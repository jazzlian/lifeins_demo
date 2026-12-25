//! 로그인 세션, 비밀번호, 교차 출처 요청 차단

use std::net::{IpAddr, SocketAddr};

use anyhow::Result;
use argon2::Argon2;
use argon2::password_hash::{PasswordHasher, PasswordVerifier, phc::PasswordHash};
use axum::extract::{ConnectInfo, FromRequestParts, Request};
use axum::http::request::Parts;
use axum::http::{HeaderMap, Method, StatusCode, header};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use sha2::{Digest, Sha256};

use crate::AppState;
use crate::db::{self, exec, opt};
use crate::error::AppError;
use crate::row_struct;
use crate::view;

// ---------------------------------------------------------------------------
// 비밀번호
// ---------------------------------------------------------------------------

/// Argon2id 해시. CPU 를 많이 쓰므로 별도 스레드에서 계산한다
pub async fn hash_password(password: String) -> Result<String> {
    tokio::task::spawn_blocking(move || {
        Argon2::default().hash_password(password.as_bytes()).map(|h| h.to_string()).map_err(|e| anyhow::anyhow!("비밀번호 해시 실패: {e}"))
    })
    .await?
}

/// 저장된 해시가 없어도 같은 시간이 걸리게 해, 응답 시간으로 아이디 존재 여부를 알 수 없게 한다
pub async fn verify_password(password: String, stored: Option<String>) -> Result<bool> {
    tokio::task::spawn_blocking(move || {
        const DUMMY: &str = "$argon2id$v=19$m=19456,t=2,p=1$bGlmZWlucy1kdW1teS1zYWx0$PUyqIe3ma3rl0mEN3tWlBGMDeTVJL0sVCGGQXWvgFVk";
        let hash = PasswordHash::new(stored.as_deref().unwrap_or(DUMMY)).map_err(|e| anyhow::anyhow!("해시 형식 오류: {e}"))?;
        Ok(Argon2::default().verify_password(password.as_bytes(), &hash).is_ok() && stored.is_some())
    })
    .await?
}

/// 비밀번호 규칙. 어긋나면 이유를 돌려준다
pub fn password_problem(password: &str, login_id: &str) -> Option<&'static str> {
    let n = password.chars().count();
    if !(10..=64).contains(&n) {
        Some("비밀번호는 10자 이상 64자 이하로 입력해 주세요.")
    } else if !password.chars().any(|c| c.is_ascii_alphabetic()) || !password.chars().any(|c| !c.is_ascii_alphabetic()) {
        Some("영문자와 함께 숫자나 기호를 하나 이상 넣어 주세요.")
    } else if !login_id.is_empty() && password.to_lowercase().contains(&login_id.to_lowercase()) {
        Some("비밀번호에 아이디를 넣을 수 없습니다.")
    } else {
        None
    }
}

// ---------------------------------------------------------------------------
// 세션
// ---------------------------------------------------------------------------

const CUSTOMER_COOKIE: &str = "cb_session";
const STAFF_COOKIE: &str = "cb_staff";
/// 아무 동작이 없으면 끊기는 시간(분)
const IDLE_MINUTES: i32 = 30;

row_struct! {
    /// 로그인한 고객
    pub struct Customer {
        pub account_id: i64,
        pub customer_id: i64,
        pub customer_name: String,
        pub login_id: String,
        pub birth_date: Option<chrono::NaiveDate>,
        pub gender: Option<String>,
        pub unread: i64,
    }
}

row_struct! {
    /// 로그인한 직원
    pub struct Staff {
        pub user_id: String,
        pub user_name: String,
        pub dept_name: String,
        pub role_code: String,
        pub role_name: String,
    }
}

/// 직원이 할 수 있는 업무
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Duty {
    Underwriting,
    Claims,
    Service,
    /// 일마감과 접근기록 조회
    Operations,
}

impl Staff {
    pub fn can(&self, duty: Duty) -> bool {
        matches!(
            (self.role_code.as_str(), duty),
            ("ADMIN", _) | ("UNDERWRITER", Duty::Underwriting) | ("CLAIM_ADJUSTER", Duty::Claims) | ("CS_AGENT", Duty::Service)
        )
    }
    pub fn require(&self, duty: Duty) -> Result<(), AppError> {
        if self.can(duty) { Ok(()) } else { Err(AppError::Forbidden) }
    }
    // 화면에서 쓰는 짧은 이름
    pub fn can_uw(&self) -> bool {
        self.can(Duty::Underwriting)
    }
    pub fn can_claims(&self) -> bool {
        self.can(Duty::Claims)
    }
    pub fn can_service(&self) -> bool {
        self.can(Duty::Service)
    }
    pub fn can_ops(&self) -> bool {
        self.can(Duty::Operations)
    }
}

fn sha256_hex(data: &[u8]) -> String {
    Sha256::digest(data).iter().map(|b| format!("{b:02x}")).collect()
}

/// 문서 해시(전자서명용)
pub fn document_hash(text: &str) -> String {
    sha256_hex(text.as_bytes())
}

fn cookie<'h>(headers: &'h HeaderMap, name: &str) -> Option<&'h str> {
    headers
        .get_all(header::COOKIE)
        .iter()
        .filter_map(|v| v.to_str().ok())
        .flat_map(|v| v.split(';'))
        .find_map(|p| p.trim().strip_prefix(name)?.strip_prefix('='))
}

fn cookie_header(name: &str, value: &str, max_age: i64, secure: bool) -> String {
    let secure = if secure { "; Secure" } else { "" };
    format!("{name}={value}; Path=/; HttpOnly; SameSite=Lax; Max-Age={max_age}{secure}")
}

pub enum Who<'a> {
    Customer(i64),
    Staff(&'a str),
}

/// 세션을 만들고 쿠키에 넣을 값을 돌려준다. 로그인할 때마다 새 토큰을 쓰므로 세션 고정 공격이 통하지 않는다.
pub async fn start_session(state: &AppState, who: Who<'_>, ip: IpAddr) -> Result<String> {
    let mut raw = [0u8; 32];
    getrandom::fill(&mut raw).map_err(|e| anyhow::anyhow!("난수를 만들 수 없습니다: {e}"))?;
    let token: String = raw.iter().map(|b| format!("{b:02x}")).collect();
    let hash = sha256_hex(token.as_bytes());
    let c = state.pool.get().await?;
    let (kind, account_id, user_id, name) = match who {
        Who::Customer(id) => ("01", Some(id), None, CUSTOMER_COOKIE),
        Who::Staff(id) => ("02", None, Some(id), STAFF_COOKIE),
    };
    exec(&c, "DELETE FROM digital.web_session WHERE expires_at < now()", &[]).await?;
    exec(
        &c,
        "INSERT INTO digital.web_session (token_hash, user_type, account_id, user_id, expires_at, client_ip) \
         VALUES ($1, $2, $3, $4, now() + make_interval(mins => $5), $6::text::inet)",
        &[&hash, &kind, &account_id, &user_id, &IDLE_MINUTES, &ip.to_string()],
    )
    .await?;
    Ok(cookie_header(name, &token, 12 * 3600, state.config.secure_cookie))
}

/// 세션을 지우고 쿠키를 비우는 값을 돌려준다
pub async fn end_session(state: &AppState, headers: &HeaderMap, staff: bool) -> Result<String> {
    let name = if staff { STAFF_COOKIE } else { CUSTOMER_COOKIE };
    if let Some(token) = cookie(headers, name) {
        let c = state.pool.get().await?;
        exec(&c, "DELETE FROM digital.web_session WHERE token_hash = $1", &[&sha256_hex(token.as_bytes())]).await?;
    }
    Ok(cookie_header(name, "", 0, state.config.secure_cookie))
}

async fn load_customer(state: &AppState, headers: &HeaderMap) -> Result<Option<Customer>> {
    let Some(token) = cookie(headers, CUSTOMER_COOKIE) else { return Ok(None) };
    let c = state.pool.get().await?;
    opt(
        &c,
        "WITH s AS (UPDATE digital.web_session SET last_seen_at = now(), expires_at = now() + make_interval(mins => $2) \
                     WHERE token_hash = $1 AND user_type = '01' AND expires_at > now() RETURNING account_id) \
         SELECT a.account_id, a.customer_id, c.customer_name, a.login_id, c.birth_date, c.gender::text AS gender, \
                (SELECT count(*) FROM digital.notification n WHERE n.customer_id = a.customer_id AND n.read_at IS NULL) AS unread \
           FROM s JOIN digital.online_account a USING (account_id) JOIN customer.customer c USING (customer_id) WHERE a.account_status = '01'",
        &[&sha256_hex(token.as_bytes()), &IDLE_MINUTES],
    )
    .await
}

async fn load_staff(state: &AppState, headers: &HeaderMap) -> Result<Option<Staff>> {
    let Some(token) = cookie(headers, STAFF_COOKIE) else { return Ok(None) };
    let c = state.pool.get().await?;
    opt(
        &c,
        "WITH s AS (UPDATE digital.web_session SET last_seen_at = now(), expires_at = now() + make_interval(mins => $2) \
                     WHERE token_hash = $1 AND user_type = '02' AND expires_at > now() RETURNING user_id) \
         SELECT u.user_id, u.user_name, COALESCE(u.dept_name, '') AS dept_name, u.role_code, COALESCE(common.fn_code_name('USER_ROLE', u.role_code), u.role_code) AS role_name \
           FROM s JOIN common.app_user u USING (user_id) WHERE u.user_status = '01'",
        &[&sha256_hex(token.as_bytes()), &IDLE_MINUTES],
    )
    .await
}

/// 로그인했으면 `Some`. 로그인 여부와 관계없이 볼 수 있는 화면에서 쓴다
pub struct MaybeCustomer(pub Option<Customer>);

impl FromRequestParts<AppState> for MaybeCustomer {
    type Rejection = AppError;
    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, AppError> {
        Ok(MaybeCustomer(load_customer(state, &parts.headers).await?))
    }
}

/// 로그인 뒤 돌아올 주소. 화면을 여는 요청만 되돌려보내고, 저장 요청은 첫 화면으로 보낸다
fn return_path(parts: &Parts, fallback: &str) -> String {
    if parts.method == Method::GET {
        parts.uri.path_and_query().map_or_else(|| fallback.into(), ToString::to_string)
    } else {
        fallback.into()
    }
}

impl FromRequestParts<AppState> for Customer {
    type Rejection = AppError;
    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, AppError> {
        load_customer(state, &parts.headers).await?.ok_or_else(|| AppError::Login { staff: false, next: return_path(parts, "/my") })
    }
}

impl FromRequestParts<AppState> for Staff {
    type Rejection = AppError;
    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, AppError> {
        load_staff(state, &parts.headers).await?.ok_or_else(|| AppError::Login { staff: true, next: return_path(parts, "/staff") })
    }
}

/// 접속한 쪽의 주소. 프록시 헤더는 위조할 수 있으므로 쓰지 않는다
pub struct ClientIp(pub IpAddr);

impl<S: Send + Sync> FromRequestParts<S> for ClientIp {
    type Rejection = std::convert::Infallible;
    async fn from_request_parts(parts: &mut Parts, _: &S) -> Result<Self, Self::Rejection> {
        let ip = parts.extensions.get::<ConnectInfo<SocketAddr>>().map_or(IpAddr::from([127, 0, 0, 1]), |c| c.0.ip());
        Ok(ClientIp(ip))
    }
}

/// 요청한 기기의 접속 채널 코드(01 PC웹, 02 모바일웹)
pub struct Access(pub &'static str);

impl<S: Send + Sync> FromRequestParts<S> for Access {
    type Rejection = std::convert::Infallible;
    async fn from_request_parts(parts: &mut Parts, _: &S) -> Result<Self, Self::Rejection> {
        let agent = parts.headers.get(header::USER_AGENT).and_then(|v| v.to_str().ok()).unwrap_or("");
        Ok(Access(if agent.contains("Mobi") || agent.contains("Android") { "02" } else { "01" }))
    }
}

/// 다른 사이트에서 보낸 저장 요청을 막는다(CSRF).
///
/// 브라우저가 붙이는 `Sec-Fetch-Site` 를 먼저 보고, 없으면 `Origin` 이 이 서버와 같은지 비교한다.
/// 둘 다 없는 요청은 브라우저가 아니므로 쿠키를 훔쳐 쓸 수 없다.
pub async fn block_cross_origin(req: Request, next: Next) -> Response {
    if matches!(*req.method(), Method::GET | Method::HEAD | Method::OPTIONS) || same_origin(req.headers()) {
        return next.run(req).await;
    }
    view::error_page(StatusCode::FORBIDDEN, "다른 사이트에서 보낸 요청입니다", "이 사이트의 화면에서 다시 시도해 주세요.").into_response()
}

fn same_origin(headers: &HeaderMap) -> bool {
    let get = |name: &str| headers.get(name).and_then(|v| v.to_str().ok());
    if let Some(site) = get("sec-fetch-site") {
        return matches!(site, "same-origin" | "none");
    }
    let Some(origin) = get("origin") else { return true };
    let host = origin.split_once("://").map(|(_, h)| h);
    host.is_some() && host == get("host")
}

/// 로그인 뒤 이동할 주소가 이 사이트 안인지 확인한다. 밖으로 보내는 주소는 버린다
pub fn safe_next(next: Option<&str>, fallback: &str) -> String {
    match next {
        Some(n) if n.starts_with('/') && !n.starts_with("//") && !n.contains('\\') && !n.contains(['\r', '\n']) => n.to_string(),
        _ => fallback.to_string(),
    }
}

/// 개인정보 접근기록. 직원이 고객 정보를 볼 때마다 남긴다
pub async fn log_access(state: &AppState, staff: &Staff, customer_id: i64, purpose: &str, menu: &str, ip: IpAddr) -> Result<()> {
    let c = state.pool.get().await?;
    exec(
        &c,
        "INSERT INTO audit.personal_data_access_log (accessed_at, user_id, customer_id, access_type, purpose_code, menu_code, client_ip) \
         VALUES (now(), $1, $2, '01', $3, $4, $5::text::inet)",
        &[&staff.user_id, &customer_id, &purpose, &menu, &ip.to_string()],
    )
    .await?;
    Ok(())
}

/// 로그인·로그아웃 감사로그(직원)
pub async fn log_staff_session(state: &AppState, user_id: &str, action: &str, ip: IpAddr) -> Result<()> {
    let c = state.pool.get().await?;
    db::exec(
        &c,
        "INSERT INTO audit.audit_log (logged_at, user_id, action_type, target_schema, target_table, target_key, client_ip, app_name) \
         VALUES (now(), $1, $2, 'common', 'app_user', $1, $3::text::inet, 'lifeins-web')",
        &[&user_id, &action, &ip.to_string()],
    )
    .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn headers(pairs: &[(&'static str, &str)]) -> HeaderMap {
        pairs.iter().map(|(k, v)| (header::HeaderName::from_static(k), v.parse().unwrap())).collect()
    }

    #[test]
    fn cross_origin_posts_are_rejected() {
        assert!(same_origin(&headers(&[("sec-fetch-site", "same-origin")])));
        assert!(!same_origin(&headers(&[("sec-fetch-site", "cross-site"), ("host", "a"), ("origin", "http://a")])));
        assert!(!same_origin(&headers(&[("sec-fetch-site", "same-site")])));
        assert!(same_origin(&headers(&[("origin", "http://localhost:8080"), ("host", "localhost:8080")])));
        assert!(!same_origin(&headers(&[("origin", "http://evil.example"), ("host", "localhost:8080")])));
        assert!(!same_origin(&headers(&[("origin", "null"), ("host", "localhost:8080")])));
    }

    #[test]
    fn next_must_stay_on_site() {
        assert_eq!(safe_next(Some("/my/claims?x=1"), "/my"), "/my/claims?x=1");
        for bad in ["//evil.example", "https://evil.example", "/\\evil.example", "javascript:alert(1)", "/a\r\nSet-Cookie: x"] {
            assert_eq!(safe_next(Some(bad), "/my"), "/my", "{bad}");
        }
    }

    #[test]
    fn reads_only_the_named_cookie() {
        let h = headers(&[("cookie", "x=1; cb_session=abc; cb_staff=def")]);
        assert_eq!((cookie(&h, "cb_session"), cookie(&h, "cb_staff"), cookie(&h, "cb")), (Some("abc"), Some("def"), None));
    }

    #[tokio::test]
    async fn password_round_trip() {
        let hash = hash_password("구름처럼-단단하게1a".into()).await.unwrap();
        assert!(hash.starts_with("$argon2id$"));
        assert!(verify_password("구름처럼-단단하게1a".into(), Some(hash.clone())).await.unwrap());
        assert!(!verify_password("틀린 비밀번호".into(), Some(hash)).await.unwrap());
        assert!(!verify_password("아무거나".into(), None).await.unwrap(), "해시가 없으면 언제나 실패");
    }

    #[test]
    fn password_rules() {
        assert!(password_problem("short1", "me").is_some());
        assert!(password_problem("onlyletters", "me").is_some());
        assert!(password_problem("hong1234567", "hong").is_some());
        assert!(password_problem("bluecloud-2026", "hong").is_none());
    }
}
