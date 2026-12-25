//! 보험금 청구: 계약 고르기 → 청구 내용 → 접수, 진행 확인, 서류 추가

use std::path::PathBuf;

use anyhow::{Context, Result};
use askama::Template;
use axum::extract::{DefaultBodyLimit, Multipart, Path, Query, State};
use axum::http::header;
use axum::response::{IntoResponse, Redirect};
use axum::{Router, routing};
use chrono::NaiveDate;
use deadpool_postgres::GenericClient;

use super::service::payout;
use crate::AppState;
use crate::auth::ClientIp;
use crate::db::{SELF_SERVICE, begin};
use crate::domain::billing::{Account, active_account, sample_account};
use crate::domain::claim::{self, Ask, Assessment, Claim, ClaimLine, Document, NewClaim, NewDocument, Payment, SURGERY_CLASSES};
use crate::domain::notify;
use crate::domain::policy::{self, CoverageRow, Policy};
use crate::domain::pricing::Params;
use crate::error::{AppError, AppResult, rule};
use crate::view::{Member, Opt, Ui, filters, options, render, render_invalid};

/// 한 번에 올릴 수 있는 크기(파일 세 개와 입력값)
const UPLOAD_LIMIT: usize = 32 * 1024 * 1024;
const FILE_LIMIT: usize = 10 * 1024 * 1024;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/my/claims", routing::get(list).post(create).layer(DefaultBodyLimit::max(UPLOAD_LIMIT)))
        .route("/my/claims/new", routing::get(new))
        .route("/my/claims/{id}", routing::get(detail))
        .route("/my/claims/{id}/documents", routing::post(add_documents).layer(DefaultBodyLimit::max(UPLOAD_LIMIT)))
        .route("/my/claims/{id}/documents/{document_id}", routing::get(download))
        .route("/my/claims/{id}/cancel", routing::post(cancel))
}

// ---------------------------------------------------------------------------
// 파일
// ---------------------------------------------------------------------------

struct Upload {
    /// DOCUMENT_TYPE 코드
    kind: String,
    name: String,
    extension: &'static str,
    bytes: Vec<u8>,
}

/// 확장자가 아니라 내용의 첫 바이트로 파일 종류를 확인한다
fn sniff(bytes: &[u8]) -> Option<&'static str> {
    match bytes {
        [0x25, 0x50, 0x44, 0x46, 0x2d, ..] => Some("pdf"),
        [0xff, 0xd8, 0xff, ..] => Some("jpg"),
        [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, ..] => Some("png"),
        _ => None,
    }
}

/// 화면에 보여 줄 파일 이름. 경로와 제어 문자를 없애고 확장자는 실제 종류로 맞춘다
fn clean_name(raw: &str, extension: &str) -> String {
    let base = raw.rsplit(['/', '\\']).next().unwrap_or("");
    let stem = base.rsplit_once('.').map_or(base, |(s, _)| s);
    let stem: String = stem.chars().filter(|c| !c.is_control() && !matches!(c, '<' | '>' | '"' | ':' | '|' | '?' | '*')).take(80).collect();
    format!("{}.{extension}", if stem.trim().is_empty() { "서류" } else { stem.trim() })
}

/// 멀티파트 폼을 입력값과 파일로 나눈다. 파일 칸 이름은 file_{서류코드}
async fn read_form(mut form: Multipart) -> AppResult<(Params, Vec<Upload>)> {
    let mut params = Params::new();
    let mut files = Vec::new();
    let broken = |_| AppError::Rule("파일이 너무 크거나 전송이 끊겼습니다. 파일마다 10MB까지 올릴 수 있습니다.".into());
    while let Some(field) = form.next_field().await.map_err(broken)? {
        let name = field.name().unwrap_or("").to_string();
        if let Some(kind) = name.strip_prefix("file_") {
            let original = field.file_name().unwrap_or("").to_string();
            let bytes = field.bytes().await.map_err(broken)?;
            if bytes.is_empty() {
                continue;
            }
            if bytes.len() > FILE_LIMIT {
                return rule("파일마다 10MB까지 올릴 수 있습니다.");
            }
            let Some(extension) = sniff(&bytes) else { return rule("PDF, JPG, PNG 파일만 올릴 수 있습니다.") };
            files.push(Upload { kind: kind.into(), name: clean_name(&original, extension), extension, bytes: bytes.to_vec() });
        } else {
            params.insert(name, field.text().await.map_err(broken)?);
        }
    }
    Ok((params, files))
}

async fn store(state: &AppState, c: &impl GenericClient, claim_id: i64, files: &[Upload]) -> AppResult<()> {
    for f in files {
        if !state.codes.has("DOCUMENT_TYPE", &f.kind) {
            return rule("서류 종류를 다시 확인해 주세요.");
        }
        let mut raw = [0u8; 16];
        getrandom::fill(&mut raw).map_err(|e| anyhow::anyhow!("난수를 만들 수 없습니다: {e}"))?;
        let key: String = raw.iter().map(|b| format!("{b:02x}")).collect();
        let relative = format!("upload/{claim_id}/{key}.{}", f.extension);
        let path = file_path(state, &relative).context("저장 경로")?;
        tokio::fs::create_dir_all(path.parent().context("상위 폴더")?).await?;
        tokio::fs::write(&path, &f.bytes).await?;
        let document = NewDocument { kind: &f.kind, file_name: &f.name, size: i32::try_from(f.bytes.len())?, path: Some(&relative) };
        claim::add_document(c, claim_id, &document).await?;
    }
    Ok(())
}

/// DB 에 적힌 경로를 실제 파일 경로로 바꾼다. 이 사이트가 만든 꼴(upload/숫자/16진수.확장자)만 받는다
fn file_path(state: &AppState, relative: &str) -> Option<PathBuf> {
    let mut parts = relative.strip_prefix("upload/")?.split('/');
    let (id, name) = (parts.next()?, parts.next()?);
    let safe = parts.next().is_none()
        && id.chars().all(|c| c.is_ascii_digit())
        && !id.is_empty()
        && !name.starts_with('.')
        && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '.');
    safe.then(|| state.config.upload_dir.join(id).join(name))
}

/// 서류를 내려받는다. 고객과 직원 화면이 함께 쓴다
pub async fn send_file(state: &AppState, document: &Document) -> AppResult {
    let path = document.path.as_deref().and_then(|p| file_path(state, p)).ok_or(AppError::NotFound)?;
    let bytes = tokio::fs::read(&path).await.map_err(|_| AppError::NotFound)?;
    let mime = match path.extension().and_then(|e| e.to_str()) {
        Some("pdf") => "application/pdf",
        Some("jpg") => "image/jpeg",
        Some("png") => "image/png",
        _ => "application/octet-stream",
    };
    let disposition = format!("attachment; filename*=UTF-8''{}", crate::view::encode_query(&document.file_name).replace('/', "%2F"));
    Ok(([(header::CONTENT_TYPE, mime.to_string()), (header::CONTENT_DISPOSITION, disposition)], bytes).into_response())
}

// ---------------------------------------------------------------------------
// 목록과 접수
// ---------------------------------------------------------------------------

#[derive(Template)]
#[template(path = "my/claims.html")]
struct Claims {
    ui: Ui,
    claims: Vec<Claim>,
}

async fn list(State(state): State<AppState>, m: Member) -> AppResult {
    let c = state.pool.get().await?;
    render(Claims { claims: claim::of_claimant(&c, m.me.customer_id).await?, ui: m.ui.titled("보험금 청구") })
}

#[derive(Template)]
#[template(path = "my/claim_pick.html")]
struct PickPage {
    ui: Ui,
    policies: Vec<Policy>,
}

/// 청구할 담보 한 줄
struct Row {
    coverage: CoverageRow,
    /// once, days, surgery, teeth, expense
    ask: &'static str,
    value: String,
    choices: Vec<Opt>,
    maximum: i64,
}

#[derive(Template)]
#[template(path = "my/claim_new.html")]
struct NewPage {
    ui: Ui,
    policy: Policy,
    rows: Vec<Row>,
    accident_date: String,
    accidents: Vec<Opt>,
    hospital: String,
    detail: String,
    saved_account: Option<String>,
    other_account: bool,
    banks: Vec<Opt>,
    number: String,
    verifies: Vec<Opt>,
    auto_limit: i64,
    error: Option<String>,
}

fn row(coverage: CoverageRow, params: &Params) -> Row {
    let value = params.get(&format!("c_{}", coverage.policy_coverage_id)).cloned().unwrap_or_default();
    let maximum = i64::from(coverage.max_payment_count.unwrap_or(120));
    let (ask, choices) = match claim::ask(&coverage) {
        Ask::Once => ("once", Vec::new()),
        Ask::Days => ("days", Vec::new()),
        Ask::Teeth => ("teeth", Vec::new()),
        Ask::Expense => ("expense", Vec::new()),
        Ask::SurgeryClass => {
            let mut list = options(
                SURGERY_CLASSES.iter().enumerate().map(|(i, (name, pct))| ((i + 1).to_string(), format!("{name} (가입금액의 {pct}%)"))),
                &value,
            );
            list.insert(0, Opt { value: String::new(), label: "청구 안 함".into(), selected: value.is_empty() });
            ("surgery", list)
        }
    };
    Row { coverage, ask, value, choices, maximum }
}

async fn new_page(state: &AppState, m: Member, policy: Policy, params: &Params, error: Option<String>) -> AppResult {
    let c = state.pool.get().await?;
    let coverages = policy::coverages(&c, policy.policy_id).await?;
    let account = active_account(&c, policy.policy_id).await?.filter(|a| !a.is_card());
    let get = |k: &str| params.get(k).cloned().unwrap_or_default();
    let mut banks = state.codes.institutions("BANK", &get("bank"));
    let blank = !banks.iter().any(|b| b.selected);
    banks.insert(0, Opt { value: String::new(), label: "은행 고르기".into(), selected: blank });
    let accident = if get("accident_type").is_empty() { "01".into() } else { get("accident_type") };
    let page = NewPage {
        rows: coverages.into_iter().filter(claim::is_claimable).map(|c| row(c, params)).collect(),
        accident_date: get("accident_date"),
        accidents: options(state.codes.list("ACCIDENT_TYPE").iter().filter(|a| a.code != "04").map(|a| (&a.code, &a.code_name)), &accident),
        hospital: get("hospital"),
        detail: get("detail"),
        other_account: account.is_none() || get("source") == "other",
        saved_account: account.as_ref().map(Account::text),
        number: if get("account").is_empty() { sample_account() } else { get("account") },
        verifies: state.codes.options("VERIFY_METHOD", "01"),
        auto_limit: crate::db::value(&c, "SELECT common.fn_param('AUTO_CLAIM_LIMIT')::bigint", &[]).await?,
        ui: m.ui.titled("보험금 청구하기"),
        banks,
        policy,
        error,
    };
    if page.error.is_some() { render_invalid(page) } else { render(page) }
}

async fn new(State(state): State<AppState>, m: Member, Query(params): Query<Params>) -> AppResult {
    let c = state.pool.get().await?;
    let Some(id) = params.get("policy").and_then(|v| v.parse().ok()) else {
        let policies = policy::of_holder(&c, m.me.customer_id).await?.into_iter().filter(|p| p.in_force() || p.is_lapsed()).collect();
        return render(PickPage { policies, ui: m.ui.titled("보험금 청구하기") });
    };
    let policy = policy::owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    drop(c);
    new_page(&state, m, policy, &params, None).await
}

async fn create(State(state): State<AppState>, m: Member, ClientIp(ip): ClientIp, form: Multipart) -> AppResult {
    let (params, files) = read_form(form).await?;
    let c = state.pool.get().await?;
    let id: i64 = params.get("policy").and_then(|v| v.parse().ok()).ok_or(AppError::NotFound)?;
    let policy = policy::owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    drop(c);
    match try_create(&state, &m, &policy, &params, &files, &ip.to_string()).await {
        Ok((claim_id, true)) => Ok(Redirect::to(&format!("/my/claims/{claim_id}?done=autopaid")).into_response()),
        Ok((claim_id, false)) => Ok(Redirect::to(&format!("/my/claims/{claim_id}?done=claimed")).into_response()),
        Err(AppError::Rule(e)) => new_page(&state, m, policy, &params, Some(e)).await,
        Err(e) => Err(e),
    }
}

/// 청구를 접수하고, 소액 실손이면 바로 심사해 지급한다
async fn try_create(state: &AppState, m: &Member, policy: &Policy, params: &Params, files: &[Upload], ip: &str) -> AppResult<(i64, bool)> {
    let get = |k: &str| params.get(k).map(|v| v.trim()).unwrap_or("");
    let Ok(accident_date) = get("accident_date").parse::<NaiveDate>() else {
        return rule("다치거나 진단받은 날을 입력해 주세요.");
    };
    if accident_date > m.ui.today {
        return rule("사고일은 오늘보다 뒤일 수 없습니다.");
    }
    if accident_date < policy.contract_date {
        return rule("가입하기 전에 생긴 일은 보장하지 않습니다. 날짜를 다시 확인해 주세요.");
    }
    // 청구권은 3년이 지나면 없어진다(상법 제662조)
    if accident_date < m.ui.today - chrono::Days::new(1096) {
        return rule("사고가 나고 3년이 지난 보험금은 청구할 수 없습니다. 사정이 있으면 고객센터로 문의해 주세요.");
    }
    if !matches!(get("accident_type"), "01" | "02" | "03") {
        return rule("원인을 골라 주세요.");
    }
    let detail: String = get("detail").chars().take(500).collect();
    if detail.is_empty() {
        return rule("무슨 일이 있었는지 적어 주세요.");
    }
    if !state.codes.has("VERIFY_METHOD", get("verify")) {
        return rule("본인인증 방법을 골라 주세요.");
    }
    if files.is_empty() && get("sample").is_empty() {
        return rule("영수증이나 진단서를 하나 이상 올려 주세요. 없으면 연습용 서류로 대신할 수 있습니다.");
    }
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    let policy = policy::lock_owned(&tx, policy.policy_id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    let items = claim::items_from(params, &policy::coverages(&tx, policy.policy_id).await?)?;
    let to = payout(&state.codes, active_account(&tx, policy.policy_id).await?.as_ref(), params)?;
    let hospital: String = get("hospital").chars().take(100).collect();
    let new = NewClaim {
        accident_date,
        accident_type: get("accident_type"),
        hospital: &hospital,
        detail: &detail,
        payout: to,
        verify_method: get("verify"),
        ip,
    };
    let claim_id = claim::receive(&tx, &policy, &new, &items).await?;
    claim::add_document(&tx, claim_id, &NewDocument { kind: "01", file_name: "보험금청구서(전자서명).pdf", size: 0, path: None }).await?;
    store(state, &tx, claim_id, files).await?;
    if files.is_empty() {
        let kind = if items.iter().any(|i| i.expense.is_some()) {
            ("03", "연습용 진료비영수증.pdf")
        } else {
            ("02", "연습용 진단서.pdf")
        };
        claim::add_document(&tx, claim_id, &NewDocument { kind: kind.0, file_name: kind.1, size: 0, path: None }).await?;
    }
    let paid = claim::try_auto_pay(&tx, claim_id).await?;
    if !paid {
        let names: Vec<&str> = items.iter().map(|i| i.name.as_str()).collect();
        let body = format!("{} 청구를 접수했습니다. 심사 결과가 나오면 알려 드리겠습니다.", names.join(", "));
        let body: String = body.chars().take(500).collect();
        notify(&tx, m.me.customer_id, "03", "보험금 청구가 접수되었습니다", &body, &format!("/my/claims/{claim_id}")).await?;
    }
    tx.commit().await?;
    Ok((claim_id, paid))
}

// ---------------------------------------------------------------------------
// 진행 확인
// ---------------------------------------------------------------------------

#[derive(Template)]
#[template(path = "my/claim.html")]
struct ClaimPage {
    ui: Ui,
    claim: Claim,
    lines: Vec<ClaimLine>,
    documents: Vec<Document>,
    assessments: Vec<Assessment>,
    payments: Vec<Payment>,
    has_expense: bool,
}

/// 본인이 청구한 건만
async fn owned(c: &impl GenericClient, id: i64, customer_id: i64) -> Result<Option<Claim>> {
    Ok(claim::find(c, id).await?.filter(|x| x.claimant_id == customer_id))
}

async fn detail(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    let c = state.pool.get().await?;
    let claim = owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    let lines = claim::lines(&c, id).await?;
    render(ClaimPage {
        has_expense: lines.iter().any(|l| l.expense.is_some()),
        documents: claim::documents(&c, id).await?,
        assessments: claim::assessments(&c, id).await?,
        payments: claim::payments(&c, id).await?,
        ui: m.ui.titled("보험금 청구 내용"),
        claim,
        lines,
    })
}

async fn add_documents(State(state): State<AppState>, m: Member, Path(id): Path<i64>, form: Multipart) -> AppResult {
    let (_, files) = read_form(form).await?;
    if files.is_empty() {
        return rule("올릴 파일을 골라 주세요.");
    }
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    let claim = owned(&tx, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    if !claim.is_open() {
        return rule("심사가 끝난 청구에는 서류를 더 올릴 수 없습니다.");
    }
    if claim::documents(&tx, id).await?.len() + files.len() > 20 {
        return rule("서류는 20개까지 올릴 수 있습니다.");
    }
    store(&state, &tx, id, &files).await?;
    tx.commit().await?;
    Ok(Redirect::to(&format!("/my/claims/{id}?done=document")).into_response())
}

async fn download(State(state): State<AppState>, m: Member, Path((id, document_id)): Path<(i64, i64)>) -> AppResult {
    let c = state.pool.get().await?;
    owned(&c, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    let document = claim::documents(&c, id).await?.into_iter().find(|d| d.document_id == document_id).ok_or(AppError::NotFound)?;
    send_file(&state, &document).await
}

async fn cancel(State(state): State<AppState>, m: Member, Path(id): Path<i64>) -> AppResult {
    let mut c = state.pool.get().await?;
    let tx = begin(&mut c, SELF_SERVICE).await?;
    owned(&tx, id, m.me.customer_id).await?.ok_or(AppError::NotFound)?;
    claim::cancel(&tx, id).await?;
    tx.commit().await?;
    Ok(Redirect::to(&format!("/my/claims/{id}?done=canceled")).into_response())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn file_kind_comes_from_content() {
        assert_eq!(sniff(b"%PDF-1.7\n"), Some("pdf"));
        assert_eq!(sniff(&[0xff, 0xd8, 0xff, 0xe0, 0]), Some("jpg"));
        assert_eq!(sniff(&[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1]), Some("png"));
        for bad in [&b"<html>"[..], b"MZ\x90", b"", b"PK\x03\x04"] {
            assert_eq!(sniff(bad), None);
        }
    }

    #[test]
    fn names_lose_paths_and_fake_extensions() {
        assert_eq!(clean_name("진단서.pdf.exe", "pdf"), "진단서.pdf.pdf");
        assert_eq!(clean_name("C:\\Users\\me\\영수증.JPG", "jpg"), "영수증.jpg");
        assert_eq!(clean_name("../../etc/passwd", "png"), "passwd.png");
        assert_eq!(clean_name("", "png"), "서류.png");
        assert_eq!(clean_name("a\r\nb\".pdf", "pdf"), "ab.pdf");
    }
}
