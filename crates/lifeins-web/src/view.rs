//! 화면 공통: 레이아웃에 넘기는 값, 표시 형식, 정적 파일, 오류 화면

use askama::Template;
use axum::extract::FromRequestParts;
use axum::http::request::Parts;
use axum::http::{HeaderMap, StatusCode, header};
use axum::response::{Html, IntoResponse, Response};
use chrono::{DateTime, Datelike, FixedOffset, NaiveDate, Utc};

use crate::AppState;
use crate::auth::{self, Customer, Staff};
use crate::error::{AppError, AppResult};

// ---------------------------------------------------------------------------
// 레이아웃
// ---------------------------------------------------------------------------

/// 모든 화면이 함께 쓰는 값
#[derive(Clone, Default)]
pub struct Ui {
    pub title: String,
    /// 지금 보고 있는 메뉴
    pub nav: String,
    pub customer: Option<Customer>,
    pub staff: Option<Staff>,
    pub today: NaiveDate,
    /// 저장이 끝났을 때 한 번 보여 주는 문장
    pub flash: Option<&'static str>,
    pub demo_login: bool,
}

impl Ui {
    async fn load(parts: &Parts, state: &AppState) -> anyhow::Result<Self> {
        let mut segments = parts.uri.path().trim_matches('/').splitn(3, '/');
        let (first, second) = (segments.next().unwrap_or(""), segments.next().unwrap_or(""));
        let nav = if matches!(first, "my" | "staff") && !second.is_empty() { second } else { first };
        let done = parts.uri.query().and_then(|q| q.split('&').find_map(|p| p.strip_prefix("done=")));
        Ok(Ui {
            nav: nav.to_string(),
            today: state.today().await?,
            flash: done.and_then(done_message),
            demo_login: state.config.demo_login,
            ..Ui::default()
        })
    }
    pub fn titled(mut self, title: impl Into<String>) -> Self {
        self.title = title.into();
        self
    }
    pub fn at(&self, nav: &str) -> bool {
        self.nav == nav
    }
    pub fn version(&self) -> &'static str {
        ASSET_VERSION
    }
}

/// 누구나 볼 수 있는 화면
pub struct Visit(pub Ui);

impl FromRequestParts<AppState> for Visit {
    type Rejection = AppError;
    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, AppError> {
        let mut ui = Ui::load(parts, state).await?;
        ui.customer = auth::MaybeCustomer::from_request_parts(parts, state).await?.0;
        Ok(Visit(ui))
    }
}

/// 로그인한 고객만 볼 수 있는 화면
pub struct Member {
    pub me: Customer,
    pub ui: Ui,
}

impl FromRequestParts<AppState> for Member {
    type Rejection = AppError;
    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, AppError> {
        let me = Customer::from_request_parts(parts, state).await?;
        let mut ui = Ui::load(parts, state).await?;
        ui.customer = Some(me.clone());
        Ok(Member { me, ui })
    }
}

/// 직원만 볼 수 있는 화면
pub struct Desk {
    pub staff: Staff,
    pub ui: Ui,
}

impl FromRequestParts<AppState> for Desk {
    type Rejection = AppError;
    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, AppError> {
        let staff = Staff::from_request_parts(parts, state).await?;
        let mut ui = Ui::load(parts, state).await?;
        ui.staff = Some(staff.clone());
        Ok(Desk { staff, ui })
    }
}

/// 저장한 뒤 이동한 화면에 띄우는 문장. 주소에는 코드만 넣어, 주소로 아무 문장이나 띄울 수 없게 한다
fn done_message(code: &str) -> Option<&'static str> {
    Some(match code {
        "saved" => "저장했습니다.",
        "joined" => "회원가입을 마쳤습니다.",
        "quote" => "보험료 설계를 저장했습니다. 30일 동안 여기에서 다시 볼 수 있습니다.",
        "paid" => "보험료를 납입했습니다.",
        "account" => "보험료 납입 계좌를 바꿨습니다.",
        "beneficiary" => "수익자를 바꿨습니다.",
        "loan" => "대출금을 등록 계좌로 보냈습니다.",
        "repaid" => "대출금을 갚았습니다.",
        "withdrawn" => "청약을 철회했습니다. 낸 보험료를 등록 계좌로 돌려드렸습니다.",
        "surrendered" => "계약을 해지하고 해약환급금을 등록 계좌로 보냈습니다.",
        "reinstated" => "계약을 되살렸습니다. 오늘부터 다시 보장합니다.",
        "review" => "신청을 접수했습니다. 심사 결과를 알림으로 보내 드립니다.",
        "claimed" => "보험금 청구를 접수했습니다.",
        "autopaid" => "자동 심사를 마치고 보험금을 바로 지급했습니다.",
        "document" => "서류를 올렸습니다.",
        "canceled" => "취소했습니다.",
        "inquired" => "문의를 등록했습니다. 답변이 오면 알림으로 알려 드립니다.",
        "password" => "비밀번호를 바꿨습니다.",
        "decided" => "심사 결과를 저장하고 고객에게 알렸습니다.",
        "investigate" => "조사 의뢰로 넘겼습니다.",
        "claimpaid" => "보험금을 지급했습니다.",
        "answered" => "답변을 보냈습니다.",
        "closed" => "영업일을 마감했습니다.",
        _ => return None,
    })
}

// ---------------------------------------------------------------------------
// 렌더링
// ---------------------------------------------------------------------------

pub fn render(template: impl Template) -> AppResult {
    Ok(([(header::CACHE_CONTROL, "no-store")], Html(template.render()?)).into_response())
}

/// 입력 오류를 담은 화면. 상태 코드로도 처리되지 않았음을 알린다
pub fn render_invalid(template: impl Template) -> AppResult {
    Ok((StatusCode::UNPROCESSABLE_ENTITY, [(header::CACHE_CONTROL, "no-store")], Html(template.render()?)).into_response())
}

#[derive(Template)]
#[template(path = "error.html")]
struct ErrorPage<'a> {
    ui: Ui,
    heading: &'a str,
    message: &'a str,
}

pub fn error_page(status: StatusCode, heading: &str, message: &str) -> Response {
    let ui = Ui { title: heading.into(), ..Ui::default() };
    let body = ErrorPage { ui, heading, message }.render().unwrap_or_else(|_| heading.to_string());
    (status, [(header::CACHE_CONTROL, "no-store")], Html(body)).into_response()
}

// ---------------------------------------------------------------------------
// 선택 항목
// ---------------------------------------------------------------------------

/// `<option>` 이나 라디오 한 개
#[derive(Clone)]
pub struct Opt {
    pub value: String,
    pub label: String,
    pub selected: bool,
}

pub fn options<V: AsRef<str>, L: AsRef<str>>(list: impl IntoIterator<Item = (V, L)>, current: &str) -> Vec<Opt> {
    list.into_iter().map(|(v, l)| Opt { value: v.as_ref().into(), label: l.as_ref().into(), selected: v.as_ref() == current }).collect()
}

// ---------------------------------------------------------------------------
// 표시 형식
// ---------------------------------------------------------------------------

/// 천 단위 쉼표
pub fn comma(n: i64) -> String {
    let digits = n.unsigned_abs().to_string();
    let mut out = String::with_capacity(digits.len() + digits.len() / 3 + 1);
    if n < 0 {
        out.push('-');
    }
    for (i, c) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(c);
    }
    out
}

/// 1억 5,000만 원처럼 읽기 쉬운 금액. 만 원 단위로 떨어지지 않으면 쉼표만 찍는다
pub fn korean_amount(n: i64) -> String {
    let (eok, man) = (n / 100_000_000, n % 100_000_000 / 10_000);
    if n < 10_000 || n % 10_000 != 0 {
        format!("{}원", comma(n))
    } else if eok == 0 {
        format!("{}만 원", comma(man))
    } else if man == 0 {
        format!("{}억 원", comma(eok))
    } else {
        format!("{}억 {}만 원", comma(eok), comma(man))
    }
}

pub fn seoul(t: DateTime<Utc>) -> DateTime<FixedOffset> {
    t.with_timezone(&FixedOffset::east_opt(9 * 3600).expect("고정 시차"))
}

/// 만 나이
pub fn age_at(birth: NaiveDate, on: NaiveDate) -> i32 {
    on.year() - birth.year() - i32::from((on.month(), on.day()) < (birth.month(), birth.day()))
}

/// 보험기간·납입기간 표시. 999 는 종신
pub fn term_label(years: i16) -> String {
    match years {
        999 => "종신".into(),
        0 => "일시납".into(),
        n => format!("{n}년"),
    }
}

pub fn encode_query(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' | b'/' => out.push(b as char),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

/// 이름 가운데를 가린다(직원 목록 화면)
pub fn mask_name(name: &str) -> String {
    if name == "법정상속인" {
        return name.to_string(); // 사람 이름이 아니다
    }
    let c: Vec<char> = name.chars().collect();
    match c.len() {
        0 | 1 => name.to_string(),
        2 => format!("{}*", c[0]),
        n => format!("{}{}{}", c[0], "*".repeat(n - 2), c[n - 1]),
    }
}

/// 받침에 맞는 조사를 붙인다. 뒤에 붙은 괄호 설명은 건너뛰고 그 앞 글자를 본다
pub fn josa(word: &str, closed: &str, open: &str) -> String {
    let core = if word.ends_with(')') { word.rfind('(').map_or(word, |at| &word[..at]) } else { word };
    let has_final = match core.trim_end().chars().last() {
        Some(c @ '가'..='힣') => !(c as u32 - '가' as u32).is_multiple_of(28),
        Some(c) => matches!(c, '0' | '1' | '3' | '6' | '7' | '8'),
        None => false,
    };
    format!("{word}{}", if has_final { closed } else { open })
}

/// 연락처와 주소의 일부를 가린다
pub fn mask_contact(value: &str) -> String {
    if let Some((id, domain)) = value.split_once('@') {
        return format!("{}***@{domain}", id.chars().take(2).collect::<String>());
    }
    let parts: Vec<&str> = value.split('-').collect();
    if parts.len() == 3 { format!("{}-****-{}", parts[0], parts[2]) } else { value.to_string() }
}

/// 템플릿이 값을 넘길 때 붙는 참조(&, &&)를 벗긴다
pub trait Plain<T> {
    fn plain(&self) -> T;
}

macro_rules! plain {
    ($($t:ty),*) => { $(impl Plain<$t> for $t { fn plain(&self) -> $t { *self } })* };
}
plain!(i64, i16, f64, NaiveDate, DateTime<Utc>, Option<i64>, Option<NaiveDate>, Option<DateTime<Utc>>);

impl<T, U: Plain<T>> Plain<T> for &U {
    fn plain(&self) -> T {
        (**self).plain()
    }
}

/// 템플릿 필터
pub mod filters {
    use askama::{Result, Values, filter_fn};
    use chrono::{DateTime, NaiveDate, Utc};

    use super::{Plain, comma, encode_query, korean_amount, mask_contact, mask_name, seoul, term_label};

    #[filter_fn]
    pub fn won(v: impl Plain<i64>, _: &dyn Values) -> Result<String> {
        Ok(format!("{}원", comma(v.plain())))
    }
    #[filter_fn]
    pub fn num(v: impl Plain<i64>, _: &dyn Values) -> Result<String> {
        Ok(comma(v.plain()))
    }
    #[filter_fn]
    pub fn amount(v: impl Plain<i64>, _: &dyn Values) -> Result<String> {
        Ok(korean_amount(v.plain()))
    }
    /// 값이 없으면 줄표
    #[filter_fn]
    pub fn won_opt(v: impl Plain<Option<i64>>, _: &dyn Values) -> Result<String> {
        Ok(v.plain().map_or_else(|| "–".into(), |n| format!("{}원", comma(n))))
    }
    #[filter_fn]
    pub fn date(v: impl Plain<NaiveDate>, _: &dyn Values) -> Result<String> {
        Ok(v.plain().format("%Y.%m.%d").to_string())
    }
    #[filter_fn]
    pub fn iso(v: impl Plain<NaiveDate>, _: &dyn Values) -> Result<String> {
        Ok(v.plain().format("%Y-%m-%d").to_string())
    }
    #[filter_fn]
    pub fn date_ko(v: impl Plain<NaiveDate>, _: &dyn Values) -> Result<String> {
        Ok(v.plain().format("%Y년 %-m월 %-d일").to_string())
    }
    #[filter_fn]
    pub fn date_opt(v: impl Plain<Option<NaiveDate>>, _: &dyn Values) -> Result<String> {
        Ok(v.plain().map_or_else(|| "–".into(), |d| d.format("%Y.%m.%d").to_string()))
    }
    #[filter_fn]
    pub fn time(v: impl Plain<DateTime<Utc>>, _: &dyn Values) -> Result<String> {
        Ok(seoul(v.plain()).format("%Y.%m.%d %H:%M").to_string())
    }
    #[filter_fn]
    pub fn time_opt(v: impl Plain<Option<DateTime<Utc>>>, _: &dyn Values) -> Result<String> {
        Ok(v.plain().map_or_else(|| "–".into(), |t| seoul(t).format("%Y.%m.%d %H:%M").to_string()))
    }
    #[filter_fn]
    pub fn term(v: impl Plain<i16>, _: &dyn Values) -> Result<String> {
        Ok(term_label(v.plain()))
    }
    /// 주소의 쿼리 값으로 쓸 수 있게 바꾼다
    #[filter_fn]
    pub fn query(v: impl AsRef<str>, _: &dyn Values) -> Result<String> {
        Ok(encode_query(v.as_ref()))
    }
    #[filter_fn]
    pub fn pct(v: impl Plain<f64>, _: &dyn Values) -> Result<String> {
        Ok(format!("{:.1}%", v.plain()))
    }
    #[filter_fn]
    pub fn masked(v: impl AsRef<str>, _: &dyn Values) -> Result<String> {
        Ok(mask_name(v.as_ref()))
    }
    #[filter_fn]
    pub fn contact(v: impl AsRef<str>, _: &dyn Values) -> Result<String> {
        Ok(mask_contact(v.as_ref()))
    }
}

// ---------------------------------------------------------------------------
// 정적 파일: 실행 파일 안에 넣어, 복사할 파일이 하나로 끝나게 한다
// ---------------------------------------------------------------------------

macro_rules! assets {
    ($($name:literal => $mime:literal),* $(,)?) => {
        const ASSETS: &[(&str, &str, &[u8])] = &[$(($name, $mime, include_bytes!(concat!("../static/", $name)))),*];
    };
}

assets! {
    "site.css" => "text/css; charset=utf-8",
    "staff.css" => "text/css; charset=utf-8",
    "site.js" => "text/javascript; charset=utf-8",
    "cb-display.woff2" => "font/woff2",
    "cb-sans-regular.woff2" => "font/woff2",
    "cb-sans-medium.woff2" => "font/woff2",
    "cb-sans-semibold.woff2" => "font/woff2",
    "cloud.svg" => "image/svg+xml",
    "guilloche.svg" => "image/svg+xml",
    "favicon.svg" => "image/svg+xml",
}

/// 주소 뒤에 붙여, 새로 빌드하면 브라우저가 옛 파일을 쓰지 않게 한다
const ASSET_VERSION: &str = env!("LIFEINS_ASSET_HASH");

pub async fn asset(axum::extract::Path(name): axum::extract::Path<String>, headers: HeaderMap) -> Response {
    let Some((_, mime, body)) = ASSETS.iter().find(|a| a.0 == name) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let etag = format!("\"{ASSET_VERSION}\"");
    let cache =
        [(header::ETAG, etag.clone()), (header::CACHE_CONTROL, "public, max-age=604800".into()), (header::CONTENT_TYPE, (*mime).into())];
    if headers.get(header::IF_NONE_MATCH).is_some_and(|v| v.as_bytes() == etag.as_bytes()) {
        return (StatusCode::NOT_MODIFIED, cache).into_response();
    }
    (cache, *body).into_response()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn money() {
        assert_eq!((comma(0), comma(999), comma(1000), comma(-1234567)), ("0".into(), "999".into(), "1,000".into(), "-1,234,567".into()));
        assert_eq!(korean_amount(150_000_000), "1억 5,000만 원");
        assert_eq!(korean_amount(100_000_000), "1억 원");
        assert_eq!(korean_amount(30_000), "3만 원");
        assert_eq!(korean_amount(12_340), "12,340원");
        assert_eq!(korean_amount(5_000), "5,000원");
    }

    #[test]
    fn age_counts_birthday() {
        let d = |y, m, d| NaiveDate::from_ymd_opt(y, m, d).unwrap();
        assert_eq!(age_at(d(1990, 9, 16), d(2026, 9, 15)), 35);
        assert_eq!(age_at(d(1990, 9, 16), d(2026, 9, 16)), 36);
        assert_eq!(age_at(d(2024, 2, 29), d(2025, 2, 28)), 0);
    }

    #[test]
    fn particles_follow_the_final_consonant() {
        assert_eq!(josa("암 진단보험금(일반암)", "을", "를"), "암 진단보험금(일반암)을");
        assert_eq!(josa("실손 질병입원의료비", "은", "는"), "실손 질병입원의료비는");
        assert_eq!((josa("특약 3", "을", "를"), josa("특약 2", "을", "를")), ("특약 3을".into(), "특약 2를".into()));
    }

    #[test]
    fn masks() {
        assert_eq!((mask_name("윤명식"), mask_name("김수"), mask_name("황보관우")), ("윤*식".into(), "김*".into(), "황**우".into()));
        assert_eq!((mask_contact("010-1234-5678"), mask_contact("hong@example.com")), ("010-****-5678".into(), "ho***@example.com".into()));
    }
}
