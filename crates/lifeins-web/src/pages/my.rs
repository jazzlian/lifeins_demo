//! 내 보험: 한눈에 보기, 계약, 청약과 설계, 알림, 1:1 문의

use anyhow::Result;
use askama::Template;
use axum::extract::{Path, Query, State};
use axum::response::{IntoResponse, Redirect};
use axum::{Form, Router, routing};
use chrono::{DateTime, NaiveDate, Utc};
use deadpool_postgres::GenericClient;

use super::paper::Paper;
use crate::AppState;
use crate::auth::Access;
use crate::db::{SELF_SERVICE, all, begin, exec, opt};
use crate::domain::application::{self as app, Application, Decision, FinalCoverage, Party};
use crate::domain::billing::{Account, Method, active_account, sample_account};
use crate::domain::claim::{self, Claim};
use crate::domain::policy::{self, CoverageRow, HistoryRow, Loan, PartyRow, PaymentRow, Policy};
use crate::domain::pricing::Params;
use crate::error::{AppError, AppResult};
use crate::row_struct;
use crate::view::{Member, Opt, Ui, comma, filters, options, render, render_invalid};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/my", routing::get(dashboard))
        .route("/my/policies", routing::get(policies))
        .route("/my/policies/{id}", routing::get(policy_detail))
        .route("/my/applications", routing::get(applications))
        .route("/my/applications/{id}", routing::get(application_detail))
        .route("/my/applications/{id}/pay", routing::post(pay_first))
        .route("/my/applications/{id}/withdraw", routing::post(withdraw))
        .route("/my/notifications", routing::get(notifications).post(read_all))
        .route("/my/notifications/{id}", routing::get(open_notification))
        .route("/my/inquiries", routing::get(inquiries).post(ask))
        .route("/my/inquiries/new", routing::get(ask_form))
        .route("/my/inquiries/{id}", routing::get(inquiry))
}

// ---------------------------------------------------------------------------
// 한눈에 보기
// ---------------------------------------------------------------------------

struct Todo {
    text: String,
    action: &'static str,
    link: String,
}

row_struct! {
    struct Protection {
        coverage_name: String,
        insured_name: String,
        benefit_type: String,
        benefit_basis: String,
        sum: i64,
        policies: i64,
    }
}

impl Protection {
    fn text(&self) -> String {
        let prefix = match self.benefit_basis.as_str() {
            "03" => "하루 ",
            "02" => "연간 한도 ",
            _ if self.benefit_type == "07" => "매달 ",
            _ => "",
        };
        format!("{prefix}{}", crate::view::korean_amount(self.sum))
    }
}

#[derive(Template)]
#[template(path = "my/dashboard.html")]
struct Dashboard {
    ui: Ui,
    name: String,
    todos: Vec<Todo>,
    active: usize,
    monthly: i64,
    accumulated: i64,
    policies: Vec<Policy>,
    protections: Vec<Protection>,
    claims: Vec<Claim>,
}

async fn dashboard(State(state): State<AppState>, m: Member) -> AppResult {
    let c = state.pool.get().await?;
    let id = m.me.customer_id;
    let policies = policy::of_holder(&c, id).await?;
    let mut todos = Vec::new();
    for p in &policies {
        if p.status == "01" && p.unpaid_count > 0 {
            todos.push(Todo {
                text: format!("{} 보험료 {}회분 {}원이 밀렸습니다.", p.product_name, p.unpaid_count, comma(p.unpaid_amount)),
                action: "보험료 내기",
                link: format!("/my/policies/{}/pay", p.policy_id),
            });
        }
        if let Some(due) = policy::arrears(&c, p).await?.filter(|d| m.ui.today <= d.deadline) {
            let text = if due.is_pending() {
                "부활 신청을 심사하고 있습니다."
            } else {
                "의 보장이 멈췄습니다. 되살릴 수 있습니다."
            };
            todos.push(Todo {
                text: format!("{}{}{text}", p.product_name, if due.is_pending() { " " } else { "" }),
                action: "계약 되살리기",
                link: format!("/my/policies/{}/reinstate", p.policy_id),
            });
        }
    }
    for a in my_applications(&c, id).await?.iter().filter(|a| a.is_payable()) {
        todos.push(Todo {
            text: format!("{} 청약이 승낙되었습니다. 첫 보험료를 내면 보장이 시작됩니다.", a.product_name),
            action: "첫 보험료 내기",
            link: format!("/my/applications/{}", a.application_id),
        });
    }
    for d in open_drafts(&c, id).await? {
        todos.push(Todo {
            text: format!(
                "쓰다 만 {} 청약서가 있습니다. {}까지 보관합니다.",
                d.display_name,
                crate::view::seoul(d.expires_at).format("%-m월 %-d일")
            ),
            action: "이어 쓰기",
            link: format!("/apply/{}", d.key),
        });
    }
    let monthly = policies.iter().filter(|p| p.status == "01").map(|p| match p.frequency.as_str() {
        "01" => p.premium,
        "02" => p.premium / 3,
        "03" => p.premium / 6,
        "04" => p.premium / 12,
        _ => 0,
    });
    let claims = claim::of_claimant(&c, id).await?.into_iter().take(3).collect();
    render(Dashboard {
        active: policies.iter().filter(|p| p.in_force()).count(),
        monthly: monthly.sum(),
        accumulated: policies.iter().filter(|p| p.in_force() || p.is_lapsed()).map(|p| p.accumulated).sum(),
        protections: protections(&c, id).await?,
        name: m.me.customer_name,
        ui: m.ui.titled("내 보험"),
        todos,
        claims,
        policies: policies.into_iter().filter(|p| p.in_force() || p.is_lapsed()).collect(),
    })
}

/// 유지 중인 계약의 보장을 피보험자와 담보별로 더한다
async fn protections(c: &impl GenericClient, customer_id: i64) -> Result<Vec<Protection>> {
    all(
        c,
        "SELECT cv.coverage_name, i.customer_name AS insured_name, cv.benefit_type, cv.benefit_basis, sum(pc.sum_assured)::bigint AS sum, count(DISTINCT p.policy_id) AS policies \
           FROM policy.policy p JOIN policy.policy_coverage pc USING (policy_id) JOIN product.coverage cv USING (coverage_id) JOIN customer.customer i ON i.customer_id = p.insured_customer_id \
          WHERE p.policyholder_customer_id = $1 AND p.policy_status IN ('01','02') AND pc.coverage_status = '01' \
          GROUP BY 1, 2, 3, 4 ORDER BY 2, 3, 5 DESC",
        &[&customer_id],
    )
    .await
}

// ---------------------------------------------------------------------------
// 계약
// ---------------------------------------------------------------------------

#[derive(Template)]
#[template(path = "my/policies.html")]
struct Policies {
    ui: Ui,
    live: Vec<Policy>,
    ended: Vec<Policy>,
}

async fn policies(State(state): State<AppState>, m: Member) -> AppResult {
    let c = state.pool.get().await?;
    let (live, ended) = policy::of_holder(&c, m.me.customer_id).await?.into_iter().partition(|p| p.in_force() || p.is_lapsed());
    render(Policies { live, ended, ui: m.ui.titled("내 계약") })
}

#[derive(Template)]
#[template(path = "my/policy.html")]
struct PolicyPage {
    ui: Ui,
    policy: Policy,
    coverages: Vec<CoverageRow>,
    parties: Vec<PartyRow>,
    payments: Vec<PaymentRow>,
    account: Option<Account>,
    loans: Vec<Loan>,
    history: Vec<HistoryRow>,
    cooling_off: Option<NaiveDate>,
    claimable: bool,
}

async fn policy_detail(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    let c = state.pool.get().await?;
    let policy = policy::owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    let coverages = policy::coverages(&c, id).await?;
    render(PolicyPage {
        claimable: policy.in_force() && coverages.iter().any(claim::is_claimable),
        cooling_off: policy::cooling_off_until(&c, &policy).await?,
        parties: policy::parties(&c, id).await?,
        payments: policy::payments(&c, id, 12).await?,
        account: active_account(&c, id).await?,
        loans: policy::loans(&c, id).await?,
        history: policy::history(&c, id).await?,
        ui: m.ui.titled(policy.product_name.clone()),
        coverages,
        policy,
    })
}

// ---------------------------------------------------------------------------
// 청약과 설계
// ---------------------------------------------------------------------------

row_struct! {
    struct OpenDraft {
        key: String,
        display_name: String,
        step_name: String,
        updated_at: DateTime<Utc>,
        expires_at: DateTime<Utc>,
    }
}

/// 이어서 쓸 수 있는 청약서만. 생성한 데이터의 청약서에는 입력값이 없어 이어 쓸 수 없다
async fn open_drafts(c: &impl GenericClient, customer_id: i64) -> Result<Vec<OpenDraft>> {
    all(
        c,
        "SELECT d.draft_key::text AS key, x.display_name, COALESCE(common.fn_code_name('DRAFT_STEP', d.current_step::text), '') AS step_name, d.updated_at, d.expires_at \
           FROM digital.application_draft d JOIN digital.product_display x USING (product_id) \
          WHERE d.customer_id = $1 AND d.draft_status = '01' AND d.form_data IS NOT NULL AND d.expires_at > common.fn_business_now() ORDER BY d.updated_at DESC",
        &[&customer_id],
    )
    .await
}

async fn my_applications(c: &impl GenericClient, customer_id: i64) -> Result<Vec<Application>> {
    all(
        c,
        &format!(
            "{} WHERE a.policyholder_customer_id = $1 ORDER BY a.application_date DESC, a.application_id DESC LIMIT 30",
            app::APPLICATION_SQL
        ),
        &[&customer_id],
    )
    .await
}

row_struct! {
    struct SavedQuote {
        product_code: String,
        display_name: String,
        quoted_at: DateTime<Utc>,
        birth: NaiveDate,
        gender: String,
        smoker: String,
        insurance_term: i16,
        payment_term: i16,
        frequency: String,
        main_sum: i64,
        premium: i64,
        coverage_ids: Vec<i32>,
        sums: Vec<i64>,
    }
}

impl SavedQuote {
    /// 저장한 조건 그대로 설계 화면을 연다
    fn link(&self) -> String {
        let sums: String = self.coverage_ids.iter().zip(&self.sums).map(|(id, sum)| format!("&sa_{id}={sum}")).collect();
        format!(
            "/products/{}?birth={}&gender={}&smoker={}&term={}-{}&freq={}{sums}",
            self.product_code, self.birth, self.gender, self.smoker, self.insurance_term, self.payment_term, self.frequency
        )
    }
}

async fn saved_quotes(c: &impl GenericClient, customer_id: i64) -> Result<Vec<SavedQuote>> {
    all(
        c,
        "SELECT p.product_code, x.display_name, q.quoted_at, q.insured_birth_date AS birth, q.gender::text AS gender, q.smoker_yn::text AS smoker, q.insurance_term, q.payment_term, q.payment_frequency AS frequency, \
                q.main_sum_assured::bigint AS main_sum, q.total_premium::bigint AS premium, \
                ARRAY(SELECT pc.coverage_id FROM product.product_coverage pc WHERE pc.product_version_id = q.product_version_id ORDER BY pc.coverage_id) AS coverage_ids, \
                ARRAY(SELECT COALESCE(qc.sum_assured, 0)::bigint FROM product.product_coverage pc LEFT JOIN digital.premium_quote_coverage qc ON qc.quote_id = q.quote_id AND qc.coverage_id = pc.coverage_id \
                       WHERE pc.product_version_id = q.product_version_id ORDER BY pc.coverage_id) AS sums \
           FROM digital.premium_quote q JOIN product.product p USING (product_id) JOIN digital.product_display x USING (product_id) \
          WHERE q.customer_id = $1 AND q.quote_status = '02' AND q.quoted_at > common.fn_business_now() - make_interval(days => common.fn_param('QUOTE_KEEP_DAYS')::int) \
            AND NOT EXISTS (SELECT 1 FROM digital.application_draft d WHERE d.quote_id = q.quote_id) ORDER BY q.quoted_at DESC LIMIT 20",
        &[&customer_id],
    )
    .await
}

#[derive(Template)]
#[template(path = "my/applications.html")]
struct Applications {
    ui: Ui,
    drafts: Vec<OpenDraft>,
    applications: Vec<Application>,
    quotes: Vec<SavedQuote>,
}

async fn applications(State(state): State<AppState>, m: Member) -> AppResult {
    let c = state.pool.get().await?;
    let id = m.me.customer_id;
    render(Applications {
        drafts: open_drafts(&c, id).await?,
        applications: my_applications(&c, id).await?,
        quotes: saved_quotes(&c, id).await?,
        ui: m.ui.titled("청약과 설계"),
    })
}

/// 본인이 계약자인 청약만
async fn owned_application(c: &impl GenericClient, id: i64, customer_id: i64) -> AppResult<Application> {
    app::find(c, id).await?.filter(|a| a.holder_id == customer_id).ok_or(AppError::NotFound)
}

#[derive(Template)]
#[template(path = "my/application.html")]
struct ApplicationPage {
    ui: Ui,
    /// 청약 단계(4 심사결과, 5 첫 보험료, 6 가입완료)
    step: usize,
    application: Application,
    coverages: Vec<FinalCoverage>,
    premium: i64,
    parties: Vec<Party>,
    decision: Option<Decision>,
    /// 자동심사에서 걸린 규칙
    reasons: Vec<String>,
    doc: Option<Paper>,
    pay: PayForm,
    error: Option<String>,
}

/// 첫 보험료를 낼 때 입력하는 값
struct PayForm {
    is_card: bool,
    banks: Vec<Opt>,
    cards: Vec<Opt>,
    account: String,
    days: Vec<Opt>,
    /// 저축성보험은 카드로 낼 수 없다
    card_allowed: bool,
}

pub fn transfer_days(current: &str) -> Vec<Opt> {
    options(["5", "10", "15", "20", "25"].map(|d| (d.to_string(), format!("매달 {d}일"))), current)
}

fn with_blank(mut list: Vec<Opt>, label: &str) -> Vec<Opt> {
    let none = !list.iter().any(|o| o.selected);
    list.insert(0, Opt { value: String::new(), label: label.into(), selected: none });
    list
}

async fn application_page(state: &AppState, m: Member, id: i64, params: &Params, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let application = owned_application(&c, id, m.me.customer_id).await?;
    let coverages = app::final_coverages(&c, id).await?;
    let decisions = app::decisions(&c, id).await?;
    let reasons = decisions
        .first()
        .and_then(|d| d.comments.as_deref())
        .and_then(|t| t.split_once(": "))
        .map_or(Vec::new(), |(_, list)| list.split(", ").map(Into::into).collect());
    let pressed = m.ui.flash.is_none() && params.get("new").is_some();
    let doc = match application.policy_id {
        Some(policy_id) => {
            let policy = policy::owned(&c, policy_id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
            Some(Paper::issued(&policy, &policy::coverages(&c, policy_id).await?, &policy::parties(&c, policy_id).await?, pressed))
        }
        None => None,
    };
    let get = |k: &str| params.get(k).map(String::as_str).unwrap_or("");
    let pay = PayForm {
        is_card: get("method") == "02",
        banks: with_blank(state.codes.institutions("BANK", get("bank")), "은행 고르기"),
        cards: with_blank(state.codes.institutions("CARD", get("card")), "카드사 고르기"),
        account: if get("account").is_empty() { sample_account() } else { get("account").into() },
        days: transfer_days(if get("day").is_empty() { "25" } else { get("day") }),
        card_allowed: application.product_type != "02",
    };
    let page = ApplicationPage {
        step: match (&doc, application.is_payable()) {
            (Some(_), _) => 6,
            (None, true) => 5,
            _ => 4,
        },
        premium: coverages.iter().map(|c| c.premium).sum(),
        parties: app::parties(&c, id).await?,
        decision: decisions.into_iter().next_back(),
        ui: m.ui.titled("청약 결과"),
        application,
        coverages,
        reasons,
        doc,
        pay,
        error,
    };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn application_detail(State(state): State<AppState>, m: Member, Path(id): Path<i64>, Query(params): Query<Params>) -> AppResult {
    application_page(&state, m, id, &params, None).await
}

async fn pay_first(
    State(state): State<AppState>,
    m: Member,
    Access(access): Access,
    Path(id): Path<i64>,
    Form(params): Form<Params>,
) -> AppResult {
    match try_pay_first(&state, &m, id, access, &params).await {
        Ok(()) => Ok(Redirect::to(&format!("/my/applications/{id}?new=1")).into_response()),
        Err(AppError::Rule(message)) => application_page(&state, m, id, &params, Some(message)).await,
        Err(e) => Err(e),
    }
}

async fn try_pay_first(state: &AppState, m: &Member, id: i64, access: &str, params: &Params) -> AppResult<()> {
    let get = |k: &str| params.get(k).map(String::as_str).unwrap_or("");
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    exec(&tx, "SELECT 1 FROM underwriting.application WHERE application_id = $1 FOR UPDATE", &[&id]).await?;
    let a = owned_application(&tx, id, m.me.customer_id).await?;
    if !a.is_payable() {
        return Err(AppError::Rule("첫 보험료를 낼 수 있는 상태가 아닙니다.".into()));
    }
    if a.status == "04" && get("agree_change").is_empty() {
        return Err(AppError::Rule("바뀐 조건에 동의해야 가입할 수 있습니다.".into()));
    }
    let method = Method::from_form(get("method"), get("bank"), get("account"), get("card"), &state.codes)?;
    if method.code == "02" && a.product_type == "02" {
        return Err(AppError::Rule("저축성보험은 계좌이체로만 낼 수 있습니다.".into()));
    }
    let day = get("day").parse::<i16>().ok().filter(|d| matches!(d, 5 | 10 | 15 | 20 | 25)).unwrap_or(25);
    let paid = app::pay_and_issue(&tx, &a, &method, day, access).await?;
    // 결제가 거절돼도 실패 기록은 남긴다
    tx.commit().await?;
    paid.map(|_| ()).map_err(|reason| AppError::Rule(format!("결제하지 못했습니다: {reason}. 다른 계좌나 카드로 다시 시도해 주세요.")))
}

async fn withdraw(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    exec(&tx, "SELECT 1 FROM underwriting.application WHERE application_id = $1 FOR UPDATE", &[&id]).await?;
    let a = owned_application(&tx, id, m.me.customer_id).await?;
    app::withdraw(&tx, &a).await?;
    tx.commit().await?;
    Ok(Redirect::to("/my/applications?done=canceled").into_response())
}

// ---------------------------------------------------------------------------
// 알림
// ---------------------------------------------------------------------------

row_struct! {
    struct Notification {
        notification_id: i64,
        title: String,
        body: String,
        link: Option<String>,
        sent_at: DateTime<Utc>,
        unread: bool,
    }
}

const NOTIFICATION_SQL: &str =
    "SELECT notification_id, title, body, link_path AS link, sent_at, read_at IS NULL AS unread FROM digital.notification";

#[derive(Template)]
#[template(path = "my/notifications.html")]
struct Notifications {
    ui: Ui,
    items: Vec<Notification>,
}

async fn notifications(State(state): State<AppState>, m: Member) -> AppResult {
    let c = state.pool.get().await?;
    let items = all(
        &c,
        &format!("{NOTIFICATION_SQL} WHERE customer_id = $1 ORDER BY sent_at DESC, notification_id DESC LIMIT 50"),
        &[&m.me.customer_id],
    )
    .await?;
    render(Notifications { items, ui: m.ui.titled("알림") })
}

async fn read_all(State(state): State<AppState>, m: Member) -> AppResult {
    let c = state.pool.get().await?;
    exec(
        &c,
        "UPDATE digital.notification SET read_at = common.fn_business_now() WHERE customer_id = $1 AND read_at IS NULL",
        &[&m.me.customer_id],
    )
    .await?;
    Ok(Redirect::to("/my/notifications").into_response())
}

/// 읽음으로 바꾸고 알림이 가리키는 화면으로 보낸다
async fn open_notification(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    let c = state.pool.get().await?;
    let item: Notification =
        opt(&c, &format!("{NOTIFICATION_SQL} WHERE notification_id = $1 AND customer_id = $2"), &[&id, &m.me.customer_id])
            .await?
            .ok_or(AppError::NotFound)?;
    exec(&c, "UPDATE digital.notification SET read_at = common.fn_business_now() WHERE notification_id = $1 AND read_at IS NULL", &[&id])
        .await?;
    let link = crate::auth::safe_next(item.link.as_deref(), "/my/notifications");
    Ok(Redirect::to(&link).into_response())
}

// ---------------------------------------------------------------------------
// 1:1 문의
// ---------------------------------------------------------------------------

row_struct! {
    struct Inquiry {
        inquiry_id: i64,
        category_name: String,
        title: String,
        content: String,
        answered: bool,
        inquired_at: DateTime<Utc>,
        answer: Option<String>,
        answered_at: Option<DateTime<Utc>>,
        product_name: Option<String>,
    }
}

const INQUIRY_SQL: &str = "SELECT q.inquiry_id, COALESCE(common.fn_code_name('CONTACT_CATEGORY', q.inquiry_category), '') AS category_name, q.title, q.content, q.inquiry_status = '02' AS answered, q.inquired_at, q.answer, q.answered_at, \
        pr.product_name FROM digital.inquiry q LEFT JOIN policy.policy p USING (policy_id) LEFT JOIN product.product pr USING (product_id)";

#[derive(Template)]
#[template(path = "my/inquiries.html")]
struct Inquiries {
    ui: Ui,
    items: Vec<Inquiry>,
}

async fn inquiries(State(state): State<AppState>, m: Member) -> AppResult {
    let c = state.pool.get().await?;
    let items =
        all(&c, &format!("{INQUIRY_SQL} WHERE q.customer_id = $1 ORDER BY q.inquired_at DESC LIMIT 50"), &[&m.me.customer_id]).await?;
    render(Inquiries { items, ui: m.ui.titled("1:1 문의") })
}

#[derive(Template)]
#[template(path = "my/inquiry.html")]
struct InquiryPage {
    ui: Ui,
    item: Inquiry,
}

async fn inquiry(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    let c = state.pool.get().await?;
    let item: Inquiry = opt(&c, &format!("{INQUIRY_SQL} WHERE q.inquiry_id = $1 AND q.customer_id = $2"), &[&id, &m.me.customer_id])
        .await?
        .ok_or(AppError::NotFound)?;
    render(InquiryPage { ui: m.ui.titled(item.title.clone()), item })
}

#[derive(Template)]
#[template(path = "my/inquiry_new.html")]
struct AskPage {
    ui: Ui,
    categories: Vec<Opt>,
    policies: Vec<Opt>,
    title: String,
    content: String,
    error: Option<String>,
}

async fn ask_page(state: &AppState, m: Member, params: &Params, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let get = |k: &str| params.get(k).cloned().unwrap_or_default();
    let mine = policy::of_holder(&c, m.me.customer_id).await?;
    let policies = options(
        mine.iter()
            .filter(|p| p.in_force() || p.is_lapsed())
            .map(|p| (p.policy_id.to_string(), format!("{} ({})", p.product_name, p.policy_no))),
        &get("policy"),
    );
    let page = AskPage {
        categories: with_blank(state.codes.options("CONTACT_CATEGORY", &get("category")), "문의 종류 고르기"),
        policies: with_blank(policies, "해당 없음"),
        title: get("title"),
        content: get("content"),
        ui: m.ui.titled("1:1 문의하기"),
        error,
    };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn ask_form(State(state): State<AppState>, m: Member, Query(params): Query<Params>) -> AppResult {
    ask_page(&state, m, &params, None).await
}

async fn ask(State(state): State<AppState>, m: Member, Form(params): Form<Params>) -> AppResult {
    let get = |k: &str| params.get(k).map(|v| v.trim().to_string()).unwrap_or_default();
    let (category, title, content) = (get("category"), get("title"), get("content"));
    let problem = if !state.codes.has("CONTACT_CATEGORY", &category) {
        Some("문의 종류를 골라 주세요.")
    } else if title.is_empty() || title.chars().count() > 100 {
        Some("제목을 100자 안으로 입력해 주세요.")
    } else if content.is_empty() || content.chars().count() > 2000 {
        Some("내용을 2,000자 안으로 입력해 주세요.")
    } else {
        None
    };
    if let Some(problem) = problem {
        return ask_page(&state, m, &params, Some(problem.into())).await;
    }
    let c = state.pool.get().await?;
    let policy_id = match get("policy").parse::<i64>() {
        Ok(id) => Some(policy::owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?.policy_id),
        Err(_) => None,
    };
    exec(
        &c,
        "INSERT INTO digital.inquiry (customer_id, policy_id, inquiry_category, title, content, inquiry_status, inquired_at) VALUES ($1, $2, $3, $4, $5, '01', common.fn_business_now())",
        &[&m.me.customer_id, &policy_id, &category, &title, &content],
    )
    .await?;
    Ok(Redirect::to("/my/inquiries?done=inquired").into_response())
}
