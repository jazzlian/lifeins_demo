//! 직원 업무화면

mod claims;
mod customers;
mod dashboard;
mod inquiries;
mod operations;
mod underwriting;

pub use dashboard::Stats;

use anyhow::Result;
use askama::Template;
use axum::extract::{Query, State};
use axum::http::{HeaderMap, header};
use axum::response::{IntoResponse, Redirect};
use axum::{Form, Router, routing};

use crate::AppState;
use crate::auth::{self, ClientIp, Who, log_staff_session, safe_next, start_session, verify_password};
use crate::db::{all, exec, opt};
use crate::domain::pricing::Params;
use crate::error::{AppError, AppResult};
use crate::row_struct;
use crate::view::{Ui, Visit, filters, render, render_invalid};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/staff/login", routing::get(login_form).post(login))
        .route("/staff/login/demo", routing::post(demo_login))
        .route("/staff/logout", routing::post(logout))
        .merge(dashboard::routes())
        .merge(underwriting::routes())
        .merge(claims::routes())
        .merge(customers::routes())
        .merge(inquiries::routes())
        .merge(operations::routes())
}

/// 목록에서 한 번에 보여 주는 줄 수
const PAGE: i64 = 50;

/// 목록의 쪽 번호. 1부터 센다
fn page_of(params: &Params) -> i64 {
    params.get("page").and_then(|p| p.parse().ok()).filter(|p| (1..=10_000).contains(p)).unwrap_or(1)
}

row_struct! {
    struct DemoStaff {
        user_id: String,
        user_name: String,
        dept_name: String,
        role_code: String,
        role_name: String,
    }
}

impl DemoStaff {
    fn story(&self) -> &'static str {
        match self.role_code.as_str() {
            "UNDERWRITER" => "자동심사가 넘긴 청약과 부활 신청을 심사합니다.",
            "CLAIM_ADJUSTER" => "접수된 보험금 청구를 점검하고 지급을 결정합니다.",
            "CS_AGENT" => "1:1 문의에 답하고 고객과 계약을 조회합니다.",
            _ => "영업일을 마감하고 접근기록을 확인합니다. 모든 업무를 볼 수 있습니다.",
        }
    }
}

#[derive(Template)]
#[template(path = "staff/login.html")]
struct LoginPage {
    ui: Ui,
    next: String,
    user_id: String,
    error: Option<&'static str>,
    demos: Vec<DemoStaff>,
}

async fn login_page(state: &AppState, ui: Ui, next: String, user_id: String, error: Option<&'static str>) -> AppResult {
    let demos = if state.config.demo_login {
        let c = state.pool.get().await?;
        all(
            &c,
            "SELECT DISTINCT ON (r.ord) u.user_id, u.user_name, COALESCE(u.dept_name, '') AS dept_name, u.role_code, COALESCE(common.fn_code_name('USER_ROLE', u.role_code), u.role_code) AS role_name \
               FROM common.app_user u JOIN (VALUES ('UNDERWRITER', 1), ('CLAIM_ADJUSTER', 2), ('CS_AGENT', 3), ('ADMIN', 4)) r(code, ord) ON r.code = u.role_code WHERE u.user_status = '01' ORDER BY r.ord, u.user_id",
            &[],
        )
        .await?
    } else {
        Vec::new()
    };
    let page = LoginPage { ui: ui.titled("직원 로그인"), next, user_id, error, demos };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn login_form(State(state): State<AppState>, Visit(ui): Visit, Query(params): Query<Params>) -> AppResult {
    let next = safe_next(params.get("next").map(String::as_str), "/staff");
    login_page(&state, ui, next, String::new(), None).await
}

row_struct! {
    struct Credential {
        user_id: String,
        password_hash: String,
        locked: bool,
    }
}

async fn login(State(state): State<AppState>, Visit(ui): Visit, ClientIp(ip): ClientIp, Form(params): Form<Params>) -> AppResult {
    let get = |k: &str| params.get(k).cloned().unwrap_or_default();
    let next = safe_next(params.get("next").map(String::as_str), "/staff");
    let user_id = get("user_id").trim().to_uppercase();
    let c = state.pool.get().await?;
    let known: Option<Credential> = opt(
        &c,
        "SELECT u.user_id, k.password_hash, COALESCE(k.locked_until > now(), false) AS locked FROM common.app_user u JOIN common.user_credential k USING (user_id) WHERE u.user_id = $1 AND u.user_status = '01'",
        &[&user_id],
    )
    .await?;
    let matched = verify_password(get("password"), known.as_ref().map(|k| k.password_hash.clone())).await?;
    let wrong = "사번 또는 비밀번호가 맞지 않습니다.";
    let Some(known) = known else { return login_page(&state, ui, next, user_id, Some(wrong)).await };
    if known.locked {
        return login_page(&state, ui, next, user_id, Some("비밀번호를 여러 번 틀려 잠시 잠긴 계정입니다. 10분 뒤에 다시 시도해 주세요."))
            .await;
    }
    if !matched {
        exec(
            &c,
            "UPDATE common.user_credential SET login_fail_count = CASE WHEN login_fail_count + 1 >= common.fn_param('LOGIN_MAX_FAIL') THEN 0 ELSE login_fail_count + 1 END, \
                    locked_until = CASE WHEN login_fail_count + 1 >= common.fn_param('LOGIN_MAX_FAIL') THEN now() + make_interval(mins => common.fn_param('LOGIN_LOCK_MINUTES')::int) END WHERE user_id = $1",
            &[&known.user_id],
        )
        .await?;
        return login_page(&state, ui, next, user_id, Some(wrong)).await;
    }
    exec(&c, "UPDATE common.user_credential SET login_fail_count = 0, locked_until = NULL WHERE user_id = $1", &[&known.user_id]).await?;
    enter(&state, &known.user_id, ip, &next).await
}

async fn enter(state: &AppState, user_id: &str, ip: std::net::IpAddr, next: &str) -> AppResult {
    let c = state.pool.get().await?;
    exec(&c, "UPDATE common.app_user SET last_login_at = now() WHERE user_id = $1", &[&user_id]).await?;
    log_staff_session(state, user_id, "LOGIN", ip).await?;
    let cookie = start_session(state, Who::Staff(user_id), ip).await?;
    Ok(([(header::SET_COOKIE, cookie)], Redirect::to(next)).into_response())
}

async fn demo_login(State(state): State<AppState>, ClientIp(ip): ClientIp, Form(params): Form<Params>) -> AppResult {
    let role = params.get("role").map(String::as_str).unwrap_or("");
    if !state.config.demo_login || !matches!(role, "UNDERWRITER" | "CLAIM_ADJUSTER" | "CS_AGENT" | "ADMIN") {
        return Err(AppError::NotFound);
    }
    row_struct! {
        struct Found {
            user_id: String,
        }
    }
    let c = state.pool.get().await?;
    let found: Option<Found> =
        opt(&c, "SELECT user_id FROM common.app_user WHERE role_code = $1 AND user_status = '01' ORDER BY user_id LIMIT 1", &[&role])
            .await?;
    let user = found.ok_or(AppError::NotFound)?;
    enter(&state, &user.user_id, ip, &safe_next(params.get("next").map(String::as_str), "/staff")).await
}

async fn logout(State(state): State<AppState>, ClientIp(ip): ClientIp, headers: HeaderMap, desk: crate::view::Desk) -> AppResult {
    log_staff_session(&state, &desk.staff.user_id, "LOGOUT", ip).await?;
    let cookie = auth::end_session(&state, &headers, true).await?;
    Ok(([(header::SET_COOKIE, cookie)], Redirect::to("/staff/login")).into_response())
}

/// 직원 비밀번호를 정한다. 명령줄에서만 부른다
pub async fn set_password(c: &tokio_postgres::Client, user_id: &str, password: String) -> Result<()> {
    if let Some(problem) = auth::password_problem(&password, user_id) {
        anyhow::bail!(problem);
    }
    let hash = auth::hash_password(password).await?;
    let n = c
        .execute(
            "INSERT INTO common.user_credential (user_id, password_hash, password_changed_at) SELECT user_id, $2, now() FROM common.app_user WHERE user_id = $1 AND user_status = '01' \
             ON CONFLICT (user_id) DO UPDATE SET password_hash = EXCLUDED.password_hash, password_changed_at = now(), login_fail_count = 0, locked_until = NULL",
            &[&user_id, &hash],
        )
        .await?;
    anyhow::ensure!(n == 1, "재직 중인 직원이 아닙니다: {user_id}");
    Ok(())
}
