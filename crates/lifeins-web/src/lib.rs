//! 클라우드브로생명 인터넷 보험 사이트.
//!
//! 고객 화면(가입·계약관리·보험금청구)과 직원 화면(심사·지급·상담·마감)을 한 서버에서 제공한다.
//! 화면은 서버에서 만든 HTML 이고, 자바스크립트가 없어도 모든 업무를 처리할 수 있다.

pub mod auth;
pub mod chart;
pub mod db;
pub mod domain;
pub mod error;
pub mod pages;
pub mod view;

use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::Arc;

use anyhow::{Context, Result};
use axum::Router;
use axum::http::{HeaderName, HeaderValue, header};
use axum::middleware;
use chrono::NaiveDate;
use deadpool_postgres::Pool;
use tower::ServiceBuilder;
use tower_http::compression::CompressionLayer;
use tower_http::set_header::SetResponseHeaderLayer;
use tower_http::trace::TraceLayer;

use domain::codes::Codes;

pub struct Config {
    pub listen: SocketAddr,
    /// 비밀번호 없이 골라서 로그인하는 체험 계정을 보여 줄지
    pub demo_login: bool,
    /// HTTPS 뒤에서 돌릴 때 켠다. 쿠키를 HTTPS 로만 보낸다
    pub secure_cookie: bool,
    /// 보험금 청구 서류를 저장할 폴더
    pub upload_dir: PathBuf,
}

#[derive(Clone)]
pub struct AppState {
    pub pool: Pool,
    pub config: Arc<Config>,
    pub codes: Arc<Codes>,
    /// 로그인 화면에 보여 줄 체험 고객
    pub personas: Arc<tokio::sync::Mutex<pages::account::Personas>>,
    /// 직원 첫 화면의 집계
    pub stats: Arc<tokio::sync::Mutex<Option<Arc<pages::staff::Stats>>>>,
}

impl AppState {
    pub async fn new(db: tokio_postgres::Config, config: Config) -> Result<Self> {
        let pool = db::pool(db, 16)?;
        let c = pool.get().await.context("데이터베이스에 연결할 수 없습니다")?;
        let ready: bool = db::value(&c, "SELECT to_regclass('digital.online_account') IS NOT NULL", &[]).await?;
        anyhow::ensure!(ready, "이 데이터베이스에는 사이트가 쓰는 테이블이 없습니다. 먼저 `lifeins build` 로 데이터를 만들어 주세요");
        let codes = Codes::load(&c).await?;
        drop(c);
        Ok(Self { pool, config: Arc::new(config), codes: Arc::new(codes), personas: Arc::default(), stats: Arc::default() })
    }

    /// 지금 영업일. 서버 날짜가 아니라 업무 데이터의 날짜를 쓴다
    pub async fn today(&self) -> Result<NaiveDate> {
        let c = self.pool.get().await?;
        db::value(&c, "SELECT common.fn_business_date()", &[]).await
    }
}

pub fn router(state: AppState) -> Router {
    let secure = |name: &'static str, value: &'static str| {
        SetResponseHeaderLayer::if_not_present(HeaderName::from_static(name), HeaderValue::from_static(value))
    };
    pages::routes()
        .layer(
            ServiceBuilder::new()
                .layer(TraceLayer::new_for_http())
                .layer(CompressionLayer::new())
                .layer(secure(
                    "content-security-policy",
                    "default-src 'self'; img-src 'self' data:; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
                ))
                .layer(secure("x-content-type-options", "nosniff"))
                .layer(secure("referrer-policy", "same-origin"))
                .layer(secure("permissions-policy", "camera=(), microphone=(), geolocation=(), payment=()"))
                .layer(SetResponseHeaderLayer::if_not_present(header::CACHE_CONTROL, HeaderValue::from_static("no-store")))
                .layer(middleware::from_fn(auth::block_cross_origin)),
        )
        .with_state(state)
}

/// 서버를 띄우고 Ctrl+C 를 누를 때까지 요청을 받는다. `ready` 는 주소를 여는 데 성공하면 불린다
pub async fn serve(state: AppState, ready: impl FnOnce()) -> Result<()> {
    let listen = state.config.listen;
    tokio::fs::create_dir_all(&state.config.upload_dir)
        .await
        .with_context(|| format!("서류를 저장할 폴더를 만들 수 없습니다: {}", state.config.upload_dir.display()))?;
    let listener = tokio::net::TcpListener::bind(listen)
        .await
        .with_context(|| format!("{listen} 주소를 열 수 없습니다. 다른 프로그램이 쓰고 있는지 확인해 주세요"))?;
    ready();
    let app = router(state).into_make_service_with_connect_info::<SocketAddr>();
    axum::serve(listener, app).with_graceful_shutdown(async { _ = tokio::signal::ctrl_c().await }).await?;
    Ok(())
}
