//! 공통코드. 실행 중에 바뀌지 않으므로 시작할 때 한 번 읽어 둔다.

use std::collections::HashMap;

use anyhow::Result;
use deadpool_postgres::GenericClient;

use crate::db::all;
use crate::row_struct;
use crate::view::{Opt, options};

row_struct! {
    pub struct Code {
        pub code_group_id: String,
        pub code: String,
        pub code_name: String,
        pub attr1: Option<String>,
    }
}

pub struct Codes(HashMap<String, Vec<Code>>);

impl Codes {
    pub async fn load(c: &impl GenericClient) -> Result<Self> {
        let rows: Vec<Code> = all(
            c,
            "SELECT code_group_id, code, code_name, attr1 FROM common.code WHERE use_yn = 'Y' ORDER BY code_group_id, sort_order, code",
            &[],
        )
        .await?;
        let mut groups: HashMap<String, Vec<Code>> = HashMap::new();
        for row in rows {
            groups.entry(row.code_group_id.clone()).or_default().push(row);
        }
        Ok(Self(groups))
    }

    pub fn list(&self, group: &str) -> &[Code] {
        self.0.get(group).map_or(&[], Vec::as_slice)
    }
    fn find(&self, group: &str, code: &str) -> Option<&Code> {
        self.list(group).iter().find(|c| c.code == code)
    }
    pub fn has(&self, group: &str, code: &str) -> bool {
        self.find(group, code).is_some()
    }
    pub fn name(&self, group: &str, code: &str) -> &str {
        self.find(group, code).map_or("", |c| &c.code_name)
    }
    pub fn attr(&self, group: &str, code: &str) -> Option<&str> {
        self.find(group, code)?.attr1.as_deref()
    }
    pub fn options(&self, group: &str, current: &str) -> Vec<Opt> {
        options(self.list(group).iter().map(|c| (&c.code, &c.code_name)), current)
    }
    /// 은행(BANK) 또는 카드사(CARD)만
    pub fn institutions(&self, kind: &str, current: &str) -> Vec<Opt> {
        options(self.list("BANK_CODE").iter().filter(|c| c.attr1.as_deref() == Some(kind)).map(|c| (&c.code, &c.code_name)), current)
    }
}
