//! 보험 업무 규칙과 거래. 화면(pages)은 여기 있는 함수만 불러 데이터를 바꾼다.

pub mod application;
pub mod billing;
pub mod claim;
pub mod closing;
pub mod codes;
pub mod policy;
pub mod pricing;
pub mod product;
pub mod underwriting;

use anyhow::Result;
use deadpool_postgres::GenericClient;

use crate::db::exec;

/// 고객에게 알림을 보낸다. `kind` 는 NOTIFICATION_TYPE 코드
pub async fn notify(c: &impl GenericClient, customer_id: i64, kind: &str, title: &str, body: &str, link: &str) -> Result<()> {
    exec(
        c,
        "INSERT INTO digital.notification (customer_id, notification_type, title, body, link_path, sent_at) \
         SELECT $1, $2, $3, $4, $5, common.fn_business_now() \
          WHERE EXISTS (SELECT 1 FROM digital.online_account WHERE customer_id = $1 AND account_status = '01')",
        &[&customer_id, &kind, &title, &body, &link],
    )
    .await?;
    Ok(())
}

/// 본인인증 결과. 이 사이트는 실제 인증기관에 연결하지 않으므로 늘 성공으로 남긴다
pub async fn record_verification(c: &impl GenericClient, customer_id: i64, purpose: &str, method: &str) -> Result<()> {
    exec(
        c,
        "INSERT INTO digital.identity_verification (customer_id, purpose_code, method_code, result_code, verified_at) \
         VALUES ($1, $2, $3, '01', common.fn_business_now())",
        &[&customer_id, &purpose, &method],
    )
    .await?;
    Ok(())
}

/// 전자서명. 서명한 문서 내용의 해시를 남겨 나중에 문서가 바뀌었는지 확인할 수 있게 한다
pub async fn sign(c: &impl GenericClient, customer_id: i64, document: &str, target: (&str, i64), content: &str, ip: &str) -> Result<()> {
    let hash = crate::auth::document_hash(content);
    exec(
        c,
        "INSERT INTO digital.electronic_signature (customer_id, document_type, target_type, target_id, document_hash, signed_at, client_ip) \
         VALUES ($1, $2, $3, $4, $5, common.fn_business_now(), $6::text::inet)",
        &[&customer_id, &document, &target.0, &target.1, &hash, &ip],
    )
    .await?;
    Ok(())
}
