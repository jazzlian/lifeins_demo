//! 청약서 쓰기: 가입자정보 → 계약 전 알릴의무 → 약관·서명

use askama::Template;
use axum::extract::{Path, Query, State};
use axum::response::{IntoResponse, Redirect};
use axum::{Form as Body, Router, routing};
use chrono::NaiveDate;
use deadpool_postgres::GenericClient;

use super::paper::Paper;
use crate::AppState;
use crate::auth::{Access, ClientIp, Customer};
use crate::db::{SELF_SERVICE, begin, value_opt};
use crate::domain::application::{self as app, Draft, Form, Insured, Person, Submission};
use crate::domain::pricing::{Params, Quote, quote};
use crate::domain::product::{self, Coverage, Product};
use crate::domain::underwriting::{self as uw, Question};
use crate::error::{AppError, AppResult, rule};
use crate::view::{Member, Opt, Ui, age_at, filters, options, render, render_invalid};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/apply/{key}", routing::get(show))
        .route("/apply/{key}/applicant", routing::post(save_applicant))
        .route("/apply/{key}/disclosure", routing::post(save_disclosure))
        .route("/apply/{key}/sign", routing::post(submit))
        .route("/apply/{key}/discard", routing::post(discard))
}

/// 단계마다 함께 쓰는 자료
struct Desk {
    draft: Draft,
    form: Form,
    product: Product,
    coverages: Vec<Coverage>,
    quote: Quote,
}

enum Opened {
    Ready(Box<Desk>),
    /// 이미 제출해 청약이 된 청약서
    Submitted(i64),
    /// 보관기간이 지났거나 내용이 남아 있지 않은 청약서
    Closed(String),
}

async fn open(c: &impl GenericClient, key: &str, me: &Customer, today: NaiveDate) -> AppResult<Opened> {
    let draft = app::find_draft(c, key, me.customer_id).await?.ok_or(AppError::NotFound)?;
    if let Some(id) = draft.application_id {
        return Ok(Opened::Submitted(id));
    }
    let (Some(form), "01") = (draft.form.clone(), draft.status.as_str()) else { return Ok(Opened::Closed(draft.product_code)) };
    let Some(product) = product::by_code(c, &draft.product_code, today).await? else { return Ok(Opened::Closed(draft.product_code)) };
    let coverages = product::coverages(c, product.product_version_id).await?;
    let quote = quote(c, &product, &coverages, form.plan.clone(), today).await?;
    Ok(Opened::Ready(Box::new(Desk { draft, form, product, coverages, quote })))
}

/// 저장 요청에서 쓴다. 쓸 수 없는 청약서면 알맞은 화면으로 돌려보낸다
async fn open_for_save(c: &impl GenericClient, key: &str, me: &Customer, today: NaiveDate) -> AppResult<Box<Desk>> {
    match open(c, key, me, today).await? {
        Opened::Ready(desk) => Ok(desk),
        Opened::Submitted(_) => rule("이미 제출한 청약서입니다. 내 보험의 청약 화면에서 이어서 진행해 주세요."),
        Opened::Closed(_) => rule("보관기간이 지난 청약서입니다. 상품 화면에서 다시 설계해 주세요."),
    }
}

impl Desk {
    fn paper(&self, me: &Customer, today: NaiveDate) -> Paper {
        let mut paper = Paper::sample(&self.product, &self.quote, Some(&me.customer_name), today);
        paper.number = "작성 중인 청약서".into();
        paper.foot = "첫 보험료를 내면 증권을 발행합니다.".into();
        if let Some(insured) = self.form.insured.as_ref().filter(|i| i.is_child) {
            paper.insured = format!("{}, {}", insured.name, paper.insured);
        }
        paper.beneficiary = self.beneficiary_text(&me.customer_name);
        paper
    }

    fn beneficiary_text(&self, holder: &str) -> String {
        if self.form.insured.is_none() {
            String::new()
        } else if self.product.is_savings() || self.product.is_child() {
            holder.to_string()
        } else if self.form.beneficiaries.is_empty() {
            "법정상속인".into()
        } else {
            self.form.beneficiaries.iter().map(|b| format!("{} {}%", b.name, b.share)).collect::<Vec<_>>().join(", ")
        }
    }

    /// 가입자 정보가 설계와 달라 보험료가 바뀌었으면 알려 준다
    fn repriced(&self) -> Option<String> {
        let (before, after) = (self.form.first_total, self.quote.total);
        (before > 0 && after > 0 && before != after).then(|| {
            format!(
                "가입자 정보에 맞춰 보험료를 다시 계산했습니다. {}원에서 {}원으로 바뀌었습니다.",
                crate::view::comma(before),
                crate::view::comma(after)
            )
        })
    }
}

// ---------------------------------------------------------------------------
// 화면
// ---------------------------------------------------------------------------

struct Child {
    customer_id: i64,
    label: String,
    selected: bool,
}

struct PersonRow {
    index: usize,
    name: String,
    birth: String,
    share: String,
    relations: Vec<Opt>,
}

#[derive(Template)]
#[template(path = "apply/applicant.html")]
struct ApplicantPage {
    ui: Ui,
    key: String,
    product: Product,
    doc: Paper,
    me: Customer,
    children: Vec<Child>,
    child_name: String,
    child_birth: String,
    child_genders: Vec<Opt>,
    jobs: Vec<Opt>,
    named: bool,
    people: Vec<PersonRow>,
    /// 직업 때문에 빼야 하는 특약
    barred: Vec<String>,
    error: Option<String>,
}

#[derive(Template)]
#[template(path = "apply/disclosure.html")]
struct DisclosurePage {
    ui: Ui,
    key: String,
    doc: Paper,
    repriced: Option<String>,
    questions: Vec<Asked>,
    height: String,
    weight: String,
    error: Option<String>,
}

struct Asked {
    question: Question,
    /// Y, N 또는 아직 답하지 않음
    answer: String,
    detail: String,
}

#[derive(Template)]
#[template(path = "apply/sign.html")]
struct SignPage {
    ui: Ui,
    key: String,
    product: Product,
    doc: Paper,
    documents: Vec<product::Document>,
    disclosures: Vec<(String, String)>,
    verifies: Vec<Opt>,
    repriced: Option<String>,
    signer: String,
    error: Option<String>,
}

#[derive(Template)]
#[template(path = "apply/closed.html")]
struct ClosedPage {
    ui: Ui,
    code: String,
}

async fn show(State(state): State<AppState>, m: Member, Path(key): Path<String>, Query(params): Query<Params>) -> AppResult {
    let c = state.pool.get().await?;
    let desk = match open(&c, &key, &m.me, m.ui.today).await? {
        Opened::Ready(desk) => desk,
        Opened::Submitted(id) => return Ok(Redirect::to(&format!("/my/applications/{id}")).into_response()),
        Opened::Closed(code) => return render(ClosedPage { code, ui: m.ui.titled("청약서") }),
    };
    // 앞 단계로 돌아가는 것만 된다
    let step =
        params.get("step").and_then(|s| s.parse::<i16>().ok()).filter(|s| (1..=desk.draft.step).contains(s)).unwrap_or(desk.draft.step);
    match step {
        1 => applicant_page(&state, &c, m, *desk, &Params::new(), Vec::new(), None).await,
        2 => disclosure_page(&c, m, *desk, None, None).await,
        _ => sign_page(&state, &c, m, *desk, None).await,
    }
}

async fn applicant_page(
    state: &AppState,
    c: &impl GenericClient,
    m: Member,
    desk: Desk,
    params: &Params,
    barred: Vec<String>,
    error: Option<String>,
) -> AppResult {
    let get = |k: &str| params.get(k).cloned();
    let saved = desk.form.insured.clone();
    let picked = get("child").and_then(|v| v.parse().ok()).or(saved.as_ref().and_then(|i| i.customer_id));
    let mut children = Vec::new();
    if desk.product.is_child() {
        for r in app::relatives(c, m.me.customer_id)
            .await?
            .into_iter()
            .filter(|r| r.relation_type == "02" && desk.product.accepts(age_at(r.birth_date, m.ui.today)))
        {
            let label = format!("{} (만 {}세)", r.customer_name, age_at(r.birth_date, m.ui.today));
            children.push(Child { customer_id: r.customer_id, label, selected: picked == Some(r.customer_id) });
        }
    }
    let new_child = saved.as_ref().filter(|i| i.is_child && i.customer_id.is_none());
    let stored: Option<String> =
        value_opt(c, "SELECT job_code FROM customer.customer WHERE customer_id = $1", &[&m.me.customer_id]).await?;
    let job = get("job").or(saved.as_ref().map(|i| i.job_code.clone())).or(stored).unwrap_or_default();
    let mut jobs = state.codes.options("JOB_CODE", &job);
    jobs.insert(0, Opt { value: String::new(), label: "직업 고르기".into(), selected: job.is_empty() });
    let people = (0..2)
        .map(|i| {
            let b = desk.form.beneficiaries.get(i);
            let value = |field: &str, saved: Option<String>| get(&format!("b{i}_{field}")).or(saved).unwrap_or_default();
            let relation = value("relation", b.map(|b| b.relation.clone()));
            let mut relations = options(
                state
                    .codes
                    .list("RELATION_TO_INSURED")
                    .iter()
                    .filter(|r| !matches!(r.code.as_str(), "01" | "06"))
                    .map(|r| (&r.code, &r.code_name)),
                &relation,
            );
            relations.insert(0, Opt { value: String::new(), label: "관계".into(), selected: relation.is_empty() });
            PersonRow {
                index: i,
                name: value("name", b.map(|b| b.name.clone())),
                birth: value("birth", b.map(|b| b.birth.to_string())),
                share: value("share", b.map(|b| b.share.to_string())),
                relations,
            }
        })
        .collect();
    let gender = get("child_gender").or(new_child.map(|i| i.gender.clone())).unwrap_or_else(|| desk.form.plan.gender.clone());
    let page = ApplicantPage {
        doc: desk.paper(&m.me, m.ui.today),
        child_name: get("child_name").or(new_child.map(|i| i.name.clone())).unwrap_or_default(),
        child_birth: get("child_birth").or(new_child.map(|i| i.birth.to_string())).unwrap_or_else(|| desk.form.plan.birth.to_string()),
        child_genders: options([("F", "여자아이"), ("M", "남자아이")], &gender),
        named: get("beneficiary").map_or(!desk.form.beneficiaries.is_empty(), |v| v == "named"),
        key: desk.draft.key,
        product: desk.product,
        ui: m.ui.titled("청약서 쓰기: 가입자정보"),
        me: m.me,
        children,
        jobs,
        people,
        barred,
        error,
    };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn disclosure_page(c: &impl GenericClient, m: Member, desk: Desk, params: Option<&Params>, error: Option<String>) -> AppResult {
    let mut questions = Vec::new();
    for question in uw::questions(c, desk.product.is_savings(), desk.product.is_child()).await? {
        let code = question.question_code.clone();
        let saved = desk.form.answers.get(&code);
        let get = |k: String| params.and_then(|p| p.get(&k)).cloned();
        let answer = get(code.clone()).unwrap_or_else(|| {
            match (saved, desk.form.disclosed) {
                (Some(_), _) => "Y",
                (None, true) => "N",
                // 흡연은 설계할 때 고른 값을 미리 넣어 둔다
                (None, false) if code == "Q06" => {
                    if desk.form.plan.smoker {
                        "Y"
                    } else {
                        "N"
                    }
                }
                _ => "",
            }
            .into()
        });
        let detail = get(format!("{code}_detail")).or(saved.cloned()).unwrap_or_default();
        questions.push(Asked { question, answer, detail });
    }
    let number =
        |key: &str, saved: Option<f64>| params.and_then(|p| p.get(key)).cloned().or(saved.map(|v| v.to_string())).unwrap_or_default();
    let page = DisclosurePage {
        doc: desk.paper(&m.me, m.ui.today),
        repriced: desk.repriced(),
        height: number("height", desk.form.height),
        weight: number("weight", desk.form.weight),
        key: desk.draft.key,
        ui: m.ui.titled("청약서 쓰기: 계약 전 알릴의무"),
        questions,
        error,
    };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn sign_page(state: &AppState, c: &impl GenericClient, m: Member, desk: Desk, error: Option<String>) -> AppResult {
    let mut disclosures = Vec::new();
    for q in uw::questions(c, desk.product.is_savings(), desk.product.is_child()).await? {
        if let Some(detail) = desk.form.answers.get(&q.question_code) {
            disclosures.push((q.question_text, detail.clone()));
        }
    }
    let page = SignPage {
        doc: desk.paper(&m.me, m.ui.today),
        documents: product::documents(c, desk.product.product_version_id).await?,
        verifies: state.codes.options("VERIFY_METHOD", "01"),
        repriced: desk.repriced(),
        key: desk.draft.key,
        product: desk.product,
        ui: m.ui.titled("청약서 쓰기: 약관과 서명"),
        signer: m.me.customer_name,
        disclosures,
        error,
    };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

// ---------------------------------------------------------------------------
// 저장
// ---------------------------------------------------------------------------

fn to_step(key: &str) -> AppResult {
    Ok(Redirect::to(&format!("/apply/{key}")).into_response())
}

async fn save_applicant(State(state): State<AppState>, m: Member, Path(key): Path<String>, Body(params): Body<Params>) -> AppResult {
    let c = state.pool.get().await?;
    let today = m.ui.today;
    let mut desk = open_for_save(&c, &key, &m.me, today).await?;
    match read_applicant(&state, &c, &m.me, &desk, &params, today).await {
        Ok(Applicant::Ready(form)) => {
            // 앞 단계를 고치면 뒷 단계 답변은 그대로 두고 2단계부터 다시 확인한다
            app::save_draft(&c, desk.draft.draft_id, 2, &form).await?;
            to_step(&key)
        }
        Ok(Applicant::Barred(form, names)) => {
            desk.form = *form;
            let message = format!("이 직업으로는 {}에 가입할 수 없습니다. 빼고 계속할지 아래에서 골라 주세요.", names.join(", "));
            applicant_page(&state, &c, m, *desk, &params, names, Some(message)).await
        }
        Err(AppError::Rule(message)) => applicant_page(&state, &c, m, *desk, &params, Vec::new(), Some(message)).await,
        Err(e) => Err(e),
    }
}

enum Applicant {
    Ready(Box<Form>),
    Barred(Box<Form>, Vec<String>),
}

async fn read_applicant(
    state: &AppState,
    c: &impl GenericClient,
    me: &Customer,
    desk: &Desk,
    params: &Params,
    today: NaiveDate,
) -> AppResult<Applicant> {
    let get = |k: &str| params.get(k).map(|v| v.trim().to_string()).unwrap_or_default();
    let product = &desk.product;
    let insured = if product.is_child() { read_child(c, me, params, today).await? } else { read_self(state, me, &get("job"))? };
    let age = age_at(insured.birth, today);
    if !product.accepts(age) {
        return rule(format!(
            "{}님은 만 {age}세라 이 상품에 가입할 수 없습니다. 만 {}세부터 {}세까지 가입할 수 있습니다.",
            insured.name, product.min_entry_age, product.max_entry_age
        ));
    }
    if let (true, Some(id)) = (product.is_medical(), insured.customer_id)
        && let Some(no) = app::medical_policy_of(c, id).await?
    {
        return rule(format!("이미 실손의료비보험(증권번호 {no})이 있습니다. 실손의료비보험은 한 사람이 하나만 가입할 수 있습니다."));
    }
    let mut form = desk.form.clone();
    form.beneficiaries = if get("beneficiary") == "named" && !product.is_child() && !product.is_savings() {
        read_people(params, today)?
    } else {
        Vec::new()
    };
    form.plan.birth = insured.birth;
    form.plan.gender = insured.gender.clone();
    let grade: i16 = state.codes.attr("JOB_CODE", &insured.job_code).and_then(|a| a.parse().ok()).unwrap_or(1);
    form.insured = Some(insured);

    let quote = quote(c, product, &desk.coverages, form.plan.clone(), today).await?;
    if let Some(problem) = quote.problem {
        return rule(problem);
    }
    let subject = app::subject(c, product, &quote, &form, grade).await?;
    let barred = uw::barred_coverages(&uw::rules(c, product.product_id, today).await?, &subject);
    if !barred.is_empty() {
        let hit: Vec<&Coverage> = desk.coverages.iter().filter(|c| barred.contains(&c.coverage_code)).collect();
        if get("drop_barred") != "Y" {
            return Ok(Applicant::Barred(Box::new(form), hit.iter().map(|c| c.coverage_name.clone()).collect()));
        }
        for c in hit {
            form.plan.sums.remove(&c.coverage_id);
        }
    }
    Ok(Applicant::Ready(Box::new(form)))
}

fn read_self(state: &AppState, me: &Customer, job: &str) -> AppResult<Insured> {
    let (Some(birth), Some(gender)) = (me.birth_date, me.gender.clone()) else {
        return rule("고객 정보에 생년월일이나 성별이 없습니다. 고객센터로 문의해 주세요.");
    };
    if !state.codes.has("JOB_CODE", job) {
        return rule("직업을 골라 주세요.");
    }
    Ok(Insured { customer_id: Some(me.customer_id), name: me.customer_name.clone(), birth, gender, job_code: job.into(), is_child: false })
}

async fn read_child(c: &impl GenericClient, me: &Customer, params: &Params, today: NaiveDate) -> AppResult<Insured> {
    let get = |k: &str| params.get(k).map(|v| v.trim().to_string()).unwrap_or_default();
    if let Ok(id) = get("child").parse::<i64>() {
        // 등록된 내 자녀만 고를 수 있다
        let Some(r) = app::relatives(c, me.customer_id).await?.into_iter().find(|r| r.customer_id == id && r.relation_type == "02") else {
            return rule("자녀를 다시 골라 주세요.");
        };
        return Ok(Insured {
            customer_id: Some(id),
            name: r.customer_name,
            birth: r.birth_date,
            gender: r.gender,
            job_code: r.job_code.unwrap_or_else(|| "F01".into()),
            is_child: true,
        });
    }
    let name = get("child_name");
    if name.chars().count() < 2 {
        return rule("자녀 이름을 입력해 주세요.");
    }
    let birth = get("child_birth").parse::<NaiveDate>().ok().filter(|b| *b <= today);
    let Some(birth) = birth else { return rule("자녀 생년월일을 입력해 주세요.") };
    if me.birth_date.is_some_and(|b| age_at(b, birth) < 14) {
        return rule("부모와 자녀의 나이 차이를 다시 확인해 주세요.");
    }
    let gender = get("child_gender");
    if !matches!(gender.as_str(), "M" | "F") {
        return rule("자녀 성별을 골라 주세요.");
    }
    Ok(Insured { customer_id: None, name, birth, gender, job_code: "F01".into(), is_child: true })
}

/// 수익자 두 명까지. 지분을 더해 100% 여야 한다
pub fn read_people(params: &Params, today: NaiveDate) -> AppResult<Vec<Person>> {
    let mut people = Vec::new();
    for i in 0..2 {
        let get = |k: &str| params.get(&format!("b{i}_{k}")).map(|v| v.trim().to_string()).unwrap_or_default();
        let name = get("name");
        if name.is_empty() {
            continue;
        }
        let Some(birth) = get("birth").parse::<NaiveDate>().ok().filter(|b| *b <= today) else {
            return rule(format!("{name}님의 생년월일을 입력해 주세요."));
        };
        let relation = get("relation");
        if !matches!(relation.as_str(), "02" | "03" | "04" | "05" | "07") {
            return rule(format!("{name}님과의 관계를 골라 주세요."));
        }
        let share = get("share").parse::<i32>().ok().filter(|s| (1..=100).contains(s));
        let Some(share) = share else { return rule(format!("{name}님이 받을 비율을 1~100 사이로 입력해 주세요.")) };
        people.push(Person { name, birth, relation, share });
    }
    let total: i32 = people.iter().map(|p| p.share).sum();
    if people.is_empty() {
        rule("수익자 이름을 입력하거나 법정상속인을 골라 주세요.")
    } else if total != 100 {
        rule(format!("받을 비율을 더해 100%가 되어야 합니다. 지금은 {total}%입니다."))
    } else {
        Ok(people)
    }
}

async fn save_disclosure(State(state): State<AppState>, m: Member, Path(key): Path<String>, Body(params): Body<Params>) -> AppResult {
    let c = state.pool.get().await?;
    let desk = open_for_save(&c, &key, &m.me, m.ui.today).await?;
    if desk.form.insured.is_none() {
        return to_step(&key);
    }
    let questions = uw::questions(&c, desk.product.is_savings(), desk.product.is_child()).await?;
    match read_answers(&desk.form, &questions, &params) {
        Ok(mut form) => {
            if questions.iter().any(|q| q.question_code == "Q06") {
                form.plan.smoker = form.answers.contains_key("Q06");
            }
            app::save_draft(&c, desk.draft.draft_id, 3, &form).await?;
            to_step(&key)
        }
        Err(AppError::Rule(message)) => disclosure_page(&c, m, *desk, Some(&params), Some(message)).await,
        Err(e) => Err(e),
    }
}

fn read_answers(form: &Form, questions: &[Question], params: &Params) -> AppResult<Form> {
    let mut form = form.clone();
    form.answers.clear();
    for (i, q) in questions.iter().enumerate() {
        if q.is_measure() {
            let read = |k: &str, range: std::ops::RangeInclusive<f64>| {
                params.get(k).and_then(|v| v.trim().parse::<f64>().ok()).filter(|v| range.contains(v))
            };
            let (Some(h), Some(w)) = (read("height", 40.0..=230.0), read("weight", 2.0..=250.0)) else {
                return rule("키와 몸무게를 숫자로 입력해 주세요.");
            };
            (form.height, form.weight) = (Some(h), Some(w));
            continue;
        }
        match params.get(&q.question_code).map(String::as_str) {
            Some("N") => {}
            Some("Y") => {
                let detail: String =
                    params.get(&format!("{}_detail", q.question_code)).map(|d| d.trim().chars().take(500).collect()).unwrap_or_default();
                if detail.is_empty() {
                    return rule(format!("{}번 질문에 ‘예’라고 답했습니다. 자세한 내용을 적어 주세요.", i + 1));
                }
                form.answers.insert(q.question_code.clone(), detail);
            }
            _ => return rule(format!("{}번 질문에 답해 주세요.", i + 1)),
        }
    }
    form.disclosed = true;
    Ok(form)
}

const AGREEMENTS: [&str; 5] = ["agree_privacy", "agree_health", "agree_share", "agree_edoc", "agree_read"];

async fn submit(
    State(state): State<AppState>,
    m: Member,
    ClientIp(ip): ClientIp,
    Access(access): Access,
    Path(key): Path<String>,
    Body(params): Body<Params>,
) -> AppResult {
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    // 같은 청약서를 두 번 제출하지 못하게 잠근다
    crate::db::exec(&tx, "SELECT 1 FROM digital.application_draft WHERE draft_key::text = $1 FOR UPDATE", &[&key]).await?;
    let desk = match open(&tx, &key, &m.me, m.ui.today).await? {
        Opened::Ready(desk) => desk,
        Opened::Submitted(id) => return Ok(Redirect::to(&format!("/my/applications/{id}")).into_response()),
        Opened::Closed(_) => return rule("보관기간이 지난 청약서입니다. 상품 화면에서 다시 설계해 주세요."),
    };
    if !desk.form.disclosed || desk.form.insured.is_none() {
        return to_step(&key);
    }
    let verify = params.get("verify").cloned().unwrap_or_default();
    let problem = if AGREEMENTS.iter().any(|a| !params.contains_key(*a)) {
        Some("모든 항목에 동의해야 청약할 수 있습니다.")
    } else if !state.codes.has("VERIFY_METHOD", &verify) {
        Some("본인인증 방법을 골라 주세요.")
    } else if params.get("signature").map(|s| s.trim()) != Some(m.me.customer_name.as_str()) {
        Some("서명 칸에 계약자 이름을 똑같이 입력해 주세요.")
    } else {
        None
    };
    if let Some(problem) = problem {
        return sign_page(&state, &tx, m, *desk, Some(problem.into())).await;
    }
    if let Some(problem) = &desk.quote.problem {
        return rule(problem.clone());
    }
    let insured = desk.form.insured.as_ref();
    if let (true, Some(id)) = (desk.product.is_medical(), insured.and_then(|i| i.customer_id))
        && app::medical_policy_of(&tx, id).await?.is_some()
    {
        return rule("이미 실손의료비보험이 있어 새로 가입할 수 없습니다.");
    }
    let job_risk_grade = insured.and_then(|i| state.codes.attr("JOB_CODE", &i.job_code)).and_then(|a| a.parse().ok()).unwrap_or(1);
    let submission = Submission {
        customer_id: m.me.customer_id,
        customer_name: &m.me.customer_name,
        product: &desk.product,
        draft: &desk.draft,
        form: &desk.form,
        quote: &desk.quote,
        verify_method: &verify,
        access,
        ip: &ip.to_string(),
        job_risk_grade,
    };
    let (id, _) = app::submit(&tx, &submission).await?;
    tx.commit().await?;
    Ok(Redirect::to(&format!("/my/applications/{id}")).into_response())
}

async fn discard(State(state): State<AppState>, m: Member, Path(key): Path<String>) -> AppResult {
    let c = state.pool.get().await?;
    let draft = app::find_draft(&c, &key, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    app::discard_draft(&c, draft.draft_id).await?;
    Ok(Redirect::to("/my/applications?done=canceled").into_response())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn params(pairs: &[(&str, &str)]) -> Params {
        pairs.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect()
    }

    fn day() -> NaiveDate {
        NaiveDate::from_ymd_opt(2026, 9, 16).unwrap()
    }

    fn message<T>(r: AppResult<T>) -> String {
        match r {
            Err(AppError::Rule(m)) => m,
            _ => String::new(),
        }
    }

    #[test]
    fn beneficiary_shares_must_add_up() {
        let two = [
            ("b0_name", "김하나"),
            ("b0_birth", "1990-01-01"),
            ("b0_relation", "02"),
            ("b0_share", "60"),
            ("b1_name", "김두나"),
            ("b1_birth", "2015-01-01"),
            ("b1_relation", "03"),
        ];
        let mut p = params(&two);
        p.insert("b1_share".into(), "40".into());
        assert_eq!(read_people(&p, day()).ok().map(|v| v.len()), Some(2));
        p.insert("b1_share".into(), "50".into());
        assert!(message(read_people(&p, day())).contains("110%"));
        assert!(!message(read_people(&params(&[]), day())).is_empty());
    }

    #[test]
    fn every_question_needs_an_answer() {
        let q = |code: &str, kind: &str| Question {
            question_code: code.into(),
            question_text: String::new(),
            help_text: None,
            detail_prompt: None,
            answer_type: kind.into(),
        };
        let list = [q("Q01", "01"), q("Q11", "02")];
        let form: Form = serde_json::from_value(serde_json::json!({"plan": {"birth": "1990-01-01", "gender": "F", "smoker": false, "insurance_term": 20, "payment_term": 20, "frequency": "01", "sums": {}}})).unwrap();
        assert!(message(read_answers(&form, &list, &params(&[("height", "165"), ("weight", "55")]))).starts_with("1번"));
        assert!(message(read_answers(&form, &list, &params(&[("Q01", "Y"), ("height", "165"), ("weight", "55")]))).contains("자세한 내용"));
        assert!(
            message(read_answers(&form, &list, &params(&[("Q01", "N"), ("height", "1.65"), ("weight", "55")]))).contains("키와 몸무게")
        );
        let ok =
            read_answers(&form, &list, &params(&[("Q01", "Y"), ("Q01_detail", "위염"), ("height", "165"), ("weight", "55")])).ok().unwrap();
        assert_eq!((ok.answers.get("Q01").map(String::as_str), ok.height, ok.disclosed), (Some("위염"), Some(165.0), true));
    }
}
