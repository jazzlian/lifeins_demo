//! 데이터베이스 구축 순서

use std::fs::File;
use std::io::Write;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail};
use chrono::Local;
use tokio_postgres::Client;

use crate::connect::Server;
use crate::psql::script::{quote_ident, quote_literal};
use crate::psql::table::ResultTable;
use crate::psql::{Runner, Sink};
use crate::repo_sql;

#[derive(Debug, Clone)]
pub struct BuildOptions {
    pub dbname: String,
    /// 데이터 규모 배수. SQL 에 그대로 들어가므로 입력한 문자열을 유지한다.
    pub scale: String,
    pub reserve_months: u32,
    /// `false` 면 이미 있는 데이터베이스에 적재한다
    pub create: bool,
    /// 기존 데이터베이스를 지우고 다시 만든다
    pub drop: bool,
}

impl BuildOptions {
    fn validate(&self) -> Result<()> {
        let digits = self.scale.chars().all(|c| c.is_ascii_digit() || c == '.');
        match self.scale.parse::<f64>() {
            Ok(v) if digits && (0.001..=100.0).contains(&v) => {}
            _ => bail!("규모(-s)는 0.001 ~ 100 사이의 숫자여야 합니다: {}", self.scale),
        }
        if !(1..=20).contains(&self.reserve_months) {
            bail!("준비금 스냅샷 개월 수(-m)는 1 ~ 20 이어야 합니다"); // 스냅샷 파티션은 2025-01 부터 있다
        }
        Ok(())
    }
}

/// 진행 상황은 화면에, 결과와 소요시간은 로그 파일에 남긴다
struct Progress<'a> {
    log: &'a mut File,
}

impl Sink for Progress<'_> {
    fn echo(&mut self, text: &str) {
        println!("     {}", text.trim_end());
        writeln!(self.log, "{text}").ok();
    }
    fn table(&mut self, table: &ResultTable) {
        writeln!(self.log, "{}", table.render()).ok();
    }
    fn timing(&mut self, elapsed: Duration) {
        writeln!(self.log, "Time: {:.3} ms", elapsed.as_secs_f64() * 1000.0).ok();
    }
}

struct Pipeline {
    log: File,
    log_path: PathBuf,
}

impl Pipeline {
    async fn step(&mut self, client: &Client, title: &str, name: &str, sql: &str, vars: &[(&str, String)]) -> Result<()> {
        println!("-- [{}] {title}", Local::now().format("%H:%M:%S"));
        writeln!(self.log, "\n== {title}").ok();
        let started = Instant::now();
        let mut runner = Runner::new(client, Progress { log: &mut self.log });
        for (k, v) in vars {
            runner = runner.var(k, v);
        }
        if let Err(e) = runner.run(name, sql).await {
            writeln!(self.log, "!! 실패: {e:#}").ok();
            return Err(e.context(format!("{title} 실패 (로그: {})", self.log_path.display())));
        }
        println!("   완료 ({}초)", started.elapsed().as_secs());
        Ok(())
    }
}

async fn exists(client: &Client, dbname: &str) -> Result<bool> {
    Ok(client.query_opt("SELECT 1 FROM pg_database WHERE datname = $1", &[&dbname]).await?.is_some())
}

/// (단계 이름, 로그에 적는 파일, SQL, 변수)
type Step<'a> = (&'a str, &'a str, &'a str, &'a [(&'a str, String)]);

/// 구축 전체를 실행한다. 단계마다 새 세션을 쓴다(난수 시드와 SET 이 다음 단계로 새지 않게).
pub async fn build(server: &Server, opt: &BuildOptions) -> Result<()> {
    opt.validate()?;
    let log_path = PathBuf::from(format!("build_{}.log", Local::now().format("%Y%m%d_%H%M%S")));
    let log = File::create(&log_path).with_context(|| format!("로그 파일을 만들 수 없습니다: {}", log_path.display()))?;
    let started = Instant::now();
    println!(
        "== {} 구축 시작: {}:{} (사용자 {}), 규모 {}, 준비금 {}개월, 로그 {}",
        opt.dbname,
        server.host,
        server.port,
        server.user,
        opt.scale,
        opt.reserve_months,
        log_path.display()
    );
    let mut p = Pipeline { log, log_path };
    let db = quote_ident(&opt.dbname);

    if opt.create {
        let admin = server.connect("postgres").await?;
        if exists(&admin, &opt.dbname).await? {
            if !opt.drop {
                bail!(
                    "데이터베이스 {} 가 이미 있습니다. 지우고 다시 만들려면 --drop, 비어 있는 DB 에 적재하려면 --no-create 를 붙이세요.",
                    opt.dbname
                );
            }
            p.step(&admin, "기존 데이터베이스 삭제", "drop", &format!("DROP DATABASE {db};"), &[])
                .await
                .context("DataGrip 같은 다른 프로그램이나 사이트(lifeins serve)가 접속해 있으면 먼저 끊으세요")?;
        }
        if opt.dbname == "lifeins" {
            p.step(&admin, "00. 데이터베이스 생성", "sql/00_create_database.sql", repo_sql!("sql/00_create_database.sql"), &[]).await?;
        } else {
            let sql = format!(
                "CREATE DATABASE {db} ENCODING 'UTF8' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0;\nALTER DATABASE {db} SET timezone TO 'Asia/Seoul';"
            );
            p.step(&admin, "00. 데이터베이스 생성", "create", &sql, &[]).await?;
        }
    }

    let sf = [("sf", opt.scale.clone())];
    let gen_vars = [("sf", opt.scale.clone()), ("reserve_months", opt.reserve_months.to_string())];
    let steps: [Step<'_>; 8] = [
        ("01. 스키마/테이블 생성", "sql/01_schema.sql", repo_sql!("sql/01_schema.sql"), &[]),
        ("02. 파티션 생성", "sql/02_partitions.sql", repo_sql!("sql/02_partitions.sql"), &[]),
        ("03. 기준정보 적재", "sql/03_reference_data.sql", repo_sql!("sql/03_reference_data.sql"), &sf),
        ("04. 대량 업무 데이터 생성", "sql/04_generate_data.sql", repo_sql!("sql/04_generate_data.sql"), &gen_vars),
        ("05. 제약조건/인덱스 생성", "sql/05_constraints_indexes.sql", repo_sql!("sql/05_constraints_indexes.sql"), &[]),
        ("06. 뷰/함수/트리거 생성", "sql/06_views_functions.sql", repo_sql!("sql/06_views_functions.sql"), &[]),
        ("08. 생성 헬퍼 스키마(gen) 정리", "cleanup", "DROP SCHEMA IF EXISTS gen CASCADE;", &[]),
        // 데이터 파티션은 2026-12 까지다. 실행일 기준 앞으로 3개월분을 미리 만든다.
        ("09. 향후 3개월 파티션 준비", "partitions", "SELECT * FROM common.fn_ensure_future_partitions(3);", &[]),
    ];
    for (title, name, sql, vars) in steps {
        let client = server.connect(&opt.dbname).await?;
        p.step(&client, title, name, sql, vars).await?;
    }
    let secs = started.elapsed().as_secs();
    println!("== 구축 완료: {}분 {}초", secs / 60, secs % 60);
    Ok(())
}

/// Ctrl+C 를 누르면 서버에서 실행 중인 문장까지 취소하기 위한 도우미
pub async fn cancel_running(server: &Server, dbname: &str) {
    let Ok(admin) = server.connect("postgres").await else { return };
    let sql = format!(
        "SELECT pg_cancel_backend(pid) FROM pg_stat_activity WHERE application_name = 'lifeins' AND datname = {} AND pid <> pg_backend_pid()",
        quote_literal(dbname)
    );
    admin.simple_query(&sql).await.ok();
}
