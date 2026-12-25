//! 영업일 마감: 청구 생성 → 출금 → 안내·실효 → 만기·납입완료 → 보험금 지급 → 청약 정리 → 다음 영업일 열기
//!
//! 하루치를 한 트랜잭션으로 처리한다. 중간에 실패하면 그날 마감 전체가 없던 일이 된다.

use anyhow::{Context, Result};
use chrono::{DateTime, Datelike, Days, NaiveDate, Utc, Weekday};
use deadpool_postgres::{GenericClient, Transaction};

use super::claim;
use crate::db::{all, exec, opt, set_reason, value};
use crate::error::{AppResult, rule};
use crate::row_struct;
use crate::view::comma;

pub struct Step {
    pub label: &'static str,
    pub count: i64,
}

pub struct Report {
    pub date: NaiveDate,
    pub next: NaiveDate,
    pub steps: Vec<Step>,
}

/// 주말을 건너뛴 다음 날
fn next_business_day(day: NaiveDate) -> NaiveDate {
    let mut next = day + Days::new(1);
    while matches!(next.weekday(), Weekday::Sat | Weekday::Sun) {
        next = next + Days::new(1);
    }
    next
}

/// 지금 영업일을 마감하고 다음 영업일을 연다
pub async fn close_day(tx: &Transaction<'_>, user_id: &str) -> AppResult<Report> {
    // 다른 화면에서 마감하고 있으면 기다리지 않고 알려 준다
    if !value::<bool>(tx, "SELECT pg_try_advisory_xact_lock(hashtext('lifeins.close_day'))", &[]).await? {
        return rule("다른 곳에서 영업일을 마감하고 있습니다. 끝난 뒤 결과를 확인해 주세요.");
    }
    let day: NaiveDate = opt(tx, "SELECT business_date FROM common.business_day WHERE day_status = '01' FOR UPDATE", &[])
        .await?
        .map(|OneDate(d)| d)
        .context("영업중인 날이 없습니다")?;
    // 주말에 납입기일이 돌아온 보험료도 다음 영업일에 처리하도록, 지난 마감일 다음 날부터 오늘까지를 한 번에 본다
    let previous: NaiveDate = value(
        tx,
        "SELECT COALESCE((SELECT max(business_date) FROM common.business_day WHERE day_status = '02' AND business_date < $1), $1 - 1)",
        &[&day],
    )
    .await?;
    let next = next_business_day(day);

    let mut run = Run { tx, day, steps: Vec::new() };
    run.step("BAT_BILLING", "보험료 청구 생성", bill(tx, previous, day)).await?;
    run.step("BAT_AUTO_DEBIT", "출금 결과 반영(수납 회차)", collect(tx, previous, day)).await?;
    run.step("BAT_ARREARS_NOTICE", "미납 안내·최고 발송", notices(tx, previous, day)).await?;
    run.step("BAT_LAPSE_PROCESS", "실효 처리", lapse(tx, day)).await?;
    run.step("BAT_MATURITY_PROCESS", "만기 처리", mature(tx, day)).await?;
    run.step("BAT_PAYUP_PROCESS", "납입완료 처리", pay_up(tx, day)).await?;
    run.step("BAT_CLAIM_PAYMENT", "보험금 지급", pay_claims(tx, day)).await?;
    run.step("BAT_APPLICATION_EXPIRE", "기한 지난 청약·설계 정리", expire(tx)).await?;
    if next.month() != day.month() {
        run.step("BAT_RESERVE_CALC", "월말 책임준비금 산출", month_end(tx, day)).await?;
        run.step("BAT_PARTITION", "다음 달 파티션 준비", partitions(tx)).await?;
    }
    let steps = run.steps;
    exec(
        tx,
        "UPDATE common.business_day SET day_status = '02', closed_at = now(), closed_by = $2 WHERE business_date = $1",
        &[&day, &user_id],
    )
    .await?;
    exec(tx, "INSERT INTO common.business_day (business_date, day_status, opened_at) VALUES ($1, '01', now()) ON CONFLICT (business_date) DO UPDATE SET day_status = '01', opened_at = now()", &[&next]).await?;
    Ok(Report { date: day, next, steps })
}

struct OneDate(NaiveDate);

impl From<&tokio_postgres::Row> for OneDate {
    fn from(r: &tokio_postgres::Row) -> Self {
        OneDate(r.get(0))
    }
}

struct Run<'a, 't> {
    tx: &'a Transaction<'t>,
    day: NaiveDate,
    steps: Vec<Step>,
}

impl Run<'_, '_> {
    /// 단계 하나를 실행하고 배치 로그를 남긴다
    async fn step(&mut self, job: &str, label: &'static str, work: impl Future<Output = Result<i64>>) -> Result<()> {
        let started = Utc::now();
        let count = work.await.with_context(|| label.to_string())?;
        exec(
            self.tx,
            "INSERT INTO common.batch_job_log (job_name, business_date, started_at, ended_at, job_status, processed_count) VALUES ($1, $2, $3, clock_timestamp(), '01', $4)",
            &[&job, &self.day, &started, &count],
        )
        .await?;
        self.steps.push(Step { label, count });
        Ok(())
    }
}

/// 납입기일이 돌아온 회차의 청구를 만든다. n회차 납입기일 = 보장개시일 + (n−1)×주기
async fn bill(tx: &Transaction<'_>, after: NaiveDate, day: NaiveDate) -> Result<i64> {
    let n = exec(
        tx,
        "INSERT INTO billing.premium_payment (policy_id, installment_no, due_date, premium_amount, paid_amount, payment_status, payment_method, bank_code) \
         SELECT p.policy_id, n.no, n.due, p.premium_amount, 0, '02', p.payment_method, pa.bank_code FROM policy.policy p \
          CROSS JOIN LATERAL (SELECT CASE p.payment_frequency WHEN '01' THEN 1 WHEN '02' THEN 3 WHEN '03' THEN 6 ELSE 12 END AS every, \
                 ((extract(year FROM $2::date) - extract(year FROM p.effective_date)) * 12 + extract(month FROM $2::date) - extract(month FROM p.effective_date))::int AS months) k \
          CROSS JOIN LATERAL (SELECT m / k.every + 1 AS no, (p.effective_date + make_interval(months => m))::date AS due FROM (VALUES (k.months - 1), (k.months)) v(m) WHERE m > 0 AND m % k.every = 0) n \
           LEFT JOIN billing.payment_account pa ON pa.policy_id = p.policy_id AND pa.is_active \
          WHERE p.policy_status = '01' AND p.payment_frequency IN ('01','02','03','04') AND n.due > $1 AND n.due <= $2 AND n.due < p.payment_end_date \
            AND NOT EXISTS (SELECT 1 FROM billing.premium_payment x WHERE x.policy_id = p.policy_id AND x.installment_no = n.no AND x.due_date = n.due)",
        &[&after, &day],
    )
    .await?;
    Ok(i64::try_from(n)?)
}

/// 은행·카드사 회신을 흉내 낸다. 처음 출금은 96%, 5일마다 하는 재출금은 12%가 성공한다.
/// 계약번호와 날짜로 정하므로 같은 날을 다시 돌려도 결과가 같다.
async fn collect(tx: &Transaction<'_>, after: NaiveDate, day: NaiveDate) -> Result<i64> {
    exec(tx, "DROP TABLE IF EXISTS pg_temp.debit", &[]).await?;
    tx.batch_execute(
        "CREATE TEMP TABLE debit (policy_id bigint PRIMARY KEY, org_id int, customer_id bigint, first_due date, ok boolean) ON COMMIT DROP",
    )
    .await?;
    // 임시 테이블을 쓰는 문장은 준비된 문장을 재사용하지 않도록 바로 실행한다
    tx.execute(
        "INSERT INTO pg_temp.debit SELECT u.policy_id, p.org_id, p.policyholder_customer_id, u.first_due, \
                abs(hashtext(u.policy_id || '-' || $2::date)) % 100 < CASE WHEN u.fresh THEN CASE WHEN u.first_due > $1 THEN 96 ELSE 55 END ELSE 12 END \
           FROM (SELECT policy_id, min(due_date) AS first_due, bool_or(due_date > $1) AS fresh FROM billing.premium_payment \
                  WHERE payment_status = '02' AND due_date <= $2 AND due_date > $2::date - 200 GROUP BY policy_id) u JOIN policy.policy p ON p.policy_id = u.policy_id AND p.policy_status = '01' \
          WHERE u.fresh OR EXISTS (SELECT 1 FROM generate_series($1::date + 1, $2::date, interval '1 day') d WHERE (d::date - u.first_due) % 5 = 0)",
        &[&after, &day],
    )
    .await?;
    let collected = tx
        .query_one(
            "WITH paid AS (UPDATE billing.premium_payment pp SET payment_status = '01', paid_amount = pp.premium_amount, paid_at = $1::date + interval '11 hours', arrears_days = LEAST(32767, $1::date - pp.due_date), \
                    receipt_no = 'R' || to_char($1::date, 'YYYYMMDD') || lpad(pp.policy_id::text, 10, '0') || lpad(pp.installment_no::text, 3, '0') \
                    FROM pg_temp.debit d WHERE d.ok AND pp.policy_id = d.policy_id AND pp.payment_status = '02' AND pp.due_date <= $1 AND pp.due_date > $1::date - 200 RETURNING pp.policy_id, pp.paid_amount, d.org_id), \
                  s AS (SELECT policy_id, count(*)::int AS cnt, sum(paid_amount) AS amt FROM paid GROUP BY policy_id), \
                  acc AS (UPDATE policy.policy p SET paid_installments = p.paid_installments + s.cnt, accumulated_premium = p.accumulated_premium + s.amt, updated_at = now() FROM s WHERE p.policy_id = s.policy_id RETURNING p.policy_id), \
                  o AS (SELECT org_id, count(*) AS cnt, sum(paid_amount) AS amt FROM paid GROUP BY org_id), \
                  gl AS (INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, cost_center_org_id, description, posted_yn, posted_at) \
                         SELECT $1::date, 'WB' || to_char($1::date, 'YYYYMMDD') || lpad(o.org_id::text, 6, '0'), v.line, v.account, v.debit, v.credit, 'BILLING', 'DAILY_COLLECTION', o.org_id, '보험료 수납(' || $1::date || ') ' || o.cnt || '건', 'Y', now() \
                           FROM o CROSS JOIN LATERAL (VALUES (1, '1110', o.amt, 0), (2, '2100', 0, o.amt)) v(line, account, debit, credit) RETURNING 1) \
             SELECT (SELECT count(*) FROM paid) AS n",
            &[&day],
        )
        .await?;
    tx.execute(
        "UPDATE billing.premium_payment pp SET retry_count = LEAST(32767, pp.retry_count + 1), arrears_days = LEAST(32767, $1::date - pp.due_date) \
           FROM pg_temp.debit d WHERE NOT d.ok AND pp.policy_id = d.policy_id AND pp.payment_status = '02' AND pp.due_date <= $1 AND pp.due_date > $1::date - 200",
        &[&day],
    )
    .await?;
    tx.execute(
        "INSERT INTO digital.notification (customer_id, notification_type, title, body, link_path, sent_at) \
         SELECT d.customer_id, '02', CASE WHEN d.ok THEN '보험료가 납입되었습니다' ELSE '보험료가 출금되지 않았습니다' END, \
                CASE WHEN d.ok THEN pr.product_name || ' 보험료를 받았습니다.' ELSE pr.product_name || ' 보험료가 출금되지 않았습니다. 마이페이지에서 바로 낼 수 있습니다.' END, '/my/policies/' || d.policy_id, $2::date + interval '12 hours' \
           FROM pg_temp.debit d JOIN digital.online_account a ON a.customer_id = d.customer_id AND a.account_status = '01' JOIN policy.policy p ON p.policy_id = d.policy_id JOIN product.product pr USING (product_id) \
          WHERE d.ok OR d.first_due > $1",
        &[&after, &day],
    )
    .await?;
    Ok(collected.get(0))
}

/// 미납 3일째 납입안내, 20일째 납입최고, 45일째 실효예고
async fn notices(tx: &Transaction<'_>, after: NaiveDate, day: NaiveDate) -> Result<i64> {
    let n = exec(
        tx,
        "INSERT INTO billing.lapse_notice (policy_id, notice_type, notice_date, delivery_channel, delivered_yn, unpaid_installments, unpaid_amount) \
         SELECT u.policy_id, v.kind, $2, CASE v.kind WHEN '01' THEN '04' WHEN '02' THEN '02' ELSE '01' END, 'Y', u.cnt, u.amt \
           FROM (SELECT policy_id, count(*)::smallint AS cnt, sum(premium_amount) AS amt, min(due_date) AS first_due FROM billing.premium_payment \
                  WHERE payment_status = '02' AND due_date <= $2 AND due_date > $2::date - 200 GROUP BY policy_id) u JOIN policy.policy p ON p.policy_id = u.policy_id AND p.policy_status = '01' \
           JOIN (VALUES ('01', 3), ('02', 20), ('03', 45)) v(kind, days) ON u.first_due + v.days > $1 AND u.first_due + v.days <= $2",
        &[&after, &day],
    )
    .await?;
    Ok(i64::try_from(n)?)
}

/// 월납은 2회 연속 미납하고 두 달이 지나면, 그 밖의 주기는 미납 60일이 지나면 효력이 멈춘다
async fn lapse(tx: &Transaction<'_>, day: NaiveDate) -> Result<i64> {
    set_reason(tx, "보험료 미납으로 실효").await?;
    value(
        tx,
        "WITH due AS (SELECT u.policy_id, u.cnt, u.amt FROM (SELECT policy_id, count(*)::smallint AS cnt, sum(premium_amount) AS amt, min(due_date) AS first_due FROM billing.premium_payment \
                 WHERE payment_status = '02' AND due_date <= $1 AND due_date > $1::date - 200 GROUP BY policy_id) u JOIN policy.policy p ON p.policy_id = u.policy_id AND p.policy_status = '01' \
                WHERE CASE WHEN p.payment_frequency = '01' THEN u.cnt >= common.fn_param('LAPSE_MONTHLY_MISSES') AND u.first_due + interval '2 months' <= $1 ELSE u.first_due + common.fn_param('LAPSE_OTHER_DAYS')::int <= $1 END), \
              p AS (UPDATE policy.policy p SET policy_status = '03', lapse_date = $1 FROM due WHERE p.policy_id = due.policy_id RETURNING p.policy_id, p.policyholder_customer_id, p.product_id), \
              c AS (UPDATE reinsurance.cession ce SET cession_status = '02' FROM due WHERE ce.policy_id = due.policy_id AND ce.cession_status = '01' RETURNING 1), \
              n AS (INSERT INTO billing.lapse_notice (policy_id, notice_type, notice_date, delivery_channel, delivered_yn, unpaid_installments, unpaid_amount) SELECT policy_id, '04', $1, '01', 'Y', cnt, amt FROM due RETURNING 1), \
              m AS (INSERT INTO digital.notification (customer_id, notification_type, title, body, link_path, sent_at) \
                    SELECT p.policyholder_customer_id, '04', '보험의 효력이 멈췄습니다', pr.product_name || '의 보험료가 두 달 넘게 밀려 보장이 멈췄습니다. 3년 안에 되살릴 수 있습니다.', '/my/policies/' || p.policy_id, common.fn_business_now() \
                      FROM p JOIN product.product pr USING (product_id) JOIN digital.online_account a ON a.customer_id = p.policyholder_customer_id AND a.account_status = '01' RETURNING 1) \
         SELECT count(*) FROM p",
        &[&day],
    )
    .await
}

row_struct! {
    struct Matured {
        policy_id: i64,
        org_id: i32,
        savings: bool,
    }
}

/// 보험기간이 끝난 계약을 닫는다. 저축보험의 만기보험금은 청구를 기다리지 않고 지급 대상에 올린다
async fn mature(tx: &Transaction<'_>, day: NaiveDate) -> Result<i64> {
    let ended: Vec<Matured> = all(
        tx,
        "SELECT p.policy_id, p.org_id, pr.product_category = '06' AS savings FROM policy.policy p JOIN product.product pr USING (product_id) WHERE p.policy_status IN ('01','02') AND p.maturity_date <= $1 ORDER BY p.policy_id",
        &[&day],
    )
    .await?;
    set_reason(tx, "보험기간 만료").await?;
    for m in &ended {
        let mut message = " 계약이 만기가 되었습니다.".to_string();
        if m.savings {
            exec(
                tx,
                "WITH p AS (SELECT p.*, pc.policy_coverage_id, pc.coverage_id, a.bank_code, a.account_no_masked FROM policy.policy p JOIN policy.policy_coverage pc USING (policy_id) \
                          JOIN product.coverage cv ON cv.coverage_id = pc.coverage_id AND cv.benefit_type = '06' \
                          LEFT JOIN LATERAL (SELECT bank_code, account_no_masked FROM billing.payment_account WHERE policy_id = p.policy_id AND is_active LIMIT 1) a ON true WHERE p.policy_id = $1 LIMIT 1), \
                      c AS (INSERT INTO claim.claim (claim_id, claim_no, policy_id, insured_customer_id, claimant_customer_id, claim_type, accident_date, accident_type, receipt_date, receipt_channel, claimed_amount, approved_amount, \
                                   claim_status, decision_date, accident_detail, payout_bank_code, payout_account_no_masked) OVERRIDING SYSTEM VALUE \
                            SELECT s.id, 'CL' || to_char($2::date, 'YYYYMM') || lpad(s.id::text, 9, '0'), p.policy_id, p.insured_customer_id, p.policyholder_customer_id, '06', p.maturity_date, '04', $2, '06', p.main_sum_assured, p.main_sum_assured, \
                                   '04', $2, '보험기간 만료에 따른 만기보험금 자동 지급', p.bank_code, p.account_no_masked FROM p, (SELECT nextval(pg_get_serial_sequence('claim.claim', 'claim_id')) AS id) s RETURNING claim_id), \
                      a AS (INSERT INTO claim.claim_assessment (claim_id, assessment_seq, assessment_type, assessment_result, approved_amount, medical_advice_yn, assessed_at, comments) \
                            SELECT c.claim_id, 1, '01', '01', p.main_sum_assured, 'N', common.fn_business_now(), '만기 도래 자동 결정' FROM c, p RETURNING 1) \
                 INSERT INTO claim.claim_coverage (claim_id, policy_coverage_id, coverage_id, claimed_amount, assessed_amount, approved_amount, assessment_result) \
                 SELECT c.claim_id, p.policy_coverage_id, p.coverage_id, p.main_sum_assured, p.main_sum_assured, p.main_sum_assured, '01' FROM c, p",
                &[&m.policy_id, &day],
            )
            .await?;
            message = " 계약이 만기가 되어 만기보험금을 보냅니다.".into();
            let repaid = super::policy::settle_at_maturity(tx, m.policy_id, m.org_id).await?;
            if repaid > 0 {
                message += &format!(" 그 가운데 {}원으로 약관대출 원금과 이자를 갚았습니다.", comma(repaid));
            }
        }
        super::policy::close(tx, m.policy_id, "05", "03").await?;
        exec(
            tx,
            "INSERT INTO digital.notification (customer_id, notification_type, title, body, link_path, sent_at) \
             SELECT p.policyholder_customer_id, '04', '보험기간이 끝났습니다', pr.product_name || $2::text, '/my/policies/' || p.policy_id, common.fn_business_now() \
               FROM policy.policy p JOIN product.product pr USING (product_id) JOIN digital.online_account a ON a.customer_id = p.policyholder_customer_id AND a.account_status = '01' WHERE p.policy_id = $1",
            &[&m.policy_id, &message],
        )
        .await?;
    }
    Ok(i64::try_from(ended.len())?)
}

async fn pay_up(tx: &Transaction<'_>, day: NaiveDate) -> Result<i64> {
    set_reason(tx, "납입기간 만료(보험료 납입완료)").await?;
    let n = exec(
        tx,
        "UPDATE policy.policy p SET policy_status = '02' WHERE p.policy_status = '01' AND p.payment_end_date <= $1 \
            AND NOT EXISTS (SELECT 1 FROM billing.premium_payment pp WHERE pp.policy_id = p.policy_id AND pp.payment_status = '02')",
        &[&day],
    )
    .await?;
    Ok(i64::try_from(n)?)
}

row_struct! {
    struct ClaimId {
        claim_id: i64,
    }
}

async fn pay_claims(tx: &Transaction<'_>, day: NaiveDate) -> Result<i64> {
    let due: Vec<ClaimId> = all(
        tx,
        "SELECT claim_id FROM claim.claim WHERE claim_status = '04' AND approved_amount > 0 AND decision_date <= $1 ORDER BY claim_id",
        &[&day],
    )
    .await?;
    let mut paid = 0;
    for c in due {
        paid += i64::from(claim::pay(tx, c.claim_id).await?);
    }
    Ok(paid)
}

/// 승낙 뒤 30일 안에 첫 보험료를 내지 않은 청약, 보관기간이 지난 작성 중 청약서와 설계
async fn expire(tx: &Transaction<'_>) -> Result<i64> {
    let applications = exec(
        tx,
        "UPDATE underwriting.application a SET application_status = '07', updated_at = now() WHERE a.channel_type = '05' AND a.application_status IN ('03','04') AND a.decision_date + 30 < common.fn_business_date() \
            AND NOT EXISTS (SELECT 1 FROM policy.policy p WHERE p.application_id = a.application_id)",
        &[],
    )
    .await?;
    let drafts = exec(tx, "UPDATE digital.application_draft SET draft_status = '03', form_data = NULL WHERE draft_status = '01' AND expires_at < common.fn_business_now()", &[]).await?;
    let quotes = exec(
        tx,
        "UPDATE digital.premium_quote SET quote_status = '04' WHERE quote_status = '02' AND quoted_at < common.fn_business_now() - make_interval(days => common.fn_param('QUOTE_KEEP_DAYS')::int)",
        &[],
    )
    .await?;
    Ok(i64::try_from(applications + drafts + quotes)?)
}

/// 월말 책임준비금: 납입누계 × 준비금률. 해약환급금도 이때 다시 맞춘다
async fn month_end(tx: &Transaction<'_>, day: NaiveDate) -> Result<i64> {
    let last: NaiveDate = value(tx, "SELECT (date_trunc('month', $1::date) + interval '1 month - 1 day')::date", &[&day]).await?;
    exec(tx, "DELETE FROM accounting.reserve_snapshot WHERE snapshot_date = $1", &[&last]).await?;
    let n = exec(
        tx,
        "INSERT INTO accounting.reserve_snapshot (snapshot_date, policy_id, product_id, ifrs17_group_id, policy_year, premium_reserve, unearned_premium_reserve, claim_reserve, surrender_value, best_estimate_liability, risk_adjustment, contractual_service_margin) \
         SELECT $1, p.policy_id, p.product_id, p.ifrs17_group_id, y.py, r.reserve, 0, 0, round(p.accumulated_premium * COALESCE(f.surrender_rate, 0.5)), round(r.reserve * 0.97), round(r.reserve * 0.04), \
                CASE WHEN g.measurement_model = 'PAA' OR g.profitability_bucket = '02' THEN 0 ELSE GREATEST(0, round(p.accumulated_premium * 0.08 * (1 - y.py / GREATEST(p.payment_term, 1)::numeric))) END \
           FROM policy.policy p CROSS JOIN LATERAL (SELECT LEAST(40, extract(year FROM age($1::date, p.effective_date))::int + 1)::smallint AS py) y \
           LEFT JOIN product.reserve_factor f ON f.product_version_id = p.product_version_id AND f.insurance_term = p.insurance_term AND f.payment_term = p.payment_term AND f.policy_year = y.py \
           LEFT JOIN accounting.ifrs17_contract_group g ON g.group_id = p.ifrs17_group_id \
          CROSS JOIN LATERAL (SELECT round(p.accumulated_premium * COALESCE(f.reserve_rate, 0.6)) AS reserve) r WHERE p.policy_status IN ('01','02')",
        &[&last],
    )
    .await?;
    exec(
        tx,
        "UPDATE policy.policy p SET cash_value = s.surrender_value FROM accounting.reserve_snapshot s WHERE s.snapshot_date = $1 AND s.policy_id = p.policy_id AND p.policy_status IN ('01','02') AND p.cash_value IS DISTINCT FROM s.surrender_value",
        &[&last],
    )
    .await?;
    Ok(i64::try_from(n)?)
}

async fn partitions(tx: &Transaction<'_>) -> Result<i64> {
    Ok(i64::try_from(tx.query("SELECT * FROM common.fn_ensure_future_partitions(3)", &[]).await?.len())?)
}

row_struct! {
    pub struct Job {
        pub job_name: String,
        pub business_date: NaiveDate,
        pub started_at: DateTime<Utc>,
        pub seconds: f64,
        pub status_name: String,
        pub count: Option<i64>,
    }
}

pub async fn recent_jobs(c: &impl GenericClient, limit: i64) -> Result<Vec<Job>> {
    all(
        c,
        "SELECT job_name, business_date, started_at, COALESCE(extract(epoch FROM ended_at - started_at), 0)::float8 AS seconds, COALESCE(common.fn_code_name('JOB_STATUS', job_status), '') AS status_name, processed_count AS count \
           FROM common.batch_job_log ORDER BY job_log_id DESC LIMIT $1",
        &[&limit],
    )
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn weekends_are_skipped() {
        let d = |m, d| NaiveDate::from_ymd_opt(2026, m, d).unwrap();
        assert_eq!(next_business_day(d(9, 16)), d(9, 17));
        assert_eq!(next_business_day(d(9, 18)), d(9, 21), "금요일 다음은 월요일");
        assert_eq!(next_business_day(d(10, 30)), d(11, 2));
    }
}
