//! 검증: `07_verify.sql` 리포트와 `40_reconciliation.sql` 대사

use anyhow::Result;
use tokio_postgres::Client;

use crate::psql::table::ResultTable;
use crate::psql::{Runner, Sink};
use crate::queries;
use crate::repo_sql;

struct Print;

impl Sink for Print {
    fn echo(&mut self, text: &str) {
        println!("{text}");
    }
    fn table(&mut self, table: &ResultTable) {
        println!("{}", table.render());
    }
}

/// 행수 · 용량 · 파티션 · 업무 분포 리포트를 출력한다
pub async fn report(client: &Client) -> Result<()> {
    Runner::new(client, Print).run("sql/07_verify.sql", repo_sql!("sql/07_verify.sql")).await
}

#[derive(Default)]
struct Collect(Vec<ResultTable>);

impl Sink for &mut Collect {
    fn table(&mut self, table: &ResultTable) {
        self.0.push(table.clone());
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Check {
    pub group: String,
    pub item: String,
    pub value: String,
    /// `None` 은 참고용 항목
    pub ok: Option<bool>,
}

/// 업무 원장 사이의 대사 결과. 참고용(기준일 이후 데이터)을 뺀 모든 값이 0 이어야 정상이다.
pub async fn reconcile(client: &Client) -> Result<Vec<Check>> {
    let mut out = Vec::new();
    for q in queries::list().into_iter().filter(|q| q.id.starts_with("40-")) {
        let mut collected = Collect::default();
        Runner::new(client, &mut collected).run(q.file, &q.sql).await?;
        for table in &collected.0 {
            let item = ["점검항목", "항목", "구분"].iter().find_map(|c| table.column(c));
            let value = ["건수", "차이"].iter().find_map(|c| table.column(c));
            let (Some(item), Some(value)) = (item, value) else { continue };
            for row in &table.rows {
                let v = row[value].clone().unwrap_or_default();
                out.push(Check {
                    group: q.title.clone(),
                    item: row[item].clone().unwrap_or_default(),
                    ok: (q.id != "40-06").then(|| v.parse::<f64>() == Ok(0.0)),
                    value: v,
                });
            }
        }
    }
    Ok(out)
}
