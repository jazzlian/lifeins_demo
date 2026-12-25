//! 인수심사: 자동심사가 넘긴 청약과 부활 신청

use anyhow::Result;
use askama::Template;
use axum::extract::{Path, Query, State};
use axum::response::{IntoResponse, Redirect};
use axum::{Form, Router, routing};
use chrono::NaiveDate;
use deadpool_postgres::{GenericClient, Transaction};

use super::{PAGE, page_of};
use crate::AppState;
use crate::auth::{ClientIp, Duty, log_access};
use crate::db::{all, begin, exec, opt};
use crate::domain::application::{self as app, Application, Decision, FinalCoverage, Party};
use crate::domain::notify;
use crate::domain::pricing::Params;
use crate::error::{AppError, AppResult, rule};
use crate::row_struct;
use crate::view::{Desk, Opt, Ui, comma, filters, options, render, render_invalid};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/staff/underwriting", routing::get(queue))
        .route("/staff/underwriting/{id}", routing::get(detail).post(decide))
        .route("/staff/reinstatements/{id}", routing::post(decide_reinstatement))
}

row_struct! {
    struct Waiting {
        application_id: i64,
        application_no: String,
        product_name: String,
        insured_name: String,
        age: i32,
        main_sum: i64,
        premium: i64,
        status_name: String,
        reasons: Option<String>,
        days: i32,
    }
}

row_struct! {
    struct Revival {
        reinstatement_id: i64,
        policy_id: i64,
        policy_no: String,
        product_name: String,
        holder_name: String,
        lapse_date: NaiveDate,
        overdue: i64,
        detail: Option<String>,
    }
}

#[derive(Template)]
#[template(path = "staff/underwriting.html")]
struct Queue {
    ui: Ui,
    items: Vec<Waiting>,
    revivals: Vec<Revival>,
    page: i64,
    more: bool,
}

async fn queue(State(state): State<AppState>, desk: Desk, Query(params): Query<Params>) -> AppResult {
    desk.staff.require(Duty::Underwriting)?;
    let c = state.pool.get().await?;
    let page = page_of(&params);
    let mut items: Vec<Waiting> = all(
        &c,
        "SELECT a.application_id, a.application_no, pr.product_name, i.customer_name AS insured_name, extract(year FROM age(a.application_date, i.birth_date))::int AS age, \
                a.main_sum_assured::bigint AS main_sum, a.total_premium::bigint AS premium, COALESCE(common.fn_code_name('APPLICATION_STATUS', a.application_status), '') AS status_name, \
                (SELECT split_part(d.comments, ': ', 2) FROM underwriting.underwriting_decision d WHERE d.application_id = a.application_id AND d.decision_type = '01' ORDER BY d.decision_seq LIMIT 1) AS reasons, \
                (common.fn_business_date() - a.application_date)::int AS days \
           FROM underwriting.application a JOIN product.product pr USING (product_id) JOIN customer.customer i ON i.customer_id = a.insured_customer_id \
          WHERE a.application_status IN ('01','02') AND a.channel_type = '05' ORDER BY a.application_date, a.application_id LIMIT $1 OFFSET $2",
        &[&(PAGE + 1), &((page - 1) * PAGE)],
    )
    .await?;
    let more = items.len() as i64 > PAGE;
    items.truncate(PAGE as usize);
    let revivals = all(
        &c,
        "SELECT r.reinstatement_id, r.policy_id, p.policy_no, pr.product_name, h.customer_name AS holder_name, r.lapse_date, (r.overdue_premium + r.overdue_interest)::bigint AS overdue, \
                (SELECT c.after_value ->> 'disclosure' FROM policy.policy_change c WHERE c.policy_id = r.policy_id AND c.change_type = '07' AND c.change_status = '01' ORDER BY c.requested_at DESC LIMIT 1) AS detail \
           FROM policy.reinstatement r JOIN policy.policy p USING (policy_id) JOIN product.product pr USING (product_id) JOIN customer.customer h ON h.customer_id = p.policyholder_customer_id \
          WHERE r.reinstatement_status = '01' AND p.policy_status = '03' ORDER BY r.reinstatement_date, r.reinstatement_id LIMIT 50",
        &[],
    )
    .await?;
    render(Queue { items, revivals, page, more, ui: desk.ui.titled("인수심사") })
}

row_struct! {
    struct Person {
        customer_id: i64,
        name: String,
        birth: NaiveDate,
        gender: String,
        job_name: String,
        risk_grade: i16,
        smoker: bool,
        income: String,
    }
}

row_struct! {
    struct Answer {
        question: String,
        yes: bool,
        detail: Option<String>,
    }
}

row_struct! {
    struct InForce {
        product_name: String,
        contract_date: NaiveDate,
        status_name: String,
        main_sum: i64,
    }
}

row_struct! {
    struct Totals {
        death: i64,
        claims: i64,
        declined: i64,
    }
}

#[derive(Template)]
#[template(path = "staff/application.html")]
struct Detail {
    ui: Ui,
    application: Application,
    person: Person,
    answers: Vec<Answer>,
    coverages: Vec<FinalCoverage>,
    premium: i64,
    parties: Vec<Party>,
    decisions: Vec<Decision>,
    policies: Vec<InForce>,
    totals: Totals,
    loadings: Vec<Opt>,
    riders: Vec<Opt>,
    periods: Vec<Opt>,
    choice: String,
    comment: String,
    decidable: bool,
    error: Option<String>,
}

async fn person(c: &impl GenericClient, application_id: i64) -> Result<Option<Person>> {
    opt(
        c,
        "SELECT i.customer_id, i.customer_name AS name, i.birth_date AS birth, COALESCE(common.fn_code_name('GENDER', i.gender), '') AS gender, COALESCE(common.fn_code_name('JOB_CODE', i.job_code), '모름') AS job_name, \
                COALESCE(i.job_risk_grade, 1)::smallint AS risk_grade, COALESCE(i.smoker_yn = 'Y', false) AS smoker, COALESCE(common.fn_code_name('INCOME_BAND', i.income_band), '모름') AS income \
           FROM underwriting.application a JOIN customer.customer i ON i.customer_id = a.insured_customer_id WHERE a.application_id = $1",
        &[&application_id],
    )
    .await
}

async fn page(state: &AppState, desk: Desk, id: i64, params: &Params, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let application = app::find(&c, id).await?.ok_or(AppError::NotFound)?;
    let person = person(&c, id).await?.ok_or(AppError::NotFound)?;
    let coverages = app::final_coverages(&c, id).await?;
    let get = |k: &str| params.get(k).map(String::as_str).unwrap_or("");
    let detail = Detail {
        answers: all(
            &c,
            "SELECT COALESCE(q.question_text, common.fn_code_name('DISCLOSURE_QUESTION', d.question_code), d.question_code) AS question, d.answer_yn = 'Y' AS yes, d.detail_text AS detail \
               FROM underwriting.health_disclosure d LEFT JOIN underwriting.disclosure_question q USING (question_code) WHERE d.application_id = $1 ORDER BY d.answer_yn DESC, d.question_code",
            &[&id],
        )
        .await?,
        policies: all(
            &c,
            "SELECT pr.product_name, p.contract_date, COALESCE(common.fn_code_name('POLICY_STATUS', p.policy_status), '') AS status_name, p.main_sum_assured::bigint AS main_sum \
               FROM policy.policy p JOIN product.product pr USING (product_id) WHERE p.insured_customer_id = $1 AND p.policy_status IN ('01','02','03') ORDER BY p.contract_date DESC LIMIT 20",
            &[&person.customer_id],
        )
        .await?,
        totals: crate::db::one(
            &c,
            "SELECT COALESCE((SELECT sum(pc.sum_assured) FROM policy.policy p JOIN policy.policy_coverage pc USING (policy_id) JOIN product.coverage cv USING (coverage_id) WHERE p.insured_customer_id = $1 AND p.policy_status IN ('01','02') \
                              AND pc.coverage_status = '01' AND cv.benefit_type = '01'), 0)::bigint AS death, \
                    (SELECT count(*) FROM claim.claim WHERE insured_customer_id = $1 AND receipt_date > common.fn_business_date() - 1096) AS claims, \
                    (SELECT count(*) FROM underwriting.application WHERE insured_customer_id = $1 AND application_status = '05' AND application_id <> $2) AS declined",
            &[&person.customer_id, &id],
        )
        .await?,
        premium: coverages.iter().map(|c| c.premium).sum(),
        parties: app::parties(&c, id).await?,
        decisions: app::decisions(&c, id).await?,
        loadings: options(["25", "50", "75", "100"].map(|v| (v, format!("{v}%"))), if get("loading").is_empty() { "25" } else { get("loading") }),
        riders: options(coverages.iter().filter(|c| c.coverage_type == "02").map(|c| (c.coverage_id.to_string(), &c.coverage_name)), get("exclusion")),
        periods: options([("12", "1년"), ("24", "2년"), ("36", "3년"), ("60", "5년")], if get("months").is_empty() { "24" } else { get("months") }),
        choice: if get("decision").is_empty() { "01".into() } else { get("decision").into() },
        comment: get("comment").into(),
        decidable: application.online && matches!(application.status.as_str(), "01" | "02"),
        ui: desk.ui.titled(format!("청약 {}", application.application_no)),
        application,
        person,
        coverages,
        error,
    };
    if detail.error.is_some() { render_invalid(detail) } else { render(detail) }
}

async fn detail(State(state): State<AppState>, desk: Desk, ClientIp(ip): ClientIp, Path(id): Path<i64>) -> AppResult {
    desk.staff.require(Duty::Underwriting)?;
    let c = state.pool.get().await?;
    let insured = person(&c, id).await?.ok_or(AppError::NotFound)?;
    drop(c);
    log_access(&state, &desk.staff, insured.customer_id, "01", "WEB_UNDERWRITING", ip).await?;
    page(&state, desk, id, &Params::new(), None).await
}

async fn decide(State(state): State<AppState>, desk: Desk, Path(id): Path<i64>, Form(params): Form<Params>) -> AppResult {
    desk.staff.require(Duty::Underwriting)?;
    match try_decide(&state, &desk, id, &params).await {
        Ok(()) => Ok(Redirect::to(&format!("/staff/underwriting/{id}?done=decided")).into_response()),
        Err(AppError::Rule(e)) => page(&state, desk, id, &params, Some(e)).await,
        Err(e) => Err(e),
    }
}

async fn try_decide(state: &AppState, desk: &Desk, id: i64, params: &Params) -> AppResult<()> {
    let get = |k: &str| params.get(k).map(|v| v.trim()).unwrap_or("");
    let comment = get("comment");
    if comment.is_empty() || comment.chars().count() > 1000 {
        return rule("심사 의견을 1,000자 안으로 적어 주세요. 조건부 승낙이면 고객에게 그대로 보입니다.");
    }
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, &desk.staff.user_id).await?;
    exec(&tx, "SELECT 1 FROM underwriting.application WHERE application_id = $1 FOR UPDATE", &[&id]).await?;
    let a = app::find(&tx, id).await?.ok_or(AppError::NotFound)?;
    if !a.online || !matches!(a.status.as_str(), "01" | "02") {
        return rule("이미 결정이 끝난 청약입니다.");
    }
    let coverages = app::final_coverages(&tx, id).await?;
    let (mut loading, mut exclusion, mut months) = (None::<f64>, None::<i32>, None::<i32>);
    let status = match get("decision") {
        "01" => "03",
        "02" => {
            if !coverages.iter().any(|c| matches!(c.benefit_type.as_str(), "01" | "02")) {
                return rule("할증은 사망·진단 담보가 있는 청약에만 할 수 있습니다.");
            }
            loading = get("loading").parse().ok().filter(|v| (1.0..=200.0).contains(v));
            if loading.is_none() {
                return rule("할증률을 골라 주세요.");
            }
            "04"
        }
        "03" => {
            exclusion = get("exclusion").parse().ok().filter(|v| coverages.iter().any(|c| c.coverage_id == *v && c.coverage_type == "02"));
            months = get("months").parse().ok().filter(|v| (1..=120).contains(v));
            if exclusion.is_none() || months.is_none() {
                return rule("보장하지 않을 특약과 기간을 골라 주세요. 특약이 없는 청약은 부담보로 승낙할 수 없습니다.");
            }
            "04"
        }
        "05" => "05",
        _ => return rule("심사 결과를 골라 주세요."),
    };
    exec(
        &tx,
        "INSERT INTO underwriting.underwriting_decision (application_id, decision_seq, decision_type, underwriter_user_id, decision_code, loading_rate, exclusion_coverage_id, exclusion_period_months, decided_at, comments) \
         SELECT $1, COALESCE((SELECT max(decision_seq) FROM underwriting.underwriting_decision WHERE application_id = $1), 0) + 1, '02', $2, $3, $4::float8, $5, $6::int, common.fn_business_now(), $7",
        &[&id, &desk.staff.user_id, &get("decision"), &loading, &exclusion, &months, &comment],
    )
    .await?;
    exec(
        &tx,
        "UPDATE underwriting.application SET application_status = $2, decision_date = common.fn_business_date(), underwriter_user_id = $3, updated_at = now() WHERE application_id = $1",
        &[&id, &status, &desk.staff.user_id],
    )
    .await?;
    exec(
        &tx,
        "UPDATE digital.application_draft SET current_step = CASE WHEN $2 THEN 5 ELSE 4 END WHERE application_id = $1 AND current_step < 5",
        &[&id, &(status != "05")],
    )
    .await?;
    let link = format!("/my/applications/{id}");
    let (title, body) = match status {
        "03" => ("보험 가입이 승낙되었습니다", "첫 보험료를 내면 바로 보장이 시작됩니다."),
        "04" => ("조건을 붙여 승낙했습니다", "바뀐 조건을 확인하고 동의하면 가입할 수 있습니다."),
        _ => ("청약 심사 결과를 확인해 주세요", "이번 청약은 승낙되지 않았습니다. 이유와 다른 방법을 안내해 드립니다."),
    };
    notify(&tx, a.holder_id, "01", title, body, &link).await?;
    tx.commit().await?;
    Ok(())
}

async fn decide_reinstatement(State(state): State<AppState>, desk: Desk, Path(id): Path<i64>, Form(params): Form<Params>) -> AppResult {
    desk.staff.require(Duty::Underwriting)?;
    let approve = match params.get("decision").map(String::as_str) {
        Some("approve") => true,
        Some("decline") => false,
        _ => return rule("승인할지 거절할지 골라 주세요."),
    };
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, &desk.staff.user_id).await?;
    settle_reinstatement(&tx, id, approve).await?;
    tx.commit().await?;
    Ok(Redirect::to("/staff/underwriting?done=decided").into_response())
}

row_struct! {
    struct Settled {
        policy_id: i64,
        holder_id: i64,
        product_name: String,
        overdue: i64,
    }
}

async fn settle_reinstatement(tx: &Transaction<'_>, id: i64, approve: bool) -> AppResult<()> {
    let done: Option<Settled> = opt(
        tx,
        "UPDATE policy.reinstatement r SET reinstatement_status = CASE WHEN $2 THEN '02' ELSE '03' END FROM policy.policy p JOIN product.product pr USING (product_id) \
          WHERE r.reinstatement_id = $1 AND r.reinstatement_status = '01' AND p.policy_id = r.policy_id AND p.policy_status = '03' \
         RETURNING r.policy_id, p.policyholder_customer_id AS holder_id, pr.product_name, (r.overdue_premium + r.overdue_interest)::bigint AS overdue",
        &[&id, &approve],
    )
    .await?;
    let Some(s) = done else { return rule("이미 처리한 신청입니다.") };
    let link = format!("/my/policies/{}/reinstate", s.policy_id);
    if approve {
        let body = format!("밀린 보험료와 이자 약 {}원을 내면 {}의 보장이 다시 시작됩니다.", comma(s.overdue), s.product_name);
        notify(tx, s.holder_id, "04", "계약을 되살릴 수 있습니다", &body, &link).await?;
    } else {
        exec(
            tx,
            "UPDATE policy.policy_change SET change_status = '03', completed_at = common.fn_business_now(), handled_by = left(common.fn_actor(), 30) WHERE policy_id = $1 AND change_type = '07' AND change_status = '01'",
            &[&s.policy_id],
        )
        .await?;
        notify(
            tx,
            s.holder_id,
            "04",
            "계약을 되살리지 못했습니다",
            &format!("{}의 부활 심사가 거절되었습니다. 해약환급금을 확인해 보세요.", s.product_name),
            &format!("/my/policies/{}", s.policy_id),
        )
        .await?;
    }
    Ok(())
}
