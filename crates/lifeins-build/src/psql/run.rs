//! 해석한 스크립트를 순서대로 실행한다. 오류가 나면 바로 멈춘다(`ON_ERROR_STOP=on` 과 같음).

use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow, bail};
use tokio_postgres::error::ErrorPosition;
use tokio_postgres::{Client, SimpleQueryMessage};

use super::script::{self, Item, Vars, parse_bool};
use super::table::ResultTable;

/// 실행 결과를 받는 쪽. 구축은 진행 상황과 로그로, 검증은 화면 출력으로 쓴다.
pub trait Sink {
    fn echo(&mut self, _text: &str) {}
    fn table(&mut self, _table: &ResultTable) {}
    fn timing(&mut self, _elapsed: Duration) {}
    fn command(&mut self, _line: usize, _sql: &str) {}
}

pub struct Runner<'a, S: Sink> {
    client: &'a Client,
    sink: S,
    vars: Vars,
    timing: bool,
}

impl<'a, S: Sink> Runner<'a, S> {
    pub fn new(client: &'a Client, sink: S) -> Self {
        Runner { client, sink, vars: Vars::new(), timing: false }
    }

    /// `psql -v 이름=값`
    pub fn var(mut self, name: &str, value: impl ToString) -> Self {
        self.vars.insert(name.into(), value.to_string());
        self
    }

    pub async fn run(&mut self, name: &str, text: &str) -> Result<()> {
        let items = script::parse(text).with_context(|| format!("{name} 해석 실패"))?;
        // \if 중첩: (이 블록을 실행 중인가, 이미 실행한 가지가 있는가)
        let mut branches: Vec<(bool, bool)> = Vec::new();
        for item in &items {
            let active = branches.iter().all(|(on, _)| *on);
            let outer = branches.iter().rev().skip(1).all(|(on, _)| *on);
            match item {
                Item::If { line, cond } => {
                    let on = active && self.condition(name, *line, cond)?;
                    branches.push((on, on));
                }
                Item::Elif { line, cond } => {
                    let Some((_, taken)) = branches.last().copied() else { bail!("{name}:{line}: 짝이 없는 \\elif") };
                    let on = outer && !taken && self.condition(name, *line, cond)?;
                    branches.pop();
                    branches.push((on, taken || on));
                }
                Item::Else { line } => {
                    let Some((_, taken)) = branches.pop() else { bail!("{name}:{line}: 짝이 없는 \\else") };
                    branches.push((outer && !taken, true));
                }
                Item::Endif { line } => {
                    branches.pop().ok_or_else(|| anyhow!("{name}:{line}: 짝이 없는 \\endif"))?;
                }
                _ if !active => {}
                Item::Set { name, value } => {
                    let value = value.render(&self.vars);
                    self.vars.insert(name.clone(), value);
                }
                Item::Unset(name) => {
                    self.vars.remove(name);
                }
                Item::Echo(text) => self.sink.echo(&text.render(&self.vars)),
                Item::Timing(on) => self.timing = on.unwrap_or(!self.timing),
                Item::Pset(_) => {}
                Item::Statement { line, sql, gset } => {
                    let sql = sql.render(&self.vars);
                    self.statement(name, *line, sql.trim(), gset.as_deref()).await?;
                }
            }
        }
        Ok(())
    }

    fn condition(&self, name: &str, line: usize, cond: &script::Template) -> Result<bool> {
        let text = cond.render(&self.vars);
        parse_bool(&text).ok_or_else(|| anyhow!("{name}:{line}: \\if 조건이 참/거짓이 아닙니다: {text}"))
    }

    async fn statement(&mut self, name: &str, line: usize, sql: &str, gset: Option<&str>) -> Result<()> {
        self.sink.command(line, sql);
        let started = Instant::now();
        let messages = self.client.simple_query(sql).await.map_err(|e| explain(&e, name, line, sql))?;
        let elapsed = started.elapsed();

        let mut tables = Vec::new();
        for message in messages {
            match message {
                SimpleQueryMessage::RowDescription(cols) => {
                    tables.push(ResultTable { columns: cols.iter().map(|c| c.name().to_string()).collect(), rows: Vec::new() })
                }
                SimpleQueryMessage::Row(row) => {
                    if let Some(t) = tables.last_mut() {
                        t.rows.push((0..row.len()).map(|i| row.get(i).map(str::to_string)).collect());
                    }
                }
                _ => {}
            }
        }
        if let Some(prefix) = gset {
            let table = tables.first().ok_or_else(|| anyhow!("{name}:{line}: \\gset 에 쓸 결과가 없습니다"))?;
            let [row] = table.rows.as_slice() else {
                bail!("{name}:{line}: \\gset 은 한 행이어야 하는데 {}행입니다", table.rows.len())
            };
            for (col, value) in table.columns.iter().zip(row) {
                match value {
                    Some(v) => self.vars.insert(format!("{prefix}{col}"), v.clone()),
                    None => self.vars.remove(&format!("{prefix}{col}")),
                };
            }
        } else {
            for table in &tables {
                self.sink.table(table);
            }
        }
        if self.timing {
            self.sink.timing(elapsed);
        }
        Ok(())
    }
}

/// 서버 오류를 스크립트 위치와 함께 읽기 쉽게 만든다
fn explain(e: &tokio_postgres::Error, name: &str, line: usize, sql: &str) -> anyhow::Error {
    let Some(db) = e.as_db_error() else { return anyhow!("{name}:{line}: 서버와 연결이 끊어졌습니다: {e}") };
    // 오류 위치(문장 안 문자 순번)를 스크립트 줄 번호로 바꾼다
    let at = match db.position() {
        Some(ErrorPosition::Original(pos)) => {
            let lead = sql.lines().take_while(|l| l.trim().is_empty() || l.trim_start().starts_with("--")).count();
            let before = sql.chars().take((*pos as usize).saturating_sub(1)).filter(|c| *c == '\n').count();
            line + before.saturating_sub(lead)
        }
        _ => line,
    };
    let mut text = format!("{name}:{at}: {} ({})", db.message(), db.code().code());
    if let Some(d) = db.detail() {
        text += &format!("\n  상세: {d}");
    }
    if let Some(h) = db.hint() {
        text += &format!("\n  힌트: {h}");
    }
    anyhow!(text)
}
