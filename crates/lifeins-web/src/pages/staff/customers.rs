//! 고객 조회. 개인정보는 가려서 보여 주고, 전체를 볼 때마다 접근기록을 남긴다

use anyhow::Result;
use askama::Template;
use axum::extract::{Path, Query, State};
use axum::response::{IntoResponse, Redirect};
use axum::{Form, Router, routing};
use chrono::{DateTime, NaiveDate, Utc};
use deadpool_postgres::GenericClient;

use crate::AppState;
use crate::auth::{ClientIp, Duty, Staff, log_access};
use crate::db::{all, exec, opt};
use crate::domain::claim::{self, Claim};
use crate::domain::policy::{self, CoverageRow, HistoryRow, Loan, PartyRow, PaymentRow, Policy};
use crate::domain::pricing::Params;
use crate::error::{AppError, AppResult, rule};
use crate::row_struct;
use crate::view::{Desk, Opt, Ui, filters, render};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/staff/customers", routing::get(search))
        .route("/staff/customers/{id}", routing::get(detail))
        .route("/staff/customers/{id}/reveal", routing::post(reveal))
        .route("/staff/customers/{id}/contacts", routing::post(add_contact))
        .route("/staff/policies/{id}", routing::get(policy_detail))
}

/// 고객 정보를 볼 수 있는 직원인지. 접근 목적은 맡은 일에 따라 정한다
fn purpose(staff: &Staff) -> AppResult<&'static str> {
    if staff.can(Duty::Operations) {
        Ok("05")
    } else if staff.can(Duty::Service) {
        Ok("03")
    } else if staff.can(Duty::Claims) {
        Ok("02")
    } else if staff.can(Duty::Underwriting) {
        Ok("01")
    } else {
        Err(AppError::Forbidden)
    }
}

row_struct! {
    struct Found {
        customer_id: i64,
        customer_no: String,
        name: String,
        birth: Option<NaiveDate>,
        mobile: Option<String>,
        active: i64,
    }
}

#[derive(Template)]
#[template(path = "staff/customers.html")]
struct SearchPage {
    ui: Ui,
    query: String,
    birth: String,
    items: Vec<Found>,
    searched: bool,
}

async fn search(State(state): State<AppState>, desk: Desk, Query(params): Query<Params>) -> AppResult {
    purpose(&desk.staff)?;
    let query = params.get("q").map(|q| q.trim().to_string()).unwrap_or_default();
    let birth = params.get("birth").cloned().unwrap_or_default();
    let day = birth.parse::<NaiveDate>().ok();
    let searched = query.chars().count() >= 2;
    let items = if searched {
        let c = state.pool.get().await?;
        let upper = query.to_uppercase();
        // 증권번호·고객번호·휴대폰은 정확히 맞아야 하고, 이름은 생년월일로 좁힐 수 있다
        all(
            &c,
            "WITH hit AS (SELECT customer_id FROM customer.customer WHERE customer_no = $1 \
                    UNION SELECT policyholder_customer_id FROM policy.policy WHERE policy_no = $1 UNION SELECT insured_customer_id FROM policy.policy WHERE policy_no = $1 \
                    UNION SELECT customer_id FROM customer.customer_contact WHERE contact_value = $2 \
                    UNION (SELECT customer_id FROM customer.customer WHERE customer_name = $2 AND ($3::date IS NULL OR birth_date = $3) LIMIT 50)) \
             SELECT c.customer_id, c.customer_no, c.customer_name AS name, c.birth_date AS birth, \
                    (SELECT contact_value FROM customer.customer_contact x WHERE x.customer_id = c.customer_id AND x.contact_type = '01' ORDER BY is_primary DESC LIMIT 1) AS mobile, \
                    (SELECT count(*) FROM policy.policy p WHERE p.policyholder_customer_id = c.customer_id AND p.policy_status IN ('01','02')) AS active \
               FROM hit JOIN customer.customer c USING (customer_id) ORDER BY c.customer_name, c.birth_date LIMIT 50",
            &[&upper, &query, &day],
        )
        .await?
    } else {
        Vec::new()
    };
    render(SearchPage { query, birth, items, searched, ui: desk.ui.titled("고객 조회") })
}

row_struct! {
    struct Customer {
        customer_id: i64,
        customer_no: String,
        name: String,
        resident: Option<String>,
        birth: Option<NaiveDate>,
        gender: String,
        job_name: Option<String>,
        vip_name: Option<String>,
        status_name: String,
        login_id: Option<String>,
        last_login_at: Option<DateTime<Utc>>,
        mobile: Option<String>,
        email: Option<String>,
        address: Option<String>,
        marketing: bool,
    }
}

row_struct! {
    struct Contact {
        at: DateTime<Utc>,
        channel: String,
        category: String,
        summary: String,
        handler: Option<String>,
    }
}

#[derive(Template)]
#[template(path = "staff/customer.html")]
struct Detail {
    ui: Ui,
    customer: Customer,
    /// 연락처를 가리지 않고 보여 줄지
    revealed: bool,
    policies: Vec<Policy>,
    claims: Vec<Claim>,
    contacts: Vec<Contact>,
    channels: Vec<Opt>,
    categories: Vec<Opt>,
    can_write: bool,
}

async fn find(c: &impl GenericClient, id: i64) -> Result<Option<Customer>> {
    opt(
        c,
        "SELECT c.customer_id, c.customer_no, c.customer_name AS name, c.resident_no_masked AS resident, c.birth_date AS birth, COALESCE(common.fn_code_name('GENDER', c.gender), '') AS gender, common.fn_code_name('JOB_CODE', c.job_code) AS job_name, \
                common.fn_code_name('VIP_GRADE', c.vip_grade) AS vip_name, COALESCE(common.fn_code_name('CUSTOMER_STATUS', c.customer_status), '') AS status_name, o.login_id, o.last_login_at, \
                (SELECT contact_value FROM customer.customer_contact x WHERE x.customer_id = c.customer_id AND x.contact_type = '01' ORDER BY is_primary DESC LIMIT 1) AS mobile, \
                (SELECT contact_value FROM customer.customer_contact x WHERE x.customer_id = c.customer_id AND x.contact_type = '04' LIMIT 1) AS email, \
                (SELECT address_line1 || COALESCE(' ' || address_line2, '') FROM customer.customer_address x WHERE x.customer_id = c.customer_id AND x.is_primary ORDER BY valid_from DESC LIMIT 1) AS address, \
                c.marketing_consent_yn = 'Y' AS marketing \
           FROM customer.customer c LEFT JOIN digital.online_account o USING (customer_id) WHERE c.customer_id = $1",
        &[&id],
    )
    .await
}

async fn page(state: &AppState, desk: Desk, id: i64, revealed: bool) -> AppResult {
    let c = state.pool.get().await?;
    let customer = find(&c, id).await?.ok_or(AppError::NotFound)?;
    render(Detail {
        policies: policy::of_holder(&c, id).await?.into_iter().take(30).collect(),
        claims: claim::of_claimant(&c, id).await?.into_iter().take(10).collect(),
        contacts: all(
            &c,
            "SELECT h.contact_at AS at, COALESCE(common.fn_code_name('CONTACT_CHANNEL', h.channel_code), '') AS channel, COALESCE(common.fn_code_name('CONTACT_CATEGORY', h.contact_category), '') AS category, COALESCE(h.contact_summary, '') AS summary, u.user_name AS handler \
               FROM service.contact_history h LEFT JOIN common.app_user u ON u.user_id = h.handled_by WHERE h.customer_id = $1 ORDER BY h.contact_at DESC LIMIT 15",
            &[&id],
        )
        .await?,
        channels: state.codes.options("CONTACT_CHANNEL", "01").into_iter().filter(|o| matches!(o.value.as_str(), "01" | "02" | "04" | "05" | "07")).collect(),
        categories: state.codes.options("CONTACT_CATEGORY", "01"),
        can_write: desk.staff.can(Duty::Service),
        ui: desk.ui.titled(format!("고객 {}", customer.customer_no)),
        customer,
        revealed,
    })
}

async fn detail(State(state): State<AppState>, desk: Desk, ClientIp(ip): ClientIp, Path(id): Path<i64>) -> AppResult {
    let why = purpose(&desk.staff)?;
    log_access(&state, &desk.staff, id, why, "WEB_CUSTOMER", ip).await?;
    page(&state, desk, id, false).await
}

async fn reveal(State(state): State<AppState>, desk: Desk, ClientIp(ip): ClientIp, Path(id): Path<i64>) -> AppResult {
    let why = purpose(&desk.staff)?;
    log_access(&state, &desk.staff, id, why, "WEB_CUSTOMER_FULL", ip).await?;
    page(&state, desk, id, true).await
}

async fn add_contact(State(state): State<AppState>, desk: Desk, Path(id): Path<i64>, Form(params): Form<Params>) -> AppResult {
    desk.staff.require(Duty::Service)?;
    let get = |k: &str| params.get(k).map(|v| v.trim()).unwrap_or("");
    let summary = get("summary");
    if summary.is_empty()
        || summary.chars().count() > 500
        || !state.codes.has("CONTACT_CHANNEL", get("channel"))
        || !state.codes.has("CONTACT_CATEGORY", get("category"))
    {
        return rule("상담 채널과 종류를 고르고 내용을 500자 안으로 적어 주세요.");
    }
    let c = state.pool.get().await?;
    let n = exec(
        &c,
        "INSERT INTO service.contact_history (customer_id, contact_at, channel_code, contact_category, contact_summary, handled_by, follow_up_required_yn) \
         SELECT customer_id, common.fn_business_now(), $2, $3, $4, $5, 'N' FROM customer.customer WHERE customer_id = $1",
        &[&id, &get("channel"), &get("category"), &summary, &desk.staff.user_id],
    )
    .await?;
    if n == 0 {
        return Err(AppError::NotFound);
    }
    Ok(Redirect::to(&format!("/staff/customers/{id}?done=saved")).into_response())
}

#[derive(Template)]
#[template(path = "staff/policy.html")]
struct PolicyPage {
    ui: Ui,
    policy: Policy,
    coverages: Vec<CoverageRow>,
    parties: Vec<PartyRow>,
    payments: Vec<PaymentRow>,
    loans: Vec<Loan>,
    history: Vec<HistoryRow>,
}

async fn policy_detail(State(state): State<AppState>, desk: Desk, ClientIp(ip): ClientIp, Path(id): Path<i64>) -> AppResult {
    let why = purpose(&desk.staff)?;
    let c = state.pool.get().await?;
    let policy = policy::find(&c, id).await?.ok_or(AppError::NotFound)?;
    log_access(&state, &desk.staff, policy.holder_id, why, "WEB_POLICY", ip).await?;
    render(PolicyPage {
        coverages: policy::coverages(&c, id).await?,
        parties: policy::parties(&c, id).await?,
        payments: policy::payments(&c, id, 12).await?,
        loans: policy::loans(&c, id).await?,
        history: policy::history(&c, id).await?,
        ui: desk.ui.titled(format!("계약 {}", policy.policy_no)),
        policy,
    })
}
