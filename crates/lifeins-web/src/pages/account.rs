//! 로그인, 회원가입, 내 정보

use std::collections::HashSet;
use std::net::IpAddr;
use std::sync::Arc;
use std::time::Instant;

use anyhow::Result;
use askama::Template;
use axum::extract::{Query, State};
use axum::http::{HeaderMap, header};
use axum::response::{IntoResponse, Redirect, Response};
use axum::{Form, Router, routing};
use chrono::NaiveDate;
use deadpool_postgres::{GenericClient, Transaction};

use crate::AppState;
use crate::auth::{self, Access, ClientIp, Who, hash_password, password_problem, safe_next, start_session, verify_password};
use crate::db::{SELF_SERVICE, all, begin, exec, opt, value, value_opt};
use crate::domain::application::{NewCustomer, create_customer, save_consents};
use crate::domain::pricing::Params;
use crate::domain::record_verification;
use crate::error::{AppError, AppResult};
use crate::row_struct;
use crate::view::{Member, Opt, Ui, Visit, age_at, filters, options, render, render_invalid};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/login", routing::get(login_form).post(login))
        .route("/login/demo", routing::post(demo_login))
        .route("/logout", routing::post(logout))
        .route("/join", routing::get(join_form).post(join))
        .route("/my/profile", routing::get(profile))
        .route("/my/profile/contact", routing::post(save_contact))
        .route("/my/profile/password", routing::post(save_password))
}

// ---------------------------------------------------------------------------
// 로그인
// ---------------------------------------------------------------------------

row_struct! {
    /// 업무 상황별 체험 고객
    pub struct Persona {
        pub customer_id: i64,
        pub name: String,
        pub age: i32,
        pub gender: String,
        pub story: String,
    }
}

/// 찾아 둔 체험 고객. 보험료를 내거나 계약을 끝내면 상황이 달라지므로 1분마다, 그리고 영업일이 바뀌면 다시 찾는다
#[derive(Default)]
pub struct Personas {
    found: Option<(NaiveDate, Instant)>,
    list: Arc<Vec<Persona>>,
    /// 한 번이라도 화면에 보여 준 고객. 이 고객으로만 비밀번호 없이 들어갈 수 있다
    shown: HashSet<i64>,
}

/// 해 볼 일이 서로 다른 고객을 한 명씩 고른다
async fn personas(state: &AppState) -> Result<Arc<Vec<Persona>>> {
    let today = state.today().await?;
    let mut kept = state.personas.lock().await;
    if kept.found.is_some_and(|(day, at)| day == today && at.elapsed().as_secs() < 60) {
        return Ok(kept.list.clone());
    }
    let c = state.pool.get().await?;
    let list: Vec<Persona> = all(
        &c,
        "WITH me AS MATERIALIZED (SELECT a.customer_id FROM digital.online_account a JOIN customer.customer c USING (customer_id) WHERE a.account_status = '01' AND c.customer_status = '01' AND c.customer_type = '01'), \
                      p AS MATERIALIZED (SELECT p.*, pr.product_category FROM policy.policy p JOIN me ON me.customer_id = p.policyholder_customer_id JOIN product.product pr USING (product_id) WHERE p.channel_type = '05'), \
                      late AS MATERIALIZED (SELECT DISTINCT p.policy_id FROM p JOIN billing.premium_payment pp ON pp.policy_id = p.policy_id AND pp.payment_status = '02' AND pp.due_date BETWEEN common.fn_business_date() - 60 AND common.fn_business_date() WHERE p.policy_status = '01'), \
                      pick AS ( \
                 (SELECT 1 AS ord, p.policyholder_customer_id AS customer_id, '보험을 여러 개 가진 고객. 보장을 모아 보고 보험금을 청구해 보세요.' AS story FROM p WHERE p.policy_status = '01' AND p.product_category IN ('02','03','04','09') AND p.policy_id NOT IN (SELECT policy_id FROM late) \
                    GROUP BY 2 HAVING count(DISTINCT p.product_category) >= 3 AND bool_or(p.product_category = '09' AND p.policyholder_customer_id = p.insured_customer_id) ORDER BY count(*) DESC, 2 LIMIT 1) \
                 UNION ALL (SELECT 2, p.policyholder_customer_id, '이번 달 보험료가 출금되지 않은 고객. 밀린 보험료를 내 보세요.' FROM p JOIN late USING (policy_id) ORDER BY p.policy_id DESC LIMIT 1) \
                 UNION ALL (SELECT 3, p.policyholder_customer_id, '얼마 전에 가입한 고객. 청약을 철회하면 낸 보험료를 모두 돌려받습니다.' FROM p WHERE p.policy_status = '01' AND p.contract_date BETWEEN common.fn_business_date() - 8 AND common.fn_business_date() - 1 ORDER BY p.contract_date DESC, p.policy_id DESC LIMIT 1) \
                 UNION ALL (SELECT 4, p.policyholder_customer_id, '보험료를 못 내 보장이 멈춘 고객. 계약을 되살려 보세요.' FROM p WHERE p.policy_status = '03' AND p.payment_frequency = '01' AND p.lapse_date > common.fn_business_date() - 80 ORDER BY p.lapse_date DESC, p.policy_id LIMIT 1) \
                 UNION ALL (SELECT 5, p.policyholder_customer_id, '저축보험이 있는 고객. 약관대출을 받거나 갚아 보세요.' FROM p WHERE p.policy_status = '01' AND p.product_category IN ('05','06') AND p.cash_value > 5000000 ORDER BY EXISTS (SELECT 1 FROM policy.policy_loan l WHERE l.policy_id = p.policy_id AND l.loan_status = '01') DESC, p.policy_id DESC LIMIT 1) \
                 UNION ALL (SELECT 6, p.policyholder_customer_id, '아이 보험을 들어 준 부모. 아이가 다쳤을 때 보험금을 청구해 보세요.' FROM p WHERE p.policy_status = '01' AND p.product_category = '08' ORDER BY p.policy_id DESC LIMIT 1)) \
                 SELECT c.customer_id, c.customer_name AS name, extract(year FROM age(common.fn_business_date(), c.birth_date))::int AS age, COALESCE(c.gender::text, '') AS gender, pick.story \
                   FROM pick JOIN customer.customer c USING (customer_id) ORDER BY pick.ord",
        &[],
    )
    .await?;
    kept.found = Some((today, Instant::now()));
    kept.shown.extend(list.iter().map(|p| p.customer_id));
    kept.list = Arc::new(list);
    Ok(kept.list.clone())
}

#[derive(Template)]
#[template(path = "login.html")]
struct LoginPage {
    ui: Ui,
    next: String,
    login_id: String,
    error: Option<String>,
    personas: Arc<Vec<Persona>>,
}

async fn login_page(state: &AppState, ui: Ui, next: &str, login_id: &str, error: Option<String>) -> AppResult {
    let personas = if state.config.demo_login { personas(state).await? } else { Arc::default() };
    let failed = error.is_some();
    let page = LoginPage { ui: ui.titled("로그인"), next: next.into(), login_id: login_id.into(), error, personas };
    if failed { render_invalid(page) } else { render(page) }
}

fn next_of(params: &Params, fallback: &str) -> String {
    safe_next(params.get("next").map(String::as_str), fallback)
}

async fn login_form(State(state): State<AppState>, Visit(ui): Visit, Query(params): Query<Params>) -> AppResult {
    let next = next_of(&params, "/my");
    if ui.customer.is_some() {
        return Ok(Redirect::to(&next).into_response());
    }
    login_page(&state, ui, &next, "", None).await
}

row_struct! {
    struct Account {
        account_id: i64,
        password_hash: Option<String>,
        locked: bool,
    }
}

async fn log_login(c: &impl GenericClient, account_id: i64, method: &str, access: &str, result: &str, ip: IpAddr) -> Result<()> {
    exec(
        c,
        "INSERT INTO digital.login_history (account_id, logged_in_at, login_method, access_channel, result_code, client_ip) VALUES ($1, common.fn_business_now(), $2, $3, $4, $5::text::inet)",
        &[&account_id, &method, &access, &result, &ip.to_string()],
    )
    .await?;
    Ok(())
}

async fn signed_in(state: &AppState, who: Who<'_>, ip: IpAddr, next: &str) -> AppResult {
    let cookie = start_session(state, who, ip).await?;
    Ok(([(header::SET_COOKIE, cookie)], Redirect::to(next)).into_response())
}

async fn login(
    State(state): State<AppState>,
    Visit(ui): Visit,
    ClientIp(ip): ClientIp,
    Access(access): Access,
    Form(params): Form<Params>,
) -> AppResult {
    let next = next_of(&params, "/my");
    let get = |k: &str| params.get(k).cloned().unwrap_or_default();
    let login_id = get("login_id").trim().to_lowercase();
    let c = state.pool.get().await?;
    let account: Option<Account> = opt(
        &c,
        "SELECT account_id, password_hash, COALESCE(locked_until > now(), false) AS locked FROM digital.online_account WHERE login_id = $1 AND account_status IN ('01','02')",
        &[&login_id],
    )
    .await?;
    let hash = account.as_ref().and_then(|a| a.password_hash.clone());
    let matched = verify_password(get("password"), hash).await?;
    let Some(account) = account else {
        return login_page(&state, ui, &next, &login_id, Some("아이디 또는 비밀번호가 맞지 않습니다.".into())).await;
    };
    if account.locked {
        log_login(&c, account.account_id, "01", access, "02", ip).await?;
        return login_page(
            &state,
            ui,
            &next,
            &login_id,
            Some("비밀번호를 여러 번 틀려 잠시 잠긴 계정입니다. 10분 뒤에 다시 시도해 주세요.".into()),
        )
        .await;
    }
    if !matched {
        log_login(&c, account.account_id, "01", access, "01", ip).await?;
        // 연속으로 정해진 횟수를 틀리면 일정 시간 잠근다
        exec(
            &c,
            "UPDATE digital.online_account SET login_fail_count = CASE WHEN login_fail_count + 1 >= common.fn_param('LOGIN_MAX_FAIL') THEN 0 ELSE login_fail_count + 1 END, \
                    locked_until = CASE WHEN login_fail_count + 1 >= common.fn_param('LOGIN_MAX_FAIL') THEN now() + make_interval(mins => common.fn_param('LOGIN_LOCK_MINUTES')::int) END WHERE account_id = $1",
            &[&account.account_id],
        )
        .await?;
        return login_page(&state, ui, &next, &login_id, Some("아이디 또는 비밀번호가 맞지 않습니다.".into())).await;
    }
    record_success(&c, account.account_id).await?;
    log_login(&c, account.account_id, "01", access, "00", ip).await?;
    signed_in(&state, Who::Customer(account.account_id), ip, &next).await
}

async fn record_success(c: &impl GenericClient, account_id: i64) -> Result<()> {
    exec(c, "UPDATE digital.online_account SET login_fail_count = 0, locked_until = NULL, last_login_at = common.fn_business_now() WHERE account_id = $1", &[&account_id]).await?;
    Ok(())
}

async fn demo_login(
    State(state): State<AppState>,
    ClientIp(ip): ClientIp,
    Access(access): Access,
    Form(params): Form<Params>,
) -> AppResult {
    if !state.config.demo_login {
        return Err(AppError::NotFound);
    }
    let id: i64 = params.get("customer_id").and_then(|v| v.parse().ok()).ok_or(AppError::NotFound)?;
    // 화면에 보여 준 체험 고객으로만 들어갈 수 있다
    if !state.personas.lock().await.shown.contains(&id) {
        return Err(AppError::NotFound);
    }
    let c = state.pool.get().await?;
    let account_id: i64 = value(&c, "SELECT account_id FROM digital.online_account WHERE customer_id = $1", &[&id]).await?;
    record_success(&c, account_id).await?;
    log_login(&c, account_id, "05", access, "00", ip).await?;
    signed_in(&state, Who::Customer(account_id), ip, &next_of(&params, "/my")).await
}

async fn logout(State(state): State<AppState>, headers: HeaderMap) -> AppResult {
    let cookie = auth::end_session(&state, &headers, false).await?;
    Ok(([(header::SET_COOKIE, cookie)], Redirect::to("/")).into_response())
}

// ---------------------------------------------------------------------------
// 회원가입
// ---------------------------------------------------------------------------

#[derive(Default)]
struct JoinForm {
    existing: bool,
    name: String,
    birth: String,
    gender: String,
    mobile: String,
    email: String,
    region: String,
    address: String,
    policy_no: String,
    login_id: String,
    verify: String,
    marketing: bool,
}

impl JoinForm {
    fn read(params: &Params) -> Self {
        let get = |k: &str| params.get(k).map(|v| v.trim().to_string()).unwrap_or_default();
        JoinForm {
            existing: get("kind") == "existing",
            name: get("name"),
            birth: get("birth"),
            gender: get("gender"),
            mobile: get("mobile"),
            email: get("email"),
            region: get("region"),
            address: get("address"),
            policy_no: get("policy_no").to_uppercase(),
            login_id: get("login_id").to_lowercase(),
            verify: get("verify"),
            marketing: params.contains_key("agree_marketing"),
        }
    }
}

/// 010-0000-0000 꼴로 맞춘다. 휴대폰 번호가 아니면 `None`
pub fn normalize_mobile(raw: &str) -> Option<String> {
    let d: String = raw.chars().filter(char::is_ascii_digit).collect();
    let valid = d.starts_with("01") && (10..=11).contains(&d.len()) && raw.chars().all(|c| c.is_ascii_digit() || matches!(c, '-' | ' '));
    valid.then(|| format!("{}-{}-{}", &d[..3], &d[3..d.len() - 4], &d[d.len() - 4..]))
}

fn looks_like_email(s: &str) -> bool {
    s.len() <= 100
        && s.split_once('@')
            .is_some_and(|(id, host)| !id.is_empty() && host.contains('.') && !host.starts_with('.') && !host.ends_with('.'))
        && !s.contains(char::is_whitespace)
}

fn login_id_problem(id: &str) -> Option<&'static str> {
    let ok = (5..=20).contains(&id.len())
        && id.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_')
        && id.starts_with(|c: char| c.is_ascii_lowercase());
    (!ok).then_some("아이디는 영문 소문자로 시작하는 5~20자로 만들어 주세요. 숫자와 밑줄을 쓸 수 있습니다.")
}

#[derive(Template)]
#[template(path = "join.html")]
struct JoinPage {
    ui: Ui,
    form: JoinForm,
    genders: Vec<Opt>,
    regions: Vec<Opt>,
    verifies: Vec<Opt>,
    next: String,
    error: Option<String>,
}

async fn regions(c: &impl GenericClient, current: &str) -> Result<Vec<Opt>> {
    row_struct! {
        struct Region {
            code: String,
            name: String,
        }
    }
    let rows: Vec<Region> =
        all(c, "SELECT region_code AS code, sido_name || ' ' || sigungu_name AS name FROM common.region ORDER BY region_code", &[]).await?;
    let mut list = options(rows.iter().map(|r| (&r.code, &r.name)), current);
    list.insert(0, Opt { value: String::new(), label: "시·군·구 고르기".into(), selected: current.is_empty() });
    Ok(list)
}

async fn join_page(state: &AppState, ui: Ui, form: JoinForm, next: String, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let verify = if form.verify.is_empty() { "01" } else { &form.verify };
    let page = JoinPage {
        genders: options([("F", "여성"), ("M", "남성")], &form.gender),
        regions: regions(&c, &form.region).await?,
        verifies: state.codes.options("VERIFY_METHOD", verify),
        ui: ui.titled("회원가입"),
        form,
        next,
        error,
    };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn join_form(State(state): State<AppState>, Visit(ui): Visit, Query(params): Query<Params>) -> AppResult {
    let form = JoinForm::read(&params);
    join_page(&state, ui, form, next_of(&params, "/my"), None).await
}

async fn join(
    State(state): State<AppState>,
    Visit(ui): Visit,
    ClientIp(ip): ClientIp,
    Access(access): Access,
    Form(params): Form<Params>,
) -> AppResult {
    let form = JoinForm::read(&params);
    let next = next_of(&params, "/my");
    match register(&state, &form, &params, access, ui.today).await {
        Ok(account_id) => {
            let to = if next == "/my" { "/my?done=joined".to_string() } else { next };
            signed_in(&state, Who::Customer(account_id), ip, &to).await
        }
        Err(AppError::Rule(message)) => join_page(&state, ui, form, next, Some(message)).await,
        Err(e) => Err(e),
    }
}

async fn register(state: &AppState, form: &JoinForm, params: &Params, access: &str, today: NaiveDate) -> AppResult<i64> {
    let fail = |m: &str| Err(AppError::Rule(m.to_string()));
    if form.name.chars().count() < 2 || form.name.chars().count() > 50 {
        return fail("이름을 입력해 주세요.");
    }
    let Ok(birth) = form.birth.parse::<NaiveDate>() else { return fail("생년월일을 입력해 주세요.") };
    if birth > today || age_at(birth, today) < 19 {
        return fail("만 19세부터 회원으로 가입할 수 있습니다.");
    }
    let Some(mobile) = normalize_mobile(&form.mobile) else { return fail("휴대폰 번호를 010-0000-0000처럼 입력해 주세요.") };
    if !looks_like_email(&form.email) {
        return fail("이메일 주소를 다시 확인해 주세요.");
    }
    if let Some(problem) = login_id_problem(&form.login_id) {
        return fail(problem);
    }
    let password = params.get("password").cloned().unwrap_or_default();
    if let Some(problem) = password_problem(&password, &form.login_id) {
        return fail(problem);
    }
    if params.get("password2") != Some(&password) {
        return fail("비밀번호를 두 칸에 똑같이 입력해 주세요.");
    }
    if !state.codes.has("VERIFY_METHOD", &form.verify) {
        return fail("본인인증 방법을 골라 주세요.");
    }
    if !params.contains_key("agree_terms") || !params.contains_key("agree_privacy") {
        return fail("이용약관과 개인정보 수집·이용에 동의해야 가입할 수 있습니다.");
    }
    let hash = hash_password(password).await?;
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    let taken: bool = value(&tx, "SELECT EXISTS (SELECT 1 FROM digital.online_account WHERE login_id = $1)", &[&form.login_id]).await?;
    if taken {
        return fail("이미 쓰고 있는 아이디입니다. 다른 아이디를 입력해 주세요.");
    }
    let customer_id = if form.existing { existing_customer(&tx, form, birth).await? } else { new_customer(&tx, form, birth).await? };
    save_contacts(&tx, customer_id, &mobile, &form.email).await?;
    let consents: &[&str] = if form.marketing { &["01", "02", "05"] } else { &["01", "05"] };
    save_consents(&tx, customer_id, consents).await?;
    record_verification(&tx, customer_id, "01", &form.verify).await?;
    // 생성된 고객의 계정은 비밀번호가 없다. 본인 확인을 마쳤으므로 아이디와 비밀번호를 새로 정해 준다
    let account: Option<i64> = value_opt(
        &tx,
        "INSERT INTO digital.online_account (customer_id, login_id, password_hash, join_channel, joined_at, last_login_at, password_changed_at) \
         VALUES ($1, $2, $3, $4, common.fn_business_now(), common.fn_business_now(), now()) \
         ON CONFLICT (customer_id) DO UPDATE SET login_id = EXCLUDED.login_id, password_hash = EXCLUDED.password_hash, password_changed_at = now(), last_login_at = EXCLUDED.last_login_at, account_status = '01', withdrawn_at = NULL \
           WHERE online_account.password_hash IS NULL RETURNING account_id",
        &[&customer_id, &form.login_id, &hash, &access],
    )
    .await?;
    let Some(account_id) = account else { return fail("이미 회원으로 가입한 고객입니다. 로그인해 주세요.") };
    tx.commit().await?;
    Ok(account_id)
}

async fn existing_customer(tx: &Transaction<'_>, form: &JoinForm, birth: NaiveDate) -> AppResult<i64> {
    let found: Option<i64> = value_opt(
        tx,
        "SELECT c.customer_id FROM policy.policy p JOIN customer.customer c ON c.customer_id = p.policyholder_customer_id \
          WHERE p.policy_no = $1 AND c.customer_name = $2 AND c.birth_date = $3 AND c.customer_status = '01' AND c.customer_type = '01'",
        &[&form.policy_no, &form.name, &birth],
    )
    .await?;
    // 어느 항목이 틀렸는지는 알려 주지 않는다
    found.ok_or_else(|| AppError::Rule("입력한 증권번호, 이름, 생년월일과 맞는 계약이 없습니다. 증권을 보고 다시 입력해 주세요.".into()))
}

async fn new_customer(tx: &Transaction<'_>, form: &JoinForm, birth: NaiveDate) -> AppResult<i64> {
    if !matches!(form.gender.as_str(), "M" | "F") {
        return Err(AppError::Rule("성별을 골라 주세요.".into()));
    }
    if form.region.is_empty() || form.address.is_empty() {
        return Err(AppError::Rule("증권과 안내문을 받을 주소를 입력해 주세요.".into()));
    }
    let customer = NewCustomer { name: &form.name, birth, gender: Some(&form.gender), job_code: None, marketing: form.marketing };
    let id = create_customer(tx, &customer).await?;
    save_address(tx, id, &form.region, &form.address).await?;
    Ok(id)
}

/// 주소를 바꾼다. 전에 쓰던 주소는 종료일을 넣어 남긴다
async fn save_address(tx: &Transaction<'_>, customer_id: i64, region: &str, line: &str) -> Result<()> {
    let known: bool = value(tx, "SELECT EXISTS (SELECT 1 FROM common.region WHERE region_code = $1)", &[&region]).await?;
    let region = known.then_some(region);
    exec(tx, "UPDATE customer.customer_address SET is_primary = false, valid_to = GREATEST(valid_from, common.fn_business_date() - 1) WHERE customer_id = $1 AND is_primary", &[&customer_id]).await?;
    exec(
        tx,
        "INSERT INTO customer.customer_address (customer_id, address_type, zip_code, region_code, address_line1, is_primary, valid_from) \
         SELECT $1, '01', NULL, $2::text, left(COALESCE((SELECT sido_name || ' ' || sigungu_name || ' ' FROM common.region WHERE region_code = $2::text), '') || $3::text, 200), true, common.fn_business_date()",
        &[&customer_id, &region, &line],
    )
    .await?;
    Ok(())
}

/// 휴대폰과 이메일을 저장한다. 바뀐 값만 변경이력에 남긴다
async fn save_contacts(tx: &Transaction<'_>, customer_id: i64, mobile: &str, email: &str) -> Result<()> {
    for (kind, column, new) in [("01", "mobile_no", mobile), ("04", "email", email)] {
        let old: Option<String> =
            value_opt(tx, "SELECT contact_value FROM customer.customer_contact WHERE customer_id = $1 AND contact_type = $2 ORDER BY is_primary DESC, contact_id DESC LIMIT 1", &[&customer_id, &kind]).await?;
        match old {
            Some(old) if old == new => continue,
            Some(old) => {
                exec(
                    tx,
                    "UPDATE customer.customer_contact SET contact_value = $3, verified_yn = 'Y', verified_at = common.fn_business_now() WHERE contact_id = \
                            (SELECT contact_id FROM customer.customer_contact WHERE customer_id = $1 AND contact_type = $2 ORDER BY is_primary DESC, contact_id DESC LIMIT 1)",
                    &[&customer_id, &kind, &new],
                )
                .await?;
                history(tx, customer_id, "03", column, &old, new).await?;
            }
            None => {
                exec(
                    tx,
                    "INSERT INTO customer.customer_contact (customer_id, contact_type, contact_value, is_primary, verified_yn, verified_at) VALUES ($1, $2::text, $3, $2::text = '01', 'Y', common.fn_business_now())",
                    &[&customer_id, &kind, &new],
                )
                .await?;
            }
        }
    }
    Ok(())
}

async fn history(tx: &Transaction<'_>, customer_id: i64, kind: &str, column: &str, old: &str, new: &str) -> Result<()> {
    exec(
        tx,
        "INSERT INTO customer.customer_change_history (customer_id, changed_at, change_type, column_name, old_value, new_value, change_channel, changed_by) \
         VALUES ($1, common.fn_business_now(), $2, $3, $4, $5, '03', left(common.fn_actor(), 30))",
        &[&customer_id, &kind, &column, &old, &new],
    )
    .await?;
    Ok(())
}

// ---------------------------------------------------------------------------
// 내 정보
// ---------------------------------------------------------------------------

row_struct! {
    struct Contact {
        customer_no: String,
        mobile: Option<String>,
        email: Option<String>,
        address: Option<String>,
        job_name: Option<String>,
        marketing: bool,
        has_password: bool,
        last_login_at: Option<chrono::DateTime<chrono::Utc>>,
    }
}

async fn contact_of(c: &impl GenericClient, customer_id: i64) -> Result<Contact> {
    crate::db::one(
        c,
        "SELECT c.customer_no, (SELECT contact_value FROM customer.customer_contact x WHERE x.customer_id = c.customer_id AND x.contact_type = '01' ORDER BY is_primary DESC, contact_id DESC LIMIT 1) AS mobile, \
                (SELECT contact_value FROM customer.customer_contact x WHERE x.customer_id = c.customer_id AND x.contact_type = '04' ORDER BY contact_id DESC LIMIT 1) AS email, \
                a.address_line1 || COALESCE(' ' || a.address_line2, '') AS address, common.fn_code_name('JOB_CODE', c.job_code) AS job_name, \
                c.marketing_consent_yn = 'Y' AS marketing, o.password_hash IS NOT NULL AS has_password, \
                (SELECT max(logged_in_at) FROM digital.login_history h WHERE h.account_id = o.account_id AND h.result_code = '00' AND h.logged_in_at < o.last_login_at) AS last_login_at \
           FROM customer.customer c JOIN digital.online_account o USING (customer_id) \
           LEFT JOIN LATERAL (SELECT * FROM customer.customer_address x WHERE x.customer_id = c.customer_id AND x.is_primary ORDER BY valid_from DESC LIMIT 1) a ON true WHERE c.customer_id = $1",
        &[&customer_id],
    )
    .await
}

#[derive(Template)]
#[template(path = "my/profile.html")]
struct Profile {
    ui: Ui,
    contact: Contact,
    login_id: String,
    regions: Vec<Opt>,
    error: Option<String>,
}

async fn profile_page(state: &AppState, m: Member, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let contact = contact_of(&c, m.me.customer_id).await?;
    let regions = regions(&c, "").await?;
    let page = Profile { regions, contact, login_id: m.me.login_id, error, ui: m.ui.titled("내 정보") };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn profile(State(state): State<AppState>, m: Member) -> AppResult {
    profile_page(&state, m, None).await
}

async fn save_contact(State(state): State<AppState>, m: Member, Form(params): Form<Params>) -> AppResult {
    let get = |k: &str| params.get(k).map(|v| v.trim().to_string()).unwrap_or_default();
    let Some(mobile) = normalize_mobile(&get("mobile")) else {
        return profile_page(&state, m, Some("휴대폰 번호를 010-0000-0000처럼 입력해 주세요.".into())).await;
    };
    let email = get("email");
    if !looks_like_email(&email) {
        return profile_page(&state, m, Some("이메일 주소를 다시 확인해 주세요.".into())).await;
    }
    let (region, address) = (get("region"), get("address"));
    if region.is_empty() != address.is_empty() {
        return profile_page(&state, m, Some("주소를 바꾸려면 시·군·구와 나머지 주소를 모두 입력해 주세요.".into())).await;
    }
    let mut c = state.pool.get().await?;
    let id = m.me.customer_id;
    let before = contact_of(&c, id).await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    save_contacts(&tx, id, &mobile, &email).await?;
    let mut changed = before.mobile.as_deref() != Some(&mobile) || before.email.as_deref() != Some(&email);
    if !address.is_empty() {
        save_address(&tx, id, &region, &address).await?;
        let after = contact_of(&tx, id).await?;
        history(&tx, id, "02", "address_line1", before.address.as_deref().unwrap_or(""), after.address.as_deref().unwrap_or("")).await?;
        changed = true;
    }
    if changed {
        // 연락처는 고객 단위로 바뀌지만, 보전이력은 유지 중인 계약마다 남긴다
        exec(
            &tx,
            "INSERT INTO policy.policy_change (policy_id, change_type, requested_at, effective_date, change_status, request_channel, before_value, after_value, handled_by, completed_at) \
             SELECT policy_id, '08', common.fn_business_now(), common.fn_business_date(), '02', '03', jsonb_build_object('mobile_no', $2::text), jsonb_build_object('mobile_no', $3::text), left(common.fn_actor(), 30), common.fn_business_now() \
               FROM policy.policy WHERE policyholder_customer_id = $1 AND policy_status IN ('01','02','03')",
            &[&id, &before.mobile, &mobile],
        )
        .await?;
    }
    let marketing = params.contains_key("marketing");
    if marketing != before.marketing {
        let flag = if marketing { "Y" } else { "N" };
        exec(&tx, "UPDATE customer.customer SET marketing_consent_yn = $2::text, updated_at = now() WHERE customer_id = $1", &[&id, &flag])
            .await?;
        if marketing {
            save_consents(&tx, id, &["02"]).await?;
        } else {
            exec(
                &tx,
                "UPDATE customer.customer_consent SET withdrawn_at = common.fn_business_now() WHERE customer_id = $1 AND consent_type = '02' AND consent_yn = 'Y' AND withdrawn_at IS NULL",
                &[&id],
            )
            .await?;
        }
        history(&tx, id, "06", "marketing_consent_yn", if marketing { "N" } else { "Y" }, flag).await?;
    }
    tx.commit().await?;
    Ok(Redirect::to("/my/profile?done=saved").into_response())
}

async fn save_password(
    State(state): State<AppState>,
    m: Member,
    headers: HeaderMap,
    ClientIp(ip): ClientIp,
    Form(params): Form<Params>,
) -> AppResult {
    let get = |k: &str| params.get(k).cloned().unwrap_or_default();
    let c = state.pool.get().await?;
    let stored: Option<String> =
        value(&c, "SELECT password_hash FROM digital.online_account WHERE account_id = $1", &[&m.me.account_id]).await?;
    // 체험 고객은 비밀번호가 없으므로 처음 한 번은 묻지 않는다
    if stored.is_some() && !verify_password(get("current"), stored).await? {
        return profile_page(&state, m, Some("지금 비밀번호가 맞지 않습니다.".into())).await;
    }
    let password = get("password");
    if let Some(problem) = password_problem(&password, &m.me.login_id) {
        return profile_page(&state, m, Some(problem.into())).await;
    }
    if password != get("password2") {
        return profile_page(&state, m, Some("새 비밀번호를 두 칸에 똑같이 입력해 주세요.".into())).await;
    }
    let hash = hash_password(password).await?;
    exec(
        &c,
        "UPDATE digital.online_account SET password_hash = $2, password_changed_at = now() WHERE account_id = $1",
        &[&m.me.account_id, &hash],
    )
    .await?;
    // 다른 기기에 남은 로그인은 모두 끊고 이 기기만 새로 로그인한다
    exec(&c, "DELETE FROM digital.web_session WHERE account_id = $1", &[&m.me.account_id]).await?;
    drop(headers);
    let response: Response = signed_in(&state, Who::Customer(m.me.account_id), ip, "/my/profile?done=password").await?;
    Ok(response)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mobile_numbers() {
        assert_eq!(normalize_mobile("01012345678").as_deref(), Some("010-1234-5678"));
        assert_eq!(normalize_mobile("010-1234-5678").as_deref(), Some("010-1234-5678"));
        assert_eq!(normalize_mobile("011 234 5678").as_deref(), Some("011-234-5678"));
        for bad in ["02-123-4567", "010-12-34", "010123456789", "전화 01012345678"] {
            assert_eq!(normalize_mobile(bad), None, "{bad}");
        }
    }

    #[test]
    fn login_ids() {
        assert!(login_id_problem("cloud_01").is_none());
        for bad in ["abc", "1cloud", "Cloud1", "클라우드", "a b c d e"] {
            assert!(login_id_problem(bad).is_some(), "{bad}");
        }
    }

    #[test]
    fn emails() {
        assert!(looks_like_email("a@b.co"));
        for bad in ["a", "a@b", "@b.co", "a@.co", "a b@c.co"] {
            assert!(!looks_like_email(bad), "{bad}");
        }
    }
}
