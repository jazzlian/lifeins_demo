//! DB 접근 도우미. 조회 결과를 구조체로 옮기고, 거래마다 누가 바꿨는지 DB 에 알려 준다.

use std::time::Duration;

use anyhow::{Context, Result};
use deadpool_postgres::{GenericClient, Manager, ManagerConfig, Object, Pool, RecyclingMethod, Runtime, Transaction};
use tokio_postgres::types::ToSql;
use tokio_postgres::{Config, NoTls, Row};

pub type Params<'a> = &'a [&'a (dyn ToSql + Sync)];

/// 조회 결과 한 행을 담는 구조체를 정의한다. 필드 이름은 SQL 의 컬럼 이름과 같아야 한다.
#[macro_export]
macro_rules! row_struct {
    ($(#[$meta:meta])* $vis:vis struct $name:ident { $($(#[$fmeta:meta])* $fvis:vis $field:ident : $ty:ty),* $(,)? }) => {
        $(#[$meta])*
        #[derive(Debug, Clone)]
        $vis struct $name { $($(#[$fmeta])* $fvis $field: $ty),* }
        impl From<&tokio_postgres::Row> for $name {
            fn from(row: &tokio_postgres::Row) -> Self {
                Self { $($field: row.get(stringify!($field))),* }
            }
        }
    };
}

pub fn pool(mut config: Config, max_size: usize) -> Result<Pool> {
    config.application_name("lifeins-web").options("-c timezone=Asia/Seoul -c statement_timeout=30s -c client_min_messages=warning");
    let manager = Manager::from_config(config, NoTls, ManagerConfig { recycling_method: RecyclingMethod::Fast });
    Pool::builder(manager)
        .max_size(max_size)
        .runtime(Runtime::Tokio1)
        .wait_timeout(Some(Duration::from_secs(10)))
        .create_timeout(Some(Duration::from_secs(10)))
        .build()
        .context("연결 풀을 만들 수 없습니다")
}

pub async fn all<T: for<'r> From<&'r Row>>(c: &impl GenericClient, sql: &str, params: Params<'_>) -> Result<Vec<T>> {
    let stmt = c.prepare_cached(sql).await?;
    Ok(c.query(&stmt, params).await?.iter().map(T::from).collect())
}

pub async fn opt<T: for<'r> From<&'r Row>>(c: &impl GenericClient, sql: &str, params: Params<'_>) -> Result<Option<T>> {
    let stmt = c.prepare_cached(sql).await?;
    Ok(c.query_opt(&stmt, params).await?.as_ref().map(T::from))
}

pub async fn one<T: for<'r> From<&'r Row>>(c: &impl GenericClient, sql: &str, params: Params<'_>) -> Result<T> {
    let stmt = c.prepare_cached(sql).await?;
    Ok(T::from(&c.query_one(&stmt, params).await?))
}

/// 값 하나만 조회한다
pub async fn value<T: for<'r> tokio_postgres::types::FromSql<'r>>(c: &impl GenericClient, sql: &str, params: Params<'_>) -> Result<T> {
    let stmt = c.prepare_cached(sql).await?;
    Ok(c.query_one(&stmt, params).await?.try_get(0)?)
}

pub async fn value_opt<T: for<'r> tokio_postgres::types::FromSql<'r>>(
    c: &impl GenericClient,
    sql: &str,
    params: Params<'_>,
) -> Result<Option<T>> {
    let stmt = c.prepare_cached(sql).await?;
    Ok(match c.query_opt(&stmt, params).await? {
        Some(row) => row.try_get(0)?,
        None => None,
    })
}

pub async fn exec(c: &impl GenericClient, sql: &str, params: Params<'_>) -> Result<u64> {
    let stmt = c.prepare_cached(sql).await?;
    Ok(c.execute(&stmt, params).await?)
}

/// 고객이 스스로 처리한 변경에 남기는 사용자 표시(생성 데이터와 같은 값)
pub const SELF_SERVICE: &str = "CUSTOMER_SELF";

/// 변경 주체를 DB 에 알려 주고 트랜잭션을 시작한다. 트리거가 이 값을 상태이력과 감사로그에 남긴다.
pub async fn begin<'a>(client: &'a mut Object, actor: &str) -> Result<Transaction<'a>> {
    let tx = client.transaction().await?;
    exec(&tx, "SELECT set_config('lifeins.user_id', $1, true)", &[&actor]).await?;
    Ok(tx)
}

/// 이어지는 계약 상태 변경의 사유. 트리거가 상태이력에 기록한다
pub async fn set_reason(tx: &Transaction<'_>, reason: &str) -> Result<()> {
    exec(tx, "SELECT set_config('lifeins.reason', $1, true)", &[&reason]).await?;
    Ok(())
}
