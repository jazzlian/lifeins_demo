//! Graphviz(dot) 기반 ERD 생성.
//!
//! - `00_conceptual_overview` 주제영역 개요(도메인 간 관계 수)
//! - `10_logical_erd_full` / `20_physical_erd_full` 전체 논리·물리 ERD
//! - `logical/NN_<schema>` / `physical/NN_<schema>` 도메인별 ERD(외부 참조 엔터티 포함)

use std::collections::{BTreeMap, BTreeSet};

use crate::dsl::{Column, Table};
use crate::{Model, Relation, SCHEMAS};

const FONT: &str = "Noto Sans CJK KR";

/// 도메인 색상 (헤더 배경, 본문 배경)
fn palette(schema: &str) -> (&'static str, &'static str) {
    match schema {
        "common" => ("#607D8B", "#ECEFF1"),
        "customer" => ("#1E88E5", "#E3F2FD"),
        "product" => ("#8E24AA", "#F3E5F5"),
        "sales" => ("#00897B", "#E0F2F1"),
        "underwriting" => ("#F4511E", "#FBE9E7"),
        "policy" => ("#3949AB", "#E8EAF6"),
        "billing" => ("#43A047", "#E8F5E9"),
        "claim" => ("#E53935", "#FFEBEE"),
        "commission" => ("#FB8C00", "#FFF3E0"),
        "reinsurance" => ("#6D4C41", "#EFEBE9"),
        "accounting" => ("#546E7A", "#ECEFF1"),
        "service" => ("#00ACC1", "#E0F7FA"),
        "digital" => ("#5E35B1", "#EDE7F6"),
        _ => ("#757575", "#F5F5F5"),
    }
}

fn schema_kname(schema: &str) -> &'static str {
    SCHEMAS.iter().find(|s| s.name == schema).map_or("", |s| s.kname)
}

fn esc(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;").replace('\'', "&#x27;")
}

fn node_id(full: &str) -> String {
    full.replace('.', "__")
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum View {
    Logical,
    Physical,
}

/// 노드 라벨(HTML 테이블). `dim` 이면 외부 참조용으로 식별자와 관계 속성만 보여 준다.
fn label(t: &Table, view: View, dim: bool) -> String {
    let (hdr, body) = palette(t.schema);
    let pk = t.pk_cols();
    let is_key = |c: &Column| pk.contains(&c.name) || c.target().is_some();
    let shown: Vec<_> = t.cols.iter().filter(|c| !dim || is_key(c)).collect();

    let mut rows = String::new();
    for c in &shown {
        let mut marks = Vec::new();
        if pk.contains(&c.name) {
            marks.push("PK");
        }
        if c.target().is_some() {
            // 물리 ERD 는 제약 없는 논리 참조를 소문자 fk 로 구분한다
            marks.push(if view == View::Physical && c.fk.is_none() { "fk" } else { "FK" });
        }
        let mark = if marks.is_empty() { "&nbsp;".to_string() } else { marks.join(",") };
        let text = esc(if view == View::Logical { c.kname } else { c.name });
        let text = if pk.contains(&c.name) { format!("<B>{text}</B>") } else { text };
        let color = if c.required() { "" } else { " COLOR=\"#777777\"" };
        let key_cell = format!(
            "<TR><TD ALIGN=\"LEFT\" WIDTH=\"22\" PORT=\"{}_w\"><FONT POINT-SIZE=\"7\" COLOR=\"#555555\">{mark}</FONT></TD>",
            c.name
        );
        rows += &key_cell;
        rows += &match view {
            View::Logical => format!("<TD ALIGN=\"LEFT\" PORT=\"{}_e\"><FONT{color}>{text}</FONT></TD></TR>", c.name),
            View::Physical => {
                let ty = format!(
                    "{}{}{}{}",
                    esc(c.ty),
                    if c.identity { " ID" } else { "" },
                    if c.seq { " SEQ" } else { "" },
                    if c.generated.is_some() { " GEN" } else { "" }
                );
                format!(
                    "<TD ALIGN=\"LEFT\"><FONT{color}>{text}</FONT></TD>\
                     <TD ALIGN=\"LEFT\" PORT=\"{}_e\"><FONT POINT-SIZE=\"7\" COLOR=\"#444444\">{ty}</FONT></TD></TR>",
                    c.name
                )
            }
        };
    }

    let (span, more_span, more, title, subtitle) = match view {
        View::Logical => (2, "", "엔터티", esc(t.kname), esc(schema_kname(t.schema))),
        View::Physical => (3, " COLSPAN=\"2\"", "테이블", esc(&t.full()), esc(t.kname)),
    };
    if dim && shown.len() < t.cols.len() {
        rows += &format!(
            "<TR><TD></TD><TD{more_span} ALIGN=\"LEFT\"><FONT POINT-SIZE=\"7\" COLOR=\"#999999\">… (외부 참조 {more})</FONT></TD></TR>"
        );
    }
    let part = t
        .partition
        .as_ref()
        .map(|p| {
            let text = match view {
                View::Logical => "이력 · 월별 파티션".to_string(),
                View::Physical => {
                    let hash = p.hash.map(|(k, n)| format!(" → HASH ({k}) x{n}")).unwrap_or_default();
                    esc(&format!("PARTITION BY RANGE ({}) 월별{hash}", p.key))
                }
            };
            format!("<TR><TD COLSPAN=\"{span}\" BGCOLOR=\"{hdr}\"><FONT POINT-SIZE=\"7\" COLOR=\"white\">{text}</FONT></TD></TR>")
        })
        .unwrap_or_default();
    format!(
        "<<TABLE BORDER=\"0\" CELLBORDER=\"1\" CELLSPACING=\"0\" CELLPADDING=\"3\" BGCOLOR=\"{body}\">\
         <TR><TD COLSPAN=\"{span}\" BGCOLOR=\"{hdr}\"><FONT COLOR=\"white\"><B>{title}</B></FONT>\
         <BR/><FONT POINT-SIZE=\"7\" COLOR=\"#EEEEEE\">{subtitle}</FONT></TD></TR>{part}{rows}</TABLE>>"
    )
}

/// 까마귀발 표기: 부모(1) 쪽 `teetee`, 자식(다) 쪽 `crowtee`(필수) / `crowodot`(선택)
fn edge(m: &Model, r: &Relation) -> String {
    let required = m.table(&r.child).and_then(|t| t.col(r.child_col)).is_some_and(Column::required);
    let head = if required { "crowtee" } else { "crowodot" };
    let (style, color, note) = if r.hard { ("solid", "#333333", "") } else { ("dashed", "#888888", " (논리 참조)") };
    let tip = esc(&format!("{}.{} → {}.{}{note}", r.child, r.child_col, r.parent, r.parent_col));
    format!(
        "  {}:{}_e:e -> {}:{}_w:w [dir=both arrowtail=teetee arrowhead={head} style={style} color=\"{color}\" tooltip=\"{tip}\"];",
        node_id(&r.parent),
        r.parent_col,
        node_id(&r.child),
        r.child_col
    )
}

struct Layout {
    rankdir: &'static str,
    ranksep: &'static str,
    nodesep: &'static str,
}

fn graph(m: &Model, tables: &[&Table], dims: &[&Table], title: &str, view: View, layout: Layout) -> String {
    let Layout { rankdir, ranksep, nodesep } = layout;
    let shown: BTreeSet<String> = tables.iter().chain(dims).map(|t| t.full()).collect();
    let mut lines = vec![
        "digraph ERD {".to_string(),
        format!(
            "  graph [rankdir={rankdir}, fontname=\"{FONT}\", fontsize=18, labelloc=t, label=<<B>{}</B>>, \
             \u{20}        splines=spline, ranksep={ranksep}, nodesep={nodesep}, concentrate=false, pad=0.5, bgcolor=\"white\", tooltip=\" \"];",
            esc(title)
        ),
        format!("  node  [shape=plain, fontname=\"{FONT}\", fontsize=9];"),
        format!("  edge  [fontname=\"{FONT}\", fontsize=8, penwidth=1.1, arrowsize=0.9];"),
    ];
    for s in SCHEMAS {
        let members: Vec<_> = tables.iter().filter(|t| t.schema == s.name).collect();
        if members.is_empty() {
            continue;
        }
        let (hdr, body) = palette(s.name);
        lines.push(format!(
            "  subgraph cluster_{0} {{ label=<<B>{1}</B> <FONT POINT-SIZE=\"10\">({0})</FONT>>; \
             style=\"rounded,filled\"; fillcolor=\"{body}55\"; color=\"{hdr}\"; fontname=\"{FONT}\"; fontsize=13; margin=14;",
            s.name,
            esc(s.kname)
        ));
        for t in members {
            let tip = esc(&format!("{} - {}", t.kname, t.desc));
            lines.push(format!("    {} [label={} tooltip=\"{tip}\"];", node_id(&t.full()), label(t, view, false)));
        }
        lines.push("  }".into());
    }
    for t in dims {
        lines.push(format!(
            "  {} [label={} style=dashed tooltip=\"{} (외부 참조)\"];",
            node_id(&t.full()),
            label(t, view, true),
            esc(t.kname)
        ));
    }
    lines.extend(m.relations.iter().filter(|r| shown.contains(&r.child) && shown.contains(&r.parent)).map(|r| edge(m, r)));
    lines.push("}".into());
    lines.join("\n")
}

fn overview(m: &Model) -> String {
    let mut lines = vec![
        "digraph OVERVIEW {".to_string(),
        format!(
            "  graph [rankdir=LR, fontname=\"{FONT}\", fontsize=18, labelloc=t, label=<<B>lifeins 생명보험 데모 DB — 주제영역(도메인) 개요</B>>, \
             \u{20}        splines=true, ranksep=1.6, nodesep=0.5, pad=0.5, bgcolor=\"white\"];"
        ),
        format!("  node  [shape=plain, fontname=\"{FONT}\", fontsize=10];"),
        format!("  edge  [fontname=\"{FONT}\", fontsize=9, color=\"#555555\", penwidth=1.2, arrowsize=0.8];"),
    ];
    for s in SCHEMAS {
        let (hdr, body) = palette(s.name);
        let rows: String = m
            .in_schema(s.name)
            .map(|t| {
                let part = if t.partition.is_some() { " <FONT POINT-SIZE=\"7\" COLOR=\"#888888\">(파티션)</FONT>" } else { "" };
                format!("<TR><TD ALIGN=\"LEFT\">{}{part}</TD></TR>", esc(t.kname))
            })
            .collect();
        lines.push(format!(
            "  {0} [label=<<TABLE BORDER=\"0\" CELLBORDER=\"1\" CELLSPACING=\"0\" CELLPADDING=\"4\" BGCOLOR=\"{body}\">\
             <TR><TD BGCOLOR=\"{hdr}\"><FONT COLOR=\"white\"><B>{1}</B> <FONT POINT-SIZE=\"8\">({0})</FONT></FONT></TD></TR>{rows}</TABLE>> tooltip=\"{2}\"];",
            s.name,
            esc(s.kname),
            esc(s.desc)
        ));
    }
    let mut counts: BTreeMap<(&str, &str), u32> = BTreeMap::new();
    for r in &m.relations {
        let (child, parent) = (r.child.split('.').next().unwrap_or(""), r.parent.split('.').next().unwrap_or(""));
        if child != parent {
            *counts.entry((parent, child)).or_default() += 1;
        }
    }
    for ((parent, child), n) in counts {
        lines.push(format!("  {parent} -> {child} [label=\"{n}\" dir=both arrowtail=teetee arrowhead=crow];"));
    }
    // 배치 힌트: 기준정보(왼쪽) → 계약 프로세스 → 회계/감사(오른쪽)
    lines.push("  {rank=same; common; product; sales;}".into());
    lines.push("  {rank=same; customer; underwriting;}".into());
    lines.push("  {rank=same; billing; claim; commission; reinsurance;}".into());
    lines.push("  {rank=same; accounting; service; audit; digital;}".into());
    lines.push("}".into());
    lines.join("\n")
}

/// 이 테이블들과 직접 참조 관계에 있는 다른 도메인의 테이블
fn related<'a>(m: &'a Model, tables: &[&Table]) -> Vec<&'a Table> {
    let own: BTreeSet<String> = tables.iter().map(|t| t.full()).collect();
    let mut dims = BTreeSet::new();
    for r in &m.relations {
        match (own.contains(&r.child), own.contains(&r.parent)) {
            (true, false) => dims.insert(&r.parent),
            (false, true) => dims.insert(&r.child),
            _ => false,
        };
    }
    dims.into_iter().filter_map(|full| m.table(full)).collect()
}

/// 생성할 dot 파일 전체: (확장자를 뺀 `erd/` 기준 경로, dot 소스)
pub fn diagrams(m: &Model) -> Vec<(String, String)> {
    let all: Vec<_> = m.tables.iter().collect();
    let mut out = vec![
        ("00_conceptual_overview".to_string(), overview(m)),
        (
            "10_logical_erd_full".to_string(),
            graph(
                m,
                &all,
                &[],
                "lifeins 생명보험 데모 DB — 논리 ERD (Logical Data Model)",
                View::Logical,
                Layout { rankdir: "TB", ranksep: "1.4", nodesep: "0.5" },
            ),
        ),
        (
            "20_physical_erd_full".to_string(),
            graph(
                m,
                &all,
                &[],
                "lifeins 생명보험 데모 DB — 물리 ERD (Physical Data Model, PostgreSQL 17)",
                View::Physical,
                Layout { rankdir: "TB", ranksep: "1.6", nodesep: "0.5" },
            ),
        ),
    ];
    for (i, s) in SCHEMAS.iter().enumerate() {
        let tables: Vec<_> = m.in_schema(s.name).collect();
        let dims = related(m, &tables);
        for (view, dir, word, ranksep) in [(View::Logical, "logical", "논리", "1.0"), (View::Physical, "physical", "물리", "1.2")] {
            let title = format!("{word} ERD — {} ({})", s.kname, s.name);
            let layout = Layout { rankdir: "LR", ranksep, nodesep: "0.35" };
            out.push((format!("{dir}/{:02}_{}", i + 1, s.name), graph(m, &tables, &dims, &title, view, layout)));
        }
    }
    out
}

/// `erd/README.md`
pub fn readme() -> &'static str {
    "\
# ERD 산출물

| 파일 | 내용 |
|---|---|
| `00_conceptual_overview.*` | 주제영역(14개 도메인) 개요 — 도메인 간 참조 관계 수 |
| `10_logical_erd_full.*` | 논리 ERD 전체 (한글 엔터티/속성, 까마귀발 표기, 도메인별 클러스터) |
| `20_physical_erd_full.*` | 물리 ERD 전체 (테이블/컬럼/데이터타입/PK/FK/파티션) |
| `logical/NN_<schema>.*` | 도메인별 논리 ERD (점선 박스 = 외부 도메인 참조 엔터티) |
| `physical/NN_<schema>.*` | 도메인별 물리 ERD |

- 형식: `.svg`(확대/툴팁 지원, 권장), `.png`, `.pdf`, `.dot`(Graphviz 소스)
- 표기: **PK** 기본키, **FK** 외래키 제약, **fk** 논리 참조(대량 이력 파티션 테이블은 성능을 위해 FK 제약 미생성), 회색 속성 = NULL 허용, `ID` = IDENTITY, `SEQ` = 시퀀스 기본값, `GEN` = 생성 컬럼
- 관계선: 부모(1) 쪽 `||`, 자식(다) 쪽 까마귀발(`|<` 필수, `o<` 선택), 점선 = 논리 참조
- 재생성: `lifeins gen erd` (graphviz, Noto Sans CJK 폰트 필요)
"
}
