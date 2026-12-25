//! 온라인 청약: 작성 → 제출 → 자동심사 → 초회보험료 → 계약 성립

use std::collections::BTreeMap;

use anyhow::{Context, Result};
use chrono::{DateTime, NaiveDate, Utc};
use deadpool_postgres::{GenericClient, Transaction};
use serde::{Deserialize, Serialize};
use tokio_postgres::types::Json;

use super::billing::{self, Charge, Method, Source};
use super::pricing::{Plan, Quote, annualized};
use super::product::Product;
use super::underwriting::{self as uw, Subject, Verdict};
use super::{notify, record_verification, sign};
use crate::db::{all, exec, one, opt, value, value_opt};
use crate::error::{AppResult, rule};
use crate::row_struct;
use crate::view::age_at;

// ---------------------------------------------------------------------------
// 작성 중인 청약서
// ---------------------------------------------------------------------------

/// 작성 중인 청약서에 저장하는 값. 제출하면 지운다
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Form {
    pub plan: Plan,
    #[serde(default)]
    pub insured: Option<Insured>,
    /// 비어 있으면 법정상속인(보장성) 또는 계약자 본인(저축성)
    #[serde(default)]
    pub beneficiaries: Vec<Person>,
    /// "예"라고 답한 질문과 자세한 내용
    #[serde(default)]
    pub answers: BTreeMap<String, String>,
    #[serde(default)]
    pub height: Option<f64>,
    #[serde(default)]
    pub weight: Option<f64>,
    /// 알릴의무에 모두 답했는지
    #[serde(default)]
    pub disclosed: bool,
    /// 처음 설계한 보험료. 가입자 정보 때문에 달라지면 알려 준다
    #[serde(default)]
    pub first_total: i64,
}

/// 피보험자. 본인이거나 자녀
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Insured {
    /// 이미 등록된 고객이면 고객ID
    pub customer_id: Option<i64>,
    pub name: String,
    pub birth: NaiveDate,
    pub gender: String,
    pub job_code: String,
    pub is_child: bool,
}

/// 수익자처럼 계약에 이름을 올리는 사람
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Person {
    pub name: String,
    pub birth: NaiveDate,
    /// RELATION_TO_INSURED 코드
    pub relation: String,
    pub share: i32,
}

pub struct Draft {
    pub draft_id: i64,
    pub key: String,
    pub product_code: String,
    pub quote_id: Option<i64>,
    pub application_id: Option<i64>,
    pub step: i16,
    pub status: String,
    pub form: Option<Form>,
    pub expires_at: DateTime<Utc>,
}

impl From<&tokio_postgres::Row> for Draft {
    fn from(r: &tokio_postgres::Row) -> Self {
        Draft {
            draft_id: r.get("draft_id"),
            key: r.get("key"),
            product_code: r.get("product_code"),
            quote_id: r.get("quote_id"),
            application_id: r.get("application_id"),
            step: r.get("current_step"),
            status: r.get("draft_status"),
            form: r.get::<_, Option<Json<Form>>>("form_data").map(|j| j.0),
            expires_at: r.get("expires_at"),
        }
    }
}

/// 설계를 저장한다. `status` 는 QUOTE_STATUS 코드
pub async fn save_quote(
    c: &impl GenericClient,
    customer_id: Option<i64>,
    product: &Product,
    quote: &Quote,
    access: &str,
    status: &str,
) -> Result<i64> {
    let plan = &quote.plan;
    let smoker = if plan.smoker { "Y" } else { "N" };
    let id: i64 = value(
        c,
        "INSERT INTO digital.premium_quote (customer_id, product_id, product_version_id, quoted_at, access_channel, insured_birth_date, gender, smoker_yn, \
                insurance_term, payment_term, payment_frequency, main_sum_assured, total_premium, quote_status) \
         VALUES ($1, $2, $3, common.fn_business_now(), $4, $5, $6::text, $7::text, $8, $9, $10, $11::bigint, $12::bigint, $13) RETURNING quote_id",
        &[
            &customer_id,
            &product.product_id,
            &product.product_version_id,
            &access,
            &plan.birth,
            &plan.gender,
            &smoker,
            &plan.insurance_term,
            &plan.payment_term,
            &plan.frequency,
            &quote.main_sum(),
            &quote.total,
            &status,
        ],
    )
    .await?;
    save_quote_lines(c, id, quote).await?;
    Ok(id)
}

async fn save_quote_lines(c: &impl GenericClient, quote_id: i64, quote: &Quote) -> Result<()> {
    let (ids, sums, premiums) = columns(quote);
    exec(c, "DELETE FROM digital.premium_quote_coverage WHERE quote_id = $1", &[&quote_id]).await?;
    exec(
        c,
        "INSERT INTO digital.premium_quote_coverage (quote_id, coverage_id, sum_assured, premium) SELECT $1, * FROM unnest($2::int[], $3::bigint[], $4::bigint[])",
        &[&quote_id, &ids, &sums, &premiums],
    )
    .await?;
    Ok(())
}

fn columns(quote: &Quote) -> (Vec<i32>, Vec<i64>, Vec<i64>) {
    let chosen = quote.chosen();
    (
        chosen.iter().map(|l| l.coverage.coverage_id).collect(),
        chosen.iter().map(|l| l.sum).collect(),
        chosen.iter().map(|l| l.premium).collect(),
    )
}

pub async fn start_draft(tx: &Transaction<'_>, customer_id: i64, product: &Product, quote: &Quote, access: &str) -> Result<String> {
    let quote_id = save_quote(tx, Some(customer_id), product, quote, access, "02").await?;
    let form = Form {
        plan: quote.plan.clone(),
        insured: None,
        beneficiaries: Vec::new(),
        answers: BTreeMap::new(),
        height: None,
        weight: None,
        disclosed: false,
        first_total: quote.total,
    };
    value(
        tx,
        "INSERT INTO digital.application_draft (customer_id, product_id, quote_id, current_step, draft_status, access_channel, form_data, started_at, updated_at, expires_at) \
         VALUES ($1, $2, $3, 1, '01', $4, $5, common.fn_business_now(), common.fn_business_now(), \
                 common.fn_business_now() + make_interval(days => common.fn_param('DRAFT_KEEP_DAYS')::int)) RETURNING draft_key::text",
        &[&customer_id, &product.product_id, &quote_id, &access, &Json(&form)],
    )
    .await
}

/// 본인이 작성한 청약서만 찾는다
pub async fn find_draft(c: &impl GenericClient, key: &str, customer_id: i64) -> Result<Option<Draft>> {
    opt(
        c,
        "SELECT d.draft_id, d.draft_key::text AS key, p.product_code, d.quote_id, d.application_id, d.current_step, \
                CASE WHEN d.draft_status = '01' AND d.expires_at < common.fn_business_now() THEN '03' ELSE d.draft_status END AS draft_status, d.form_data, d.expires_at \
           FROM digital.application_draft d JOIN product.product p USING (product_id) WHERE d.draft_key::text = $1 AND d.customer_id = $2",
        &[&key, &customer_id],
    )
    .await
}

pub async fn save_draft(c: &impl GenericClient, draft_id: i64, step: i16, form: &Form) -> Result<()> {
    exec(
        c,
        "UPDATE digital.application_draft SET current_step = $2, form_data = $3, updated_at = common.fn_business_now() WHERE draft_id = $1 AND draft_status = '01'",
        &[&draft_id, &step, &Json(form)],
    )
    .await?;
    Ok(())
}

pub async fn discard_draft(c: &impl GenericClient, draft_id: i64) -> Result<()> {
    exec(c, "UPDATE digital.application_draft SET draft_status = '03', form_data = NULL, updated_at = common.fn_business_now() WHERE draft_id = $1 AND draft_status = '01'", &[&draft_id]).await?;
    Ok(())
}

// ---------------------------------------------------------------------------
// 사람 등록
// ---------------------------------------------------------------------------

row_struct! {
    pub struct Relative {
        pub customer_id: i64,
        pub customer_name: String,
        pub birth_date: NaiveDate,
        pub gender: String,
        pub job_code: Option<String>,
        pub relation_type: String,
    }
}

/// 고객과 가족으로 등록된 사람. `kind` 는 RELATION_TYPE(01 배우자, 02 자녀)
pub async fn relatives(c: &impl GenericClient, customer_id: i64) -> Result<Vec<Relative>> {
    all(
        c,
        "SELECT DISTINCT ON (c.customer_id) c.customer_id, c.customer_name, c.birth_date, COALESCE(c.gender::text, 'M') AS gender, c.job_code, r.relation_type \
           FROM customer.customer_relation r JOIN customer.customer c ON c.customer_id = r.related_customer_id \
          WHERE r.customer_id = $1 AND c.customer_status = '01' AND c.birth_date IS NOT NULL ORDER BY c.customer_id",
        &[&customer_id],
    )
    .await
}

pub struct NewCustomer<'a> {
    pub name: &'a str,
    pub birth: NaiveDate,
    pub gender: Option<&'a str>,
    pub job_code: Option<&'a str>,
    pub marketing: bool,
}

/// 고객을 등록한다. 주민등록번호는 받지 않으므로 생년월일로 만든 가린 번호만 둔다
pub async fn create_customer(tx: &Transaction<'_>, person: &NewCustomer<'_>) -> Result<i64> {
    let marketing = if person.marketing { "Y" } else { "N" };
    value(
        tx,
        "INSERT INTO customer.customer (customer_id, customer_no, customer_type, customer_name, resident_no_hash, resident_no_masked, birth_date, gender, job_code, job_risk_grade, \
                customer_status, vip_grade, acquisition_channel, marketing_consent_yn) OVERRIDING SYSTEM VALUE \
         SELECT s.id, 'CU' || lpad(s.id::text, 10, '0'), '01', $1, encode(sha256(convert_to('WEB-' || s.id || '-' || gen_random_uuid(), 'UTF8')), 'hex'), \
                to_char($2::date, 'YYMMDD') || '-' || CASE WHEN $3::text IS NULL THEN '*' ELSE ((CASE WHEN $2 >= DATE '2000-01-01' THEN 3 ELSE 1 END) + (CASE $3::text WHEN 'F' THEN 1 ELSE 0 END))::text END || '******', \
                $2, $3::text, $4::text, (SELECT attr1::smallint FROM common.code WHERE code_group_id = 'JOB_CODE' AND code = $4::text), '01', '01', '05', $5::text \
           FROM (SELECT nextval(pg_get_serial_sequence('customer.customer', 'customer_id')) AS id) s RETURNING customer_id",
        &[&person.name, &person.birth, &person.gender, &person.job_code, &marketing],
    )
    .await
}

/// 이미 가족으로 등록된 사람이면 그대로 쓰고, 아니면 고객과 가족관계를 새로 만든다. `relation` 은 RELATION_TYPE
async fn ensure_relative(
    tx: &Transaction<'_>,
    owner: i64,
    name: &str,
    birth: NaiveDate,
    gender: Option<&str>,
    relation: Option<&str>,
) -> Result<i64> {
    let known: Option<i64> = value_opt(
        tx,
        "SELECT c.customer_id FROM customer.customer_relation r JOIN customer.customer c ON c.customer_id = r.related_customer_id \
          WHERE r.customer_id = $1 AND c.customer_name = $2 AND c.birth_date = $3 LIMIT 1",
        &[&owner, &name, &birth],
    )
    .await?;
    if let Some(id) = known {
        return Ok(id);
    }
    let id = create_customer(tx, &NewCustomer { name, birth, gender, job_code: None, marketing: false }).await?;
    if let Some(relation) = relation {
        let reverse = match relation {
            "02" => "03",
            "03" => "02",
            other => other,
        };
        exec(
            tx,
            "INSERT INTO customer.customer_relation (customer_id, related_customer_id, relation_type) VALUES ($1, $2, $3), ($2, $1, $4)",
            &[&owner, &id, &relation, &reverse],
        )
        .await?;
    }
    Ok(id)
}

// ---------------------------------------------------------------------------
// 제출과 자동심사
// ---------------------------------------------------------------------------

/// 피보험자가 이미 유지 중인 실손의료비보험의 증권번호. 실손은 한 사람이 하나만 가입할 수 있다
pub async fn medical_policy_of(c: &impl GenericClient, insured_id: i64) -> Result<Option<String>> {
    value_opt(
        c,
        "SELECT p.policy_no FROM policy.policy p JOIN product.product pr USING (product_id) \
          WHERE p.insured_customer_id = $1 AND pr.product_category = '09' AND p.policy_status IN ('01','02','03') LIMIT 1",
        &[&insured_id],
    )
    .await
}

/// 심사 규칙이 보는 값을 모은다
pub async fn subject(c: &impl GenericClient, product: &Product, quote: &Quote, form: &Form, job_risk_grade: i16) -> Result<Subject> {
    let insured_id = form.insured.as_ref().and_then(|i| i.customer_id);
    let death_in_force: i64 = value(
        c,
        "SELECT COALESCE(sum(pc.sum_assured), 0)::bigint FROM policy.policy p JOIN policy.policy_coverage pc USING (policy_id) JOIN product.coverage cv USING (coverage_id) \
          WHERE p.insured_customer_id = $1 AND p.policy_status IN ('01','02') AND pc.coverage_status = '01' AND cv.benefit_type = '01'",
        &[&insured_id],
    )
    .await?;
    Ok(Subject {
        product_code: product.product_code.clone(),
        entry_age: quote.age,
        smoker: quote.plan.smoker,
        job_risk_grade,
        bmi: form.height.zip(form.weight).map(|(h, w)| uw::bmi(h, w)),
        death_in_force,
        coverages: quote.chosen().iter().map(|l| (l.coverage.coverage_code.clone(), l.coverage.benefit_type.clone(), l.sum)).collect(),
        disclosed: form.answers.keys().cloned().collect(),
        guardian_consent: product.is_child(),
    })
}

pub struct Submission<'a> {
    pub customer_id: i64,
    pub customer_name: &'a str,
    pub product: &'a Product,
    pub draft: &'a Draft,
    pub form: &'a Form,
    pub quote: &'a Quote,
    /// 본인인증 수단(VERIFY_METHOD)
    pub verify_method: &'a str,
    pub access: &'a str,
    pub ip: &'a str,
    pub job_risk_grade: i16,
}

/// 청약서를 접수하고 자동심사까지 마친다. 청약ID와 심사 결과를 돌려준다
pub async fn submit(tx: &Transaction<'_>, s: &Submission<'_>) -> Result<(i64, Verdict)> {
    let insured = s.form.insured.as_ref().context("피보험자 정보가 없습니다")?;
    let insured_id = match insured.customer_id {
        Some(id) => id,
        None => ensure_relative(tx, s.customer_id, &insured.name, insured.birth, Some(&insured.gender), Some("02")).await?,
    };
    let smoker = if s.quote.plan.smoker { "Y" } else { "N" };
    exec(
        tx,
        "UPDATE customer.customer SET job_code = $2, job_risk_grade = $3, smoker_yn = CASE WHEN $5 THEN smoker_yn ELSE $4::text END, updated_at = now() \
          WHERE customer_id = $1 AND (job_code, job_risk_grade) IS DISTINCT FROM ($2, $3) OR (customer_id = $1 AND NOT $5 AND smoker_yn IS DISTINCT FROM $4::text)",
        &[&insured_id, &insured.job_code, &s.job_risk_grade, &smoker, &(s.product.is_savings() || s.product.is_child())],
    )
    .await?;

    // 온라인 청약은 접속 채널별 다이렉트 코드로 접수한다(모집수수료 없음)
    let agent_code = if s.access == "03" { "ONLINE-APP" } else { "ONLINE-WEB" };
    let plan = &s.quote.plan;
    let application_id: i64 = value(
        tx,
        "INSERT INTO underwriting.application (application_id, application_no, product_id, product_version_id, policyholder_customer_id, insured_customer_id, agent_id, org_id, \
                channel_type, application_date, receipt_date, insurance_term, payment_term, payment_frequency, payment_method, main_sum_assured, total_premium, \
                first_premium_paid_yn, is_electronic_yn, application_status) OVERRIDING SYSTEM VALUE \
         SELECT i.id, 'A' || to_char(d.today, 'YYYYMM') || lpad(i.id::text, 9, '0'), $1, $2, $3, $4, a.agent_id, a.org_id, '05', d.today, d.today, $5, $6, $7, '01', \
                $8::bigint, $9::bigint, 'N', 'Y', '01' \
           FROM (SELECT nextval(pg_get_serial_sequence('underwriting.application', 'application_id')) AS id) i, (SELECT common.fn_business_date() AS today) d, \
                (SELECT agent_id, org_id FROM sales.agent WHERE agent_code = $10) a RETURNING application_id",
        &[
            &s.product.product_id,
            &s.product.product_version_id,
            &s.customer_id,
            &insured_id,
            &plan.insurance_term,
            &plan.payment_term,
            &plan.frequency,
            &s.quote.main_sum(),
            &s.quote.total,
            &agent_code,
        ],
    )
    .await?;
    let (ids, sums, premiums) = columns(s.quote);
    exec(
        tx,
        "INSERT INTO underwriting.application_coverage (application_id, coverage_id, sum_assured, premium, insurance_term, payment_term) \
         SELECT $1, u.*, $5, $6 FROM unnest($2::int[], $3::bigint[], $4::bigint[]) u",
        &[&application_id, &ids, &sums, &premiums, &plan.insurance_term, &plan.payment_term],
    )
    .await?;
    save_parties(tx, application_id, s, insured).await?;
    save_disclosure(tx, application_id, insured_id, s).await?;

    let subject = Subject {
        ..subject(
            tx,
            s.product,
            s.quote,
            &Form { insured: Some(Insured { customer_id: Some(insured_id), ..insured.clone() }), ..s.form.clone() },
            s.job_risk_grade,
        )
        .await?
    };
    let rules = uw::rules(tx, s.product.product_id, value(tx, "SELECT common.fn_business_date()", &[]).await?).await?;
    let outcome = uw::evaluate(&rules, &subject);
    // 심사자에게 넘기는 건도 1차 결과(보류)로 남겨, 어떤 규칙에 걸렸는지 화면에서 볼 수 있게 한다
    let (decision, status, comment) = match outcome.verdict {
        Verdict::Approve => ("01", "03", "자동심사 통과".to_string()),
        Verdict::Review => ("06", "02", format!("심사자 확인 필요: {}", outcome.reasons.join(", "))),
        Verdict::Decline => ("05", "05", format!("인수 기준 초과: {}", outcome.reasons.join(", "))),
    };
    let comment: String = comment.chars().take(1000).collect();
    exec(
        tx,
        "INSERT INTO underwriting.underwriting_decision (application_id, decision_seq, decision_type, decision_code, applied_rule_ids, decided_at, comments) \
         VALUES ($1, 1, '01', $2, $3, common.fn_business_now(), $4)",
        &[&application_id, &decision, &outcome.rule_ids, &comment],
    )
    .await?;
    exec(
        tx,
        "UPDATE underwriting.application SET application_status = $2::text, decision_date = CASE WHEN $2::text <> '02' THEN common.fn_business_date() END, updated_at = now() WHERE application_id = $1",
        &[&application_id, &status],
    )
    .await?;

    save_consents(tx, s.customer_id, &["01", "03", "04", "05"]).await?;
    record_verification(tx, s.customer_id, "02", s.verify_method).await?;
    let document = serde_json::to_string(s.form)?;
    for kind in ["01", "02", "03", "04"] {
        sign(tx, s.customer_id, kind, ("APPLICATION", application_id), &format!("{kind}|{application_id}|{document}"), s.ip).await?;
    }
    if let Some(quote_id) = s.draft.quote_id {
        exec(
            tx,
            "UPDATE digital.premium_quote SET quote_status = '03', application_id = $2, insured_birth_date = $3, gender = $4::text, smoker_yn = $5::text, main_sum_assured = $6::bigint, total_premium = $7::bigint WHERE quote_id = $1",
            &[&quote_id, &application_id, &plan.birth, &plan.gender, &smoker, &s.quote.main_sum(), &s.quote.total],
        )
        .await?;
        save_quote_lines(tx, quote_id, s.quote).await?;
    }
    exec(
        tx,
        "UPDATE digital.application_draft SET application_id = $2, current_step = CASE WHEN $3 = '03' THEN 5 ELSE 4 END, draft_status = '02', form_data = NULL, updated_at = common.fn_business_now() WHERE draft_id = $1",
        &[&s.draft.draft_id, &application_id, &status],
    )
    .await?;
    let link = format!("/my/applications/{application_id}");
    match outcome.verdict {
        Verdict::Approve => {
            notify(tx, s.customer_id, "01", "보험 가입이 승낙되었습니다", "첫 보험료를 내면 바로 보장이 시작됩니다.", &link).await?
        }
        Verdict::Review => {
            notify(
                tx,
                s.customer_id,
                "01",
                "청약을 심사하고 있습니다",
                "알려 주신 내용을 심사자가 확인하고 있습니다. 결과가 나오면 알려 드립니다.",
                &link,
            )
            .await?
        }
        Verdict::Decline => {
            notify(
                tx,
                s.customer_id,
                "01",
                "청약 심사 결과를 확인해 주세요",
                "이번 청약은 승낙되지 않았습니다. 이유와 다른 방법을 안내해 드립니다.",
                &link,
            )
            .await?
        }
    }
    Ok((application_id, outcome.verdict))
}

async fn save_parties(tx: &Transaction<'_>, application_id: i64, s: &Submission<'_>, insured: &Insured) -> Result<()> {
    const SQL: &str = "INSERT INTO underwriting.application_party (application_id, party_role, customer_id, party_name, relation_to_insured, beneficiary_share_rate, created_at) \
                       VALUES ($1, $2, $3, $4, $5, $6::int, common.fn_business_now())";
    let holder = s.customer_name.chars().take(50).collect::<String>();
    // 피보험자가 자녀면 계약자는 부모다
    let holder_relation = if insured.is_child { "04" } else { "01" };
    if s.product.is_savings() {
        exec(tx, SQL, &[&application_id, &"05", &Some(s.customer_id), &holder, &holder_relation, &Some(100)]).await?;
        return Ok(());
    }
    if insured.is_child {
        exec(tx, SQL, &[&application_id, &"04", &Some(s.customer_id), &holder, &holder_relation, &Some(100)]).await?;
        return Ok(());
    }
    if s.form.beneficiaries.is_empty() {
        exec(tx, SQL, &[&application_id, &"04", &None::<i64>, &"법정상속인", &"06", &Some(100)]).await?;
    }
    for person in &s.form.beneficiaries {
        let id = ensure_relative(tx, s.customer_id, &person.name, person.birth, None, relation_type(&person.relation)).await?;
        exec(tx, SQL, &[&application_id, &"04", &Some(id), &person.name, &person.relation, &Some(person.share)]).await?;
    }
    Ok(())
}

/// 피보험자와의 관계(RELATION_TO_INSURED)를 가족관계(RELATION_TYPE)로 바꾼다
pub fn relation_type(relation_to_insured: &str) -> Option<&'static str> {
    match relation_to_insured {
        "02" => Some("01"),
        "03" => Some("02"),
        "04" => Some("03"),
        "05" => Some("04"),
        _ => None,
    }
}

async fn save_disclosure(tx: &Transaction<'_>, application_id: i64, insured_id: i64, s: &Submission<'_>) -> Result<()> {
    let measures = s.form.height.zip(s.form.weight).map(|(h, w)| format!("{h}cm / {w}kg"));
    let mut codes = Vec::new();
    let mut answers = Vec::new();
    let mut details: Vec<Option<String>> = Vec::new();
    for q in uw::questions(tx, s.product.is_savings(), s.product.is_child()).await? {
        // 키·몸무게는 예/아니오 질문이 아니므로 값만 남기고 고지사항(Y)으로 세지 않는다
        let detail = if q.is_measure() { measures.clone() } else { s.form.answers.get(&q.question_code).cloned() };
        answers.push(if detail.is_some() && !q.is_measure() { "Y" } else { "N" });
        details.push(detail);
        codes.push(q.question_code);
    }
    exec(
        tx,
        "INSERT INTO underwriting.health_disclosure (application_id, insured_customer_id, question_code, answer_yn, detail_text, disclosed_at) \
         SELECT $1, $2, q.*, common.fn_business_now() FROM unnest($3::text[], $4::text[], $5::text[]) q",
        &[&application_id, &insured_id, &codes, &answers, &details],
    )
    .await?;
    Ok(())
}

/// 동의를 남긴다. 이미 유효한 동의가 있으면 건너뛴다
pub async fn save_consents(tx: &Transaction<'_>, customer_id: i64, kinds: &[&str]) -> Result<()> {
    exec(
        tx,
        "INSERT INTO customer.customer_consent (customer_id, consent_type, consent_yn, consent_at, channel_code, expires_at) \
         SELECT $1, k, 'Y', common.fn_business_now(), '05', CASE WHEN k = '02' THEN (common.fn_business_date() + interval '2 years')::date END FROM unnest($2::text[]) k \
          WHERE NOT EXISTS (SELECT 1 FROM customer.customer_consent x WHERE x.customer_id = $1 AND x.consent_type = k AND x.consent_yn = 'Y' \
                               AND x.withdrawn_at IS NULL AND COALESCE(x.expires_at, DATE '9999-12-31') >= common.fn_business_date())",
        &[&customer_id, &kinds],
    )
    .await?;
    Ok(())
}

// ---------------------------------------------------------------------------
// 조회
// ---------------------------------------------------------------------------

row_struct! {
    pub struct Application {
        pub application_id: i64,
        pub application_no: String,
        pub application_date: NaiveDate,
        pub decision_date: Option<NaiveDate>,
        pub status: String,
        pub status_name: String,
        pub product_code: String,
        pub product_name: String,
        pub product_type: String,
        pub product_category: String,
        pub holder_id: i64,
        pub holder_name: String,
        pub insured_id: i64,
        pub insured_name: String,
        pub insured_birth: NaiveDate,
        pub insured_gender: String,
        pub insurance_term: i16,
        pub payment_term: i16,
        pub frequency: String,
        pub main_sum: i64,
        pub applied_premium: i64,
        pub paid: bool,
        pub online: bool,
        pub policy_id: Option<i64>,
        pub policy_no: Option<String>,
        pub expires_on: Option<NaiveDate>,
    }
}

impl Application {
    /// 승낙돼서 초회보험료만 내면 되는 상태
    pub fn is_payable(&self) -> bool {
        self.online && matches!(self.status.as_str(), "03" | "04") && self.policy_id.is_none()
    }
    pub fn is_open(&self) -> bool {
        matches!(self.status.as_str(), "01" | "02") || self.is_payable()
    }
    pub fn term_text(&self) -> String {
        super::product::Term { insurance: self.insurance_term, payment: self.payment_term }.label(&self.product_category)
    }
    pub fn frequency_text(&self) -> &'static str {
        super::pricing::frequency_text(&self.frequency)
    }
}

pub const APPLICATION_SQL: &str = "SELECT a.application_id, a.application_no, a.application_date, a.decision_date, a.application_status AS status, \
        COALESCE(common.fn_code_name('APPLICATION_STATUS', a.application_status), '') AS status_name, pr.product_code, pr.product_name, pr.product_type, pr.product_category, \
        a.policyholder_customer_id AS holder_id, h.customer_name AS holder_name, a.insured_customer_id AS insured_id, i.customer_name AS insured_name, i.birth_date AS insured_birth, COALESCE(i.gender::text, '') AS insured_gender, \
        a.insurance_term, a.payment_term, a.payment_frequency AS frequency, a.main_sum_assured::bigint AS main_sum, a.total_premium::bigint AS applied_premium, \
        a.first_premium_paid_yn = 'Y' AS paid, a.channel_type = '05' AS online, p.policy_id, p.policy_no, \
        CASE WHEN p.policy_id IS NULL AND a.application_status IN ('03','04') THEN a.decision_date + 30 END AS expires_on \
   FROM underwriting.application a JOIN product.product pr USING (product_id) \
   JOIN customer.customer h ON h.customer_id = a.policyholder_customer_id JOIN customer.customer i ON i.customer_id = a.insured_customer_id \
   LEFT JOIN policy.policy p ON p.application_id = a.application_id";

pub async fn find(c: &impl GenericClient, application_id: i64) -> Result<Option<Application>> {
    opt(c, &format!("{APPLICATION_SQL} WHERE a.application_id = $1"), &[&application_id]).await
}

row_struct! {
    /// 심사 결과를 반영한 담보
    pub struct FinalCoverage {
        pub coverage_id: i32,
        pub coverage_name: String,
        pub coverage_type: String,
        pub benefit_type: String,
        pub benefit_basis: String,
        pub sum: i64,
        pub applied_premium: i64,
        pub premium: i64,
        pub loading_rate: Option<f64>,
        pub exclusion_months: Option<i16>,
    }
}

/// 청약 담보. 할증 승낙이면 사망·진단 담보의 보험료를 올리고, 부담보면 보장하지 않는 기간을 붙인다
pub async fn final_coverages(c: &impl GenericClient, application_id: i64) -> Result<Vec<FinalCoverage>> {
    all(
        c,
        "WITH d AS (SELECT decision_code, loading_rate, exclusion_coverage_id, exclusion_period_months FROM underwriting.underwriting_decision WHERE application_id = $1 ORDER BY decision_seq DESC LIMIT 1) \
         SELECT ac.coverage_id, cv.coverage_name, cv.coverage_type, cv.benefit_type, cv.benefit_basis, ac.sum_assured::bigint AS sum, ac.premium::bigint AS applied_premium, \
                (CASE WHEN l.loading IS NOT NULL THEN round(ac.premium * (1 + l.loading / 100.0), -1) ELSE ac.premium END)::bigint AS premium, l.loading::float8 AS loading_rate, \
                CASE WHEN d.exclusion_coverage_id = ac.coverage_id THEN d.exclusion_period_months END AS exclusion_months \
           FROM underwriting.application_coverage ac JOIN product.coverage cv USING (coverage_id) LEFT JOIN d ON true \
           CROSS JOIN LATERAL (SELECT CASE WHEN d.decision_code = '02' AND cv.benefit_type IN ('01','02') THEN d.loading_rate END AS loading) l \
          WHERE ac.application_id = $1 ORDER BY cv.coverage_type, ac.application_coverage_id",
        &[&application_id],
    )
    .await
}

row_struct! {
    pub struct Party {
        pub party_role: String,
        pub role_name: String,
        pub party_name: String,
        pub relation_name: String,
        pub share: Option<f64>,
    }
}

pub async fn parties(c: &impl GenericClient, application_id: i64) -> Result<Vec<Party>> {
    all(
        c,
        "SELECT party_role, COALESCE(common.fn_code_name('PARTY_ROLE', party_role), '') AS role_name, party_name, \
                COALESCE(common.fn_code_name('RELATION_TO_INSURED', relation_to_insured), '') AS relation_name, beneficiary_share_rate::float8 AS share \
           FROM underwriting.application_party WHERE application_id = $1 ORDER BY party_role, application_party_id",
        &[&application_id],
    )
    .await
}

row_struct! {
    pub struct Decision {
        pub decision_seq: i16,
        pub decision_type: String,
        pub type_name: String,
        pub decision_code: String,
        pub code_name: String,
        pub loading_rate: Option<f64>,
        pub exclusion_name: Option<String>,
        pub exclusion_months: Option<i16>,
        pub comments: Option<String>,
        pub underwriter_name: Option<String>,
        pub decided_at: DateTime<Utc>,
    }
}

pub async fn decisions(c: &impl GenericClient, application_id: i64) -> Result<Vec<Decision>> {
    all(
        c,
        "SELECT d.decision_seq, d.decision_type, COALESCE(common.fn_code_name('UW_DECISION_TYPE', d.decision_type), '') AS type_name, d.decision_code, \
                COALESCE(common.fn_code_name('UW_DECISION_CODE', d.decision_code), '') AS code_name, d.loading_rate::float8 AS loading_rate, cv.coverage_name AS exclusion_name, \
                d.exclusion_period_months AS exclusion_months, d.comments, u.user_name AS underwriter_name, d.decided_at \
           FROM underwriting.underwriting_decision d LEFT JOIN product.coverage cv ON cv.coverage_id = d.exclusion_coverage_id LEFT JOIN common.app_user u ON u.user_id = d.underwriter_user_id \
          WHERE d.application_id = $1 ORDER BY d.decision_seq",
        &[&application_id],
    )
    .await
}

// ---------------------------------------------------------------------------
// 초회보험료 납입과 계약 성립
// ---------------------------------------------------------------------------

/// 초회보험료를 결제하고 계약을 만든다. 결제가 거절되면 `Err(이유)`
pub async fn pay_and_issue(
    tx: &Transaction<'_>,
    app: &Application,
    method: &Method,
    transfer_day: i16,
    access: &str,
) -> AppResult<Result<i64, &'static str>> {
    if app.product_category == "09" {
        // 청약서를 두 장 써서 둘 다 승낙받았어도 계약은 하나만 성립한다. 피보험자를 잠가 동시에 내는 경우도 막는다
        exec(tx, "SELECT 1 FROM customer.customer WHERE customer_id = $1 FOR UPDATE", &[&app.insured_id]).await?;
        if medical_policy_of(tx, app.insured_id).await?.is_some() {
            return rule("이미 실손의료비보험이 있어 새로 가입할 수 없습니다. 이 청약은 취소해 주세요.");
        }
    }
    let premium: i64 = final_coverages(tx, app.application_id).await?.iter().map(|c| c.premium).sum();
    let charge = Charge {
        customer_id: app.holder_id,
        policy_id: None,
        application_id: Some(app.application_id),
        purpose: "01",
        amount: premium,
        access,
    };
    let txn_id = match billing::charge(tx, &charge, method).await? {
        Ok(id) => id,
        Err(reason) => return Ok(Err(reason)),
    };
    let policy_id = issue(tx, app, premium, method, transfer_day).await?;
    exec(tx, "UPDATE billing.payment_transaction SET policy_id = $2 WHERE payment_txn_id = $1", &[&txn_id, &policy_id]).await?;
    Ok(Ok(policy_id))
}

row_struct! {
    struct Issued {
        policy_id: i64,
        policy_no: String,
        org_id: i32,
    }
}

async fn issue(tx: &Transaction<'_>, app: &Application, premium: i64, method: &Method, transfer_day: i16) -> Result<i64> {
    let yearly = annualized(premium, &app.frequency);
    let issued: Issued = one(
        tx,
        "INSERT INTO policy.policy (policy_id, policy_no, application_id, product_id, product_version_id, policyholder_customer_id, insured_customer_id, agent_id, org_id, channel_type, \
                ifrs17_group_id, contract_date, issue_date, effective_date, maturity_date, payment_end_date, insurance_term, payment_term, payment_frequency, payment_method, \
                premium_amount, annualized_premium, main_sum_assured, policy_status, status_changed_date, paid_installments, accumulated_premium, cash_value) OVERRIDING SYSTEM VALUE \
         SELECT s.id, 'P' || to_char(d.today, 'YYYY') || lpad(s.id::text, 10, '0'), a.application_id, a.product_id, a.product_version_id, a.policyholder_customer_id, a.insured_customer_id, \
                a.agent_id, a.org_id, a.channel_type, \
                (SELECT group_id FROM accounting.ifrs17_contract_group g WHERE g.product_id = a.product_id AND g.cohort_year = extract(year FROM d.today) ORDER BY g.profitability_bucket LIMIT 1), \
                d.today, d.today, d.today, CASE WHEN a.insurance_term <> 999 THEN (d.today + make_interval(years => a.insurance_term))::date END, \
                (d.today + make_interval(years => a.payment_term))::date, a.insurance_term, a.payment_term, a.payment_frequency, $2, $3::bigint, $4::bigint, a.main_sum_assured, \
                CASE WHEN a.payment_term = 0 THEN '02' ELSE '01' END, d.today, 1, $3::bigint, 0 \
           FROM underwriting.application a, (SELECT common.fn_business_date() AS today) d, (SELECT nextval(pg_get_serial_sequence('policy.policy', 'policy_id')) AS id) s \
          WHERE a.application_id = $1 RETURNING policy_id, policy_no, org_id",
        &[&app.application_id, &method.code, &premium, &yearly],
    )
    .await?;
    let id = issued.policy_id;

    let coverages = final_coverages(tx, app.application_id).await?;
    let ids: Vec<i32> = coverages.iter().map(|c| c.coverage_id).collect();
    let sums: Vec<i64> = coverages.iter().map(|c| c.sum).collect();
    let premiums: Vec<i64> = coverages.iter().map(|c| c.premium).collect();
    let loadings: Vec<Option<f64>> = coverages.iter().map(|c| c.loading_rate).collect();
    let exclusions: Vec<Option<i32>> = coverages.iter().map(|c| c.exclusion_months.map(i32::from)).collect();
    exec(
        tx,
        "INSERT INTO policy.policy_coverage (policy_id, coverage_id, sum_assured, premium, insurance_term, payment_term, coverage_start_date, coverage_end_date, coverage_status, \
                loading_rate, exclusion_yn, exclusion_end_date) \
         SELECT p.policy_id, u.coverage_id, u.sum, u.premium, p.insurance_term, p.payment_term, p.effective_date, p.maturity_date, '01', u.loading, \
                CASE WHEN u.months IS NULL THEN 'N' ELSE 'Y' END, (p.effective_date + make_interval(months => u.months))::date \
           FROM policy.policy p, unnest($2::int[], $3::bigint[], $4::bigint[], $5::float8[], $6::int[]) AS u(coverage_id, sum, premium, loading, months) WHERE p.policy_id = $1",
        &[&id, &ids, &sums, &premiums, &loadings, &exclusions],
    )
    .await?;
    // 계약자(01), 주피보험자(02), 수익자(04·05), 미성년 피보험자의 친권자(07). 법정상속인은 계약자 행에 관계 06 으로 둔다
    exec(
        tx,
        "INSERT INTO policy.policy_party (policy_id, customer_id, party_role, beneficiary_share_rate, beneficiary_order, relation_to_insured, valid_from) \
         SELECT p.policy_id, p.policyholder_customer_id, '01', NULL::numeric, NULL::smallint, h.relation, p.contract_date FROM policy.policy p CROSS JOIN LATERAL (SELECT CASE WHEN $2 THEN '04' ELSE '01' END AS relation) h WHERE p.policy_id = $1 \
         UNION ALL SELECT p.policy_id, p.insured_customer_id, '02', NULL::numeric, NULL::smallint, '01', p.contract_date FROM policy.policy p WHERE p.policy_id = $1 \
         UNION ALL SELECT p.policy_id, p.policyholder_customer_id, '07', NULL::numeric, NULL::smallint, '04', p.contract_date FROM policy.policy p WHERE p.policy_id = $1 AND $2 \
         UNION ALL SELECT p.policy_id, COALESCE(ap.customer_id, p.policyholder_customer_id), ap.party_role, ap.beneficiary_share_rate, 1::smallint, ap.relation_to_insured, p.contract_date \
           FROM policy.policy p JOIN underwriting.application_party ap ON ap.application_id = p.application_id AND ap.party_role IN ('04','05') WHERE p.policy_id = $1",
        &[&id, &app_is_child(tx, app).await?],
    )
    .await?;
    exec(
        tx,
        "INSERT INTO policy.policy_status_history (policy_id, changed_at, old_status, new_status, reason_detail, changed_by) \
         SELECT policy_id, common.fn_business_now(), NULL, policy_status, '신계약 성립(초회보험료 납입)', left(common.fn_actor(), 30) FROM policy.policy WHERE policy_id = $1",
        &[&id],
    )
    .await?;
    billing::register_account(tx, id, app.holder_id, method, transfer_day).await?;
    exec(
        tx,
        "INSERT INTO billing.premium_payment (policy_id, installment_no, due_date, premium_amount, paid_amount, payment_status, paid_at, payment_method, bank_code, receipt_no) \
         SELECT policy_id, 1, effective_date, premium_amount, premium_amount, '01', common.fn_business_now(), payment_method, $2, \
                'R' || to_char(effective_date, 'YYYYMMDD') || lpad(policy_id::text, 10, '0') || '001' FROM policy.policy WHERE policy_id = $1",
        &[&id, &method.institution],
    )
    .await?;
    billing::refresh_cash_value(tx, id).await?;
    let source = Source { system: "BILLING", kind: "DAILY_COLLECTION", id: None };
    billing::journal(tx, source, Some(id), issued.org_id, "온라인 초회보험료 수납", &[("1110", premium, 0), ("2100", 0, premium)]).await?;
    cede(tx, id).await?;

    exec(
        tx,
        "UPDATE underwriting.application SET first_premium_paid_yn = 'Y', first_premium_paid_at = common.fn_business_now(), payment_method = $2, updated_at = now() WHERE application_id = $1",
        &[&app.application_id, &method.code],
    )
    .await?;
    exec(
        tx,
        "UPDATE digital.application_draft SET current_step = 6, updated_at = common.fn_business_now() WHERE application_id = $1",
        &[&app.application_id],
    )
    .await?;
    exec(
        tx,
        "UPDATE customer.customer SET first_contract_date = common.fn_business_date(), updated_at = now() WHERE customer_id = $1 AND first_contract_date IS NULL",
        &[&app.holder_id],
    )
    .await?;
    let body = format!("증권번호 {} 계약의 보장이 오늘 시작됐습니다. 증권은 언제든 다시 볼 수 있습니다.", issued.policy_no);
    notify(tx, app.holder_id, "04", "가입을 마쳤습니다", &body, &format!("/my/policies/{id}")).await?;
    Ok(id)
}

/// 부모가 자녀를 피보험자로 넣은 청약인지
async fn app_is_child(tx: &Transaction<'_>, app: &Application) -> Result<bool> {
    let today: NaiveDate = value(tx, "SELECT common.fn_business_date()", &[]).await?;
    let same: bool = value(
        tx,
        "SELECT policyholder_customer_id = insured_customer_id FROM underwriting.application WHERE application_id = $1",
        &[&app.application_id],
    )
    .await?;
    Ok(!same && age_at(app.insured_birth, today) < 19)
}

/// 보유한도를 넘는 담보는 재보험사에 나눠 넘긴다. 규칙은 데이터 생성(sql/04)과 같다
async fn cede(tx: &Transaction<'_>, policy_id: i64) -> Result<()> {
    exec(
        tx,
        "INSERT INTO reinsurance.cession (policy_coverage_id, policy_id, treaty_id, cession_date, ceded_sum_assured, cession_rate, cession_status) \
         SELECT DISTINCT ON (pc.policy_coverage_id) pc.policy_coverage_id, pc.policy_id, t.treaty_id, p.contract_date, x.ceded, round(x.ceded / pc.sum_assured, 4), '01' \
           FROM policy.policy_coverage pc JOIN policy.policy p USING (policy_id) JOIN product.coverage c USING (coverage_id) \
           JOIN reinsurance.treaty t ON t.covered_benefit_type = c.benefit_type AND t.treaty_type <> '03' AND t.treaty_code <> 'TR-GROUP-QS' \
                AND p.contract_date BETWEEN t.effective_from AND COALESCE(t.effective_to, DATE '9999-12-31') AND pc.sum_assured > t.retention_amount \
           CROSS JOIN LATERAL (SELECT CASE t.treaty_type WHEN '02' THEN LEAST(t.treaty_limit, pc.sum_assured - t.retention_amount) \
                WHEN '04' THEN pc.sum_assured - t.retention_amount ELSE round(pc.sum_assured * t.cession_rate) END AS ceded) x \
          WHERE pc.policy_id = $1 AND (c.benefit_type IN ('01','02','05','10') OR (c.benefit_type = '08' AND c.coverage_type = '01')) \
          ORDER BY pc.policy_coverage_id, t.retention_amount DESC",
        &[&policy_id],
    )
    .await?;
    Ok(())
}

/// 고객이 청약을 거둬들인다. 아직 계약이 되지 않은 청약만 가능하다
pub async fn withdraw(tx: &Transaction<'_>, app: &Application) -> AppResult<()> {
    let changed = exec(
        tx,
        "UPDATE underwriting.application SET application_status = '06', decision_date = COALESCE(decision_date, common.fn_business_date()), updated_at = now() \
          WHERE application_id = $1 AND application_status IN ('01','02','03','04') AND NOT EXISTS (SELECT 1 FROM policy.policy p WHERE p.application_id = $1)",
        &[&app.application_id],
    )
    .await?;
    if changed == 0 { rule("이미 처리가 끝난 청약이라 취소할 수 없습니다.") } else { Ok(()) }
}
