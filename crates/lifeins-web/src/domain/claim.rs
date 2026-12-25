//! 보험금: 청구 접수 → 점검 → 심사 → 지급

use anyhow::Result;
use chrono::{DateTime, NaiveDate, Utc};
use deadpool_postgres::{GenericClient, Transaction};

use super::billing::{self, Source};
use super::policy::{CoverageRow, Policy};
use super::pricing::Params;
use super::{notify, record_verification, sign};
use crate::db::{all, exec, opt, set_reason, value};
use crate::error::{AppResult, rule};
use crate::row_struct;
use crate::view::{comma, josa};

// ---------------------------------------------------------------------------
// 청구할 담보와 금액
// ---------------------------------------------------------------------------

/// 담보마다 고객에게 무엇을 물어야 금액을 정할 수 있는지
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Ask {
    /// 정해진 금액을 한 번 지급
    Once,
    /// 입원일수
    Days,
    /// 수술 종류(1~5종)
    SurgeryClass,
    /// 치아 개수
    Teeth,
    /// 영수증에서 고객이 낸 의료비
    Expense,
}

pub fn ask(c: &CoverageRow) -> Ask {
    match (c.benefit_basis.as_str(), c.benefit_type.as_str()) {
        ("03", _) => Ask::Days,
        ("02", _) => Ask::Expense,
        (_, "11") => Ask::Teeth,
        _ if c.coverage_code == "R_SURG_1_5" => Ask::SurgeryClass,
        _ => Ask::Once,
    }
}

/// 사이트에서 청구할 수 있는 담보. 사망보험금은 상속 서류를 확인해야 해서 고객센터에서 받는다
pub fn is_claimable(c: &CoverageRow) -> bool {
    c.is_active() && matches!(c.benefit_type.as_str(), "02" | "03" | "04" | "05" | "08" | "10" | "11" | "12")
}

/// 수술 종류별 지급 비율(%)
pub const SURGERY_CLASSES: [(&str, i64); 5] = [("1종", 20), ("2종", 40), ("3종", 60), ("4종", 100), ("5종", 100)];

/// 실손 보험금 = 낸 의료비 − 자기부담금. 자기부담금은 비율과 최소금액 가운데 큰 쪽
pub fn after_self_pay(expense: i64, rate: Option<i32>, minimum: Option<i64>) -> i64 {
    // DB 의 round(expense × rate ÷ 100, -1) 과 같은 10원 단위 반올림
    let share = (expense * i64::from(rate.unwrap_or(0)) + 500) / 1000 * 10;
    (expense - share.max(minimum.unwrap_or(0))).max(0)
}

pub struct Item {
    pub policy_coverage_id: i64,
    pub coverage_id: i32,
    pub benefit_type: String,
    pub name: String,
    pub expense: Option<i64>,
    pub amount: i64,
}

/// 화면 값에서 청구 담보와 금액을 읽는다. 고르지 않은 담보는 빠진다
pub fn items_from(params: &Params, coverages: &[CoverageRow]) -> AppResult<Vec<Item>> {
    let mut items = Vec::new();
    for c in coverages.iter().filter(|c| is_claimable(c)) {
        let raw = params.get(&format!("c_{}", c.policy_coverage_id)).map_or("", |v| v.trim());
        let digits: String = raw.chars().filter(char::is_ascii_digit).collect();
        let n: i64 = digits.parse().unwrap_or(0);
        if n == 0 {
            continue;
        }
        let limit = |max: i64, unit: &str| {
            if n > max {
                rule(format!("{} {max}{unit}까지 청구할 수 있습니다.", josa(&c.coverage_name, "은", "는")))
            } else {
                Ok(())
            }
        };
        let mut expense = None;
        let amount = match ask(c) {
            Ask::Once => c.sum,
            Ask::Days => {
                limit(i64::from(c.max_payment_count.unwrap_or(120)), "일")?;
                c.sum * n
            }
            Ask::Teeth => {
                limit(i64::from(c.max_payment_count.unwrap_or(3)), "개")?;
                c.sum * n
            }
            Ask::SurgeryClass => c.sum * SURGERY_CLASSES.get(usize::try_from(n - 1).unwrap_or(9)).map_or(0, |x| x.1) / 100,
            Ask::Expense => {
                limit(c.sum, "원")?;
                expense = Some(n);
                after_self_pay(n, c.self_pay_rate, c.self_pay_min)
            }
        };
        if amount == 0 {
            return rule(format!("{} 자기부담금을 빼면 받을 금액이 없습니다.", josa(&c.coverage_name, "은", "는")));
        }
        let (policy_coverage_id, coverage_id) = (c.policy_coverage_id, c.coverage_id);
        items.push(Item {
            policy_coverage_id,
            coverage_id,
            benefit_type: c.benefit_type.clone(),
            name: c.coverage_name.clone(),
            expense,
            amount,
        });
    }
    if items.is_empty() { rule("청구할 담보를 하나 이상 골라 주세요.") } else { Ok(items) }
}

/// 급부유형으로 청구유형을 정한다
fn claim_type(benefit_type: &str) -> &'static str {
    match benefit_type {
        "03" | "11" => "03",
        "04" => "04",
        "05" => "05",
        "08" => "09",
        _ => "02",
    }
}

pub struct NewClaim<'a> {
    pub accident_date: NaiveDate,
    pub accident_type: &'a str,
    pub hospital: &'a str,
    pub detail: &'a str,
    pub payout: (String, String),
    pub verify_method: &'a str,
    pub ip: &'a str,
}

/// 청구를 접수한다
pub async fn receive(tx: &Transaction<'_>, policy: &Policy, claim: &NewClaim<'_>, items: &[Item]) -> Result<i64> {
    let total: i64 = items.iter().map(|i| i.amount).sum();
    let kind = items.first().map_or("02", |i| claim_type(&i.benefit_type));
    let claim_id: i64 = value(
        tx,
        "INSERT INTO claim.claim (claim_id, claim_no, policy_id, insured_customer_id, claimant_customer_id, claim_type, accident_date, accident_type, hospital_name, receipt_date, receipt_channel, \
                claimed_amount, claim_status, adjuster_user_id, fraud_suspicion_yn, accident_detail, payout_bank_code, payout_account_no_masked) OVERRIDING SYSTEM VALUE \
         SELECT s.id, 'CL' || to_char(common.fn_business_date(), 'YYYYMM') || lpad(s.id::text, 9, '0'), $1, $2, $3, $4, $5, $6, NULLIF($7, ''), common.fn_business_date(), '06', $8::bigint, '01', \
                (SELECT user_id FROM common.app_user WHERE role_code = 'CLAIM_ADJUSTER' AND user_status = '01' ORDER BY hashtext(user_id || s.id) LIMIT 1), 'N', $9, $10, $11 \
           FROM (SELECT nextval(pg_get_serial_sequence('claim.claim', 'claim_id')) AS id) s RETURNING claim_id",
        &[
            &policy.policy_id,
            &policy.insured_id,
            &policy.holder_id,
            &kind,
            &claim.accident_date,
            &claim.accident_type,
            &claim.hospital,
            &total,
            &claim.detail,
            &claim.payout.0,
            &claim.payout.1,
        ],
    )
    .await?;
    let ids: Vec<i64> = items.iter().map(|i| i.policy_coverage_id).collect();
    let coverages: Vec<i32> = items.iter().map(|i| i.coverage_id).collect();
    let expenses: Vec<Option<i64>> = items.iter().map(|i| i.expense).collect();
    let amounts: Vec<i64> = items.iter().map(|i| i.amount).collect();
    exec(
        tx,
        "INSERT INTO claim.claim_coverage (claim_id, policy_coverage_id, coverage_id, medical_expense, claimed_amount) SELECT $1, u.* FROM unnest($2::bigint[], $3::int[], $4::bigint[], $5::bigint[]) u",
        &[&claim_id, &ids, &coverages, &expenses, &amounts],
    )
    .await?;
    record_verification(tx, policy.holder_id, "03", claim.verify_method).await?;
    let content = format!("{}|{}|{}|{total}|{}", policy.policy_no, claim.accident_date, claim.accident_type, claim.detail);
    sign(tx, policy.holder_id, "06", ("CLAIM", claim_id), &content, claim.ip).await?;
    Ok(claim_id)
}

pub struct NewDocument<'a> {
    pub kind: &'a str,
    pub file_name: &'a str,
    pub size: i32,
    pub path: Option<&'a str>,
}

pub async fn add_document(c: &impl GenericClient, claim_id: i64, d: &NewDocument<'_>) -> Result<()> {
    exec(
        c,
        "INSERT INTO claim.claim_document (claim_id, document_type, file_name, file_size_bytes, storage_path, received_at) VALUES ($1, $2, $3, $4, $5, common.fn_business_now())",
        &[&claim_id, &d.kind, &d.file_name, &d.size, &d.path],
    )
    .await?;
    Ok(())
}

// ---------------------------------------------------------------------------
// 조회
// ---------------------------------------------------------------------------

row_struct! {
    pub struct Claim {
        pub claim_id: i64,
        pub claim_no: String,
        pub policy_id: i64,
        pub policy_no: String,
        pub product_name: String,
        pub claimant_id: i64,
        pub claimant_name: String,
        pub insured_name: String,
        pub type_name: String,
        pub accident_date: NaiveDate,
        pub accident_type: String,
        pub diagnosis_code: Option<String>,
        pub hospital_name: Option<String>,
        pub detail: Option<String>,
        pub receipt_date: NaiveDate,
        pub channel_name: String,
        pub claimed: i64,
        pub approved: Option<i64>,
        pub paid: Option<i64>,
        pub status: String,
        pub status_name: String,
        pub decision_date: Option<NaiveDate>,
        pub adjuster_name: Option<String>,
        pub suspicious: bool,
        pub payout_bank: Option<String>,
        pub payout_account: Option<String>,
        pub due_date: NaiveDate,
    }
}

impl Claim {
    pub fn is_open(&self) -> bool {
        matches!(self.status.as_str(), "01" | "02" | "03")
    }
    pub fn tone(&self) -> &'static str {
        match self.status.as_str() {
            "05" | "07" => "good",
            "06" => "bad",
            "08" => "off",
            _ => "warn",
        }
    }
    /// 진행 단계: 1 접수, 2 심사, 3 결정, 4 지급
    pub fn step(&self) -> u8 {
        match self.status.as_str() {
            "01" => 1,
            "02" | "03" => 2,
            "04" | "06" | "08" => 3,
            _ => 4,
        }
    }
}

/// 지급기한은 접수한 날부터 영업일로 센다(토·일 제외)
pub const CLAIM_SQL: &str = "SELECT c.claim_id, c.claim_no, c.policy_id, p.policy_no, pr.product_name, c.claimant_customer_id AS claimant_id, cl.customer_name AS claimant_name, i.customer_name AS insured_name, \
        COALESCE(common.fn_code_name('CLAIM_TYPE', c.claim_type), '') AS type_name, c.accident_date, COALESCE(common.fn_code_name('ACCIDENT_TYPE', c.accident_type), '') AS accident_type, \
        c.diagnosis_code, c.hospital_name, c.accident_detail AS detail, c.receipt_date, COALESCE(common.fn_code_name('RECEIPT_CHANNEL', c.receipt_channel), '') AS channel_name, \
        c.claimed_amount::bigint AS claimed, c.approved_amount::bigint AS approved, c.paid_amount::bigint AS paid, c.claim_status AS status, \
        COALESCE(common.fn_code_name('CLAIM_STATUS', c.claim_status), '') AS status_name, c.decision_date, u.user_name AS adjuster_name, c.fraud_suspicion_yn = 'Y' AS suspicious, \
        common.fn_code_name('BANK_CODE', c.payout_bank_code) AS payout_bank, c.payout_account_no_masked AS payout_account, \
        (SELECT d::date FROM generate_series(c.receipt_date + 1, c.receipt_date + 10, interval '1 day') d WHERE extract(isodow FROM d) < 6 ORDER BY d OFFSET common.fn_param('CLAIM_PAY_DAYS')::int - 1 LIMIT 1) AS due_date \
   FROM claim.claim c JOIN policy.policy p USING (policy_id) JOIN product.product pr USING (product_id) JOIN customer.customer cl ON cl.customer_id = c.claimant_customer_id \
   JOIN customer.customer i ON i.customer_id = c.insured_customer_id LEFT JOIN common.app_user u ON u.user_id = c.adjuster_user_id";

pub async fn of_claimant(c: &impl GenericClient, customer_id: i64) -> Result<Vec<Claim>> {
    all(c, &format!("{CLAIM_SQL} WHERE c.claimant_customer_id = $1 ORDER BY c.receipt_date DESC, c.claim_id DESC"), &[&customer_id]).await
}

pub async fn find(c: &impl GenericClient, claim_id: i64) -> Result<Option<Claim>> {
    opt(c, &format!("{CLAIM_SQL} WHERE c.claim_id = $1"), &[&claim_id]).await
}

row_struct! {
    pub struct ClaimLine {
        pub claim_coverage_id: i64,
        pub coverage_name: String,
        pub sum: i64,
        pub expense: Option<i64>,
        pub claimed: i64,
        pub approved: Option<i64>,
        pub result_name: Option<String>,
        pub rejection_name: Option<String>,
    }
}

pub async fn lines(c: &impl GenericClient, claim_id: i64) -> Result<Vec<ClaimLine>> {
    all(
        c,
        "SELECT cc.claim_coverage_id, cv.coverage_name, pc.sum_assured::bigint AS sum, cc.medical_expense::bigint AS expense, cc.claimed_amount::bigint AS claimed, cc.approved_amount::bigint AS approved, \
                common.fn_code_name('CLAIM_COVERAGE_RESULT', cc.assessment_result) AS result_name, common.fn_code_name('REJECTION_REASON', cc.rejection_reason_code) AS rejection_name \
           FROM claim.claim_coverage cc JOIN product.coverage cv USING (coverage_id) JOIN policy.policy_coverage pc USING (policy_coverage_id) WHERE cc.claim_id = $1 ORDER BY cc.claim_coverage_id",
        &[&claim_id],
    )
    .await
}

row_struct! {
    pub struct Document {
        pub document_id: i64,
        pub claim_id: i64,
        pub type_name: String,
        pub file_name: String,
        pub size: Option<i32>,
        pub path: Option<String>,
        pub received_at: DateTime<Utc>,
        pub verified: bool,
    }
}

impl Document {
    /// 이 사이트에서 올린 파일만 실제로 열 수 있다. 생성한 데이터에는 파일이 없다
    pub fn has_file(&self) -> bool {
        self.path.as_deref().is_some_and(|p| p.starts_with("upload/"))
    }
}

pub async fn documents(c: &impl GenericClient, claim_id: i64) -> Result<Vec<Document>> {
    all(
        c,
        "SELECT document_id, claim_id, COALESCE(common.fn_code_name('DOCUMENT_TYPE', document_type), '') AS type_name, file_name, file_size_bytes AS size, storage_path AS path, received_at, verified_yn = 'Y' AS verified \
           FROM claim.claim_document WHERE claim_id = $1 ORDER BY received_at, document_id",
        &[&claim_id],
    )
    .await
}

row_struct! {
    pub struct Assessment {
        pub at: DateTime<Utc>,
        pub type_name: String,
        pub result_name: String,
        pub approved: Option<i64>,
        pub assessor_name: Option<String>,
        pub comments: Option<String>,
    }
}

pub async fn assessments(c: &impl GenericClient, claim_id: i64) -> Result<Vec<Assessment>> {
    all(
        c,
        "SELECT a.assessed_at AS at, COALESCE(common.fn_code_name('CLAIM_ASSESSMENT_TYPE', a.assessment_type), '') AS type_name, COALESCE(common.fn_code_name('CLAIM_ASSESSMENT_RESULT', a.assessment_result), '') AS result_name, \
                a.approved_amount::bigint AS approved, u.user_name AS assessor_name, a.comments \
           FROM claim.claim_assessment a LEFT JOIN common.app_user u ON u.user_id = a.assessor_user_id WHERE a.claim_id = $1 ORDER BY a.assessment_seq",
        &[&claim_id],
    )
    .await
}

row_struct! {
    pub struct Payment {
        pub paid_at: DateTime<Utc>,
        pub type_name: String,
        pub amount: i64,
        pub tax: i64,
        pub net: i64,
        pub bank_name: Option<String>,
        pub account: Option<String>,
    }
}

pub async fn payments(c: &impl GenericClient, claim_id: i64) -> Result<Vec<Payment>> {
    all(
        c,
        "SELECT paid_at, COALESCE(common.fn_code_name('CLAIM_PAYMENT_TYPE', payment_type), '') AS type_name, amount::bigint AS amount, withholding_tax::bigint AS tax, net_amount::bigint AS net, \
                common.fn_code_name('BANK_CODE', bank_code) AS bank_name, account_no_masked AS account FROM claim.claim_payment WHERE claim_id = $1 AND payment_status = '01' ORDER BY paid_at",
        &[&claim_id],
    )
    .await
}

// ---------------------------------------------------------------------------
// 지급 사유 점검
// ---------------------------------------------------------------------------

row_struct! {
    pub struct Check {
        pub item: String,
        pub ok: bool,
        pub detail: String,
    }
}

/// 심사자가 보는 점검표. 하나라도 걸리면 자동으로 지급하지 않는다
pub async fn checks(c: &impl GenericClient, claim_id: i64) -> Result<Vec<Check>> {
    all(
        c,
        "SELECT v.item, v.ok, v.detail FROM claim.claim c JOIN policy.policy p USING (policy_id) \
          CROSS JOIN LATERAL (SELECT COALESCE(CASE WHEN p.reinstatement_count = 0 THEN p.lapse_date END, p.termination_date, DATE '9999-12-31') AS end_date) e \
          CROSS JOIN LATERAL (SELECT count(*) FILTER (WHERE c.accident_date < pc.coverage_start_date + cv.waiting_period_days) AS waiting, max(cv.waiting_period_days) AS max_wait, \
                 count(*) FILTER (WHERE pc.exclusion_yn = 'Y' AND COALESCE(pc.exclusion_end_date, DATE '9999-12-31') >= c.accident_date) AS excluded, \
                 count(*) FILTER (WHERE cv.benefit_basis = '01' AND cv.max_payment_count IS NOT NULL AND used.cnt >= cv.max_payment_count) AS used_up, \
                 count(*) FILTER (WHERE cv.benefit_basis = '02' AND used.amt + cc.claimed_amount > pc.sum_assured) AS over_limit \
            FROM claim.claim_coverage cc JOIN policy.policy_coverage pc USING (policy_coverage_id) JOIN product.coverage cv ON cv.coverage_id = cc.coverage_id \
            CROSS JOIN LATERAL (SELECT count(*) AS cnt, COALESCE(sum(x.approved_amount) FILTER (WHERE y.accident_date > c.accident_date - 365), 0) AS amt FROM claim.claim_coverage x JOIN claim.claim y USING (claim_id) \
                  WHERE x.policy_coverage_id = cc.policy_coverage_id AND x.claim_id <> c.claim_id AND x.approved_amount > 0) used \
           WHERE cc.claim_id = c.claim_id) k \
          CROSS JOIN LATERAL (SELECT count(*) AS cnt FROM billing.premium_payment pp WHERE pp.policy_id = p.policy_id AND pp.payment_status = '02' AND pp.due_date BETWEEN c.accident_date - 400 AND c.accident_date) u \
          CROSS JOIN LATERAL (SELECT count(*) AS cnt FROM underwriting.health_disclosure d WHERE d.application_id = p.application_id AND d.answer_yn = 'Y') h \
          CROSS JOIN LATERAL (SELECT count(*) AS cnt FROM claim.claim x WHERE x.insured_customer_id = c.insured_customer_id AND x.claim_id <> c.claim_id AND x.receipt_date > c.receipt_date - 365) r \
          CROSS JOIN LATERAL (VALUES \
            (1, '사고일에 계약이 유효', c.accident_date >= p.contract_date AND c.accident_date < e.end_date, '계약일 ' || to_char(p.contract_date, 'YYYY.MM.DD')), \
            (2, '면책기간 경과', k.waiting = 0, CASE WHEN k.max_wait > 0 THEN '면책 ' || k.max_wait || '일' ELSE '면책기간 없음' END), \
            (3, '부담보 담보 아님', k.excluded = 0, CASE WHEN k.excluded > 0 THEN '부담보 ' || k.excluded || '건' ELSE '해당 없음' END), \
            (4, '사고일까지 보험료 2회 이상 미납 없음', u.cnt < 2, '미납 ' || u.cnt || '회'), \
            (5, '계약 후 2년 경과 또는 고지사항 없음', c.accident_date >= p.contract_date + interval '2 years' OR h.cnt = 0, '고지사항 ' || h.cnt || '건'), \
            (6, '최근 1년 청구 3건 미만', r.cnt < 3, '최근 1년 ' || r.cnt || '건'), \
            (7, '지급 횟수와 연간 한도 안', k.used_up + k.over_limit = 0, CASE WHEN k.used_up > 0 THEN '이미 지급한 담보' WHEN k.over_limit > 0 THEN '연간 한도 초과' ELSE '이상 없음' END) \
          ) v(seq, item, ok, detail) WHERE c.claim_id = $1 ORDER BY v.seq",
        &[&claim_id],
    )
    .await
}

// ---------------------------------------------------------------------------
// 심사와 지급
// ---------------------------------------------------------------------------

/// 자동 심사: 소액 실손이고 점검을 모두 통과하면 심사자 없이 바로 지급한다
pub async fn try_auto_pay(tx: &Transaction<'_>, claim_id: i64) -> Result<bool> {
    let small: bool = value(
        tx,
        "SELECT c.claimed_amount <= common.fn_param('AUTO_CLAIM_LIMIT') AND NOT EXISTS (SELECT 1 FROM claim.claim_coverage cc JOIN product.coverage cv USING (coverage_id) \
                WHERE cc.claim_id = c.claim_id AND cv.benefit_type <> '08') FROM claim.claim c WHERE c.claim_id = $1",
        &[&claim_id],
    )
    .await?;
    if !small || checks(tx, claim_id).await?.iter().any(|k| !k.ok) {
        return Ok(false);
    }
    exec(tx, "UPDATE claim.claim_coverage SET assessed_amount = claimed_amount, approved_amount = claimed_amount, assessment_result = '01' WHERE claim_id = $1", &[&claim_id]).await?;
    exec(tx, "UPDATE claim.claim SET adjuster_user_id = NULL WHERE claim_id = $1", &[&claim_id]).await?;
    conclude(tx, claim_id, None, "소액 실손 자동심사 통과").await?;
    pay(tx, claim_id).await?;
    Ok(true)
}

pub struct LineDecision {
    pub claim_coverage_id: i64,
    pub approved: i64,
    /// REJECTION_REASON. 전액 지급이면 비운다
    pub reason: Option<String>,
}

/// 심사자가 담보마다 지급액을 정한다
pub async fn decide(tx: &Transaction<'_>, claim: &Claim, decisions: &[LineDecision], user_id: &str, comment: &str) -> AppResult<()> {
    if !claim.is_open() {
        return rule("이미 결정이 끝난 청구입니다.");
    }
    for line in lines(tx, claim.claim_id).await? {
        let Some(d) = decisions.iter().find(|d| d.claim_coverage_id == line.claim_coverage_id) else {
            return rule("모든 담보의 지급액을 입력해 주세요.");
        };
        if !(0..=line.claimed).contains(&d.approved) {
            return rule(format!("{}의 지급액은 청구액 {}원을 넘을 수 없습니다.", line.coverage_name, comma(line.claimed)));
        }
        if d.approved < line.claimed && d.reason.is_none() {
            return rule(format!("{} 덜 지급하거나 지급하지 않는 이유를 골라 주세요.", josa(&line.coverage_name, "을", "를")));
        }
        let result = if d.approved == 0 {
            "03"
        } else if d.approved < line.claimed {
            "02"
        } else {
            "01"
        };
        let reason = d.reason.as_ref().filter(|_| d.approved < line.claimed);
        exec(
            tx,
            "UPDATE claim.claim_coverage SET assessed_amount = $2::bigint, approved_amount = $2::bigint, assessment_result = $3, rejection_reason_code = $4 WHERE claim_coverage_id = $1",
            &[&d.claim_coverage_id, &d.approved, &result, &reason],
        )
        .await?;
    }
    exec(
        tx,
        "UPDATE claim.claim_document SET verified_yn = 'Y', verified_by = $2 WHERE claim_id = $1 AND verified_yn = 'N'",
        &[&claim.claim_id, &user_id],
    )
    .await?;
    exec(tx, "UPDATE claim.claim SET adjuster_user_id = $2 WHERE claim_id = $1", &[&claim.claim_id, &user_id]).await?;
    conclude(tx, claim.claim_id, Some(user_id), comment).await?;
    Ok(())
}

/// 담보별 결정을 모아 청구 건의 상태를 정하고 심사이력을 남긴다
async fn conclude(tx: &Transaction<'_>, claim_id: i64, user_id: Option<&str>, comment: &str) -> Result<()> {
    exec(
        tx,
        "WITH s AS (SELECT sum(claimed_amount) AS claimed, sum(approved_amount) AS approved FROM claim.claim_coverage WHERE claim_id = $1), \
              a AS (INSERT INTO claim.claim_assessment (claim_id, assessment_seq, assessment_type, assessor_user_id, assessment_result, approved_amount, medical_advice_yn, assessed_at, comments) \
                    SELECT $1, COALESCE((SELECT max(assessment_seq) FROM claim.claim_assessment WHERE claim_id = $1), 0) + 1, CASE WHEN $2::text IS NULL THEN '01' ELSE '02' END, $2, \
                           CASE WHEN s.approved = 0 THEN '03' WHEN s.approved < s.claimed THEN '02' ELSE '01' END, s.approved, 'N', common.fn_business_now(), $3 FROM s) \
         UPDATE claim.claim c SET claim_status = CASE WHEN s.approved = 0 THEN '06' ELSE '04' END, approved_amount = s.approved, paid_amount = CASE WHEN s.approved = 0 THEN 0 END, \
                decision_date = common.fn_business_date(), updated_at = now() FROM s WHERE c.claim_id = $1",
        &[&claim_id, &user_id, &comment],
    )
    .await?;
    Ok(())
}

/// 추가 조사가 필요하면 조사자에게 넘긴다
pub async fn investigate(tx: &Transaction<'_>, claim: &Claim, user_id: &str, comment: &str) -> AppResult<()> {
    if !matches!(claim.status.as_str(), "01" | "02") {
        return rule("접수했거나 심사 중인 청구만 조사를 의뢰할 수 있습니다.");
    }
    exec(
        tx,
        "INSERT INTO claim.claim_assessment (claim_id, assessment_seq, assessment_type, assessor_user_id, assessment_result, medical_advice_yn, assessed_at, comments) \
         SELECT $1, COALESCE((SELECT max(assessment_seq) FROM claim.claim_assessment WHERE claim_id = $1), 0) + 1, '02', $2, '04', 'N', common.fn_business_now(), $3",
        &[&claim.claim_id, &user_id, &comment],
    )
    .await?;
    exec(
        tx,
        "INSERT INTO claim.claim_investigation (claim_id, investigator_user_id, investigation_type, start_date, result_code) \
         SELECT $1::bigint, (SELECT user_id FROM common.app_user WHERE role_code = 'INVESTIGATOR' AND user_status = '01' ORDER BY hashtext(user_id || $1::bigint) LIMIT 1), '02', common.fn_business_date(), '05'",
        &[&claim.claim_id],
    )
    .await?;
    exec(tx, "UPDATE claim.claim SET claim_status = '03', updated_at = now() WHERE claim_id = $1", &[&claim.claim_id]).await?;
    let link = format!("/my/claims/{}", claim.claim_id);
    notify(
        tx,
        claim.claimant_id,
        "03",
        "보험금 청구를 더 확인하고 있습니다",
        "사고 경위와 진료 내용을 확인하고 있습니다. 필요한 서류가 있으면 따로 연락드립니다.",
        &link,
    )
    .await?;
    Ok(())
}

/// 지급이 결정된 청구에 보험금을 보낸다
pub async fn pay(tx: &Transaction<'_>, claim_id: i64) -> Result<bool> {
    let paid: Option<PaidRow> = opt(
        tx,
        "WITH c AS (UPDATE claim.claim SET claim_status = CASE WHEN approved_amount < claimed_amount THEN '07' ELSE '05' END, paid_amount = approved_amount, updated_at = now() \
                     WHERE claim_id = $1 AND claim_status = '04' AND approved_amount > 0 RETURNING *) \
         INSERT INTO claim.claim_payment (claim_id, policy_id, paid_at, payment_seq, payment_type, amount, withholding_tax, net_amount, payee_customer_id, bank_code, account_no_masked, payment_status) \
         SELECT c.claim_id, c.policy_id, common.fn_business_now(), 1, '01', c.approved_amount, 0, c.approved_amount, c.claimant_customer_id, COALESCE(c.payout_bank_code, a.bank_code), \
                COALESCE(c.payout_account_no_masked, a.account_no_masked), '01' \
           FROM c LEFT JOIN LATERAL (SELECT bank_code, account_no_masked FROM billing.payment_account WHERE policy_id = c.policy_id AND is_active LIMIT 1) a ON true \
         RETURNING payment_id, policy_id, net_amount::bigint AS net, payee_customer_id AS payee, (SELECT org_id FROM policy.policy p WHERE p.policy_id = claim_payment.policy_id) AS org_id, (SELECT claim_no FROM c) AS claim_no",
        &[&claim_id],
    )
    .await?;
    let Some(p) = paid else { return Ok(false) };
    let source = Source { system: "CLAIM", kind: "CLAIM_PAYMENT", id: Some(p.payment_id) };
    billing::journal(
        tx,
        source,
        Some(p.policy_id),
        p.org_id,
        &format!("보험금 지급 {}", p.claim_no),
        &[("5110", p.net, 0), ("1110", 0, p.net)],
    )
    .await?;
    // 한 번만 주는 담보는 지급하면 없어진다
    exec(
        tx,
        "UPDATE policy.policy_coverage pc SET coverage_status = '03', coverage_end_date = common.fn_business_date() FROM claim.claim_coverage cc JOIN product.coverage cv USING (coverage_id) \
          WHERE cc.claim_id = $1 AND cc.policy_coverage_id = pc.policy_coverage_id AND cc.approved_amount > 0 AND cv.max_payment_count = 1 AND cv.coverage_type = '02' AND pc.coverage_status = '01'",
        &[&claim_id],
    )
    .await?;
    // 재보험에 넘긴 담보면 이번 분기 정산에 회수할 보험금을 올린다
    exec(
        tx,
        "WITH r AS (SELECT ce.cession_id, ce.treaty_id, ce.policy_id, date_trunc('quarter', common.fn_business_date())::date AS quarter, sum(round(cc.approved_amount * ce.cession_rate)) AS amount \
                      FROM claim.claim_coverage cc JOIN reinsurance.cession ce USING (policy_coverage_id) WHERE cc.claim_id = $1 AND cc.approved_amount > 0 AND ce.cession_status = '01' GROUP BY 1, 2, 3), \
              u AS (UPDATE reinsurance.cession_premium cp SET recovered_claim = cp.recovered_claim + r.amount FROM r \
                     WHERE cp.cession_id = r.cession_id AND cp.settlement_month = r.quarter AND cp.settlement_status = '01' RETURNING cp.cession_id) \
         INSERT INTO reinsurance.cession_premium (cession_id, treaty_id, policy_id, settlement_month, ceded_premium, ri_commission, recovered_claim, settlement_status) \
         SELECT r.cession_id, r.treaty_id, r.policy_id, r.quarter, 0, 0, r.amount, '01' FROM r WHERE NOT EXISTS (SELECT 1 FROM u WHERE u.cession_id = r.cession_id)",
        &[&claim_id],
    )
    .await?;
    let body = format!("{}원을 등록하신 계좌로 보냈습니다.", comma(p.net));
    notify(tx, p.payee, "03", "보험금이 지급되었습니다", &body, &format!("/my/claims/{claim_id}")).await?;
    Ok(true)
}

row_struct! {
    struct PaidRow {
        payment_id: i64,
        policy_id: i64,
        net: i64,
        payee: i64,
        org_id: i32,
        claim_no: String,
    }
}

/// 고객이 청구를 거둬들인다
pub async fn cancel(tx: &Transaction<'_>, claim_id: i64) -> AppResult<()> {
    set_reason(tx, "고객 청구 취하").await?;
    let changed = exec(
        tx,
        "UPDATE claim.claim SET claim_status = '08', approved_amount = 0, paid_amount = 0, decision_date = common.fn_business_date(), updated_at = now() WHERE claim_id = $1 AND claim_status IN ('01','02')",
        &[&claim_id],
    )
    .await?;
    if changed == 0 {
        return rule("심사가 끝났거나 조사 중인 청구는 취소할 수 없습니다.");
    }
    exec(tx, "UPDATE claim.claim_coverage SET assessed_amount = 0, approved_amount = 0 WHERE claim_id = $1", &[&claim_id]).await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn self_pay_uses_the_larger_of_rate_and_minimum() {
        // 급여 통원: 20% 또는 1만 원 중 큰 금액
        assert_eq!(after_self_pay(30_000, Some(20), Some(10_000)), 20_000);
        assert_eq!(after_self_pay(100_000, Some(20), Some(10_000)), 80_000);
        // 비급여: 30% 또는 3만 원
        assert_eq!(after_self_pay(80_000, Some(30), Some(30_000)), 50_000);
        assert_eq!(after_self_pay(20_000, Some(30), Some(30_000)), 0);
        // 입원은 최소금액이 없다. 자기부담금은 10원 단위로 반올림한다
        assert_eq!(after_self_pay(12_345, Some(20), None), 9_875);
    }

    #[test]
    fn claim_type_follows_benefit() {
        assert_eq!([claim_type("08"), claim_type("04"), claim_type("11"), claim_type("12")], ["09", "04", "03", "02"]);
    }
}
