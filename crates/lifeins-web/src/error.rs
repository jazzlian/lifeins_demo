//! 요청 처리 오류. 사용자에게는 할 수 있는 행동을 알려 주고, 내부 원인은 로그에만 남긴다.

use axum::http::StatusCode;
use axum::response::{IntoResponse, Redirect, Response};
use tokio_postgres::error::SqlState;

use crate::view;

pub enum AppError {
    /// 없거나, 볼 권한이 없는 대상. 둘을 구분하지 않아 번호를 바꿔 가며 존재 여부를 알아낼 수 없다
    NotFound,
    Forbidden,
    /// 업무 규칙에 어긋나는 요청. 메시지를 그대로 보여 준다
    Rule(String),
    /// 로그인이 필요하면 돌아올 주소와 함께 로그인 화면으로 보낸다
    Login {
        staff: bool,
        next: String,
    },
    Internal(anyhow::Error),
}

pub type AppResult<T = Response> = Result<T, AppError>;

/// 업무 규칙 위반으로 처리를 멈춘다
pub fn rule<T>(message: impl Into<String>) -> AppResult<T> {
    Err(AppError::Rule(message.into()))
}

impl<E: Into<anyhow::Error>> From<E> for AppError {
    fn from(e: E) -> Self {
        let e = e.into();
        // 화면에서 미리 거르지 못한 입력값. 서버가 고장 난 것이 아니므로 고칠 방법을 알려 준다
        let state = e.downcast_ref::<tokio_postgres::Error>().and_then(|e| e.code()).cloned();
        if state == Some(SqlState::CHARACTER_NOT_IN_REPERTOIRE) {
            AppError::Rule("입력한 내용에 쓸 수 없는 문자가 있습니다. 지우고 다시 입력해 주세요.".into())
        } else if state == Some(SqlState::STRING_DATA_RIGHT_TRUNCATION) {
            AppError::Rule("입력한 내용이 너무 깁니다. 줄여서 다시 입력해 주세요.".into())
        } else if state == Some(SqlState::UNIQUE_VIOLATION) {
            tracing::warn!("{e:?}");
            AppError::Rule("같은 내용이 방금 등록되었습니다. 화면을 새로 고쳐 확인해 주세요.".into())
        } else if [SqlState::QUERY_CANCELED, SqlState::T_R_DEADLOCK_DETECTED].into_iter().any(|s| state == Some(s)) {
            tracing::warn!("{e:?}");
            AppError::Rule("다른 처리와 겹쳐 끝내지 못했습니다. 잠시 뒤 다시 시도해 주세요.".into())
        } else {
            AppError::Internal(e)
        }
    }
}

impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        match self {
            AppError::NotFound => {
                view::error_page(StatusCode::NOT_FOUND, "찾는 화면이 없습니다", "주소가 바뀌었거나, 볼 수 있는 권한이 없는 내용입니다.")
            }
            AppError::Forbidden => {
                view::error_page(StatusCode::FORBIDDEN, "이 업무를 처리할 권한이 없습니다", "담당 업무가 맞는지 확인해 주세요.")
            }
            AppError::Rule(message) => view::error_page(StatusCode::UNPROCESSABLE_ENTITY, "처리할 수 없습니다", &message),
            AppError::Login { staff, next } => {
                let base = if staff { "/staff/login" } else { "/login" };
                Redirect::to(&format!("{base}?next={}", view::encode_query(&next))).into_response()
            }
            AppError::Internal(e) => {
                tracing::error!("{e:?}");
                view::error_page(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    "일시적인 오류가 생겼습니다",
                    "처리되지 않았으니 잠시 뒤 다시 시도해 주세요. 같은 오류가 이어지면 고객센터로 알려 주세요.",
                )
            }
        }
    }
}
