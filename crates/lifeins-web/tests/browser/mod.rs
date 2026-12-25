//! 시험용 작은 브라우저. 쿠키를 기억하고, 폼에 채워진 처음 값을 읽어 고친 값만 바꿔 보낸다.

use std::collections::BTreeMap;
use std::net::SocketAddr;

use axum::Router;
use axum::body::Body;
use axum::extract::ConnectInfo;
use axum::http::{HeaderMap, Request, StatusCode, header};
use http_body_util::BodyExt;
use lifeins_web::{AppState, Config, router};
use tokio::sync::{Mutex, MutexGuard};
use tower::ServiceExt;

/// 시험은 한 번에 하나씩 돌린다. 영업일을 넘기는 시험이 다른 시험의 날짜를 바꾸기 때문이다
static TURN: Mutex<()> = Mutex::const_new(());

pub struct Site {
    pub state: AppState,
    app: Router,
    _turn: MutexGuard<'static, ()>,
}

/// `LIFEINS_TEST_DB` 가 가리키는 데이터베이스로 사이트를 띄운다. 정하지 않았으면 `None`
pub async fn site(demo_login: bool) -> Option<Site> {
    let Ok(db) = std::env::var("LIFEINS_TEST_DB") else {
        eprintln!("LIFEINS_TEST_DB 를 정하지 않아 건너뜁니다");
        return None;
    };
    let turn = TURN.lock().await;
    let var = |name: &str, default: &str| std::env::var(name).unwrap_or_else(|_| default.into());
    let mut config = tokio_postgres::Config::new();
    config
        .host(var("PGHOST", "localhost"))
        .port(var("PGPORT", "5432").parse().expect("PGPORT"))
        .user(var("PGUSER", "postgres"))
        .dbname(&db);
    if let Ok(password) = std::env::var("PGPASSWORD") {
        config.password(password);
    }
    let upload_dir = std::env::temp_dir().join("lifeins-web-test");
    std::fs::create_dir_all(&upload_dir).expect("업로드 폴더");
    let state = AppState::new(config, Config { listen: ([127, 0, 0, 1], 0).into(), demo_login, secure_cookie: false, upload_dir })
        .await
        .expect("시험용 데이터베이스");
    Some(Site { app: router(state.clone()), state, _turn: turn })
}

impl Site {
    pub fn browser(&self) -> Browser {
        Browser { app: self.app.clone(), cookies: BTreeMap::new() }
    }
    pub async fn db(&self) -> deadpool_postgres::Object {
        self.state.pool.get().await.expect("데이터베이스 연결")
    }
}

#[derive(Clone)]
pub struct Browser {
    app: Router,
    pub cookies: BTreeMap<String, String>,
}

pub struct Page {
    pub status: StatusCode,
    pub headers: HeaderMap,
    pub body: String,
    /// 이동을 따라간 뒤의 주소
    pub path: String,
}

pub type Fields = BTreeMap<String, String>;

pub struct File<'a> {
    pub field: &'a str,
    pub name: &'a str,
    pub bytes: &'a [u8],
}

impl Browser {
    /// 요청 하나를 보낸다. 이동은 따라가지 않는다
    pub async fn send(&mut self, method: &str, path: &str, headers: &[(&str, &str)], body: Vec<u8>) -> Page {
        let mut request = Request::builder().method(method).uri(path).header(header::HOST, "localhost");
        for (name, value) in headers {
            request = request.header(*name, *value);
        }
        if !self.cookies.is_empty() {
            let list: Vec<String> = self.cookies.iter().map(|(k, v)| format!("{k}={v}")).collect();
            request = request.header(header::COOKIE, list.join("; "));
        }
        let mut request = request.body(Body::from(body)).expect("요청");
        request.extensions_mut().insert(ConnectInfo(SocketAddr::from(([127, 0, 0, 1], 50_000))));
        let response = self.app.clone().oneshot(request).await.expect("응답");
        for cookie in response.headers().get_all(header::SET_COOKIE) {
            let text = cookie.to_str().expect("쿠키");
            let (name, value) = text.split(';').next().and_then(|c| c.split_once('=')).expect("쿠키 형식");
            if value.is_empty() || text.contains("Max-Age=0") {
                self.cookies.remove(name);
            } else {
                self.cookies.insert(name.into(), value.into());
            }
        }
        let (status, headers) = (response.status(), response.headers().clone());
        let bytes = response.into_body().collect().await.expect("본문").to_bytes();
        Page { status, headers, body: String::from_utf8_lossy(&bytes).into_owned(), path: path.into() }
    }

    async fn follow(&mut self, mut page: Page) -> Page {
        for _ in 0..5 {
            let Some(to) = page.headers.get(header::LOCATION).and_then(|v| v.to_str().ok()).map(str::to_string) else { break };
            page = self.send("GET", &to, &[], Vec::new()).await;
        }
        page
    }

    pub async fn get(&mut self, path: &str) -> Page {
        let page = self.send("GET", path, &[], Vec::new()).await;
        self.follow(page).await
    }

    pub async fn post(&mut self, path: &str, fields: &Fields) -> Page {
        let body: Vec<String> = fields.iter().map(|(k, v)| format!("{}={}", encode(k), encode(v))).collect();
        let headers = [("content-type", "application/x-www-form-urlencoded"), ("sec-fetch-site", "same-origin")];
        let page = self.send("POST", path, &headers, body.join("&").into_bytes()).await;
        self.follow(page).await
    }

    pub async fn upload(&mut self, path: &str, fields: &Fields, files: &[File<'_>]) -> Page {
        const EDGE: &str = "----lifeins-test";
        let mut body = Vec::new();
        for (name, value) in fields {
            body.extend(format!("--{EDGE}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{value}\r\n").into_bytes());
        }
        for f in files {
            body.extend(format!("--{EDGE}\r\nContent-Disposition: form-data; name=\"{}\"; filename=\"{}\"\r\nContent-Type: application/octet-stream\r\n\r\n", f.field, f.name).into_bytes());
            body.extend(f.bytes);
            body.extend(b"\r\n");
        }
        body.extend(format!("--{EDGE}--\r\n").into_bytes());
        let content_type = format!("multipart/form-data; boundary={EDGE}");
        let page = self.send("POST", path, &[("content-type", &content_type), ("sec-fetch-site", "same-origin")], body).await;
        self.follow(page).await
    }

    /// 지금 화면의 폼에서 몇 칸만 바꿔 보낸다. 빈 값을 주면 그 칸을 빼고 보낸다
    pub async fn submit(&mut self, page: &Page, action: &str, changes: &[(&str, &str)]) -> Page {
        let mut fields = page.form(action);
        for (name, value) in changes {
            if value.is_empty() {
                fields.remove(*name);
            } else {
                fields.insert((*name).into(), (*value).into());
            }
        }
        self.post(action, &fields).await
    }

    /// 업무를 맡은 체험 직원으로 들어간다
    pub async fn enter_as(&mut self, role: &str) -> Page {
        self.post("/staff/login/demo", &fields(&[("role", role)])).await
    }
}

pub fn fields(pairs: &[(&str, &str)]) -> Fields {
    pairs.iter().map(|(k, v)| ((*k).to_string(), (*v).to_string())).collect()
}

fn encode(text: &str) -> String {
    text.bytes()
        .map(|b| if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") })
        .collect()
}

impl Page {
    /// 화면에 보이는 오류 문구
    pub fn problem(&self) -> String {
        self.between("class=\"note bad\" role=\"alert\">", "</p>")
    }
    /// 저장한 뒤 보여 주는 알림
    pub fn flash(&self) -> String {
        self.between("class=\"flash\" role=\"status\">", "</p>")
    }
    fn between(&self, from: &str, to: &str) -> String {
        self.body.split_once(from).and_then(|(_, rest)| rest.split_once(to)).map(|(text, _)| text.trim().to_string()).unwrap_or_default()
    }
    /// `/my/policies/123` 에서 123
    pub fn id_after(&self, prefix: &str) -> i64 {
        let rest =
            self.path.strip_prefix(prefix).unwrap_or_else(|| panic!("{} 는 {prefix} 로 시작하지 않습니다. {}", self.path, self.problem()));
        rest.split(['/', '?']).next().and_then(|n| n.parse().ok()).expect("주소의 번호")
    }
    fn find_form(&self, action: &str) -> Option<&str> {
        let button = format!("formaction=\"{action}\"");
        self.body
            .match_indices("<form")
            .map(|(at, _)| &self.body[at..at + self.body[at..].find("</form>").expect("</form>")])
            .find(|form| attribute(tag_at(form, 0), "action").as_deref() == Some(action) || form.contains(&button))
    }
    pub fn has_form(&self, action: &str) -> bool {
        self.find_form(action).is_some()
    }
    /// 폼 안의 입력칸과 처음 값
    pub fn form(&self, action: &str) -> Fields {
        let form = self
            .find_form(action)
            .unwrap_or_else(|| panic!("{} 화면에 {action} 폼이 없습니다. {} {}", self.path, self.status, self.problem()));
        let mut out = Fields::new();
        for (at, _) in form.match_indices('<') {
            let tag = tag_at(form, at);
            let Some(name) = attribute(tag, "name") else { continue };
            if tag.starts_with("<input") {
                let kind = attribute(tag, "type").unwrap_or_default();
                if kind == "file" || (matches!(kind.as_str(), "radio" | "checkbox") && !tag.contains(" checked")) {
                    continue;
                }
                out.insert(name, attribute(tag, "value").unwrap_or_default());
            } else if tag.starts_with("<textarea") {
                let text = &form[at + tag.len()..];
                out.insert(name, unescape(&text[..text.find("</textarea>").expect("</textarea>")]));
            } else if tag.starts_with("<select") {
                let list = &form[at..at + form[at..].find("</select>").expect("</select>")];
                let choices: Vec<&str> = list.match_indices("<option").map(|(o, _)| tag_at(list, o)).collect();
                let picked = choices.iter().find(|o| o.contains(" selected")).or(choices.first()).and_then(|o| attribute(o, "value"));
                out.insert(name, picked.unwrap_or_default());
            }
        }
        out
    }
    /// 이 화면이 가리키는 주소 가운데 `prefix` 로 시작하는 첫 번째
    pub fn link(&self, prefix: &str) -> Option<String> {
        self.body.match_indices("<a ").filter_map(|(at, _)| attribute(tag_at(&self.body, at), "href")).find(|href| href.starts_with(prefix))
    }
}

fn tag_at(html: &str, at: usize) -> &str {
    let rest = &html[at..];
    &rest[..rest.find('>').map_or(rest.len(), |end| end + 1)]
}

fn attribute(tag: &str, name: &str) -> Option<String> {
    let from = tag.find(&format!(" {name}=\""))? + name.len() + 3;
    Some(unescape(&tag[from..from + tag[from..].find('"')?]))
}

fn unescape(text: &str) -> String {
    [
        ("&#38;", "&"),
        ("&#60;", "<"),
        ("&#62;", ">"),
        ("&#34;", "\""),
        ("&#39;", "'"),
        ("&amp;", "&"),
        ("&lt;", "<"),
        ("&gt;", ">"),
        ("&quot;", "\""),
    ]
    .iter()
    .fold(text.to_string(), |t, (from, to)| t.replace(from, to))
}
