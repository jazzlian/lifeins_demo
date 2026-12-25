//! 돈의 이동: 온라인 결제, 보험료 수납, 전표

use anyhow::{Result, ensure};
use chrono::NaiveDate;
use deadpool_postgres::{GenericClient, Transaction};

use crate::auth::document_hash;
use crate::db::{all, exec, one, value};
use crate::error::{AppResult, rule};
use crate::row_struct;

/// 전표가 어느 업무에서 나왔는지
pub struct Source<'a> {
    pub system: &'a str,
    pub kind: &'a str,
    pub id: Option<i64>,
}

/// 전표를 남긴다. 줄마다 (계정, 차변, 대변)이고 합계가 맞지 않으면 거래 전체를 되돌린다
pub async fn journal(
    tx: &Transaction<'_>,
    source: Source<'_>,
    policy_id: Option<i64>,
    org_id: i32,
    text: &str,
    lines: &[(&str, i64, i64)],
) -> Result<()> {
    let (debit, credit) = lines.iter().fold((0, 0), |sum, l| (sum.0 + l.1, sum.1 + l.2));
    ensure!(debit == credit, "차변 {debit} ≠ 대변 {credit}: {text}");
    let accounts: Vec<&str> = lines.iter().map(|l| l.0).collect();
    let debits: Vec<i64> = lines.iter().map(|l| l.1).collect();
    let credits: Vec<i64> = lines.iter().map(|l| l.2).collect();
    exec(
        tx,
        "WITH n AS MATERIALIZED (SELECT 'W' || to_char(common.fn_business_date(), 'YYMMDD') || lpad(nextval('accounting.journal_entry_journal_id_seq')::text, 12, '0') AS no) \
         INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, \
                source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at) \
         SELECT common.fn_business_date(), n.no, l.ord, l.account, l.debit, l.credit, $4, $5, $6, $7, $8, $9, 'Y', now() \
           FROM n, unnest($1::text[], $2::bigint[], $3::bigint[]) WITH ORDINALITY AS l(account, debit, credit, ord) WHERE l.debit + l.credit > 0",
        &[&accounts, &debits, &credits, &source.system, &source.kind, &source.id, &policy_id, &org_id, &text],
    )
    .await?;
    Ok(())
}

/// 결제수단. 계좌번호와 카드번호는 가린 값만 다룬다
#[derive(Clone, Debug)]
pub struct Method {
    /// PAYMENT_METHOD 코드: 01 자동이체, 02 신용카드
    pub code: &'static str,
    pub institution: String,
    pub masked: String,
    pub hash: String,
    /// 체험용: 실패하는 경우도 볼 수 있게 정해 둔 번호
    pub fails: bool,
}

fn random_digits<const N: usize>() -> String {
    let mut raw = [0u8; N];
    // 난수를 못 얻어도 화면에 보일 가짜 번호일 뿐이므로 0 으로 둔다
    let _ = getrandom::fill(&mut raw);
    raw.iter().map(|b| char::from(b'0' + b % 10)).collect()
}

/// 가입 화면에 미리 채워 두는 가짜 계좌번호
pub fn sample_account() -> String {
    let d = random_digits::<12>();
    // 끝 네 자리 0000 은 실패 체험용이므로 피한다
    let tail = if &d[8..] == "0000" { "0001" } else { &d[8..] };
    format!("{}-{}-{}{tail}", &d[..3], &d[3..5], &d[5..8])
}

impl Method {
    /// 화면에서 받은 값으로 만든다. `kind` 는 01 자동이체, 02 신용카드
    pub fn from_form(kind: &str, bank: &str, account: &str, card: &str, codes: &super::codes::Codes) -> AppResult<Self> {
        if kind == "02" {
            if codes.attr("BANK_CODE", card) != Some("CARD") {
                return rule("카드사를 골라 주세요.");
            }
            // 카드번호는 받지 않는다. 실제 서비스라면 결제대행사가 돌려준 가린 번호를 저장한다
            let masked = format!("{}-****-****-{}", random_digits::<4>(), random_digits::<4>());
            return Ok(Method { code: "02", institution: card.into(), hash: document_hash(&masked), masked, fails: false });
        }
        if codes.attr("BANK_CODE", bank) != Some("BANK") {
            return rule("은행을 골라 주세요.");
        }
        let digits: String = account.chars().filter(char::is_ascii_digit).collect();
        if !(10..=14).contains(&digits.len()) {
            return rule("계좌번호는 숫자 10~14자리로 입력해 주세요.");
        }
        let masked = format!("{}-{}-****{}", &digits[..3], &digits[3..5], &digits[digits.len() - 3..]);
        Ok(Method {
            code: "01",
            institution: bank.into(),
            masked,
            hash: document_hash(&format!("ACCT-{digits}")),
            fails: digits.ends_with("0000"),
        })
    }
}

row_struct! {
    /// 계약에 등록된 납입수단
    pub struct Account {
        pub account_id: i64,
        pub payment_method: String,
        pub method_name: String,
        pub bank_code: Option<String>,
        pub bank_name: Option<String>,
        pub account_no_masked: String,
        pub holder_name: Option<String>,
        pub transfer_day: Option<i16>,
        pub valid_from: NaiveDate,
    }
}

impl Account {
    pub fn is_card(&self) -> bool {
        self.payment_method == "02"
    }
    pub fn text(&self) -> String {
        format!("{} {}", self.bank_name.as_deref().unwrap_or(&self.method_name), self.account_no_masked)
    }
}

pub async fn active_account(c: &impl GenericClient, policy_id: i64) -> Result<Option<Account>> {
    crate::db::opt(
        c,
        "SELECT account_id, payment_method, COALESCE(common.fn_code_name('PAYMENT_METHOD', payment_method), '') AS method_name, bank_code, bank_name, \
                account_no_masked, holder_name, transfer_day, valid_from \
           FROM billing.payment_account WHERE policy_id = $1 AND is_active ORDER BY valid_from DESC, account_id DESC LIMIT 1",
        &[&policy_id],
    )
    .await
}

/// 납입수단을 등록한다. 쓰던 것이 있으면 어제까지로 닫는다
pub async fn register_account(tx: &Transaction<'_>, policy_id: i64, customer_id: i64, method: &Method, transfer_day: i16) -> Result<()> {
    exec(
        tx,
        "UPDATE billing.payment_account SET is_active = false, valid_to = GREATEST(valid_from, common.fn_business_date() - 1) WHERE policy_id = $1 AND is_active",
        &[&policy_id],
    )
    .await?;
    exec(
        tx,
        "INSERT INTO billing.payment_account (policy_id, customer_id, payment_method, bank_code, bank_name, account_no_masked, account_no_hash, holder_name, transfer_day, is_active, valid_from) \
         SELECT $1, c.customer_id, $3, $4::text, common.fn_code_name('BANK_CODE', $4::text), $5, $6, left(c.customer_name, 50), $7, true, common.fn_business_date() \
           FROM customer.customer c WHERE c.customer_id = $2",
        &[&policy_id, &customer_id, &method.code, &method.institution, &method.masked, &method.hash, &transfer_day],
    )
    .await?;
    Ok(())
}

pub struct Charge<'a> {
    pub customer_id: i64,
    pub policy_id: Option<i64>,
    pub application_id: Option<i64>,
    /// PAYMENT_PURPOSE: 01 초회, 02 계속, 03 부활, 04 대출상환
    pub purpose: &'a str,
    pub amount: i64,
    pub access: &'a str,
}

/// 결제를 요청하고 결과를 남긴다. 실패하면 이유를 돌려준다. 실패 기록도 남아야 하므로 부르는 쪽에서 커밋한다
pub async fn charge(tx: &Transaction<'_>, request: &Charge<'_>, method: &Method) -> Result<Result<i64, &'static str>> {
    let kind = if method.code == "02" { "02" } else { "01" };
    let message = if method.fails { "출금계좌 잔액 부족" } else { "정상 승인" };
    let approval = (!method.fails).then(random_digits::<8>);
    let id: i64 = value(
        tx,
        "INSERT INTO billing.payment_transaction (payment_txn_id, txn_no, customer_id, policy_id, application_id, payment_purpose, payment_method, bank_code, \
                account_no_masked, amount, txn_status, approval_no, result_message, access_channel, requested_at, approved_at) OVERRIDING SYSTEM VALUE \
         SELECT s.id, 'T' || to_char(common.fn_business_date(), 'YYYYMMDD') || lpad(s.id::text, 10, '0'), $1, $2, $3, $4, $5, $6, $7, $8::bigint, \
                CASE WHEN $9::text IS NULL THEN '02' ELSE '01' END, $9, $10, $11, common.fn_business_now(), CASE WHEN $9::text IS NOT NULL THEN common.fn_business_now() END \
           FROM (SELECT nextval(pg_get_serial_sequence('billing.payment_transaction', 'payment_txn_id')) AS id) s RETURNING payment_txn_id",
        &[
            &request.customer_id,
            &request.policy_id,
            &request.application_id,
            &request.purpose,
            &kind,
            &method.institution,
            &method.masked,
            &request.amount,
            &approval,
            &message,
            &request.access,
        ],
    )
    .await?;
    Ok(if method.fails { Err(message) } else { Ok(id) })
}

/// 등록된 납입수단으로 결제할 때 쓴다
pub fn saved_method(account: &Account) -> Method {
    Method {
        code: if account.is_card() { "02" } else { "01" },
        institution: account.bank_code.clone().unwrap_or_default(),
        masked: account.account_no_masked.clone(),
        hash: String::new(),
        fails: false,
    }
}

row_struct! {
    pub struct Unpaid {
        pub installment_no: i32,
        pub due_date: NaiveDate,
        pub amount: i64,
    }
}

pub async fn unpaid(c: &impl GenericClient, policy_id: i64) -> Result<Vec<Unpaid>> {
    all(
        c,
        "SELECT installment_no, due_date, premium_amount::bigint AS amount FROM billing.premium_payment \
          WHERE policy_id = $1 AND payment_status = '02' AND due_date <= common.fn_business_date() ORDER BY due_date",
        &[&policy_id],
    )
    .await
}

row_struct! {
    pub struct Collected {
        pub count: i32,
        pub amount: i64,
    }
}

/// 미납 회차를 `until` 납입기일까지 수납 처리하고, 계약의 납입누계를 맞춘다. 전표는 부르는 쪽에서 남긴다
pub async fn collect(tx: &Transaction<'_>, policy_id: i64, until: NaiveDate, method: &Method) -> Result<Collected> {
    let got: Collected = one(
        tx,
        "WITH paid AS (UPDATE billing.premium_payment SET payment_status = '01', paid_amount = premium_amount, paid_at = common.fn_business_now(), \
                payment_method = $3, bank_code = $4, arrears_days = LEAST(32767, common.fn_business_date() - due_date), \
                receipt_no = 'R' || to_char(common.fn_business_date(), 'YYYYMMDD') || lpad(policy_id::text, 10, '0') || lpad(installment_no::text, 3, '0') \
              WHERE policy_id = $1 AND payment_status = '02' AND due_date <= $2 RETURNING premium_amount) \
         SELECT count(*)::int AS count, COALESCE(sum(premium_amount), 0)::bigint AS amount FROM paid",
        &[&policy_id, &until, &method.code, &method.institution],
    )
    .await?;
    exec(
        tx,
        "UPDATE policy.policy SET paid_installments = paid_installments + $2, accumulated_premium = accumulated_premium + $3::bigint, updated_at = now() WHERE policy_id = $1",
        &[&policy_id, &got.count, &got.amount],
    )
    .await?;
    refresh_cash_value(tx, policy_id).await?;
    Ok(got)
}

/// 납입누계가 바뀌면 해약환급금도 다시 계산해 둔다
pub async fn refresh_cash_value(tx: &Transaction<'_>, policy_id: i64) -> Result<()> {
    exec(tx, "UPDATE policy.policy SET cash_value = policy.fn_estimate_surrender_value(policy_id) WHERE policy_id = $1", &[&policy_id])
        .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sample_accounts_never_trigger_the_failure_demo() {
        for _ in 0..200 {
            let a = sample_account();
            assert_eq!(a.chars().filter(char::is_ascii_digit).count(), 12, "{a}");
            assert!(!a.ends_with("0000"));
        }
    }
}
