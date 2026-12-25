//! 계약 조회와 보전: 수익자 변경, 약관대출, 청약철회, 해지, 부활, 증명서

use anyhow::Result;
use chrono::{DateTime, NaiveDate, Utc};
use deadpool_postgres::{GenericClient, Transaction};
use serde_json::{Value, json};

use super::application::{NewCustomer, Person, create_customer};
use super::billing::{self, Account, Charge, Method, Source};
use super::product::{self, Term};
use super::{notify, pricing, sign};
use crate::db::{all, exec, one, opt, set_reason, value, value_opt};
use crate::error::{AppResult, rule};
use crate::row_struct;

// ---------------------------------------------------------------------------
// 조회
// ---------------------------------------------------------------------------

row_struct! {
    pub struct Policy {
        pub policy_id: i64,
        pub policy_no: String,
        pub application_id: i64,
        pub product_code: String,
        pub product_name: String,
        pub product_category: String,
        pub category_name: String,
        pub product_type: String,
        pub holder_id: i64,
        pub holder_name: String,
        pub insured_id: i64,
        pub insured_name: String,
        pub insured_birth: NaiveDate,
        pub insured_gender: String,
        pub contract_date: NaiveDate,
        pub issue_date: NaiveDate,
        pub application_date: NaiveDate,
        pub effective_date: NaiveDate,
        pub maturity_date: Option<NaiveDate>,
        pub payment_end_date: Option<NaiveDate>,
        pub insurance_term: i16,
        pub payment_term: i16,
        pub frequency: String,
        pub premium: i64,
        pub main_sum: i64,
        pub status: String,
        pub status_name: String,
        pub lapse_date: Option<NaiveDate>,
        pub termination_date: Option<NaiveDate>,
        pub paid_installments: i32,
        pub accumulated: i64,
        pub cash_value: i64,
        pub channel_name: String,
        pub agent_name: String,
        pub org_id: i32,
        pub unpaid_count: i64,
        pub unpaid_amount: i64,
        pub loan_balance: i64,
        pub is_online: bool,
        /// 계약자가 회사나 단체인 계약
        pub is_corporate: bool,
    }
}

impl Policy {
    pub fn in_force(&self) -> bool {
        matches!(self.status.as_str(), "01" | "02")
    }
    pub fn is_lapsed(&self) -> bool {
        self.status == "03"
    }
    pub fn is_savings(&self) -> bool {
        self.product_type == "02"
    }
    /// 연금보험이면 연금을 받기 시작하는 날
    pub fn pension_start(&self) -> Option<NaiveDate> {
        (self.product_category == "05")
            .then(|| product::pension_start(&self.product_name, self.insured_birth, self.payment_end_date.unwrap_or(self.effective_date)))
    }
    pub fn term_text(&self) -> String {
        Term { insurance: self.insurance_term, payment: self.payment_term }.label(&self.product_category)
    }
    pub fn frequency_text(&self) -> &'static str {
        pricing::frequency_text(&self.frequency)
    }
    /// 화면에서 상태 표시 색을 고르는 이름
    pub fn tone(&self) -> &'static str {
        match self.status.as_str() {
            "01" if self.unpaid_count > 0 => "warn",
            "01" | "02" => "good",
            "03" => "bad",
            _ => "off",
        }
    }
}

const POLICY_SQL: &str = "SELECT p.policy_id, p.policy_no, p.application_id, pr.product_code, pr.product_name, pr.product_category, \
        COALESCE(common.fn_code_name('PRODUCT_CATEGORY', pr.product_category), '') AS category_name, pr.product_type, \
        p.policyholder_customer_id AS holder_id, h.customer_name AS holder_name, p.insured_customer_id AS insured_id, i.customer_name AS insured_name, \
        COALESCE(i.birth_date, DATE '1900-01-01') AS insured_birth, COALESCE(i.gender::text, '') AS insured_gender, p.contract_date, COALESCE(p.issue_date, p.contract_date) AS issue_date, \
        a.application_date, p.effective_date, p.maturity_date, p.payment_end_date, p.insurance_term, p.payment_term, p.payment_frequency AS frequency, p.premium_amount::bigint AS premium, \
        p.main_sum_assured::bigint AS main_sum, p.policy_status AS status, COALESCE(common.fn_code_name('POLICY_STATUS', p.policy_status), '') AS status_name, p.lapse_date, p.termination_date, \
        p.paid_installments, p.accumulated_premium::bigint AS accumulated, \
        (CASE WHEN p.policy_status IN ('01','02','03') THEN policy.fn_estimate_surrender_value(p.policy_id) ELSE 0 END)::bigint AS cash_value, \
        COALESCE(common.fn_code_name('CHANNEL_TYPE', p.channel_type), '') AS channel_name, g.agent_name, p.org_id, u.cnt AS unpaid_count, u.amt AS unpaid_amount, \
        COALESCE((SELECT sum(l.outstanding_balance + l.accrued_interest) FROM policy.policy_loan l WHERE l.policy_id = p.policy_id AND l.loan_status IN ('01','03')), 0)::bigint AS loan_balance, \
        p.channel_type = '05' AS is_online, h.customer_type = '02' AS is_corporate \
   FROM policy.policy p JOIN product.product pr USING (product_id) JOIN underwriting.application a USING (application_id) JOIN sales.agent g ON g.agent_id = p.agent_id \
   JOIN customer.customer h ON h.customer_id = p.policyholder_customer_id JOIN customer.customer i ON i.customer_id = p.insured_customer_id \
   CROSS JOIN LATERAL (SELECT count(*) AS cnt, COALESCE(sum(pp.premium_amount), 0)::bigint AS amt FROM billing.premium_payment pp \
        WHERE pp.policy_id = p.policy_id AND pp.payment_status = '02' AND pp.due_date <= common.fn_business_date()) u";

/// 계약자 본인의 계약 목록. 살아 있는 계약이 먼저 나온다
pub async fn of_holder(c: &impl GenericClient, customer_id: i64) -> Result<Vec<Policy>> {
    all(
        c,
        &format!("{POLICY_SQL} WHERE p.policyholder_customer_id = $1 ORDER BY CASE p.policy_status WHEN '01' THEN 1 WHEN '02' THEN 1 WHEN '03' THEN 2 ELSE 3 END, p.contract_date DESC, p.policy_id DESC"),
        &[&customer_id],
    )
    .await
}

pub async fn find(c: &impl GenericClient, policy_id: i64) -> Result<Option<Policy>> {
    opt(c, &format!("{POLICY_SQL} WHERE p.policy_id = $1"), &[&policy_id]).await
}

/// 계약자 본인의 계약만 찾는다. 남의 계약이면 없는 것과 똑같이 `None`
pub async fn owned(c: &impl GenericClient, policy_id: i64, customer_id: i64) -> Result<Option<Policy>> {
    Ok(find(c, policy_id).await?.filter(|p| p.holder_id == customer_id))
}

/// 거래 중에 같은 계약을 동시에 바꾸지 못하게 잠근 뒤 다시 읽는다
pub async fn lock_owned(tx: &Transaction<'_>, policy_id: i64, customer_id: i64) -> Result<Option<Policy>> {
    exec(tx, "SELECT 1 FROM policy.policy WHERE policy_id = $1 FOR UPDATE", &[&policy_id]).await?;
    owned(tx, policy_id, customer_id).await
}

row_struct! {
    pub struct CoverageRow {
        pub policy_coverage_id: i64,
        pub coverage_id: i32,
        pub coverage_code: String,
        pub coverage_name: String,
        pub coverage_type: String,
        pub benefit_type: String,
        pub benefit_basis: String,
        pub waiting_period_days: i32,
        pub max_payment_count: Option<i32>,
        pub self_pay_rate: Option<i32>,
        pub self_pay_min: Option<i64>,
        pub description: String,
        pub sum: i64,
        pub premium: i64,
        pub start_date: NaiveDate,
        pub status: String,
        pub status_name: String,
        pub loading_rate: Option<f64>,
        pub excluded: bool,
        pub exclusion_end: Option<NaiveDate>,
    }
}

impl CoverageRow {
    pub fn is_active(&self) -> bool {
        self.status == "01"
    }
    pub fn sum_text(&self) -> String {
        let prefix = match self.benefit_basis.as_str() {
            "03" => "하루 ",
            "02" => "연간 한도 ",
            _ if self.benefit_type == "07" => "매달 ",
            _ => "",
        };
        format!("{prefix}{}", crate::view::korean_amount(self.sum))
    }
}

pub async fn coverages(c: &impl GenericClient, policy_id: i64) -> Result<Vec<CoverageRow>> {
    all(
        c,
        "SELECT pc.policy_coverage_id, pc.coverage_id, c.coverage_code, c.coverage_name, c.coverage_type, c.benefit_type, c.benefit_basis, c.waiting_period_days, c.max_payment_count, \
                c.self_pay_rate::int AS self_pay_rate, c.self_pay_min::bigint AS self_pay_min, COALESCE(c.description, '') AS description, \
                pc.sum_assured::bigint AS sum, pc.premium::bigint AS premium, pc.coverage_start_date AS start_date, pc.coverage_status AS status, \
                COALESCE(common.fn_code_name('COVERAGE_STATUS', pc.coverage_status), '') AS status_name, pc.loading_rate::float8 AS loading_rate, \
                pc.exclusion_yn = 'Y' AND COALESCE(pc.exclusion_end_date, DATE '9999-12-31') >= common.fn_business_date() AS excluded, pc.exclusion_end_date AS exclusion_end \
           FROM policy.policy_coverage pc JOIN product.coverage c USING (coverage_id) WHERE pc.policy_id = $1 ORDER BY c.coverage_type, pc.policy_coverage_id",
        &[&policy_id],
    )
    .await
}

row_struct! {
    pub struct PartyRow {
        pub customer_id: i64,
        pub party_role: String,
        pub role_name: String,
        pub name: String,
        pub birth: Option<NaiveDate>,
        pub relation: String,
        pub relation_name: String,
        pub share: Option<f64>,
    }
}

pub async fn parties(c: &impl GenericClient, policy_id: i64) -> Result<Vec<PartyRow>> {
    all(
        c,
        "SELECT pp.customer_id, pp.party_role, COALESCE(common.fn_code_name('PARTY_ROLE', pp.party_role), '') AS role_name, \
                CASE WHEN pp.relation_to_insured = '06' THEN '법정상속인' ELSE c.customer_name END AS name, CASE WHEN pp.relation_to_insured <> '06' THEN c.birth_date END AS birth, \
                COALESCE(pp.relation_to_insured, '') AS relation, COALESCE(common.fn_code_name('RELATION_TO_INSURED', pp.relation_to_insured), '') AS relation_name, \
                pp.beneficiary_share_rate::float8 AS share \
           FROM policy.policy_party pp JOIN customer.customer c USING (customer_id) \
          WHERE pp.policy_id = $1 AND COALESCE(pp.valid_to, DATE '9999-12-31') >= common.fn_business_date() ORDER BY pp.party_role, pp.beneficiary_order, pp.policy_party_id",
        &[&policy_id],
    )
    .await
}

row_struct! {
    pub struct PaymentRow {
        pub installment_no: i32,
        pub due_date: NaiveDate,
        pub amount: i64,
        pub paid: i64,
        pub status: String,
        pub status_name: String,
        pub paid_at: Option<DateTime<Utc>>,
        pub method_name: String,
    }
}

pub async fn payments(c: &impl GenericClient, policy_id: i64, limit: i64) -> Result<Vec<PaymentRow>> {
    all(
        c,
        "SELECT installment_no, due_date, premium_amount::bigint AS amount, paid_amount::bigint AS paid, payment_status AS status, \
                COALESCE(common.fn_code_name('PAYMENT_STATUS', payment_status), '') AS status_name, paid_at, COALESCE(common.fn_code_name('PAYMENT_METHOD', payment_method), '') AS method_name \
           FROM billing.premium_payment WHERE policy_id = $1 ORDER BY due_date DESC, installment_no DESC LIMIT $2",
        &[&policy_id, &limit],
    )
    .await
}

row_struct! {
    /// 상태이력과 보전이력을 시간순으로 합친 한 줄
    pub struct HistoryRow {
        pub at: DateTime<Utc>,
        pub title: String,
        pub detail: String,
    }
}

pub async fn history(c: &impl GenericClient, policy_id: i64) -> Result<Vec<HistoryRow>> {
    all(
        c,
        "SELECT changed_at AS at, COALESCE(common.fn_code_name('POLICY_STATUS', new_status), '') AS title, COALESCE(reason_detail, '') AS detail \
           FROM policy.policy_status_history WHERE policy_id = $1 \
         UNION ALL SELECT requested_at, COALESCE(common.fn_code_name('POLICY_CHANGE_TYPE', change_type), ''), COALESCE(common.fn_code_name('CHANGE_STATUS', change_status), '') \
           FROM policy.policy_change WHERE policy_id = $1 AND change_type <> '07' \
          ORDER BY 1 DESC LIMIT 20",
        &[&policy_id],
    )
    .await
}

pub struct Change<'a> {
    /// POLICY_CHANGE_TYPE
    pub kind: &'a str,
    pub before: Value,
    pub after: Value,
    /// REQUEST_CHANNEL: 03 홈페이지
    pub channel: &'a str,
}

/// 보전이력을 남긴다
pub async fn record_change(tx: &Transaction<'_>, policy_id: i64, change: &Change<'_>) -> Result<i64> {
    value(
        tx,
        "INSERT INTO policy.policy_change (policy_id, change_type, requested_at, effective_date, change_status, request_channel, before_value, after_value, handled_by, completed_at) \
         VALUES ($1, $2, common.fn_business_now(), common.fn_business_date(), '02', $3, $4, $5, left(common.fn_actor(), 30), common.fn_business_now()) RETURNING change_id",
        &[&policy_id, &change.kind, &change.channel, &change.before, &change.after],
    )
    .await
}

// ---------------------------------------------------------------------------
// 수익자
// ---------------------------------------------------------------------------

/// 사망수익자를 바꾼다. `people` 이 비어 있으면 법정상속인으로 돌린다
pub async fn change_beneficiaries(tx: &Transaction<'_>, policy: &Policy, people: &[Person], ip: &str) -> Result<()> {
    let describe = |rows: &[(String, f64)]| json!(rows.iter().map(|(n, s)| json!({"beneficiary": n, "share_rate": s})).collect::<Vec<_>>());
    let before: Vec<(String, f64)> = parties(tx, policy.policy_id)
        .await?
        .into_iter()
        .filter(|p| p.party_role == "04")
        .map(|p| (p.name, p.share.unwrap_or(0.0)))
        .collect();
    // 오늘 바꾼 것을 오늘 다시 바꾸면 하루도 유효하지 않은 행이 남으므로 지운다
    exec(tx, "DELETE FROM policy.policy_party WHERE policy_id = $1 AND party_role = '04' AND valid_from >= common.fn_business_date() AND valid_to IS NULL", &[&policy.policy_id]).await?;
    exec(tx, "UPDATE policy.policy_party SET valid_to = common.fn_business_date() - 1 WHERE policy_id = $1 AND party_role = '04' AND valid_to IS NULL", &[&policy.policy_id]).await?;
    const SQL: &str = "INSERT INTO policy.policy_party (policy_id, customer_id, party_role, beneficiary_share_rate, beneficiary_order, relation_to_insured, valid_from) \
                       VALUES ($1, $2, '04', $3::int, 1, $4, common.fn_business_date())";
    if people.is_empty() {
        exec(tx, SQL, &[&policy.policy_id, &policy.holder_id, &100, &"06"]).await?;
    }
    for person in people {
        let known: Option<i64> = value_opt(
            tx,
            "SELECT c.customer_id FROM customer.customer_relation r JOIN customer.customer c ON c.customer_id = r.related_customer_id \
              WHERE r.customer_id IN ($1, $2) AND c.customer_name = $3 AND c.birth_date = $4 LIMIT 1",
            &[&policy.holder_id, &policy.insured_id, &person.name, &person.birth],
        )
        .await?;
        let id = match known {
            Some(id) => id,
            None => {
                create_customer(
                    tx,
                    &NewCustomer { name: &person.name, birth: person.birth, gender: None, job_code: None, marketing: false },
                )
                .await?
            }
        };
        exec(tx, SQL, &[&policy.policy_id, &id, &person.share, &person.relation]).await?;
    }
    let after: Vec<(String, f64)> = if people.is_empty() {
        vec![("법정상속인".into(), 100.0)]
    } else {
        people.iter().map(|p| (p.name.clone(), f64::from(p.share))).collect()
    };
    let change = Change { kind: "02", before: describe(&before), after: describe(&after), channel: "03" };
    let change_id = record_change(tx, policy.policy_id, &change).await?;
    sign(tx, policy.holder_id, "05", ("POLICY_CHANGE", change_id), &describe(&after).to_string(), ip).await?;
    Ok(())
}

// ---------------------------------------------------------------------------
// 약관대출
// ---------------------------------------------------------------------------

row_struct! {
    pub struct Loan {
        pub loan_id: i64,
        pub loan_no: String,
        pub policy_id: i64,
        pub loan_date: NaiveDate,
        pub loan_amount: i64,
        pub balance: i64,
        pub interest: i64,
        pub rate: f64,
        pub status: String,
        pub status_name: String,
        pub repaid_date: Option<NaiveDate>,
    }
}

impl Loan {
    pub fn is_open(&self) -> bool {
        matches!(self.status.as_str(), "01" | "03")
    }
    pub fn total(&self) -> i64 {
        self.balance + self.interest
    }
}

/// 이자는 마지막으로 이자를 계산한 날부터 오늘까지 하루 단위로 붙는다
pub async fn loans(c: &impl GenericClient, policy_id: i64) -> Result<Vec<Loan>> {
    all(
        c,
        "SELECT loan_id, loan_no, policy_id, loan_date, loan_amount::bigint AS loan_amount, outstanding_balance::bigint AS balance, \
                (CASE WHEN loan_status IN ('01','03') THEN round(accrued_interest + outstanding_balance * interest_rate / 100 * GREATEST(0, common.fn_business_date() - COALESCE(last_interest_date, loan_date)) / 365) ELSE 0 END)::bigint AS interest, \
                interest_rate::float8 AS rate, loan_status AS status, COALESCE(common.fn_code_name('LOAN_STATUS', loan_status), '') AS status_name, repaid_date \
           FROM policy.policy_loan WHERE policy_id = $1 ORDER BY loan_id DESC",
        &[&policy_id],
    )
    .await
}

row_struct! {
    pub struct LoanTerms {
        pub limit: i64,
        pub rate: f64,
    }
}

/// 새로 빌릴 수 있는 금액과 이율. 만 원 단위로 내린다
pub async fn loan_terms(c: &impl GenericClient, policy: &Policy) -> Result<LoanTerms> {
    let owed: i64 = loans(c, policy.policy_id).await?.iter().filter(|l| l.is_open()).map(Loan::total).sum();
    one(
        c,
        "SELECT GREATEST(0, trunc($2::bigint * common.fn_param('LOAN_LIMIT_RATE') - $3::bigint, -4))::bigint AS limit, \
                (v.assumed_interest_rate * 100 + common.fn_param('LOAN_SPREAD_RATE'))::float8 AS rate \
           FROM policy.policy p JOIN product.product_version v USING (product_version_id) WHERE p.policy_id = $1",
        &[&policy.policy_id, &policy.cash_value, &owed],
    )
    .await
}

pub const MIN_LOAN: i64 = 100_000;

pub async fn borrow(tx: &Transaction<'_>, policy: &Policy, amount: i64, ip: &str) -> AppResult<()> {
    if !policy.in_force() {
        return rule("유지 중인 계약만 대출할 수 있습니다.");
    }
    let terms = loan_terms(tx, policy).await?;
    if amount < MIN_LOAN || amount % 10_000 != 0 {
        return rule("10만 원 이상, 만 원 단위로 입력해 주세요.");
    }
    if amount > terms.limit {
        return rule(format!("지금 빌릴 수 있는 금액은 {}까지입니다.", crate::view::korean_amount(terms.limit)));
    }
    let loan_id: i64 = value(
        tx,
        "INSERT INTO policy.policy_loan (loan_id, loan_no, policy_id, loan_date, loan_amount, interest_rate, outstanding_balance, accrued_interest, loan_status, last_interest_date) OVERRIDING SYSTEM VALUE \
         SELECT s.id, 'L' || to_char(common.fn_business_date(), 'YYYYMM') || lpad(s.id::text, 9, '0'), $1, common.fn_business_date(), $2::bigint, $3::float8, $2::bigint, 0, '01', common.fn_business_date() \
           FROM (SELECT nextval(pg_get_serial_sequence('policy.policy_loan', 'loan_id')) AS id) s RETURNING loan_id",
        &[&policy.policy_id, &amount, &terms.rate],
    )
    .await?;
    loan_transaction(tx, loan_id, policy.policy_id, "01", amount, amount).await?;
    let source = Source { system: "LOAN", kind: "LOAN_TXN", id: Some(loan_id) };
    billing::journal(tx, source, Some(policy.policy_id), policy.org_id, "약관대출 실행", &[("1310", amount, 0), ("1110", 0, amount)])
        .await?;
    sign(tx, policy.holder_id, "07", ("LOAN", loan_id), &format!("{}|{amount}|{}", policy.policy_no, terms.rate), ip).await?;
    let body = format!("{}을 등록 계좌로 보냈습니다. 이율은 연 {:.2}%입니다.", crate::view::korean_amount(amount), terms.rate);
    notify(tx, policy.holder_id, "04", "약관대출이 실행되었습니다", &body, &format!("/my/policies/{}", policy.policy_id)).await?;
    Ok(())
}

async fn loan_transaction(tx: &Transaction<'_>, loan_id: i64, policy_id: i64, kind: &str, amount: i64, balance: i64) -> Result<()> {
    exec(
        tx,
        "INSERT INTO policy.policy_loan_transaction (loan_id, policy_id, txn_at, txn_type, amount, balance_after, channel_code) \
         VALUES ($1, $2, common.fn_business_now() + CASE $3 WHEN '02' THEN interval '1 second' ELSE interval '0' END, $3, $4::bigint, $5::bigint, '03')",
        &[&loan_id, &policy_id, &kind, &amount, &balance],
    )
    .await?;
    Ok(())
}

/// 대출금을 갚는다. 이자를 먼저 채우고 나머지로 원금을 줄인다
pub async fn repay(
    tx: &Transaction<'_>,
    policy: &Policy,
    loan_id: i64,
    amount: i64,
    method: &Method,
    access: &str,
) -> AppResult<Result<(), &'static str>> {
    let Some(loan) = loans(tx, policy.policy_id).await?.into_iter().find(|l| l.loan_id == loan_id && l.is_open()) else {
        return rule("갚을 대출이 없습니다.");
    };
    if amount < 1 || amount > loan.total() {
        return rule(format!("갚을 금액은 {}까지 입력할 수 있습니다.", crate::view::comma(loan.total()) + "원"));
    }
    let charge =
        Charge { customer_id: policy.holder_id, policy_id: Some(policy.policy_id), application_id: None, purpose: "04", amount, access };
    if let Err(reason) = billing::charge(tx, &charge, method).await? {
        return Ok(Err(reason));
    }
    settle(tx, &loan, policy.org_id, amount, "약관대출 상환").await?;
    Ok(Ok(()))
}

/// 만기보험금이 나가는 날 남은 약관대출을 모두 갚은 것으로 처리한다. 갚은 원금과 이자의 합을 돌려준다
pub async fn settle_at_maturity(tx: &Transaction<'_>, policy_id: i64, org_id: i32) -> Result<i64> {
    let mut total = 0;
    for loan in loans(tx, policy_id).await?.iter().filter(|l| l.is_open()) {
        settle(tx, loan, org_id, loan.total(), "만기보험금으로 약관대출 상환").await?;
        total += loan.total();
    }
    Ok(total)
}

/// 받은 돈을 이자, 원금 순서로 채우고 전표를 남긴다
async fn settle(tx: &Transaction<'_>, loan: &Loan, org_id: i32, amount: i64, memo: &str) -> Result<()> {
    let interest = amount.min(loan.interest);
    let principal = amount - interest;
    let balance = loan.balance - principal;
    if interest > 0 {
        loan_transaction(tx, loan.loan_id, loan.policy_id, "03", interest, loan.balance).await?;
    }
    if principal > 0 {
        loan_transaction(tx, loan.loan_id, loan.policy_id, "02", principal, balance).await?;
    }
    exec(
        tx,
        "UPDATE policy.policy_loan SET outstanding_balance = $2::bigint, accrued_interest = $3::bigint, last_interest_date = common.fn_business_date(), \
                loan_status = CASE WHEN $2::bigint = 0 THEN '02' ELSE '01' END, repaid_date = CASE WHEN $2::bigint = 0 THEN common.fn_business_date() END WHERE loan_id = $1",
        &[&loan.loan_id, &balance, &(loan.interest - interest)],
    )
    .await?;
    let source = Source { system: "LOAN", kind: "LOAN_TXN", id: Some(loan.loan_id) };
    billing::journal(tx, source, Some(loan.policy_id), org_id, memo, &[("1110", amount, 0), ("4220", 0, interest), ("1310", 0, principal)])
        .await
}

// ---------------------------------------------------------------------------
// 청약철회와 해지
// ---------------------------------------------------------------------------

/// 청약철회를 할 수 있는 마지막 날. 증권을 받은 날부터 15일과 청약일부터 30일 중 먼저 오는 날
pub async fn cooling_off_until(c: &impl GenericClient, policy: &Policy) -> Result<Option<NaiveDate>> {
    if policy.status != "01" && policy.status != "02" {
        return Ok(None);
    }
    let until: NaiveDate = value(
        c,
        "SELECT LEAST($1::date + common.fn_param('COOLING_OFF_DAYS')::int, $2::date + common.fn_param('COOLING_OFF_MAX_DAYS')::int)",
        &[&policy.issue_date, &policy.application_date],
    )
    .await?;
    let today: NaiveDate = value(c, "SELECT common.fn_business_date()", &[]).await?;
    Ok((today <= until).then_some(until))
}

/// 환급금을 보낼 계좌. 카드로 내던 계약은 계좌가 없으므로 새로 받아야 한다
pub fn payout_account(account: Option<&Account>) -> Option<(String, String)> {
    let a = account.filter(|a| !a.is_card())?;
    Some((a.bank_code.clone()?, a.account_no_masked.clone()))
}

/// 청약을 철회하고 낸 보험료를 모두 돌려준다
pub async fn cool_off(tx: &Transaction<'_>, policy: &Policy, payout: &(String, String), ip: &str) -> AppResult<()> {
    if cooling_off_until(tx, policy).await?.is_none() {
        return rule("청약철회 기간이 지났습니다. 해지를 이용해 주세요.");
    }
    let claims: i64 =
        value(tx, "SELECT count(*) FROM claim.claim WHERE policy_id = $1 AND claim_status NOT IN ('06','08')", &[&policy.policy_id])
            .await?;
    if claims > 0 {
        return rule("보험금을 청구한 계약은 청약을 철회할 수 없습니다.");
    }
    if loans(tx, policy.policy_id).await?.iter().any(Loan::is_open) {
        return rule("약관대출이 남아 있습니다. 대출금을 모두 갚은 뒤에 철회해 주세요.");
    }
    set_reason(tx, "청약철회(보험료 전액 환급)").await?;
    // 철회한 계약의 보험료는 수납 자체를 되돌리므로 비용이 아니라 받아 둔 부채(2100)에서 뺀다
    let refund = policy.accumulated;
    let surrender_id: i64 = surrender_row(tx, policy, "03", (refund, 0, 0, refund), payout, "05").await?;
    exec(
        tx,
        "INSERT INTO billing.premium_refund (policy_id, refund_type, refund_amount, requested_at, paid_at, refund_status, bank_code, account_no_masked) \
         VALUES ($1, '02', $2::bigint, common.fn_business_now(), common.fn_business_now(), '02', $3, $4)",
        &[&policy.policy_id, &refund, &payout.0, &payout.1],
    )
    .await?;
    exec(
        tx,
        "UPDATE billing.premium_payment SET payment_status = '06' WHERE policy_id = $1 AND payment_status = '01'",
        &[&policy.policy_id],
    )
    .await?;
    exec(tx, "DELETE FROM billing.premium_payment WHERE policy_id = $1 AND payment_status = '02'", &[&policy.policy_id]).await?;
    let source = Source { system: "BILLING", kind: "SURRENDER", id: Some(surrender_id) };
    billing::journal(tx, source, Some(policy.policy_id), policy.org_id, "청약철회 환급", &[("2100", refund, 0), ("1110", 0, refund)])
        .await?;
    close(tx, policy.policy_id, "07", "05").await?;
    sign(tx, policy.holder_id, "08", ("SURRENDER", surrender_id), &format!("청약철회|{}", policy.policy_no), ip).await?;
    let body = format!("낸 보험료 {}원을 등록 계좌로 돌려드렸습니다.", crate::view::comma(refund));
    notify(tx, policy.holder_id, "04", "청약을 철회했습니다", &body, &format!("/my/policies/{}", policy.policy_id)).await?;
    Ok(())
}

/// 해지할 때 받을 금액
pub struct SurrenderQuote {
    pub reserve: i64,
    pub charge: i64,
    pub value: i64,
    pub loan: i64,
    pub payout: i64,
}

pub async fn surrender_quote(c: &impl GenericClient, policy: &Policy) -> Result<SurrenderQuote> {
    let reserve: i64 = value(
        c,
        "SELECT round(p.accumulated_premium * COALESCE((SELECT f.reserve_rate FROM product.reserve_factor f WHERE f.product_version_id = p.product_version_id AND f.insurance_term = p.insurance_term AND f.payment_term = p.payment_term \
                AND f.policy_year = LEAST(40, extract(year FROM age(common.fn_business_date(), p.effective_date))::int + 1)), 0.6))::bigint FROM policy.policy p WHERE p.policy_id = $1",
        &[&policy.policy_id],
    )
    .await?;
    let loan: i64 = loans(c, policy.policy_id).await?.iter().filter(|l| l.is_open()).map(Loan::total).sum();
    let value = policy.cash_value;
    let offset = loan.min(value);
    Ok(SurrenderQuote { reserve: reserve.max(value), charge: (reserve - value).max(0), value, loan: offset, payout: value - offset })
}

pub async fn surrender(tx: &Transaction<'_>, policy: &Policy, reason: &str, payout: &(String, String), ip: &str) -> AppResult<i64> {
    if !policy.in_force() && !policy.is_lapsed() {
        return rule("이미 끝난 계약입니다.");
    }
    let quote = surrender_quote(tx, policy).await?;
    let lapsed = policy.is_lapsed();
    let kind = if lapsed { "02" } else { "01" };
    set_reason(tx, if lapsed { "실효 후 해지" } else { "고객 요청 해지" }).await?;
    let surrender_id = surrender_row(tx, policy, kind, (quote.reserve, quote.charge, quote.loan, quote.payout), payout, reason).await?;
    // 대출이 남아 있으면 환급금에서 원금과 이자를 먼저 뺀다. 환급금이 모자라면 이자부터 채운다
    let (mut left, mut principal_paid, mut interest_paid) = (quote.loan, 0, 0);
    for loan in loans(tx, policy.policy_id).await?.iter().filter(|l| l.is_open()) {
        let interest = left.min(loan.interest);
        let principal = (left - interest).min(loan.balance);
        left -= interest + principal;
        interest_paid += interest;
        principal_paid += principal;
        loan_transaction(tx, loan.loan_id, policy.policy_id, "05", interest + principal, loan.balance - principal).await?;
        exec(
            tx,
            "UPDATE policy.policy_loan SET outstanding_balance = $2::bigint, accrued_interest = 0, loan_status = '04', repaid_date = common.fn_business_date(), last_interest_date = common.fn_business_date() WHERE loan_id = $1",
            &[&loan.loan_id, &(loan.balance - principal)],
        )
        .await?;
    }
    let source = Source { system: "BILLING", kind: "SURRENDER", id: Some(surrender_id) };
    let lines =
        [("5510", quote.payout + quote.loan, 0), ("1310", 0, principal_paid), ("4220", 0, interest_paid), ("1110", 0, quote.payout)];
    billing::journal(tx, source, Some(policy.policy_id), policy.org_id, "해약환급금 지급", &lines).await?;
    close(tx, policy.policy_id, "04", if lapsed { "02" } else { "01" }).await?;
    sign(tx, policy.holder_id, "08", ("SURRENDER", surrender_id), &format!("해지|{}|{}", policy.policy_no, quote.payout), ip).await?;
    let body = format!("해약환급금 {}원을 등록 계좌로 보냈습니다.", crate::view::comma(quote.payout));
    notify(tx, policy.holder_id, "04", "계약을 해지했습니다", &body, &format!("/my/policies/{}", policy.policy_id)).await?;
    Ok(quote.payout)
}

/// `amounts` 는 (책임준비금, 해약공제, 대출상계, 실지급액)
async fn surrender_row(
    tx: &Transaction<'_>,
    policy: &Policy,
    kind: &str,
    amounts: (i64, i64, i64, i64),
    payout: &(String, String),
    reason: &str,
) -> Result<i64> {
    value(
        tx,
        "INSERT INTO policy.surrender (policy_id, surrender_date, surrender_type, reserve_amount, surrender_charge, loan_offset_amount, unpaid_premium_offset, paid_amount, paid_at, bank_code, account_no_masked, reason_code) \
         VALUES ($1, common.fn_business_date(), $2, $3::bigint, $4::bigint, $5::bigint, 0, $6::bigint, common.fn_business_now(), $7, $8, $9) RETURNING surrender_id",
        &[&policy.policy_id, &kind, &amounts.0, &amounts.1, &amounts.2, &amounts.3, &payout.0, &payout.1, &reason],
    )
    .await
}

/// 계약을 끝내고 담보·출재·납입계좌도 함께 닫는다. 상태이력은 트리거가 남긴다
pub async fn close(tx: &Transaction<'_>, policy_id: i64, status: &str, reason: &str) -> Result<()> {
    exec(
        tx,
        "UPDATE policy.policy SET policy_status = $2, termination_date = common.fn_business_date(), termination_reason_code = $3, cash_value = 0 WHERE policy_id = $1",
        &[&policy_id, &status, &reason],
    )
    .await?;
    let coverage = if status == "05" { "04" } else { "02" };
    exec(tx, "UPDATE policy.policy_coverage SET coverage_status = $2, coverage_end_date = common.fn_business_date() WHERE policy_id = $1 AND coverage_status = '01'", &[&policy_id, &coverage]).await?;
    exec(tx, "UPDATE reinsurance.cession SET cession_status = '02' WHERE policy_id = $1 AND cession_status = '01'", &[&policy_id]).await?;
    exec(
        tx,
        "UPDATE billing.payment_account SET is_active = false, valid_to = common.fn_business_date() WHERE policy_id = $1 AND is_active",
        &[&policy_id],
    )
    .await?;
    exec(
        tx,
        "UPDATE policy.reinstatement SET reinstatement_status = '03' WHERE policy_id = $1 AND reinstatement_status = '01'",
        &[&policy_id],
    )
    .await?;
    Ok(())
}

// ---------------------------------------------------------------------------
// 부활
// ---------------------------------------------------------------------------

row_struct! {
    /// 부활할 때 낼 금액
    pub struct Arrears {
        pub installments: i32,
        pub premium: i64,
        pub interest: i64,
        pub lapse_date: NaiveDate,
        pub days: i32,
        pub deadline: NaiveDate,
        pub needs_review: bool,
        /// 심사 중이거나 승인된 신청의 상태(01 신청, 02 승인, 03 거절)
        pub request_status: Option<String>,
    }
}

impl Arrears {
    pub fn total(&self) -> i64 {
        self.premium + self.interest
    }
    pub fn is_pending(&self) -> bool {
        self.request_status.as_deref() == Some("01")
    }
    pub fn is_approved(&self) -> bool {
        self.request_status.as_deref() == Some("02")
    }
}

/// 실효 전 미납분과 실효 뒤 밀린 회차. 납입기일이 지난 회차마다 연체이자를 붙인다
const ARREARS_CTE: &str = "WITH p AS (SELECT p.*, common.fn_business_date() AS today, CASE p.payment_frequency WHEN '02' THEN 3 WHEN '03' THEN 6 WHEN '04' THEN 12 ELSE 1 END AS step \
          FROM policy.policy p WHERE p.policy_id = $1), \
      billed AS (SELECT pp.installment_no, pp.due_date, pp.premium_amount FROM billing.premium_payment pp WHERE pp.policy_id = $1 AND pp.payment_status = '02'), \
      last AS (SELECT COALESCE(max(installment_no), 0) AS no FROM billing.premium_payment WHERE policy_id = $1), \
      missed AS (SELECT g.no AS installment_no, d.due AS due_date, p.premium_amount FROM p, last, generate_series(last.no + 1, last.no + 40) g(no) \
          CROSS JOIN LATERAL (SELECT (p.effective_date + make_interval(months => (g.no - 1) * p.step))::date AS due) d WHERE d.due <= p.today AND d.due < p.payment_end_date), \
      owed AS (SELECT * FROM billed UNION ALL SELECT * FROM missed)";

pub async fn arrears(c: &impl GenericClient, policy: &Policy) -> Result<Option<Arrears>> {
    if !policy.is_lapsed() {
        return Ok(None);
    }
    opt(
        c,
        &format!(
            "{ARREARS_CTE} SELECT (SELECT count(*) FROM owed)::int AS installments, (SELECT COALESCE(sum(premium_amount), 0) FROM owed)::bigint AS premium, \
                    (SELECT COALESCE(sum(round(o.premium_amount * common.fn_param('OVERDUE_RATE') / 100 * (p.today - o.due_date) / 365)), 0) FROM owed o)::bigint AS interest, \
                    p.lapse_date, (p.today - p.lapse_date)::int AS days, (p.lapse_date + make_interval(years => common.fn_param('REINSTATE_YEARS')::int))::date AS deadline, \
                    p.today - p.lapse_date > common.fn_param('REINSTATE_UW_DAYS') AS needs_review, \
                    (SELECT r.reinstatement_status FROM policy.reinstatement r WHERE r.policy_id = p.policy_id AND r.lapse_date = p.lapse_date ORDER BY r.reinstatement_id DESC LIMIT 1) AS request_status \
               FROM p WHERE p.lapse_date IS NOT NULL"
        ),
        &[&policy.policy_id],
    )
    .await
}

/// 심사가 필요한 부활을 신청한다
pub async fn request_reinstatement(tx: &Transaction<'_>, policy: &Policy, arrears: &Arrears, detail: &str) -> Result<()> {
    exec(
        tx,
        "INSERT INTO policy.reinstatement (policy_id, lapse_date, reinstatement_date, overdue_premium, overdue_interest, uw_required_yn, reinstatement_status) \
         VALUES ($1, $2, common.fn_business_date(), $3::bigint, $4::bigint, 'Y', '01')",
        &[&policy.policy_id, &arrears.lapse_date, &arrears.premium, &arrears.interest],
    )
    .await?;
    exec(
        tx,
        "INSERT INTO policy.policy_change (policy_id, change_type, requested_at, change_status, request_channel, before_value, after_value) \
         VALUES ($1, '07', common.fn_business_now(), '01', '03', $2, $3)",
        &[&policy.policy_id, &json!({"policy_status": "03", "lapse_date": arrears.lapse_date}), &json!({"policy_status": "01", "disclosure": detail})],
    )
    .await?;
    Ok(())
}

/// 밀린 보험료와 이자를 받고 계약을 되살린다
pub async fn reinstate(tx: &Transaction<'_>, policy: &Policy, method: &Method, access: &str) -> AppResult<Result<(), &'static str>> {
    let Some(due) = arrears(tx, policy).await? else { return rule("실효된 계약만 되살릴 수 있습니다.") };
    let charge = Charge {
        customer_id: policy.holder_id,
        policy_id: Some(policy.policy_id),
        application_id: None,
        purpose: "03",
        amount: due.total(),
        access,
    };
    if let Err(reason) = billing::charge(tx, &charge, method).await? {
        return Ok(Err(reason));
    }
    exec(
        tx,
        &format!(
            "{ARREARS_CTE} INSERT INTO billing.premium_payment (policy_id, installment_no, due_date, premium_amount, paid_amount, payment_status, payment_method) \
             SELECT $1, m.installment_no, m.due_date, m.premium_amount, 0, '02', $2 FROM missed m"
        ),
        &[&policy.policy_id, &method.code],
    )
    .await?;
    let today: NaiveDate = value(tx, "SELECT common.fn_business_date()", &[]).await?;
    billing::collect(tx, policy.policy_id, today, method).await?;
    let updated = exec(
        tx,
        "UPDATE policy.reinstatement SET reinstatement_status = '02', reinstatement_date = common.fn_business_date(), overdue_premium = $3::bigint, overdue_interest = $4::bigint \
          WHERE policy_id = $1 AND lapse_date = $2 AND reinstatement_status IN ('01','02')",
        &[&policy.policy_id, &due.lapse_date, &due.premium, &due.interest],
    )
    .await?;
    if updated == 0 {
        exec(
            tx,
            "INSERT INTO policy.reinstatement (policy_id, lapse_date, reinstatement_date, overdue_premium, overdue_interest, uw_required_yn, reinstatement_status) \
             VALUES ($1, $2, common.fn_business_date(), $3::bigint, $4::bigint, $5::text, '02')",
            &[&policy.policy_id, &due.lapse_date, &due.premium, &due.interest, &if due.needs_review { "Y" } else { "N" }],
        )
        .await?;
    }
    set_reason(tx, "부활(연체보험료 납입)").await?;
    exec(
        tx,
        "UPDATE policy.policy SET policy_status = '01', reinstatement_count = reinstatement_count + 1 WHERE policy_id = $1",
        &[&policy.policy_id],
    )
    .await?;
    exec(tx, "UPDATE reinsurance.cession SET cession_status = '01' WHERE policy_id = $1", &[&policy.policy_id]).await?;
    let closed = exec(
        tx,
        "UPDATE policy.policy_change SET change_status = '02', effective_date = common.fn_business_date(), completed_at = common.fn_business_now() WHERE policy_id = $1 AND change_type = '07' AND change_status = '01'",
        &[&policy.policy_id],
    )
    .await?;
    if closed == 0 {
        let change = Change {
            kind: "07",
            before: json!({"policy_status": "03", "lapse_date": due.lapse_date}),
            after: json!({"policy_status": "01", "overdue_premium": due.premium, "overdue_interest": due.interest}),
            channel: "03",
        };
        record_change(tx, policy.policy_id, &change).await?;
    }
    let source = Source { system: "BILLING", kind: "DAILY_COLLECTION", id: None };
    let lines = [("1110", due.total(), 0), ("2100", 0, due.premium), ("4210", 0, due.interest)];
    billing::journal(tx, source, Some(policy.policy_id), policy.org_id, "부활 연체보험료 수납", &lines).await?;
    let body = format!("{} 계약의 보장이 오늘부터 다시 시작됐습니다.", policy.product_name);
    notify(tx, policy.holder_id, "04", "계약을 되살렸습니다", &body, &format!("/my/policies/{}", policy.policy_id)).await?;
    Ok(Ok(()))
}

// ---------------------------------------------------------------------------
// 증명서
// ---------------------------------------------------------------------------

row_struct! {
    pub struct Certificate {
        pub certificate_id: i64,
        pub certificate_no: String,
        pub policy_id: i64,
        pub customer_id: i64,
        pub certificate_type: String,
        pub type_name: String,
        pub target_year: Option<i16>,
        pub issued_at: DateTime<Utc>,
    }
}

const CERTIFICATE_SQL: &str = "SELECT certificate_id, certificate_no, policy_id, customer_id, certificate_type, COALESCE(common.fn_code_name('CERTIFICATE_TYPE', certificate_type), '') AS type_name, \
        target_year, issued_at FROM policy.certificate_issue";

pub async fn certificates(c: &impl GenericClient, policy_id: i64) -> Result<Vec<Certificate>> {
    all(c, &format!("{CERTIFICATE_SQL} WHERE policy_id = $1 ORDER BY issued_at DESC, certificate_id DESC LIMIT 10"), &[&policy_id]).await
}

pub async fn certificate(c: &impl GenericClient, certificate_id: i64, customer_id: i64) -> Result<Option<Certificate>> {
    opt(c, &format!("{CERTIFICATE_SQL} WHERE certificate_id = $1 AND customer_id = $2"), &[&certificate_id, &customer_id]).await
}

pub async fn issue_certificate(c: &impl GenericClient, policy: &Policy, kind: &str, year: Option<i16>) -> Result<i64> {
    value(
        c,
        "INSERT INTO policy.certificate_issue (certificate_id, certificate_no, policy_id, customer_id, certificate_type, target_year, issue_channel, issued_at) OVERRIDING SYSTEM VALUE \
         SELECT s.id, 'D' || to_char(common.fn_business_date(), 'YYYYMM') || lpad(s.id::text, 9, '0'), $1, $2, $3, $4, '03', common.fn_business_now() \
           FROM (SELECT nextval(pg_get_serial_sequence('policy.certificate_issue', 'certificate_id')) AS id) s RETURNING certificate_id",
        &[&policy.policy_id, &policy.holder_id, &kind, &year],
    )
    .await
}

row_struct! {
    pub struct YearPayment {
        pub month: i32,
        pub amount: i64,
        pub count: i64,
    }
}

/// 연말정산용 납입 내역: 그 해에 낸 보험료를 달마다 더한 금액
pub async fn paid_in_year(c: &impl GenericClient, policy_id: i64, year: i16) -> Result<Vec<YearPayment>> {
    all(
        c,
        "SELECT extract(month FROM paid_at AT TIME ZONE 'Asia/Seoul')::int AS month, sum(paid_amount)::bigint AS amount, count(*) AS count FROM billing.premium_payment \
          WHERE policy_id = $1 AND payment_status IN ('01','03') AND extract(year FROM paid_at AT TIME ZONE 'Asia/Seoul') = $2::smallint GROUP BY 1 ORDER BY 1",
        &[&policy_id, &year],
    )
    .await
}
