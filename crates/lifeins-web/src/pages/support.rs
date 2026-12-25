//! 고객센터: 자주 묻는 질문과 공지사항

use anyhow::Result;
use askama::Template;
use axum::extract::{Path, Query, State};
use axum::{Router, routing};
use chrono::NaiveDate;
use deadpool_postgres::GenericClient;

use crate::AppState;
use crate::db::{all, opt};
use crate::domain::pricing::Params;
use crate::error::{AppError, AppResult};
use crate::row_struct;
use crate::view::{Opt, Ui, Visit, filters, options, render};

pub fn routes() -> Router<AppState> {
    Router::new().route("/support", routing::get(support)).route("/support/notices/{id}", routing::get(notice))
}

row_struct! {
    pub struct Notice {
        pub notice_id: i32,
        pub category_name: String,
        pub title: String,
        pub content: String,
        pub published_date: NaiveDate,
    }
}

const NOTICE_SQL: &str = "SELECT notice_id, COALESCE(common.fn_code_name('NOTICE_CATEGORY', notice_category), '') AS category_name, title, content, published_date FROM digital.notice WHERE use_yn = 'Y'";

pub async fn notices(c: &impl GenericClient, limit: i64) -> Result<Vec<Notice>> {
    all(c, &format!("{NOTICE_SQL} ORDER BY pinned_yn DESC, published_date DESC, notice_id DESC LIMIT $1"), &[&limit]).await
}

row_struct! {
    pub struct Faq {
        pub faq_category: String,
        pub category_name: String,
        pub question: String,
        pub answer: String,
    }
}

pub async fn faqs(c: &impl GenericClient, category: Option<&str>, limit: i64) -> Result<Vec<Faq>> {
    all(
        c,
        "SELECT faq_category, COALESCE(common.fn_code_name('CONTACT_CATEGORY', faq_category), '') AS category_name, question, answer FROM digital.faq \
          WHERE use_yn = 'Y' ORDER BY ($1::text IS NOT NULL AND faq_category = $1) DESC, sort_order LIMIT $2",
        &[&category, &limit],
    )
    .await
}

#[derive(Template)]
#[template(path = "support.html")]
struct Support {
    ui: Ui,
    query: String,
    categories: Vec<Opt>,
    faqs: Vec<Faq>,
    notices: Vec<Notice>,
}

async fn support(State(state): State<AppState>, Visit(ui): Visit, Query(params): Query<Params>) -> AppResult {
    let c = state.pool.get().await?;
    let get = |k: &str| params.get(k).map(|v| v.trim().to_string()).unwrap_or_default();
    let (query, category) = (get("q"), get("category"));
    let mut list = faqs(&c, None, 200).await?;
    let mut kinds: Vec<(String, String)> = vec![(String::new(), "전체".into())];
    for f in &list {
        if !kinds.iter().any(|k| k.0 == f.faq_category) {
            kinds.push((f.faq_category.clone(), f.category_name.clone()));
        }
    }
    list.retain(|f| {
        (category.is_empty() || f.faq_category == category)
            && query.split_whitespace().all(|w| f.question.contains(w) || f.answer.contains(w))
    });
    render(Support {
        faqs: list,
        notices: notices(&c, 20).await?,
        categories: options(kinds.iter().map(|k| (&k.0, &k.1)), &category),
        query,
        ui: ui.titled("고객센터"),
    })
}

#[derive(Template)]
#[template(path = "notice.html")]
struct NoticePage {
    ui: Ui,
    notice: Notice,
}

async fn notice(State(state): State<AppState>, Visit(ui): Visit, Path(id): Path<i32>) -> AppResult {
    let c = state.pool.get().await?;
    let notice: Notice = opt(&c, &format!("{NOTICE_SQL} AND notice_id = $1"), &[&id]).await?.ok_or(AppError::NotFound)?;
    render(NoticePage { ui: ui.titled(notice.title.clone()), notice })
}
