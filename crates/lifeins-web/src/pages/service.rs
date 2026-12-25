//! 계약관리: 보험료 내기, 계좌·수익자 바꾸기, 약관대출, 철회·해지, 되살리기, 증명서

use askama::Template;
use axum::extract::{Path, Query, State};
use axum::response::{IntoResponse, Redirect};
use axum::{Form, Router, routing};
use chrono::{Datelike, NaiveDate};
use deadpool_postgres::Transaction;
use serde_json::json;

use super::apply::read_people;
use super::my::transfer_days;
use super::paper::Paper;
use crate::AppState;
use crate::auth::{Access, ClientIp};
use crate::db::{SELF_SERVICE, begin, exec};
use crate::domain::billing::{self, Account, Charge, Method, Source, Unpaid, active_account, sample_account, saved_method};
use crate::domain::codes::Codes;
use crate::domain::notify;
use crate::domain::policy::{
    self, Arrears, Certificate, Change, CoverageRow, Loan, LoanTerms, PartyRow, Policy, SurrenderQuote, YearPayment,
};
use crate::domain::pricing::Params;
use crate::domain::underwriting::Question;
use crate::error::{AppError, AppResult, rule};
use crate::view::{Member, Opt, Ui, comma, filters, options, render, render_invalid};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/my/policies/{id}/pay", routing::get(pay_form).post(pay))
        .route("/my/policies/{id}/account", routing::get(account_form).post(save_account))
        .route("/my/policies/{id}/beneficiary", routing::get(beneficiary_form).post(save_beneficiary))
        .route("/my/policies/{id}/loan", routing::get(loan_form).post(borrow))
        .route("/my/policies/{id}/loan/{loan_id}", routing::post(repay))
        .route("/my/policies/{id}/cancel", routing::get(cancel_form).post(cancel))
        .route("/my/policies/{id}/reinstate", routing::get(reinstate_form).post(reinstate))
        .route("/my/policies/{id}/certificates", routing::get(certificate_form).post(issue_certificate))
        .route("/my/certificates/{id}", routing::get(certificate))
}

fn text<'a>(params: &'a Params, key: &str) -> &'a str {
    params.get(key).map_or("", |v| v.trim())
}

async fn mine(state: &AppState, m: &Member, id: i64) -> AppResult<Policy> {
    let c = state.pool.get().await?;
    policy::owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)
}

/// 거래를 시작하면서 계약을 잠그고 본인 계약인지 다시 확인한다
async fn locked(tx: &Transaction<'_>, m: &Member, id: i64) -> AppResult<Policy> {
    policy::lock_owned(tx, id, m.me.customer_id).await?.ok_or(AppError::NotFound)
}

fn go(path: String) -> AppResult {
    Ok(Redirect::to(&path).into_response())
}

const DECLINED: &str = "다른 계좌로 다시 시도해 주세요.";

/// 돈을 내거나 받을 계좌를 고르는 칸
struct AccountPicker {
    /// 등록된 계좌 설명. 없으면 새 계좌를 입력해야 한다
    saved: Option<String>,
    other: bool,
    banks: Vec<Opt>,
    number: String,
}

impl AccountPicker {
    /// `bank_only` 는 카드로 할 수 없는 일(돈을 받는 계좌)
    fn new(codes: &Codes, account: Option<&Account>, params: &Params, bank_only: bool) -> Self {
        let saved = account.filter(|a| !bank_only || !a.is_card()).map(Account::text);
        let mut banks = codes.institutions("BANK", text(params, "bank"));
        let blank = !banks.iter().any(|b| b.selected);
        banks.insert(0, Opt { value: String::new(), label: "은행 고르기".into(), selected: blank });
        AccountPicker {
            other: saved.is_none() || text(params, "source") == "other",
            number: if text(params, "account").is_empty() { sample_account() } else { text(params, "account").into() },
            saved,
            banks,
        }
    }
}

/// 보험료나 대출금을 낼 수단
fn paying_method(codes: &Codes, account: Option<&Account>, params: &Params) -> AppResult<Method> {
    match account {
        Some(a) if text(params, "source") != "other" => Ok(saved_method(a)),
        _ => Method::from_form("01", text(params, "bank"), text(params, "account"), "", codes),
    }
}

/// 돈을 받을 계좌
pub fn payout(codes: &Codes, account: Option<&Account>, params: &Params) -> AppResult<(String, String)> {
    match policy::payout_account(account) {
        Some(saved) if text(params, "source") != "other" => Ok(saved),
        _ => {
            let m = Method::from_form("01", text(params, "bank"), text(params, "account"), "", codes)?;
            Ok((m.institution, m.masked))
        }
    }
}

// ---------------------------------------------------------------------------
// 밀린 보험료 내기
// ---------------------------------------------------------------------------

#[derive(Template)]
#[template(path = "my/pay.html")]
struct PayPage {
    ui: Ui,
    policy: Policy,
    unpaid: Vec<Unpaid>,
    counts: Vec<Opt>,
    picker: AccountPicker,
    error: Option<String>,
}

async fn pay_page(state: &AppState, m: Member, id: i64, params: &Params, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let policy = policy::owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    let unpaid = billing::unpaid(&c, id).await?;
    let account = active_account(&c, id).await?;
    let mut sum = 0;
    let mut counts = Vec::new();
    for (i, u) in unpaid.iter().enumerate() {
        sum += u.amount;
        counts.push((u.due_date.to_string(), format!("{}회분 {}원", i + 1, comma(sum))));
    }
    counts.reverse();
    let chosen = text(params, "until").to_string();
    let first = if chosen.is_empty() { counts.first().map(|c| c.0.clone()).unwrap_or_default() } else { chosen };
    let page = PayPage {
        counts: options(counts, &first),
        picker: AccountPicker::new(&state.codes, account.as_ref(), params, false),
        policy,
        unpaid,
        error,
        ui: m.ui.titled("보험료 내기"),
    };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn pay_form(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    pay_page(&state, m, id, &Params::new(), None).await
}

async fn pay(
    State(state): State<AppState>,
    m: Member,
    Access(access): Access,
    Path(id): Path<i64>,
    Form(params): Form<Params>,
) -> AppResult {
    match try_pay(&state, &m, id, access, &params).await {
        Ok(()) => go(format!("/my/policies/{id}?done=paid")),
        Err(AppError::Rule(e)) => pay_page(&state, m, id, &params, Some(e)).await,
        Err(e) => Err(e),
    }
}

async fn try_pay(state: &AppState, m: &Member, id: i64, access: &str, params: &Params) -> AppResult<()> {
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    let p = locked(&tx, m, id).await?;
    let Ok(until) = text(params, "until").parse::<NaiveDate>() else { return rule("낼 회차를 골라 주세요.") };
    if p.status != "01" {
        return rule("유지 중인 계약만 보험료를 낼 수 있습니다. 보장이 멈춘 계약은 되살리기를 이용해 주세요.");
    }
    let due: Vec<Unpaid> = billing::unpaid(&tx, id).await?.into_iter().filter(|u| u.due_date <= until).collect();
    let amount: i64 = due.iter().map(|u| u.amount).sum();
    if amount == 0 {
        return rule("밀린 보험료가 없습니다.");
    }
    let method = paying_method(&state.codes, active_account(&tx, id).await?.as_ref(), params)?;
    let charge = Charge { customer_id: p.holder_id, policy_id: Some(id), application_id: None, purpose: "02", amount, access };
    if let Err(reason) = billing::charge(&tx, &charge, &method).await? {
        tx.commit().await?;
        return rule(format!("결제하지 못했습니다: {reason}. {DECLINED}"));
    }
    let got = billing::collect(&tx, id, until, &method).await?;
    let source = Source { system: "BILLING", kind: "DAILY_COLLECTION", id: None };
    billing::journal(&tx, source, Some(id), p.org_id, "온라인 계속보험료 수납", &[("1110", got.amount, 0), ("2100", 0, got.amount)])
        .await?;
    let body = format!("{} 보험료 {}회분 {}원을 받았습니다.", p.product_name, got.count, comma(got.amount));
    notify(&tx, p.holder_id, "02", "보험료가 납입되었습니다", &body, &format!("/my/policies/{id}")).await?;
    tx.commit().await?;
    Ok(())
}

// ---------------------------------------------------------------------------
// 납입 계좌와 이체일
// ---------------------------------------------------------------------------

#[derive(Template)]
#[template(path = "my/account.html")]
struct AccountPage {
    ui: Ui,
    policy: Policy,
    current: Option<Account>,
    is_card: bool,
    banks: Vec<Opt>,
    cards: Vec<Opt>,
    number: String,
    days: Vec<Opt>,
    error: Option<String>,
}

async fn account_page(state: &AppState, m: Member, id: i64, params: &Params, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let policy = policy::owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    let current = active_account(&c, id).await?;
    let day = current.as_ref().and_then(|a| a.transfer_day).unwrap_or(25).to_string();
    let blank = |mut list: Vec<Opt>, label: &str| {
        let none = !list.iter().any(|o| o.selected);
        list.insert(0, Opt { value: String::new(), label: label.into(), selected: none });
        list
    };
    let page = AccountPage {
        is_card: if params.is_empty() { current.as_ref().is_some_and(Account::is_card) } else { text(params, "method") == "02" },
        banks: blank(state.codes.institutions("BANK", text(params, "bank")), "은행 고르기"),
        cards: blank(state.codes.institutions("CARD", text(params, "card")), "카드사 고르기"),
        number: if text(params, "account").is_empty() { sample_account() } else { text(params, "account").into() },
        days: transfer_days(if params.is_empty() { &day } else { text(params, "day") }),
        ui: m.ui.titled("납입 계좌 바꾸기"),
        policy,
        current,
        error,
    };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn account_form(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    account_page(&state, m, id, &Params::new(), None).await
}

async fn save_account(State(state): State<AppState>, m: Member, Path(id): Path<i64>, Form(params): Form<Params>) -> AppResult {
    match try_save_account(&state, &m, id, &params).await {
        Ok(()) => go(format!("/my/policies/{id}?done=account")),
        Err(AppError::Rule(e)) => account_page(&state, m, id, &params, Some(e)).await,
        Err(e) => Err(e),
    }
}

async fn try_save_account(state: &AppState, m: &Member, id: i64, params: &Params) -> AppResult<()> {
    let method =
        Method::from_form(text(params, "method"), text(params, "bank"), text(params, "account"), text(params, "card"), &state.codes)?;
    let Some(day) = text(params, "day").parse::<i16>().ok().filter(|d| matches!(d, 5 | 10 | 15 | 20 | 25)) else {
        return rule("이체일을 골라 주세요.");
    };
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    let p = locked(&tx, m, id).await?;
    if p.status != "01" {
        return rule("보험료를 내고 있는 계약만 계좌를 바꿀 수 있습니다.");
    }
    if method.code == "02" && p.is_savings() {
        return rule("저축성보험은 계좌이체로만 낼 수 있습니다.");
    }
    let before = active_account(&tx, id).await?;
    billing::register_account(&tx, id, p.holder_id, &method, day).await?;
    exec(&tx, "UPDATE policy.policy SET payment_method = $2, updated_at = now() WHERE policy_id = $1", &[&id, &method.code]).await?;
    exec(
        &tx,
        "UPDATE billing.premium_payment SET payment_method = $2, bank_code = $3 WHERE policy_id = $1 AND payment_status = '02'",
        &[&id, &method.code, &method.institution],
    )
    .await?;
    let changed_method = before.as_ref().is_some_and(|b| b.payment_method != method.code);
    let change = Change {
        kind: if changed_method { "03" } else { "04" },
        before: before.map_or(
            json!({}),
            |b| json!({"bank_code": b.bank_code, "account_no_masked": b.account_no_masked, "transfer_day": b.transfer_day}),
        ),
        after: json!({"bank_code": method.institution, "account_no_masked": method.masked, "transfer_day": day}),
        channel: "03",
    };
    policy::record_change(&tx, id, &change).await?;
    tx.commit().await?;
    Ok(())
}

// ---------------------------------------------------------------------------
// 수익자
// ---------------------------------------------------------------------------

struct Slot {
    index: usize,
    name: String,
    birth: String,
    share: String,
    relations: Vec<Opt>,
}

#[derive(Template)]
#[template(path = "my/beneficiary.html")]
struct BeneficiaryPage {
    ui: Ui,
    policy: Policy,
    current: Vec<PartyRow>,
    named: bool,
    slots: Vec<Slot>,
    error: Option<String>,
}

async fn beneficiary_page(state: &AppState, m: Member, id: i64, params: &Params, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let policy = policy::owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    let current: Vec<PartyRow> = policy::parties(&c, id).await?.into_iter().filter(|p| p.party_role == "04").collect();
    let named_now: Vec<&PartyRow> = current.iter().filter(|p| p.relation != "06" && p.relation != "01").collect();
    let slots = (0..2)
        .map(|i| {
            let p = named_now.get(i);
            let get = |field: &str, saved: Option<String>| params.get(&format!("b{i}_{field}")).cloned().or(saved).unwrap_or_default();
            let relation = get("relation", p.map(|p| p.relation.clone()));
            let codes = state.codes.list("RELATION_TO_INSURED").iter().filter(|r| !matches!(r.code.as_str(), "01" | "06"));
            let mut relations = options(codes.map(|r| (&r.code, &r.code_name)), &relation);
            relations.insert(0, Opt { value: String::new(), label: "관계".into(), selected: relation.is_empty() });
            Slot {
                index: i,
                name: get("name", p.map(|p| p.name.clone())),
                birth: get("birth", p.and_then(|p| p.birth).map(|b| b.to_string())),
                share: get("share", p.and_then(|p| p.share).map(|s| format!("{s:.0}"))),
                relations,
            }
        })
        .collect();
    let named = params.get("beneficiary").map_or(!named_now.is_empty(), |v| v == "named");
    let page = BeneficiaryPage { named, slots, policy, current, error, ui: m.ui.titled("수익자 바꾸기") };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn beneficiary_form(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    beneficiary_page(&state, m, id, &Params::new(), None).await
}

async fn save_beneficiary(
    State(state): State<AppState>,
    m: Member,
    ClientIp(ip): ClientIp,
    Path(id): Path<i64>,
    Form(params): Form<Params>,
) -> AppResult {
    let people = if text(&params, "beneficiary") == "named" { read_people(&params, m.ui.today) } else { Ok(Vec::new()) };
    let people = match people {
        Ok(p) => p,
        Err(AppError::Rule(e)) => return beneficiary_page(&state, m, id, &params, Some(e)).await,
        Err(e) => return Err(e),
    };
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    let p = locked(&tx, &m, id).await?;
    if !p.in_force() || p.is_savings() || p.is_corporate {
        return rule("유지 중인 보장성보험만 사망수익자를 바꿀 수 있습니다.");
    }
    policy::change_beneficiaries(&tx, &p, &people, &ip.to_string()).await?;
    tx.commit().await?;
    go(format!("/my/policies/{id}?done=beneficiary"))
}

// ---------------------------------------------------------------------------
// 약관대출
// ---------------------------------------------------------------------------

#[derive(Template)]
#[template(path = "my/loan.html")]
struct LoanPage {
    ui: Ui,
    policy: Policy,
    terms: LoanTerms,
    loans: Vec<Loan>,
    picker: AccountPicker,
    amount: String,
    minimum: i64,
    error: Option<String>,
}

async fn loan_page(state: &AppState, m: Member, id: i64, params: &Params, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let policy = policy::owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    let account = active_account(&c, id).await?;
    let page = LoanPage {
        terms: policy::loan_terms(&c, &policy).await?,
        loans: policy::loans(&c, id).await?,
        picker: AccountPicker::new(&state.codes, account.as_ref(), params, true),
        amount: text(params, "amount").into(),
        minimum: policy::MIN_LOAN,
        ui: m.ui.titled("약관대출"),
        policy,
        error,
    };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn loan_form(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    loan_page(&state, m, id, &Params::new(), None).await
}

fn amount_of(params: &Params) -> i64 {
    text(params, "amount").chars().filter(char::is_ascii_digit).collect::<String>().parse().unwrap_or(0)
}

async fn borrow(
    State(state): State<AppState>,
    m: Member,
    ClientIp(ip): ClientIp,
    Path(id): Path<i64>,
    Form(params): Form<Params>,
) -> AppResult {
    match try_borrow(&state, &m, id, &params, &ip.to_string()).await {
        Ok(()) => go(format!("/my/policies/{id}/loan?done=loan")),
        Err(AppError::Rule(e)) => loan_page(&state, m, id, &params, Some(e)).await,
        Err(e) => Err(e),
    }
}

async fn try_borrow(state: &AppState, m: &Member, id: i64, params: &Params, ip: &str) -> AppResult<()> {
    if text(params, "agree").is_empty() {
        return rule("대출 조건에 동의해 주세요.");
    }
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    let p = locked(&tx, m, id).await?;
    payout(&state.codes, active_account(&tx, id).await?.as_ref(), params)?;
    policy::borrow(&tx, &p, amount_of(params), ip).await?;
    tx.commit().await?;
    Ok(())
}

async fn repay(
    State(state): State<AppState>,
    m: Member,
    Access(access): Access,
    Path((id, loan_id)): Path<(i64, i64)>,
    Form(params): Form<Params>,
) -> AppResult {
    match try_repay(&state, &m, id, loan_id, &params, access).await {
        Ok(()) => go(format!("/my/policies/{id}/loan?done=repaid")),
        Err(AppError::Rule(e)) => loan_page(&state, m, id, &Params::new(), Some(e)).await,
        Err(e) => Err(e),
    }
}

async fn try_repay(state: &AppState, m: &Member, id: i64, loan_id: i64, params: &Params, access: &str) -> AppResult<()> {
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    let p = locked(&tx, m, id).await?;
    let method = paying_method(&state.codes, active_account(&tx, id).await?.filter(|a| !a.is_card()).as_ref(), params)?;
    let result = policy::repay(&tx, &p, loan_id, amount_of(params), &method, access).await?;
    tx.commit().await?;
    result.or_else(|reason| rule(format!("출금하지 못했습니다: {reason}. {DECLINED}")))
}

// ---------------------------------------------------------------------------
// 청약철회와 해지
// ---------------------------------------------------------------------------

#[derive(Template)]
#[template(path = "my/cancel.html")]
struct CancelPage {
    ui: Ui,
    policy: Policy,
    cooling_off: Option<NaiveDate>,
    quote: SurrenderQuote,
    reasons: Vec<Opt>,
    picker: AccountPicker,
    error: Option<String>,
}

async fn cancel_page(state: &AppState, m: Member, id: i64, params: &Params, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let policy = policy::owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    if !policy.in_force() && !policy.is_lapsed() {
        return rule("이미 끝난 계약입니다.");
    }
    let account = active_account(&c, id).await?;
    let page = CancelPage {
        cooling_off: policy::cooling_off_until(&c, &policy).await?,
        quote: policy::surrender_quote(&c, &policy).await?,
        reasons: state.codes.options("SURRENDER_REASON", text(params, "reason")),
        picker: AccountPicker::new(&state.codes, account.as_ref(), params, true),
        ui: m.ui.titled("청약 철회와 해지"),
        policy,
        error,
    };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn cancel_form(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    cancel_page(&state, m, id, &Params::new(), None).await
}

async fn cancel(
    State(state): State<AppState>,
    m: Member,
    ClientIp(ip): ClientIp,
    Path(id): Path<i64>,
    Form(params): Form<Params>,
) -> AppResult {
    match try_cancel(&state, &m, id, &params, &ip.to_string()).await {
        Ok(done) => go(format!("/my/policies/{id}?done={done}")),
        Err(AppError::Rule(e)) => cancel_page(&state, m, id, &params, Some(e)).await,
        Err(e) => Err(e),
    }
}

async fn try_cancel(state: &AppState, m: &Member, id: i64, params: &Params, ip: &str) -> AppResult<&'static str> {
    if text(params, "agree").is_empty() {
        return rule("되돌릴 수 없다는 내용을 확인해 주세요.");
    }
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    let p = locked(&tx, m, id).await?;
    let to = payout(&state.codes, active_account(&tx, id).await?.as_ref(), params)?;
    let done = if text(params, "kind") == "cooling_off" {
        policy::cool_off(&tx, &p, &to, ip).await?;
        "withdrawn"
    } else {
        let reason = text(params, "reason");
        if !state.codes.has("SURRENDER_REASON", reason) {
            return rule("해지하는 이유를 골라 주세요.");
        }
        policy::surrender(&tx, &p, reason, &to, ip).await?;
        "surrendered"
    };
    tx.commit().await?;
    Ok(done)
}

// ---------------------------------------------------------------------------
// 되살리기(부활)
// ---------------------------------------------------------------------------

#[derive(Template)]
#[template(path = "my/reinstate.html")]
struct ReinstatePage {
    ui: Ui,
    policy: Policy,
    due: Arrears,
    expired: bool,
    questions: Vec<Question>,
    picker: AccountPicker,
    error: Option<String>,
}

/// 되살릴 때 다시 묻는 질문. 가입할 때 질문 가운데 최근 상태만 확인한다
const REVIEW_QUESTIONS: [&str; 3] = ["Q01", "Q03", "Q04"];

async fn reinstate_page(state: &AppState, m: Member, id: i64, params: &Params, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let policy = policy::owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    let Some(due) = policy::arrears(&c, &policy).await? else { return rule("보장이 멈춘 계약만 되살릴 수 있습니다.") };
    let account = active_account(&c, id).await?;
    let mut questions = crate::domain::underwriting::questions(&c, false, false).await?;
    questions.retain(|q| REVIEW_QUESTIONS.contains(&q.question_code.as_str()));
    let page = ReinstatePage {
        expired: m.ui.today > due.deadline,
        picker: AccountPicker::new(&state.codes, account.as_ref(), params, false),
        ui: m.ui.titled("계약 되살리기"),
        questions,
        policy,
        due,
        error,
    };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn reinstate_form(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    reinstate_page(&state, m, id, &Params::new(), None).await
}

async fn reinstate(
    State(state): State<AppState>,
    m: Member,
    Access(access): Access,
    Path(id): Path<i64>,
    Form(params): Form<Params>,
) -> AppResult {
    match try_reinstate(&state, &m, id, access, &params).await {
        Ok(done) => go(format!("/my/policies/{id}?done={done}")),
        Err(AppError::Rule(e)) => reinstate_page(&state, m, id, &params, Some(e)).await,
        Err(e) => Err(e),
    }
}

async fn try_reinstate(state: &AppState, m: &Member, id: i64, access: &str, params: &Params) -> AppResult<&'static str> {
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    let p = locked(&tx, m, id).await?;
    let Some(due) = policy::arrears(&tx, &p).await? else { return rule("보장이 멈춘 계약만 되살릴 수 있습니다.") };
    if m.ui.today > due.deadline {
        return rule("보장이 멈추고 3년이 지나 되살릴 수 없습니다.");
    }
    if due.is_pending() {
        return rule("이미 신청해 심사하고 있습니다. 결과가 나오면 알려 드립니다.");
    }
    if due.needs_review && !due.is_approved() {
        // 오래 멈춘 계약은 건강 상태를 다시 묻고, 달라진 것이 있으면 심사자가 확인한다
        let answers: Vec<&str> = REVIEW_QUESTIONS.iter().map(|q| text(params, q)).collect();
        if answers.iter().any(|a| !matches!(*a, "Y" | "N")) {
            return rule("모든 질문에 답해 주세요.");
        }
        if answers.contains(&"Y") {
            let detail = text(params, "detail");
            if detail.is_empty() {
                return rule("‘예’라고 답한 내용을 자세히 적어 주세요.");
            }
            policy::request_reinstatement(&tx, &p, &due, detail).await?;
            tx.commit().await?;
            return Ok("review");
        }
    }
    let method = paying_method(&state.codes, active_account(&tx, id).await?.as_ref(), params)?;
    let result = policy::reinstate(&tx, &p, &method, access).await?;
    tx.commit().await?;
    match result {
        Ok(()) => Ok("reinstated"),
        Err(reason) => rule(format!("결제하지 못했습니다: {reason}. {DECLINED}")),
    }
}

// ---------------------------------------------------------------------------
// 증명서
// ---------------------------------------------------------------------------

#[derive(Template)]
#[template(path = "my/certificates.html")]
struct CertificatesPage {
    ui: Ui,
    policy: Policy,
    years: Vec<Opt>,
    issued: Vec<Certificate>,
}

async fn certificate_form(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    let policy = mine(&state, &m, id).await?;
    let c = state.pool.get().await?;
    let this = m.ui.today.year();
    let first = policy.contract_date.year().max(2024);
    let years = options((first..=this).rev().map(|y| (y.to_string(), format!("{y}년"))), &(this - 1).max(first).to_string());
    render(CertificatesPage { issued: policy::certificates(&c, id).await?, years, policy, ui: m.ui.titled("증명서 발급") })
}

async fn issue_certificate(State(state): State<AppState>, m: Member, Path(id): Path<i64>, Form(params): Form<Params>) -> AppResult {
    let policy = mine(&state, &m, id).await?;
    if !policy.in_force() && !policy.is_lapsed() {
        return rule("끝난 계약의 증명서는 고객센터에서 발급해 드립니다.");
    }
    let kind = text(&params, "kind");
    if !state.codes.has("CERTIFICATE_TYPE", kind) {
        return Err(AppError::NotFound);
    }
    let year = if kind == "02" { text(&params, "year").parse::<i16>().ok() } else { None };
    let c = state.pool.get().await?;
    let certificate_id = policy::issue_certificate(&c, &policy, kind, year).await?;
    go(format!("/my/certificates/{certificate_id}"))
}

#[derive(Template)]
#[template(path = "my/certificate.html")]
struct CertificatePage {
    ui: Ui,
    certificate: Certificate,
    policy: Policy,
    doc: Option<Paper>,
    coverages: Vec<CoverageRow>,
    payments: Vec<YearPayment>,
    paid: i64,
}

async fn certificate(State(state): State<AppState>, m: Member, Path(id): Path<i64>, Query(_): Query<Params>) -> AppResult {
    let c = state.pool.get().await?;
    let certificate = policy::certificate(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    let policy = policy::owned(&c, certificate.policy_id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    let coverages = policy::coverages(&c, policy.policy_id).await?;
    let payments = match certificate.target_year {
        Some(year) => policy::paid_in_year(&c, policy.policy_id, year).await?,
        None => Vec::new(),
    };
    let doc = if certificate.certificate_type == "01" {
        Some(Paper::issued(&policy, &coverages, &policy::parties(&c, policy.policy_id).await?, false))
    } else {
        None
    };
    render(CertificatePage {
        paid: payments.iter().map(|p| p.amount).sum(),
        ui: m.ui.titled(certificate.type_name.clone()),
        certificate,
        policy,
        doc,
        coverages,
        payments,
    })
}
