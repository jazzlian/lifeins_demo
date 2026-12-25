//! 영업일 마감과 접근기록

use askama::Template;
use axum::extract::{Query, State};
use axum::response::{IntoResponse, Redirect};
use axum::{Form, Router, routing};
use chrono::{DateTime, NaiveDate, Utc};

use super::{PAGE, page_of};
use crate::AppState;
use crate::auth::Duty;
use crate::db::{all, begin};
use crate::domain::closing::{self, Job};
use crate::domain::pricing::Params;
use crate::error::{AppResult, rule};
use crate::row_struct;
use crate::view::{Desk, Opt, Ui, filters, options, render};

pub fn routes() -> Router<AppState> {
    Router::new().route("/staff/operations", routing::get(show).post(close)).route("/staff/access-log", routing::get(access_log))
}

/// 하루 마감 결과. 배치 로그를 날짜별로 묶는다
struct Day {
    date: NaiveDate,
    seconds: f64,
    jobs: Vec<Job>,
}

#[derive(Template)]
#[template(path = "staff/operations.html")]
struct Page {
    ui: Ui,
    choices: Vec<Opt>,
    days: Vec<Day>,
}

/// 배치 이름을 화면에서 쓰는 말로
pub fn job_label(name: &str) -> &str {
    match name {
        "BAT_BILLING" => "보험료 청구 생성",
        "BAT_AUTO_DEBIT" => "출금 결과 반영",
        "BAT_ARREARS_NOTICE" => "미납 안내·최고 발송",
        "BAT_LAPSE_PROCESS" => "실효 처리",
        "BAT_MATURITY_PROCESS" => "만기 처리",
        "BAT_PAYUP_PROCESS" => "납입완료 처리",
        "BAT_CLAIM_PAYMENT" => "보험금 지급",
        "BAT_APPLICATION_EXPIRE" => "기한 지난 청약·설계 정리",
        "BAT_RESERVE_CALC" => "책임준비금 산출",
        "BAT_PREMIUM_COLLECT_CMS" => "보험료 자동이체 수납",
        "BAT_COMMISSION_CALC" => "수수료 계산",
        "BAT_CLAIM_PAYOUT" => "보험금 이체",
        "BAT_NOTICE_SEND" => "안내장 발송",
        "BAT_REINSURANCE_CESSION" => "재보험 출재",
        "BAT_GL_POSTING" => "전표 집계",
        "BAT_CUSTOMER_SYNC" => "고객정보 동기화",
        "BAT_AUDIT_ARCHIVE" => "접근기록 보관",
        "BAT_PARTITION" => "다음 달 파티션 준비",
        other => other,
    }
}

impl Day {
    /// 걸린 시간을 읽기 좋은 단위로
    fn duration(&self) -> String {
        match self.seconds {
            s if s < 60.0 => format!("{s:.1}초"),
            s if s < 3600.0 => format!("{:.0}분", s / 60.0),
            s => format!("{:.0}시간 {:.0}분", (s / 3600.0).floor(), (s % 3600.0) / 60.0),
        }
    }
    fn rows(&self) -> Vec<(&str, String, &str)> {
        self.jobs
            .iter()
            .map(|j| {
                (
                    job_label(&j.job_name),
                    j.count.map_or_else(|| "–".into(), |n| format!("{}건", crate::view::comma(n))),
                    j.status_name.as_str(),
                )
            })
            .collect()
    }
}

async fn show(State(state): State<AppState>, desk: Desk) -> AppResult {
    desk.staff.require(Duty::Operations)?;
    let c = state.pool.get().await?;
    let mut days: Vec<Day> = Vec::new();
    for job in closing::recent_jobs(&c, 80).await? {
        match days.last_mut().filter(|d| d.date == job.business_date) {
            Some(day) => {
                day.seconds += job.seconds;
                day.jobs.insert(0, job);
            }
            None => days.push(Day { date: job.business_date, seconds: job.seconds, jobs: vec![job] }),
        }
    }
    days.truncate(8);
    render(Page {
        choices: options([("1", "하루"), ("5", "한 주(5영업일)"), ("22", "한 달(22영업일)")], "1"),
        days,
        ui: desk.ui.titled("영업일 마감"),
    })
}

async fn close(State(state): State<AppState>, desk: Desk, Form(params): Form<Params>) -> AppResult {
    desk.staff.require(Duty::Operations)?;
    let Some(days) = params.get("days").and_then(|d| d.parse::<u32>().ok()).filter(|d| (1..=22).contains(d)) else {
        return rule("며칠을 마감할지 골라 주세요.");
    };
    for _ in 0..days {
        let mut c = state.pool.get().await?;
        let tx = begin(&mut c, &desk.staff.user_id).await?;
        // 대량 처리라 화면 요청의 30초 제한을 풀어 준다
        tx.batch_execute("SET LOCAL statement_timeout = '10min'").await?;
        closing::close_day(&tx, &desk.staff.user_id).await?;
        tx.commit().await?;
    }
    *state.stats.lock().await = None;
    Ok(Redirect::to("/staff/operations?done=closed").into_response())
}

row_struct! {
    struct Access {
        at: DateTime<Utc>,
        user_id: String,
        user_name: Option<String>,
        role_name: Option<String>,
        customer_name: Option<String>,
        customer_no: Option<String>,
        type_name: String,
        purpose: String,
        menu: Option<String>,
        ip: Option<String>,
    }
}

#[derive(Template)]
#[template(path = "staff/access_log.html")]
struct AccessPage {
    ui: Ui,
    items: Vec<Access>,
    query: String,
    page: i64,
    more: bool,
}

async fn access_log(State(state): State<AppState>, desk: Desk, Query(params): Query<Params>) -> AppResult {
    desk.staff.require(Duty::Operations)?;
    let c = state.pool.get().await?;
    let query = params.get("q").map(|q| q.trim().to_uppercase()).unwrap_or_default();
    let page = page_of(&params);
    // 찾는 말이 없으면 최근 한 달만 본다. 달마다 나뉜 파티션을 모두 읽지 않게 한다
    let scope = if query.is_empty() {
        "$1 = '' AND l.accessed_at >= common.fn_business_date() - 31"
    } else {
        "l.user_id = $1 OR c.customer_no = $1"
    };
    let sql = format!(
        "SELECT l.accessed_at AS at, l.user_id, u.user_name, common.fn_code_name('USER_ROLE', u.role_code) AS role_name, c.customer_name, c.customer_no, COALESCE(common.fn_code_name('PDA_ACCESS_TYPE', l.access_type), '') AS type_name, \
                COALESCE(common.fn_code_name('PDA_PURPOSE', l.purpose_code), '') AS purpose, l.menu_code AS menu, host(l.client_ip) AS ip \
           FROM audit.personal_data_access_log l LEFT JOIN common.app_user u ON u.user_id = l.user_id LEFT JOIN customer.customer c ON c.customer_id = l.customer_id \
          WHERE {scope} ORDER BY l.accessed_at DESC LIMIT $2 OFFSET $3"
    );
    let mut items: Vec<Access> = all(&c, &sql, &[&query, &(PAGE + 1), &((page - 1) * PAGE)]).await?;
    let more = items.len() as i64 > PAGE;
    items.truncate(PAGE as usize);
    render(AccessPage { items, query, page, more, ui: desk.ui.titled("개인정보 접근기록") })
}
