//! 1:1 문의 답변

use askama::Template;
use axum::extract::{Path, Query, State};
use axum::response::{IntoResponse, Redirect};
use axum::{Form, Router, routing};
use chrono::{DateTime, Utc};

use super::{PAGE, page_of};
use crate::AppState;
use crate::auth::{ClientIp, Duty, log_access};
use crate::db::{all, begin, exec, opt};
use crate::domain::notify;
use crate::domain::pricing::Params;
use crate::error::{AppError, AppResult};
use crate::row_struct;
use crate::view::{Desk, Opt, Ui, filters, options, render, render_invalid};

pub fn routes() -> Router<AppState> {
    Router::new().route("/staff/inquiries", routing::get(queue)).route("/staff/inquiries/{id}", routing::get(detail).post(answer))
}

row_struct! {
    struct Inquiry {
        inquiry_id: i64,
        customer_id: i64,
        customer_name: String,
        category: String,
        category_name: String,
        title: String,
        content: String,
        inquired_at: DateTime<Utc>,
        answered: bool,
        answer: Option<String>,
        answered_at: Option<DateTime<Utc>>,
        answerer: Option<String>,
        policy_id: Option<i64>,
        product_name: Option<String>,
        /// 문의를 받고 지난 시간
        hours: i32,
    }
}

const SQL: &str = "SELECT q.inquiry_id, q.customer_id, c.customer_name, q.inquiry_category AS category, COALESCE(common.fn_code_name('CONTACT_CATEGORY', q.inquiry_category), '') AS category_name, q.title, q.content, q.inquired_at, \
        q.inquiry_status = '02' AS answered, q.answer, q.answered_at, u.user_name AS answerer, q.policy_id, pr.product_name, (extract(epoch FROM common.fn_business_now() - q.inquired_at) / 3600)::int AS hours \
   FROM digital.inquiry q JOIN customer.customer c USING (customer_id) LEFT JOIN common.app_user u ON u.user_id = q.answered_by LEFT JOIN policy.policy p ON p.policy_id = q.policy_id LEFT JOIN product.product pr ON pr.product_id = p.product_id";

#[derive(Template)]
#[template(path = "staff/inquiries.html")]
struct Queue {
    ui: Ui,
    items: Vec<Inquiry>,
    views: Vec<Opt>,
    current: String,
    page: i64,
    more: bool,
}

async fn queue(State(state): State<AppState>, desk: Desk, Query(params): Query<Params>) -> AppResult {
    desk.staff.require(Duty::Service)?;
    let c = state.pool.get().await?;
    let current = params.get("view").filter(|v| *v == "done").cloned().unwrap_or_else(|| "open".into());
    let page = page_of(&params);
    let tail = if current == "done" {
        "WHERE q.inquiry_status = '02' ORDER BY q.answered_at DESC"
    } else {
        "WHERE q.inquiry_status = '01' ORDER BY q.inquired_at"
    };
    let mut items: Vec<Inquiry> = all(&c, &format!("{SQL} {tail} LIMIT $1 OFFSET $2"), &[&(PAGE + 1), &((page - 1) * PAGE)]).await?;
    let more = items.len() as i64 > PAGE;
    items.truncate(PAGE as usize);
    render(Queue {
        views: options([("open", "답변 대기"), ("done", "답변 완료")], &current),
        items,
        current,
        page,
        more,
        ui: desk.ui.titled("1:1 문의"),
    })
}

row_struct! {
    /// 같은 종류의 문의에 전에 보낸 답변
    struct Sample {
        title: String,
        answer: String,
    }
}

#[derive(Template)]
#[template(path = "staff/inquiry.html")]
struct Detail {
    ui: Ui,
    item: Inquiry,
    samples: Vec<Sample>,
    answer: String,
    error: Option<&'static str>,
}

async fn page(state: &AppState, desk: Desk, id: i64, answer: String, error: Option<&'static str>) -> AppResult {
    let c = state.pool.get().await?;
    let item: Inquiry = opt(&c, &format!("{SQL} WHERE q.inquiry_id = $1"), &[&id]).await?.ok_or(AppError::NotFound)?;
    let samples = all(&c, "SELECT DISTINCT ON (title) title, answer FROM (SELECT title, answer FROM digital.inquiry WHERE inquiry_category = $1 AND inquiry_status = '02' AND answer IS NOT NULL ORDER BY answered_at DESC LIMIT 200) x ORDER BY title LIMIT 4", &[&item.category]).await?;
    let detail = Detail { samples, answer, error, ui: desk.ui.titled(format!("문의: {}", item.title)), item };
    if detail.error.is_some() { render_invalid(detail) } else { render(detail) }
}

async fn detail(State(state): State<AppState>, desk: Desk, ClientIp(ip): ClientIp, Path(id): Path<i64>) -> AppResult {
    desk.staff.require(Duty::Service)?;
    let c = state.pool.get().await?;
    let item: Inquiry = opt(&c, &format!("{SQL} WHERE q.inquiry_id = $1"), &[&id]).await?.ok_or(AppError::NotFound)?;
    drop(c);
    log_access(&state, &desk.staff, item.customer_id, "03", "WEB_INQUIRY", ip).await?;
    page(&state, desk, id, String::new(), None).await
}

async fn answer(State(state): State<AppState>, desk: Desk, Path(id): Path<i64>, Form(params): Form<Params>) -> AppResult {
    desk.staff.require(Duty::Service)?;
    let answer = params.get("answer").map(|a| a.trim().to_string()).unwrap_or_default();
    if answer.is_empty() || answer.chars().count() > 2000 {
        return page(&state, desk, id, answer, Some("답변을 2,000자 안으로 적어 주세요.")).await;
    }
    row_struct! {
        struct Saved {
            customer_id: i64,
            title: String,
        }
    }
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, &desk.staff.user_id).await?;
    let saved: Option<Saved> = opt(
        &tx,
        "UPDATE digital.inquiry SET inquiry_status = '02', answer = $2, answered_by = $3, answered_at = common.fn_business_now() WHERE inquiry_id = $1 AND inquiry_status = '01' RETURNING customer_id, title",
        &[&id, &answer, &desk.staff.user_id],
    )
    .await?;
    let Some(saved) = saved else {
        drop(tx);
        return page(&state, desk, id, answer, Some("다른 상담원이 먼저 답변했습니다.")).await;
    };
    // 답변한 문의는 고객 상담이력에도 남는다
    exec(
        &tx,
        "INSERT INTO service.contact_history (customer_id, policy_id, contact_at, channel_code, contact_category, contact_summary, handled_by, follow_up_required_yn) \
         SELECT customer_id, policy_id, answered_at, '09', inquiry_category, '1:1문의 답변: ' || title, answered_by, 'N' FROM digital.inquiry WHERE inquiry_id = $1",
        &[&id],
    )
    .await?;
    notify(&tx, saved.customer_id, "05", "문의하신 내용에 답변드렸습니다", &saved.title, &format!("/my/inquiries/{id}")).await?;
    tx.commit().await?;
    Ok(Redirect::to("/staff/inquiries?done=answered").into_response())
}
