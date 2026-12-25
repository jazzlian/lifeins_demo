//! `queries/` 의 업무용 샘플 쿼리를 번호로 찾아 실행한다.

use anyhow::{Result, anyhow, bail};
use tokio_postgres::Client;

use crate::psql::table::ResultTable;
use crate::psql::{Runner, Sink};
use crate::repo_sql;

macro_rules! embed {
    ($($path:literal),* $(,)?) => { &[$(($path, repo_sql!($path))),*] };
}

const FILES: &[(&str, &str)] = embed![
    "queries/01_common.sql",
    "queries/02_customer.sql",
    "queries/03_product.sql",
    "queries/04_sales.sql",
    "queries/05_underwriting.sql",
    "queries/06_policy.sql",
    "queries/07_billing.sql",
    "queries/08_claim.sql",
    "queries/09_commission.sql",
    "queries/10_reinsurance.sql",
    "queries/11_accounting.sql",
    "queries/12_service.sql",
    "queries/13_audit.sql",
    "queries/14_digital.sql",
    "queries/20_tx_new_business.sql",
    "queries/21_tx_policy_service.sql",
    "queries/22_tx_billing.sql",
    "queries/23_tx_claim.sql",
    "queries/24_batch_month_end.sql",
    "queries/30_analysis_profit.sql",
    "queries/31_analysis_persistency.sql",
    "queries/32_analysis_reinsurance.sql",
    "queries/40_reconciliation.sql",
    "queries/41_dba.sql",
];

#[derive(Debug, Clone)]
pub struct Query {
    /// `06-06` 형식의 번호. 트랜잭션 예제(20~24)는 파일 번호 두 자리
    pub id: String,
    pub title: String,
    pub file: &'static str,
    pub sql: String,
}

/// 전체 샘플 쿼리 목록
pub fn list() -> Vec<Query> {
    let mut out = Vec::new();
    for (file, text) in FILES {
        let text = text.replace("\r\n", "\n");
        let mut found: Vec<Query> = Vec::new();
        for line in text.lines() {
            let header = line.strip_prefix("-- [").and_then(|r| r.split_once(']'));
            if let Some((id, title)) = header.filter(|(id, _)| id.len() == 5 && id.as_bytes()[2] == b'-') {
                found.push(Query { id: id.into(), title: title.trim().into(), file, sql: String::new() });
            }
            if let Some(q) = found.last_mut() {
                q.sql.push_str(line);
                q.sql.push('\n');
            }
        }
        if found.is_empty() {
            // 번호가 없는 트랜잭션 예제는 파일 전체가 한 덩어리다
            let id = file.trim_start_matches("queries/")[..2].to_string();
            let title = text.lines().nth(1).and_then(|l| l.split_once(". ")).map_or("", |(_, t)| t).to_string();
            found.push(Query { id, title, file, sql: text });
        }
        out.extend(found);
    }
    out
}

struct Print;

impl Sink for Print {
    fn echo(&mut self, text: &str) {
        println!("{text}");
    }
    fn table(&mut self, table: &ResultTable) {
        println!("{}({}행)\n", table.render(), table.rows.len());
    }
}

/// 번호(`06-06`), 파일 번호(`20`), 또는 SQL 파일 경로로 실행한다
pub async fn run(client: &Client, target: &str) -> Result<()> {
    if target.ends_with(".sql") {
        let text = std::fs::read_to_string(target).map_err(|e| anyhow!("{target} 를 읽을 수 없습니다: {e}"))?;
        return Runner::new(client, Print).run(target, &text).await;
    }
    let matched: Vec<_> = list().into_iter().filter(|q| q.id == target || q.id.split('-').next() == Some(target)).collect();
    if matched.is_empty() {
        bail!("쿼리 {target} 이 없습니다. `lifeins query` 로 목록을 확인하세요.");
    }
    for q in matched {
        println!("[{}] {}", q.id, q.title);
        Runner::new(client, Print).run(q.file, &q.sql).await?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn finds_every_numbered_query() {
        let all = super::list();
        let numbered = all.iter().filter(|q| q.id.len() == 5).count();
        assert_eq!((numbered, all.len() - numbered), (212, 5), "queries/README.md 에 적힌 개수와 같아야 한다");
        let q = all.iter().find(|q| q.id == "06-06").unwrap();
        assert!(q.title.contains("해약환급금"), "{}", q.title);
        assert!(all.iter().all(|q| !q.title.is_empty() && crate::psql::script::parse(&q.sql).is_ok()));
    }
}
