//! 주제영역(스키마)별 테이블 정의. 테이블·컬럼을 바꾸려면 여기만 고치고 `lifeins gen all` 을 실행한다.

mod accounting;
mod audit;
mod billing;
mod claim;
mod commission;
mod common;
mod customer;
mod digital;
mod policy;
mod product;
mod reinsurance;
mod sales;
mod service;
mod underwriting;

use crate::dsl::Table;

/// 스키마 순서대로 이어 붙인 전체 테이블
pub fn all() -> Vec<Table> {
    let mut v = Vec::new();
    v.extend(common::tables());
    v.extend(customer::tables());
    v.extend(product::tables());
    v.extend(sales::tables());
    v.extend(underwriting::tables());
    v.extend(policy::tables());
    v.extend(billing::tables());
    v.extend(claim::tables());
    v.extend(commission::tables());
    v.extend(reinsurance::tables());
    v.extend(accounting::tables());
    v.extend(service::tables());
    v.extend(audit::tables());
    v.extend(digital::tables());
    v
}
