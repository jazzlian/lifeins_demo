//! psql 스크립트 해석기.
//!
//! 스크립트를 문장과 메타명령으로 나눈다. 규칙은 psql 의 어휘 분석기를 따른다.
//!
//! - 문장은 괄호·따옴표·달러 인용·주석 밖에 있는 `;` 또는 `\gset` 에서 끝난다.
//! - `:이름`, `:'이름'`, `:"이름"`, `:{?이름}` 은 변수로 바꾼다. 따옴표와 달러 인용 안에서는 바꾸지 않는다.
//!   변숫값은 실행 도중 `\gset` 으로도 바뀌므로, 치환은 실행 직전에 한다.
//! - 정의되지 않은 변수는 원문 그대로 둔다(psql 과 같음).

use std::collections::HashMap;

use anyhow::{Result, bail};

pub type Vars = HashMap<String, String>;

#[derive(Debug, Clone, PartialEq, Eq)]
enum Part {
    Text(String),
    /// `:이름`
    Raw(String),
    /// `:'이름'` — SQL 문자열 리터럴로
    Literal(String),
    /// `:"이름"` — SQL 식별자로
    Ident(String),
    /// `:{?이름}` — 정의 여부를 TRUE/FALSE 로
    Defined(String),
}

/// 변수 자리를 남겨 둔 텍스트
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Template(Vec<Part>);

impl Template {
    fn push_str(&mut self, s: &str) {
        if s.is_empty() {
            return;
        }
        match self.0.last_mut() {
            Some(Part::Text(t)) => t.push_str(s),
            _ => self.0.push(Part::Text(s.to_string())),
        }
    }

    pub fn render(&self, vars: &Vars) -> String {
        let mut out = String::new();
        for part in &self.0 {
            match part {
                Part::Text(t) => out.push_str(t),
                Part::Raw(n) => match vars.get(n) {
                    Some(v) => out.push_str(v),
                    None => out.push_str(&format!(":{n}")),
                },
                Part::Literal(n) => match vars.get(n) {
                    Some(v) => out.push_str(&quote_literal(v)),
                    None => out.push_str(&format!(":'{n}'")),
                },
                Part::Ident(n) => match vars.get(n) {
                    Some(v) => out.push_str(&quote_ident(v)),
                    None => out.push_str(&format!(":\"{n}\"")),
                },
                Part::Defined(n) => out.push_str(if vars.contains_key(n) { "TRUE" } else { "FALSE" }),
            }
        }
        out
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Item {
    Statement {
        line: usize,
        sql: Template,
        gset: Option<String>,
    },
    Set {
        name: String,
        value: Template,
    },
    Unset(String),
    Echo(Template),
    Timing(Option<bool>),
    /// 출력 서식은 영향이 없으므로 이름만 남긴다
    Pset(String),
    If {
        line: usize,
        cond: Template,
    },
    Elif {
        line: usize,
        cond: Template,
    },
    Else {
        line: usize,
    },
    Endif {
        line: usize,
    },
}

pub fn quote_literal(s: &str) -> String {
    let body = s.replace('\'', "''");
    if s.contains('\\') { format!(" E'{}'", body.replace('\\', "\\\\")) } else { format!("'{body}'") }
}

pub fn quote_ident(s: &str) -> String {
    format!("\"{}\"", s.replace('"', "\"\""))
}

/// 식별자에 쓸 수 있는 문자(psql 은 ASCII 가 아닌 문자를 모두 허용한다)
fn is_ident_start(c: char) -> bool {
    c.is_ascii_alphabetic() || c == '_' || !c.is_ascii()
}
fn is_ident(c: char) -> bool {
    is_ident_start(c) || c.is_ascii_digit()
}

struct Scanner {
    src: Vec<char>,
    pos: usize,
    line: usize,
}

impl Scanner {
    fn peek(&self, ahead: usize) -> Option<char> {
        self.src.get(self.pos + ahead).copied()
    }
    fn bump(&mut self) -> Option<char> {
        let c = self.peek(0)?;
        self.pos += 1;
        if c == '\n' {
            self.line += 1;
        }
        Some(c)
    }
    fn take(&mut self, n: usize) -> String {
        (0..n).filter_map(|_| self.bump()).collect()
    }
    /// 여는 따옴표 위치에서 시작해 닫는 따옴표까지 읽는다. `''` 는 이스케이프로 본다.
    fn quoted(&mut self, quote: char, backslash: bool) -> Result<String> {
        let start = self.line;
        let mut out = self.take(1);
        while let Some(c) = self.bump() {
            out.push(c);
            if backslash && c == '\\' {
                out.extend(self.bump());
            } else if c == quote {
                if self.peek(0) == Some(quote) {
                    out.extend(self.bump());
                } else {
                    return Ok(out);
                }
            }
        }
        bail!("{start}번째 줄에서 연 따옴표({quote})가 닫히지 않았습니다")
    }
    /// 현재 위치가 `$tag$` 이면 태그를 돌려준다
    fn dollar_tag(&self) -> Option<String> {
        let mut tag = String::from("$");
        let mut i = 1;
        loop {
            match self.peek(i)? {
                '$' => {
                    tag.push('$');
                    return Some(tag);
                }
                c if (i == 1 && is_ident_start(c)) || (i > 1 && is_ident(c)) => tag.push(c),
                _ => return None,
            }
            i += 1;
        }
    }
    fn dollar_quoted(&mut self, tag: &str) -> Result<String> {
        let start = self.line;
        let mut out = self.take(tag.chars().count());
        let end: Vec<char> = tag.chars().collect();
        while self.pos < self.src.len() {
            if self.src[self.pos..].starts_with(&end) {
                out += &self.take(end.len());
                return Ok(out);
            }
            out.extend(self.bump());
        }
        bail!("{start}번째 줄에서 연 달러 인용({tag})이 닫히지 않았습니다")
    }
    fn block_comment(&mut self) -> Result<String> {
        let start = self.line;
        let mut out = self.take(2);
        let mut depth = 1;
        while depth > 0 {
            match (self.peek(0), self.peek(1)) {
                (Some('/'), Some('*')) => {
                    depth += 1;
                    out += &self.take(2);
                }
                (Some('*'), Some('/')) => {
                    depth -= 1;
                    out += &self.take(2);
                }
                (Some(_), _) => out.extend(self.bump()),
                (None, _) => bail!("{start}번째 줄에서 연 주석이 닫히지 않았습니다"),
            }
        }
        Ok(out)
    }
    fn line_comment(&mut self) -> String {
        let mut out = String::new();
        while let Some(c) = self.peek(0) {
            if c == '\n' {
                break;
            }
            out.push(c);
            self.bump();
        }
        out
    }
    /// 현재 위치의 `:` 뒤가 변수 참조이면 소비하고 돌려준다
    fn variable(&mut self) -> Option<Part> {
        let name_at = |from: usize| -> String { self.src[self.pos + from..].iter().take_while(|c| is_ident(**c)).collect() };
        let (part, len) = match self.peek(1)? {
            q @ ('\'' | '"') => {
                let name = name_at(2);
                let n = name.chars().count();
                if n == 0 || self.peek(2 + n) != Some(q) {
                    return None;
                }
                (if q == '\'' { Part::Literal(name) } else { Part::Ident(name) }, n + 3)
            }
            '{' if self.peek(2) == Some('?') => {
                let name = name_at(3);
                let n = name.chars().count();
                if n == 0 || self.peek(3 + n) != Some('}') {
                    return None;
                }
                (Part::Defined(name), n + 4)
            }
            c if is_ident(c) => {
                let name = name_at(1);
                let n = name.chars().count();
                (Part::Raw(name), n + 1)
            }
            _ => return None,
        };
        self.take(len);
        Some(part)
    }
    /// 메타명령의 인자들을 줄 끝까지 읽는다
    fn meta_args(&mut self) -> Result<Vec<Template>> {
        let mut args = Vec::new();
        loop {
            while matches!(self.peek(0), Some(c) if c.is_whitespace() && c != '\n') {
                self.bump();
            }
            match self.peek(0) {
                None | Some('\n') => return Ok(args),
                Some('\\') => bail!("{}번째 줄: 한 줄에 메타명령 여러 개는 지원하지 않습니다", self.line),
                _ => {}
            }
            let mut arg = Template::default();
            while let Some(c) = self.peek(0) {
                match c {
                    _ if c.is_whitespace() => break,
                    '\'' => {
                        let q = self.quoted('\'', true)?;
                        arg.push_str(&unescape(&q[1..q.len() - 1]));
                    }
                    ':' => match self.variable() {
                        Some(part) => arg.0.push(part),
                        None => arg.push_str(&self.take(1)),
                    },
                    _ => arg.push_str(&self.take(1)),
                }
            }
            args.push(arg);
        }
    }
}

/// 메타명령 인자의 작은따옴표 안 이스케이프(`''`, `\n`, `\t`, `\\` …)
fn unescape(s: &str) -> String {
    let mut out = String::new();
    let mut it = s.chars().peekable();
    while let Some(c) = it.next() {
        match c {
            '\'' if it.peek() == Some(&'\'') => {
                it.next();
                out.push('\'');
            }
            '\\' => match it.next() {
                Some('n') => out.push('\n'),
                Some('t') => out.push('\t'),
                Some(other) => out.push(other),
                None => out.push('\\'),
            },
            _ => out.push(c),
        }
    }
    out
}

fn join(args: Vec<Template>, sep: &str) -> Template {
    let mut out = Template::default();
    for (i, arg) in args.into_iter().enumerate() {
        if i > 0 {
            out.push_str(sep);
        }
        for part in arg.0 {
            match part {
                Part::Text(t) => out.push_str(&t),
                other => out.0.push(other),
            }
        }
    }
    out
}

/// 불리언 표기. psql 처럼 앞글자만 써도 된다.
pub fn parse_bool(s: &str) -> Option<bool> {
    let s = s.trim().to_lowercase();
    match s.as_str() {
        "" => None,
        "1" | "on" => Some(true),
        "0" | "of" | "off" => Some(false),
        _ if "true".starts_with(&s) || "yes".starts_with(&s) => Some(true),
        _ if "false".starts_with(&s) || "no".starts_with(&s) => Some(false),
        _ => None,
    }
}

pub fn parse(text: &str) -> Result<Vec<Item>> {
    // Windows 에서 CRLF 로 체크아웃된 파일도 같은 문장이 되도록 줄바꿈을 통일한다
    let text = text.strip_prefix('\u{feff}').unwrap_or(text).replace("\r\n", "\n");
    let mut sc = Scanner { src: text.chars().collect(), pos: 0, line: 1 };
    let mut items = Vec::new();
    let mut sql = Template::default();
    let mut first_line = None; // 문장의 실제 내용이 시작된 줄(주석·공백 제외)
    let mut depth = 0usize;
    let mut prev = ' '; // 직전 문자: E'…' 와 식별자 속 $ 를 가려낸다
    let mut prev2 = ' ';

    while let Some(c) = sc.peek(0) {
        let next = sc.peek(1);
        let at = sc.line;
        let chunk = match c {
            '-' if next == Some('-') => {
                sql.push_str(&sc.line_comment());
                continue;
            }
            '/' if next == Some('*') => {
                sql.push_str(&sc.block_comment()?);
                continue;
            }
            '\\' => {
                sc.bump();
                let name: String =
                    std::iter::from_fn(|| sc.peek(0).filter(|c| c.is_ascii_alphabetic() || *c == '?').and_then(|_| sc.bump())).collect();
                let args = sc.meta_args()?;
                if first_line.is_some() && name != "gset" {
                    bail!("{at}번째 줄: 끝나지 않은 문장 안에 \\{name} 이 있습니다");
                }
                match name.as_str() {
                    "gset" => {
                        let Some(line) = first_line.take() else { bail!("{at}번째 줄: \\gset 앞에 조회문이 없습니다") };
                        let prefix = args.first().map(|a| a.render(&Vars::new())).unwrap_or_default();
                        items.push(Item::Statement { line, sql: std::mem::take(&mut sql), gset: Some(prefix) });
                        depth = 0;
                    }
                    "set" => {
                        let mut args = args.into_iter();
                        let Some(name) = args.next().map(|a| a.render(&Vars::new())) else {
                            bail!("{at}번째 줄: \\set 에 변수 이름이 없습니다")
                        };
                        items.push(Item::Set { name, value: join(args.collect(), "") });
                    }
                    "unset" => items.push(Item::Unset(args.first().map(|a| a.render(&Vars::new())).unwrap_or_default())),
                    "echo" | "qecho" => items.push(Item::Echo(join(args, " "))),
                    "timing" => items.push(Item::Timing(args.first().and_then(|a| parse_bool(&a.render(&Vars::new()))))),
                    "pset" => items.push(Item::Pset(join(args, " ").render(&Vars::new()))),
                    "if" => items.push(Item::If { line: at, cond: join(args, " ") }),
                    "elif" => items.push(Item::Elif { line: at, cond: join(args, " ") }),
                    "else" => items.push(Item::Else { line: at }),
                    "endif" => items.push(Item::Endif { line: at }),
                    _ => bail!("{at}번째 줄: 지원하지 않는 메타명령입니다: \\{name}"),
                }
                continue;
            }
            '\'' => {
                let escape_string = matches!(prev, 'e' | 'E') && !is_ident(prev2);
                sc.quoted('\'', escape_string)?
            }
            '"' => sc.quoted('"', false)?,
            '$' if !is_ident(prev) => match sc.dollar_tag() {
                Some(tag) => sc.dollar_quoted(&tag)?,
                None => sc.take(1),
            },
            ':' if matches!(next, Some(':' | '=')) => sc.take(2),
            ':' => match sc.variable() {
                Some(part) => {
                    first_line.get_or_insert(at);
                    sql.0.push(part);
                    (prev2, prev) = (' ', 'x'); // 치환 결과 뒤에 붙는 글자는 식별자의 일부로 본다
                    continue;
                }
                None => sc.take(1),
            },
            ';' if depth == 0 => {
                sc.bump();
                let statement = std::mem::take(&mut sql);
                if let Some(line) = first_line.take() {
                    items.push(Item::Statement { line, sql: statement, gset: None });
                }
                (prev2, prev) = (' ', ' ');
                continue;
            }
            '(' => {
                depth += 1;
                sc.take(1)
            }
            ')' => {
                depth = depth.saturating_sub(1);
                sc.take(1)
            }
            _ => sc.take(1),
        };
        if !c.is_whitespace() {
            first_line.get_or_insert(at);
        }
        for ch in chunk.chars() {
            (prev2, prev) = (prev, ch);
        }
        sql.push_str(&chunk);
    }
    if let Some(line) = first_line {
        // 파일 끝에서 세미콜론 없이 끝난 문장도 실행한다
        items.push(Item::Statement { line, sql, gset: None });
    }
    Ok(items)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn vars(pairs: &[(&str, &str)]) -> Vars {
        pairs.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect()
    }
    fn statements(text: &str, v: &Vars) -> Vec<String> {
        parse(text)
            .unwrap()
            .iter()
            .filter_map(|i| match i {
                Item::Statement { sql, .. } => Some(sql.render(v).trim().to_string()),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn splits_on_semicolons_outside_quotes_and_parens() {
        let got = statements("SELECT ';', \"a;b\" /* ; */ ; -- x;\nSELECT (1;2);\n  \n-- 끝", &Vars::new());
        assert_eq!(got, ["SELECT ';', \"a;b\" /* ; */", "-- x;\nSELECT (1;2)"]);
    }

    #[test]
    fn dollar_quotes_are_opaque() {
        let body = "CREATE FUNCTION f() AS $$ BEGIN x := 'a;'; :sf END $$ LANGUAGE sql; SELECT 1 AS a$b$c;";
        let got = statements(body, &vars(&[("sf", "9")]));
        assert_eq!(got.len(), 2);
        assert!(got[0].contains(":sf"), "달러 인용 안에서는 변수를 바꾸지 않는다");
        assert_eq!(statements("DO $x$ $$;$$ $x$;", &Vars::new()), ["DO $x$ $$;$$ $x$"]);
    }

    #[test]
    fn interpolates_like_psql() {
        let v = vars(&[("sf", "0.1"), ("arr", "{a'b}"), ("t", "My Tab")]);
        let sql = "SELECT 58 * :sf::numeric, :'arr'::text[], :\"t\", ':sf', a[1:n], :undefined, x := 1";
        assert_eq!(statements(sql, &v), ["SELECT 58 * 0.1::numeric, '{a''b}'::text[], \"My Tab\", ':sf', a[1:n], :undefined, x := 1"]);
    }

    #[test]
    fn escape_strings() {
        assert_eq!(statements(r"SELECT E'it\'s;', 'c:\';", &Vars::new()), [r"SELECT E'it\'s;', 'c:\'"]);
        assert_eq!(statements(r"SELECT name'x;y';", &Vars::new()).len(), 1);
    }

    #[test]
    fn meta_commands() {
        let items = parse("\\if :{?sf}\n\\else\n\\set sf 1\n\\endif\nSELECT 1 AS n\n\\gset\n\\echo '규모: 고객' :n ', 끝'\n").unwrap();
        let v = vars(&[("n", "7")]);
        assert!(matches!(&items[0], Item::If { cond, .. } if cond.render(&v) == "FALSE"));
        assert!(matches!(&items[2], Item::Set { name, value } if name == "sf" && value.render(&v) == "1"));
        assert!(matches!(&items[4], Item::Statement { gset: Some(p), line: 5, .. } if p.is_empty()));
        assert!(matches!(&items[5], Item::Echo(t) if t.render(&v) == "규모: 고객 7 , 끝"));
    }

    #[test]
    fn crlf_is_the_same_as_lf() {
        let lf = "\\set ON_ERROR_STOP on\nSELECT 'a\nb'; \nSELECT 2;\n";
        assert_eq!(parse(lf).unwrap(), parse(&lf.replace('\n', "\r\n")).unwrap());
    }

    #[test]
    fn reports_unclosed_quote_with_line() {
        let err = parse("SELECT 1;\nSELECT 'abc").unwrap_err().to_string();
        assert!(err.contains("2번째 줄"), "{err}");
    }

    #[test]
    fn booleans() {
        assert_eq!(["TRUE", "on", "f", "0", "maybe"].map(parse_bool), [Some(true), Some(true), Some(false), Some(false), None]);
    }
}
