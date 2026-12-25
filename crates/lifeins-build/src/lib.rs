//! lifeins 데이터베이스 구축·검증.
//!
//! 데이터 생성 로직은 `sql/` 의 스크립트에 있고, 이 크레이트는 그것을 psql 없이 실행한다.
//! 스크립트는 실행파일에 들어가므로 배포할 때 `sql/` 폴더가 없어도 된다.

pub mod connect;
pub mod pipeline;
pub mod psql;
pub mod queries;
pub mod verify;

/// 저장소 루트 기준 경로의 SQL 파일을 실행파일에 넣는다
macro_rules! repo_sql {
    ($path:literal) => {
        include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../../", $path))
    };
}
pub(crate) use repo_sql;
