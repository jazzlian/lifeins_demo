//! 주소와 화면을 잇는다

pub mod account;
pub mod apply;
pub mod claims;
pub mod my;
pub mod paper;
pub mod service;
pub mod shop;
pub mod staff;
pub mod support;

use axum::Router;
use axum::routing::get;

use crate::AppState;
use crate::error::AppError;
use crate::view;

pub fn routes() -> Router<AppState> {
    Router::new()
        .merge(shop::routes())
        .merge(account::routes())
        .merge(apply::routes())
        .merge(my::routes())
        .merge(service::routes())
        .merge(claims::routes())
        .merge(support::routes())
        .merge(staff::routes())
        .route("/static/{name}", get(view::asset))
        .fallback(|| async { AppError::NotFound })
}
