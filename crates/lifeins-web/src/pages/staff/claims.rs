//! 보험금심사

use askama::Template;
use axum::extract::{Path, Query, State};
use axum::response::{IntoResponse, Redirect};
use axum::{Form, Router, routing};

use super::{PAGE, page_of};
use crate::AppState;
use crate::auth::{ClientIp, Duty, log_access};
use crate::db::{all, begin, exec, opt};
use crate::domain::claim::{self, Assessment, Check, Claim, ClaimLine, Document, LineDecision, Payment};
use crate::domain::pricing::Params;
use crate::error::{AppError, AppResult, rule};
use crate::pages::claims::send_file;
use crate::row_struct;
use crate::view::{Desk, Opt, Ui, filters, options, render, render_invalid};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/staff/claims", routing::get(queue))
        .route("/staff/claims/{id}", routing::get(detail).post(decide))
        .route("/staff/claims/{id}/investigate", routing::post(investigate))
        .route("/staff/claims/{id}/pay", routing::post(pay))
        .route("/staff/claims/{id}/documents/{document_id}", routing::get(download))
}

#[derive(Template)]
#[template(path = "staff/claims.html")]
struct Queue {
    ui: Ui,
    items: Vec<Claim>,
    filters: Vec<Opt>,
    query: String,
    current: String,
    page: i64,
    more: bool,
}

async fn queue(State(state): State<AppState>, desk: Desk, Query(params): Query<Params>) -> AppResult {
    desk.staff.require(Duty::Claims)?;
    let c = state.pool.get().await?;
    let query = params.get("q").map(|q| q.trim().to_uppercase()).unwrap_or_default();
    let current = params.get("view").cloned().unwrap_or_else(|| "open".into());
    let (condition, order) = match current.as_str() {
        "mine" => ("c.claim_status IN ('01','02') AND c.adjuster_user_id = $1", "c.receipt_date, c.claim_id"),
        "review" => ("c.claim_status = '03' AND $1::text IS NOT NULL", "c.receipt_date, c.claim_id"),
        "pay" => ("c.claim_status = '04' AND $1::text IS NOT NULL", "c.decision_date, c.claim_id"),
        "done" => (
            "c.claim_status IN ('05','06','07','08') AND c.decision_date > common.fn_business_date() - 14 AND $1::text IS NOT NULL",
            "c.decision_date DESC, c.claim_id DESC",
        ),
        // 고객이 홈페이지에서 방금 낸 청구를 바로 찾을 수 있게 최근 접수부터 보여 준다
        "recent" => ("c.claim_status IN ('01','02') AND $1::text IS NOT NULL", "c.receipt_date DESC, c.claim_id DESC"),
        _ => ("c.claim_status IN ('01','02') AND $1::text IS NOT NULL", "c.receipt_date, c.claim_id"),
    };
    let page = page_of(&params);
    let mut items: Vec<Claim> = if query.is_empty() {
        all(
            &c,
            &format!("{} WHERE {condition} ORDER BY {order} LIMIT $2 OFFSET $3", claim::CLAIM_SQL),
            &[&desk.staff.user_id, &(PAGE + 1), &((page - 1) * PAGE)],
        )
        .await?
    } else {
        all(
            &c,
            &format!("{} WHERE c.claim_no = $1 OR p.policy_no = $1 ORDER BY c.receipt_date DESC LIMIT $2", claim::CLAIM_SQL),
            &[&query, &(PAGE + 1)],
        )
        .await?
    };
    let more = items.len() as i64 > PAGE;
    items.truncate(PAGE as usize);
    let views = [
        ("open", "오래된 접수부터"),
        ("recent", "최근 접수부터"),
        ("mine", "내 담당"),
        ("review", "조사 중"),
        ("pay", "지급 대기"),
        ("done", "최근 끝난 건"),
    ];
    render(Queue { filters: options(views, &current), items, query, current, page, more, ui: desk.ui.titled("보험금심사") })
}

/// 담보별 결정 입력칸
struct Input {
    line: ClaimLine,
    approved: String,
    reasons: Vec<Opt>,
}

row_struct! {
    struct Past {
        claim_id: i64,
        claim_no: String,
        type_name: String,
        accident_date: chrono::NaiveDate,
        status_name: String,
        paid: Option<i64>,
    }
}

#[derive(Template)]
#[template(path = "staff/claim.html")]
struct Detail {
    ui: Ui,
    claim: Claim,
    inputs: Vec<Input>,
    checks: Vec<Check>,
    passed: bool,
    documents: Vec<Document>,
    assessments: Vec<Assessment>,
    payments: Vec<Payment>,
    past: Vec<Past>,
    comment: String,
    error: Option<String>,
}

async fn page(state: &AppState, desk: Desk, id: i64, params: &Params, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let claim = claim::find(&c, id).await?.ok_or(AppError::NotFound)?;
    let checks = claim::checks(&c, id).await?;
    let passed = checks.iter().all(|k| k.ok);
    let inputs = claim::lines(&c, id)
        .await?
        .into_iter()
        .map(|line| {
            let key = line.claim_coverage_id;
            let approved =
                params.get(&format!("a_{key}")).cloned().unwrap_or_else(|| if passed { line.claimed.to_string() } else { "0".into() });
            let mut reasons = state.codes.options("REJECTION_REASON", params.get(&format!("r_{key}")).map_or("", String::as_str));
            let none = !reasons.iter().any(|r| r.selected);
            reasons.insert(0, Opt { value: String::new(), label: "전액 지급".into(), selected: none });
            Input { line, approved, reasons }
        })
        .collect();
    let past = all(
        &c,
        "SELECT x.claim_id, x.claim_no, COALESCE(common.fn_code_name('CLAIM_TYPE', x.claim_type), '') AS type_name, x.accident_date, COALESCE(common.fn_code_name('CLAIM_STATUS', x.claim_status), '') AS status_name, x.paid_amount::bigint AS paid \
           FROM claim.claim x JOIN claim.claim c ON c.insured_customer_id = x.insured_customer_id WHERE c.claim_id = $1 AND x.claim_id <> c.claim_id ORDER BY x.receipt_date DESC LIMIT 10",
        &[&id],
    )
    .await?;
    let detail = Detail {
        documents: claim::documents(&c, id).await?,
        assessments: claim::assessments(&c, id).await?,
        payments: claim::payments(&c, id).await?,
        comment: params.get("comment").cloned().unwrap_or_default(),
        ui: desk.ui.titled(format!("청구 {}", claim.claim_no)),
        claim,
        inputs,
        checks,
        passed,
        past,
        error,
    };
    if detail.error.is_some() { render_invalid(detail) } else { render(detail) }
}

async fn detail(State(state): State<AppState>, desk: Desk, ClientIp(ip): ClientIp, Path(id): Path<i64>) -> AppResult {
    desk.staff.require(Duty::Claims)?;
    row_struct! {
        struct Who {
            customer_id: i64,
        }
    }
    let c = state.pool.get().await?;
    let who: Who = opt(&c, "SELECT insured_customer_id AS customer_id FROM claim.claim WHERE claim_id = $1", &[&id])
        .await?
        .ok_or(AppError::NotFound)?;
    drop(c);
    log_access(&state, &desk.staff, who.customer_id, "02", "WEB_CLAIM", ip).await?;
    page(&state, desk, id, &Params::new(), None).await
}

fn comment_of(params: &Params) -> AppResult<&str> {
    let comment = params.get("comment").map(|c| c.trim()).unwrap_or("");
    if comment.is_empty() || comment.chars().count() > 1000 {
        rule("심사 의견을 1,000자 안으로 적어 주세요.")
    } else {
        Ok(comment)
    }
}

async fn decide(State(state): State<AppState>, desk: Desk, Path(id): Path<i64>, Form(params): Form<Params>) -> AppResult {
    desk.staff.require(Duty::Claims)?;
    match try_decide(&state, &desk, id, &params).await {
        Ok(()) => Ok(Redirect::to(&format!("/staff/claims/{id}?done=decided")).into_response()),
        Err(AppError::Rule(e)) => page(&state, desk, id, &params, Some(e)).await,
        Err(e) => Err(e),
    }
}

async fn try_decide(state: &AppState, desk: &Desk, id: i64, params: &Params) -> AppResult<()> {
    let comment = comment_of(params)?;
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, &desk.staff.user_id).await?;
    exec(&tx, "SELECT 1 FROM claim.claim WHERE claim_id = $1 FOR UPDATE", &[&id]).await?;
    let claim = claim::find(&tx, id).await?.ok_or(AppError::NotFound)?;
    let mut decisions = Vec::new();
    for line in claim::lines(&tx, id).await? {
        let key = line.claim_coverage_id;
        let digits: String = params.get(&format!("a_{key}")).map_or(String::new(), |v| v.chars().filter(char::is_ascii_digit).collect());
        let Ok(approved) = digits.parse::<i64>() else {
            return rule(format!("{}의 지급액을 숫자로 입력해 주세요.", line.coverage_name));
        };
        let reason = params.get(&format!("r_{key}")).filter(|r| state.codes.has("REJECTION_REASON", r)).cloned();
        decisions.push(LineDecision { claim_coverage_id: key, approved, reason });
    }
    claim::decide(&tx, &claim, &decisions, &desk.staff.user_id, comment).await?;
    let paid: i64 = decisions.iter().map(|d| d.approved).sum();
    if paid == 0 {
        let link = format!("/my/claims/{id}");
        crate::domain::notify(
            &tx,
            claim.claimant_id,
            "03",
            "보험금 심사 결과를 확인해 주세요",
            "약관에서 보장하지 않는 경우라 지급하지 못했습니다. 이유를 확인해 주세요.",
            &link,
        )
        .await?;
    }
    tx.commit().await?;
    Ok(())
}

async fn investigate(State(state): State<AppState>, desk: Desk, Path(id): Path<i64>, Form(params): Form<Params>) -> AppResult {
    desk.staff.require(Duty::Claims)?;
    let comment = match comment_of(&params) {
        Ok(c) => c.to_string(),
        Err(AppError::Rule(e)) => return page(&state, desk, id, &params, Some(e)).await,
        Err(e) => return Err(e),
    };
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, &desk.staff.user_id).await?;
    exec(&tx, "SELECT 1 FROM claim.claim WHERE claim_id = $1 FOR UPDATE", &[&id]).await?;
    let claim = claim::find(&tx, id).await?.ok_or(AppError::NotFound)?;
    claim::investigate(&tx, &claim, &desk.staff.user_id, &comment).await?;
    tx.commit().await?;
    Ok(Redirect::to(&format!("/staff/claims/{id}?done=investigate")).into_response())
}

async fn pay(State(state): State<AppState>, desk: Desk, Path(id): Path<i64>) -> AppResult {
    desk.staff.require(Duty::Claims)?;
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, &desk.staff.user_id).await?;
    if !claim::pay(&tx, id).await? {
        return rule("지급이 결정된 청구만 지급할 수 있습니다.");
    }
    tx.commit().await?;
    Ok(Redirect::to(&format!("/staff/claims/{id}?done=claimpaid")).into_response())
}

async fn download(
    State(state): State<AppState>,
    desk: Desk,
    ClientIp(ip): ClientIp,
    Path((id, document_id)): Path<(i64, i64)>,
) -> AppResult {
    desk.staff.require(Duty::Claims)?;
    let c = state.pool.get().await?;
    let claim = claim::find(&c, id).await?.ok_or(AppError::NotFound)?;
    let document = claim::documents(&c, id).await?.into_iter().find(|d| d.document_id == document_id).ok_or(AppError::NotFound)?;
    drop(c);
    log_access(&state, &desk.staff, claim.claimant_id, "02", "WEB_CLAIM_DOC", ip).await?;
    send_file(&state, &document).await
}
