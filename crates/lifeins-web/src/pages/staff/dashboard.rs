//! 직원 첫 화면: 할 일과 온라인 영업 현황

use std::sync::Arc;
use std::time::{Duration, Instant};

use anyhow::Result;
use askama::Template;
use axum::extract::State;
use axum::{Router, routing};
use chrono::{Datelike, NaiveDate};
use deadpool_postgres::GenericClient;

use crate::AppState;
use crate::chart::{Bar, Chart, Series, bars, stacked_columns};
use crate::db::{all, one};
use crate::error::AppResult;
use crate::row_struct;
use crate::view::{Desk, Ui, filters, render};

pub fn routes() -> Router<AppState> {
    Router::new().route("/staff", routing::get(show))
}

row_struct! {
    #[derive(Default)]
    pub struct Work {
        pub underwriting: i64,
        pub reinstatements: i64,
        pub claims: i64,
        pub overdue: i64,
        pub inquiries: i64,
    }
}

row_struct! {
    struct Sales {
        online: i64,
        online_before: i64,
        premium: i64,
        premium_before: i64,
        billed: i64,
        collected: i64,
    }
}

row_struct! {
    struct Month {
        month: NaiveDate,
        online: i64,
        other: i64,
    }
}

row_struct! {
    struct Funnel {
        quotes: i64,
        drafts: i64,
        passed_applicant: i64,
        passed_disclosure: i64,
        submitted: i64,
        contracted: i64,
    }
}

row_struct! {
    struct Days {
        bucket: i32,
        cnt: i64,
    }
}

/// 집계 결과. 큰 테이블을 훑으므로 1분 동안 다시 쓴다
pub struct Stats {
    made: Instant,
    day: NaiveDate,
    sales: Sales,
    share: Option<f64>,
    trend: Chart,
    funnel: Chart,
    speed: Chart,
    /// 지급기한(영업일) 안에 끝낸 비율
    in_time: f64,
}

impl Stats {
    /// 지난달 같은 기간과 비교한 문장
    fn count_change(&self) -> String {
        change(self.sales.online, self.sales.online_before)
    }
    fn premium_change(&self) -> String {
        change(self.sales.premium, self.sales.premium_before)
    }
    fn collection_rate(&self) -> f64 {
        self.sales.collected as f64 / self.sales.billed.max(1) as f64 * 100.0
    }
}

fn month_label(m: NaiveDate, first: bool) -> String {
    if first || m.month() == 1 { format!("{}년 {}월", m.year() % 100, m.month()) } else { format!("{}월", m.month()) }
}

async fn stats(state: &AppState, today: NaiveDate) -> Result<Arc<Stats>> {
    let mut slot = state.stats.lock().await;
    if let Some(s) = slot.as_ref().filter(|s| s.day == today && s.made.elapsed() < Duration::from_secs(60)) {
        return Ok(s.clone());
    }
    let c = state.pool.get().await?;
    let fresh = Arc::new(collect(&c, today).await?);
    *slot = Some(fresh.clone());
    Ok(fresh)
}

async fn collect(c: &impl GenericClient, today: NaiveDate) -> Result<Stats> {
    // 지난달과 비교할 때는 같은 날짜까지만 센다
    let sales: Sales = one(
        c,
        "WITH d AS (SELECT $1::date AS today, date_trunc('month', $1::date)::date AS this_month, (date_trunc('month', $1::date) - interval '1 month')::date AS last_month, ($1::date - interval '1 month')::date AS last_day), \
              n AS (SELECT count(*) FILTER (WHERE p.contract_date >= d.this_month) AS online, count(*) FILTER (WHERE p.contract_date < d.this_month) AS online_before, \
                           COALESCE(sum(p.annualized_premium) FILTER (WHERE p.contract_date >= d.this_month), 0)::bigint AS premium, COALESCE(sum(p.annualized_premium) FILTER (WHERE p.contract_date < d.this_month), 0)::bigint AS premium_before \
                      FROM d JOIN policy.policy p ON p.channel_type = '05' AND (p.contract_date BETWEEN d.this_month AND d.today OR p.contract_date BETWEEN d.last_month AND d.last_day)), \
              b AS (SELECT count(*) AS billed, count(*) FILTER (WHERE pp.payment_status IN ('01','03')) AS collected FROM d JOIN billing.premium_payment pp ON pp.due_date BETWEEN d.today - 30 AND d.today - 1 WHERE pp.payment_status IN ('01','02','03')) \
         SELECT n.*, b.* FROM n, b",
        &[&today],
    )
    .await?;
    let months: Vec<Month> = all(
        c,
        "SELECT date_trunc('month', contract_date)::date AS month, count(*) FILTER (WHERE channel_type = '05') AS online, count(*) FILTER (WHERE channel_type NOT IN ('05','06')) AS other \
           FROM policy.policy WHERE contract_date >= (date_trunc('month', $1::date) - interval '12 months')::date AND contract_date < date_trunc('month', $1::date) GROUP BY 1 ORDER BY 1",
        &[&today],
    )
    .await?;
    let f: Funnel = one(
        c,
        "SELECT COALESCE(sum(quotes), 0)::bigint AS quotes, COALESCE(sum(drafts), 0)::bigint AS drafts, COALESCE(sum(passed_applicant), 0)::bigint AS passed_applicant, COALESCE(sum(passed_disclosure), 0)::bigint AS passed_disclosure, \
                COALESCE(sum(submitted), 0)::bigint AS submitted, COALESCE(sum(contracted), 0)::bigint AS contracted \
           FROM digital.v_funnel_monthly WHERE month >= (date_trunc('month', $1::date) - interval '3 months')::date AND month < date_trunc('month', $1::date)::date",
        &[&today],
    )
    .await?;
    let days: Vec<Days> = all(
        c,
        "SELECT LEAST(8, d.days)::int AS bucket, count(*) AS cnt FROM claim.claim c CROSS JOIN LATERAL \
                (SELECT count(*)::int AS days FROM generate_series(c.receipt_date + 1, c.decision_date, interval '1 day') x WHERE extract(isodow FROM x) < 6) d \
          WHERE c.decision_date BETWEEN $1::date - 90 AND $1::date AND c.claim_status IN ('04','05','06','07') AND c.claim_type <> '06' GROUP BY 1 ORDER BY 1",
        &[&today],
    )
    .await?;

    let labels: Vec<String> = months.iter().enumerate().map(|(i, m)| month_label(m.month, i == 0)).collect();
    let series = [
        Series { name: "온라인", class: "s1", values: months.iter().map(|m| m.online).collect() },
        Series { name: "그 밖의 채널", class: "ctx", values: months.iter().map(|m| m.other).collect() },
    ];
    let share = months.last().map(|m| m.online as f64 / (m.online + m.other).max(1) as f64 * 100.0);
    let step = |label: &str, value: i64, before: i64| Bar {
        label: label.into(),
        value,
        note: if before > 0 { format!("앞 단계의 {:.0}%", value as f64 / before as f64 * 100.0) } else { String::new() },
        class: "s1",
    };
    let funnel = [
        step("보험료 계산", f.quotes, 0),
        step("청약서 시작", f.drafts, f.quotes),
        step("가입자정보 작성", f.passed_applicant, f.drafts),
        step("알릴의무 작성", f.passed_disclosure, f.passed_applicant),
        step("청약 제출", f.submitted, f.passed_disclosure),
        step("첫 보험료 납입", f.contracted, f.submitted),
    ];
    let total: i64 = days.iter().map(|d| d.cnt).sum();
    let in_time: i64 = days.iter().filter(|d| d.bucket <= 3).map(|d| d.cnt).sum();
    let speed: Vec<Bar> = (0..=8)
        .map(|b| Bar {
            label: match b {
                0 => "접수한 날".into(),
                8 => "8일 이상".into(),
                n => format!("{n}영업일"),
            },
            value: days.iter().find(|d| d.bucket == b).map_or(0, |d| d.cnt),
            note: String::new(),
            class: if b <= 3 { "s1" } else { "ctx" },
        })
        .collect();
    Ok(Stats {
        made: Instant::now(),
        day: today,
        sales,
        share,
        trend: stacked_columns(1100.0, &labels, &series, "건"),
        funnel: bars(540.0, &funnel, ["단계", "건수", "비율"], "건", None),
        speed: bars(540.0, &speed, ["걸린 기간", "건수", ""], "건", Some((4, "지급기한 3영업일"))),
        in_time: in_time as f64 / total.max(1) as f64 * 100.0,
    })
}

/// 지금 처리할 일의 수. 메뉴와 첫 화면이 함께 쓴다
pub async fn work(c: &impl GenericClient) -> Result<Work> {
    one(
        c,
        "SELECT (SELECT count(*) FROM underwriting.application WHERE application_status IN ('01','02') AND channel_type = '05') AS underwriting, \
                (SELECT count(*) FROM policy.reinstatement r JOIN policy.policy p USING (policy_id) WHERE r.reinstatement_status = '01' AND p.policy_status = '03') AS reinstatements, \
                (SELECT count(*) FROM claim.claim WHERE claim_status IN ('01','02')) AS claims, \
                (SELECT count(*) FROM claim.claim WHERE claim_status IN ('01','02') AND receipt_date < common.fn_business_date() - 5) AS overdue, \
                (SELECT count(*) FROM digital.inquiry WHERE inquiry_status = '01') AS inquiries",
        &[],
    )
    .await
}

#[derive(Template)]
#[template(path = "staff/dashboard.html")]
struct Page {
    ui: Ui,
    work: Work,
    stats: Arc<Stats>,
}

/// 지난달보다 얼마나 늘었는지
fn change(now: i64, before: i64) -> String {
    if before == 0 {
        return "지난달 같은 기간 기록 없음".into();
    }
    let pct = (now - before) as f64 / before as f64 * 100.0;
    format!("지난달 같은 기간보다 {:.0}% {}", pct.abs(), if pct >= 0.0 { "늘었습니다" } else { "줄었습니다" })
}

async fn show(State(state): State<AppState>, desk: Desk) -> AppResult {
    let stats = stats(&state, desk.ui.today).await?;
    let c = state.pool.get().await?;
    render(Page { work: work(&c).await?, stats, ui: desk.ui.titled("업무 현황") })
}
