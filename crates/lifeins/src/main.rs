//! lifeins — 생명보험 데모 데이터베이스 구축과 인터넷 생명보험 사이트

mod codegen;

use std::io::IsTerminal;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::process::ExitCode;

use anyhow::{Result, bail};
use clap::{Args, Parser, Subcommand, ValueEnum};
use lifeins_build::connect::{Server, prompt_secret};
use lifeins_build::pipeline::{self, BuildOptions};
use lifeins_build::{queries, verify};
use lifeins_web::{AppState, Config};
use tracing_subscriber::fmt::time::ChronoLocal;

#[derive(Parser)]
#[command(
    name = "lifeins",
    version,
    about = "생명보험 데모 DB 구축과 인터넷 생명보험 사이트",
    disable_help_flag = true,
    subcommand_required = true,
    arg_required_else_help = true
)]
struct Cli {
    /// 도움말
    #[arg(long, action = clap::ArgAction::Help, global = true)]
    help: Option<bool>,
    #[command(subcommand)]
    command: Command,
}

/// 접속 정보. 환경변수나 `.env` 파일로도 지정할 수 있다.
#[derive(Args, Clone)]
struct Connection {
    /// 서버 주소
    #[arg(short = 'h', long, env = "PGHOST", default_value = "localhost", value_name = "HOST")]
    host: String,
    /// 포트
    #[arg(short = 'p', long, env = "PGPORT", default_value_t = 5432)]
    port: u16,
    /// 사용자
    #[arg(short = 'U', long = "user", env = "PGUSER", default_value = "postgres")]
    user: String,
    /// 데이터베이스 이름
    #[arg(short = 'd', long = "dbname", env = "PGDATABASE", default_value = "lifeins")]
    dbname: String,
}

impl Connection {
    fn server(&self) -> Server {
        // 비밀번호는 명령줄 기록에 남지 않도록 옵션으로 받지 않는다
        let password = std::env::var("PGPASSWORD").ok().filter(|p| !p.is_empty());
        Server { host: self.host.clone(), port: self.port, user: self.user.clone(), password }
    }
}

#[derive(Subcommand)]
enum Command {
    /// 데이터베이스를 만들고 가상 데이터를 채운다
    Build {
        #[command(flatten)]
        conn: Connection,
        /// 데이터 규모. 1 이면 약 11GB, 0.1 이면 약 1.3GB
        #[arg(short = 's', long = "scale", default_value = "0.1", value_name = "SF")]
        scale: String,
        /// 책임준비금 월말 스냅샷 개월 수
        #[arg(short = 'm', long, default_value_t = 6)]
        reserve_months: u32,
        /// 데이터베이스를 새로 만들지 않고 이미 있는 빈 DB 에 적재
        #[arg(long, conflicts_with = "drop")]
        no_create: bool,
        /// 기존 데이터베이스를 지우고 다시 만든다(모든 데이터 삭제)
        #[arg(long)]
        drop: bool,
        /// 구축 뒤 검증 리포트를 생략
        #[arg(long)]
        no_verify: bool,
    },
    /// 행수·용량·분포 리포트와 원장 대사를 출력한다
    Verify {
        #[command(flatten)]
        conn: Connection,
        /// 리포트 없이 대사 결과만
        #[arg(long)]
        reconcile_only: bool,
    },
    /// 인터넷 생명보험 사이트를 띄운다(고객 화면과 직원 업무화면)
    Serve {
        #[command(flatten)]
        conn: Connection,
        /// 접속을 받을 주소. 다른 컴퓨터에서도 열려면 0.0.0.0:8080
        #[arg(short = 'l', long, env = "LIFEINS_LISTEN", default_value = "127.0.0.1:8080", value_name = "ADDR")]
        listen: SocketAddr,
        /// 비밀번호 없이 들어가는 체험 로그인. 정하지 않으면 이 컴퓨터에서만 열 때 켜진다
        #[arg(long, env = "LIFEINS_DEMO_LOGIN", value_name = "true|false", action = clap::ArgAction::Set)]
        demo_login: Option<bool>,
        /// 쿠키를 HTTPS 로만 보낸다. HTTPS 프록시 뒤에서 돌릴 때 켠다
        #[arg(long, env = "LIFEINS_SECURE_COOKIE")]
        secure_cookie: bool,
        /// 보험금 청구 서류를 저장할 폴더
        #[arg(long, env = "LIFEINS_UPLOAD_DIR", default_value = "uploads", value_name = "DIR")]
        upload_dir: PathBuf,
    },
    /// 직원의 업무화면 비밀번호를 정한다. 체험 로그인을 끈 사이트에서 쓴다
    StaffPassword {
        #[command(flatten)]
        conn: Connection,
        /// 사번(예: U00741)
        user_id: String,
    },
    /// 업무용 샘플 쿼리를 실행한다. 번호를 빼면 목록을 보여 준다
    Query {
        #[command(flatten)]
        conn: Connection,
        /// 쿼리 번호(06-06), 파일 번호(06), 또는 .sql 파일 경로
        target: Option<String>,
    },
    /// 데이터모델에서 DDL · 데이터 사전 · ERD 를 다시 만든다
    Gen {
        #[arg(value_enum, default_value_t = Artifact::All)]
        what: Artifact,
        /// 저장소 폴더
        #[arg(long, default_value = ".")]
        root: PathBuf,
        /// ERD 그림 형식(쉼표 구분). none 이면 dot 소스만 만든다
        #[arg(long, default_value = "svg,png,pdf")]
        formats: String,
    },
}

#[derive(Clone, Copy, PartialEq, Eq, ValueEnum)]
enum Artifact {
    Ddl,
    Erd,
    All,
}

#[tokio::main]
async fn main() -> ExitCode {
    quiet_on_closed_pipe();
    if let Err(e) = dotenvy::dotenv()
        && !e.not_found()
    {
        match e {
            // 읽지 못한 부분에 비밀번호가 들어 있을 수 있어 내용은 보여 주지 않는다
            dotenvy::Error::LineParse(..) => {
                eprintln!("오류: .env 에 읽을 수 없는 줄이 있습니다. 값에 공백이나 # $ 같은 기호가 있으면 작은따옴표로 감싸세요.");
            }
            e => eprintln!("오류: .env 를 읽을 수 없습니다. 파일을 UTF-8 로 저장했는지 확인하세요({e})."),
        }
        return ExitCode::FAILURE;
    }
    match run(Cli::parse()).await {
        Ok(code) => code,
        Err(e) => {
            eprintln!("오류: {e}");
            for cause in e.chain().skip(1) {
                eprintln!("  원인: {cause}");
            }
            ExitCode::FAILURE
        }
    }
}

/// 결과를 `more` 나 `head` 로 넘겼는데 그쪽이 먼저 끝나면, 오류를 내지 않고 조용히 마친다
fn quiet_on_closed_pipe() {
    let report = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        if info.payload().downcast_ref::<String>().is_some_and(|m| m.starts_with("failed printing to stdout")) {
            std::process::exit(0);
        }
        report(info);
    }));
}

async fn run(cli: Cli) -> Result<ExitCode> {
    match cli.command {
        Command::Build { conn, scale, reserve_months, no_create, drop, no_verify } => {
            let server = conn.server().resolve_password("postgres").await?;
            let opt = BuildOptions { dbname: conn.dbname.clone(), scale, reserve_months, create: !no_create, drop };
            tokio::select! {
                result = pipeline::build(&server, &opt) => result?,
                _ = tokio::signal::ctrl_c() => {
                    pipeline::cancel_running(&server, &conn.dbname).await;
                    bail!("중단했습니다. 다시 만들 때는 --drop 을 붙이세요.");
                }
            }
            if no_verify {
                return Ok(ExitCode::SUCCESS);
            }
            let client = server.connect(&conn.dbname).await?;
            verify::report(&client).await?;
            reconcile(&client).await
        }
        Command::Verify { conn, reconcile_only } => {
            let client = conn.server().resolve_password(&conn.dbname).await?.connect(&conn.dbname).await?;
            if !reconcile_only {
                verify::report(&client).await?;
            }
            reconcile(&client).await
        }
        Command::Serve { conn, listen, demo_login, secure_cookie, upload_dir } => {
            // 로그는 이 컴퓨터의 시각으로 남긴다. 예전 Windows 콘솔은 색상 코드를 그대로 찍으므로 거기서는 색을 쓰지 않는다
            tracing_subscriber::fmt()
                .with_target(false)
                .with_timer(ChronoLocal::new("%Y-%m-%d %H:%M:%S".to_owned()))
                .with_ansi(cfg!(not(windows)) && std::io::stdout().is_terminal())
                .init();
            let server = conn.server().resolve_password(&conn.dbname).await?;
            // 접속이 안 되면 무엇을 확인할지 알려 주도록 먼저 한 번 연결해 본다
            drop(server.connect(&conn.dbname).await?);
            let demo_login = demo_login.unwrap_or(listen.ip().is_loopback());
            let state = AppState::new(server.config(&conn.dbname), Config { listen, demo_login, secure_cookie, upload_dir }).await?;
            // 0.0.0.0 은 '모든 주소'라는 뜻이라 브라우저로 열 수 없다. 이 컴퓨터에서 열 주소를 보여 준다
            let shown = if listen.ip().is_unspecified() { SocketAddr::from(([127, 0, 0, 1], listen.port())) } else { listen };
            lifeins_web::serve(state, || {
                println!("클라우드브로생명 사이트를 열었습니다.");
                println!("  고객 화면   http://{shown}/");
                println!("  직원 화면   http://{shown}/staff");
                if listen.ip().is_unspecified() {
                    println!("  다른 컴퓨터에서는 127.0.0.1 대신 이 컴퓨터의 주소를 쓰세요.");
                }
                println!("  체험 로그인 {}", if demo_login { "켜짐" } else { "꺼짐" });
                println!("끝내려면 Ctrl+C 를 누르세요.");
            })
            .await?;
            Ok(ExitCode::SUCCESS)
        }
        Command::StaffPassword { conn, user_id } => {
            let client = conn.server().resolve_password(&conn.dbname).await?.connect(&conn.dbname).await?;
            let password = prompt_secret(&format!("{user_id} 새 비밀번호: "))?;
            if std::io::stdin().is_terminal() && prompt_secret("한 번 더: ")? != password {
                bail!("두 번 입력한 비밀번호가 다릅니다.");
            }
            lifeins_web::pages::staff::set_password(&client, &user_id, password).await?;
            println!("{user_id} 의 비밀번호를 정했습니다. 사번과 이 비밀번호로 /staff 에 로그인하세요.");
            Ok(ExitCode::SUCCESS)
        }
        Command::Query { conn, target } => {
            let Some(target) = target else {
                for q in queries::list() {
                    println!("{:<6} {}", q.id, q.title);
                }
                return Ok(ExitCode::SUCCESS);
            };
            let client = conn.server().resolve_password(&conn.dbname).await?.connect(&conn.dbname).await?;
            queries::run(&client, &target).await?;
            Ok(ExitCode::SUCCESS)
        }
        Command::Gen { what, root, formats } => {
            if what != Artifact::Erd {
                codegen::ddl(&root)?;
            }
            if what != Artifact::Ddl {
                codegen::erd(&root, &formats)?;
            }
            Ok(ExitCode::SUCCESS)
        }
    }
}

async fn reconcile(client: &tokio_postgres::Client) -> Result<ExitCode> {
    println!("=== 원장 대사 (참고 항목을 뺀 모든 값이 0 이어야 정상) ===");
    let checks = verify::reconcile(client).await?;
    let mut group = "";
    for c in &checks {
        if c.group != group {
            group = &c.group;
            println!("\n{group}");
        }
        let mark = match c.ok {
            Some(true) => "정상",
            Some(false) => "이상",
            None => "참고",
        };
        println!("  [{mark}] {} = {}", c.item, c.value);
    }
    let bad = checks.iter().filter(|c| c.ok == Some(false)).count();
    let total = checks.iter().filter(|c| c.ok.is_some()).count();
    println!("\n=== {total}개 항목 중 {}개 정상, {bad}개 이상 ===", total - bad);
    Ok(if bad == 0 { ExitCode::SUCCESS } else { ExitCode::FAILURE })
}
