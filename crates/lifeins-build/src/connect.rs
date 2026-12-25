//! PostgreSQL 접속. 접속 정보는 libpq 와 같은 이름의 환경변수(`PGHOST`, `PGPORT`, `PGUSER`, `PGPASSWORD`)를 쓴다.

use std::io::{IsTerminal, Write};
use std::path::PathBuf;
use std::time::Duration;

use anyhow::{Context, Result, anyhow};
use futures_util::{StreamExt, stream};
use tokio_postgres::error::{Severity, SqlState};
use tokio_postgres::{AsyncMessage, Client, Config, NoTls};

#[derive(Debug, Clone)]
pub struct Server {
    pub host: String,
    pub port: u16,
    pub user: String,
    pub password: Option<String>,
}

impl Server {
    pub fn config(&self, dbname: &str) -> Config {
        let mut c = Config::new();
        c.host(&self.host)
            .port(self.port)
            .user(&self.user)
            .dbname(dbname)
            .application_name("lifeins")
            .connect_timeout(Duration::from_secs(10));
        if let Some(p) = &self.password {
            c.password(p);
        }
        c
    }

    /// 비밀번호가 없으면 pgpass 파일, 그래도 없으면 화면에서 물어본다
    pub async fn resolve_password(mut self, dbname: &str) -> Result<Self> {
        if self.password.is_none() {
            self.password = pgpass(&self, dbname);
        }
        if self.password.is_none()
            && let Err(e) = self.config(dbname).connect(NoTls).await
            && needs_password(&e)
            && std::io::stdin().is_terminal()
        {
            let prompt = format!("{} 사용자의 PostgreSQL 비밀번호: ", self.user);
            self.password = Some(ask_hidden(&prompt)?);
        }
        Ok(self)
    }

    pub async fn connect(&self, dbname: &str) -> Result<Client> {
        let (client, mut connection) = self.config(dbname).connect(NoTls).await.map_err(|e| self.explain(&e, dbname))?;
        tokio::spawn(async move {
            // 연결을 계속 돌리면서 서버가 보내는 경고를 화면에 보여 준다
            let mut messages = stream::poll_fn(move |cx| connection.poll_message(cx));
            while let Some(message) = messages.next().await {
                match message {
                    // severity() 는 서버 언어로 번역되어 온다. 종류는 번역되지 않는 값으로 가린다
                    Ok(AsyncMessage::Notice(n)) if n.parsed_severity() != Some(Severity::Notice) => {
                        eprintln!("   {}: {}", n.severity(), n.message())
                    }
                    Ok(_) => {}
                    Err(_) => break,
                }
            }
        });
        Ok(client)
    }

    pub fn explain(&self, e: &tokio_postgres::Error, dbname: &str) -> anyhow::Error {
        let at = format!("{}:{}", self.host, self.port);
        match e.code() {
            Some(c) if *c == SqlState::INVALID_CATALOG_NAME => {
                anyhow!("데이터베이스 {dbname} 가 없습니다. 먼저 `lifeins build` 로 만드세요.")
            }
            Some(c) if *c == SqlState::INVALID_PASSWORD || *c == SqlState::INVALID_AUTHORIZATION_SPECIFICATION => {
                anyhow!("{at} 로그인 실패(사용자 {}). .env 의 PGUSER, PGPASSWORD 를 확인하세요.", self.user)
            }
            Some(_) => anyhow!("{at} 접속 실패: {}", e.as_db_error().map_or_else(|| e.to_string(), |d| d.message().to_string())),
            None if needs_password(e) => anyhow!("{at} 는 비밀번호가 필요합니다. .env 에 PGPASSWORD 를 적거나 환경변수로 지정하세요."),
            None => {
                let cause = std::error::Error::source(e).map_or_else(|| e.to_string(), ToString::to_string);
                anyhow!("PostgreSQL 서버 {at} 에 연결할 수 없습니다({cause}). 서비스가 켜져 있는지, PGHOST 와 PGPORT 가 맞는지 확인하세요.")
            }
        }
    }
}

/// 화면에 묻고 입력을 감춘다. rpassword 가 문구까지 쓰게 하면 UTF-8 바이트를 그대로 콘솔에 보내
/// 한글 Windows 에서 글자가 깨지므로, 문구는 콘솔 문자집합을 맞춰 주는 eprint! 로 쓴다
fn ask_hidden(prompt: &str) -> Result<String> {
    eprint!("{prompt}");
    std::io::stderr().flush().ok();
    rpassword::read_password().context("비밀번호를 읽지 못했습니다")
}

/// 화면에 보이지 않게 비밀번호를 받는다. 다른 프로그램이 넘겨준 입력이면 한 줄을 읽는다
pub fn prompt_secret(message: &str) -> Result<String> {
    use std::io::BufRead;
    let stdin = std::io::stdin();
    if stdin.is_terminal() {
        return ask_hidden(message);
    }
    let mut line = String::new();
    stdin.lock().read_line(&mut line).context("비밀번호를 읽지 못했습니다")?;
    Ok(line.trim_end_matches(['\r', '\n']).to_string())
}

fn needs_password(e: &tokio_postgres::Error) -> bool {
    e.code().is_none() && std::error::Error::source(e).is_some_and(|s| s.to_string().contains("password missing"))
}

/// `~/.pgpass` (Windows 는 `%APPDATA%\postgresql\pgpass.conf`) 에서 맞는 줄을 찾는다
fn pgpass(server: &Server, dbname: &str) -> Option<String> {
    let path = std::env::var_os("PGPASSFILE").map(PathBuf::from).or_else(|| {
        if cfg!(windows) {
            std::env::var_os("APPDATA").map(|d| PathBuf::from(d).join("postgresql").join("pgpass.conf"))
        } else {
            std::env::var_os("HOME").map(|d| PathBuf::from(d).join(".pgpass"))
        }
    })?;
    find_pgpass(&std::fs::read_to_string(path).ok()?, server, dbname)
}

fn find_pgpass(text: &str, server: &Server, dbname: &str) -> Option<String> {
    let want = [server.host.as_str(), &server.port.to_string(), dbname, &server.user].map(str::to_string);
    text.lines().filter(|l| !l.starts_with('#')).find_map(|line| {
        // 필드 안의 : 와 \ 는 \ 로 이스케이프되어 있다
        let mut fields = vec![String::new()];
        let mut it = line.trim_end_matches('\r').chars();
        while let Some(c) = it.next() {
            match c {
                '\\' => fields.last_mut()?.extend(it.next()),
                ':' if fields.len() < 5 => fields.push(String::new()),
                _ => fields.last_mut()?.push(c),
            }
        }
        let matched = fields.len() == 5 && fields.iter().zip(&want).all(|(f, w)| f == "*" || f == w);
        matched.then(|| fields.pop()).flatten()
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pgpass_rules() {
        let s = Server { host: "localhost".into(), port: 5432, user: "postgres".into(), password: None };
        let text = "# 주석\nother:5432:*:postgres:no\nlocalhost:*:lifeins:postgres:a\\:b\\\\c\n*:*:*:*:last\r\n";
        assert_eq!(find_pgpass(text, &s, "lifeins").as_deref(), Some("a:b\\c"));
        assert_eq!(find_pgpass(text, &s, "postgres").as_deref(), Some("last"));
        assert_eq!(find_pgpass("", &s, "lifeins"), None);
    }
}
