//! 데이터 사전(`docs/data_dictionary.md`) 생성

use crate::dsl::Table;
use crate::{Model, SCHEMAS};

/// 천 단위 구분 기호
fn thousands(n: u64) -> String {
    let digits = n.to_string();
    let mut out = String::with_capacity(digits.len() + digits.len() / 3);
    for (i, ch) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(ch);
    }
    out
}

fn column_rows(t: &Table) -> impl Iterator<Item = String> + '_ {
    let pk = t.pk_cols();
    t.cols.iter().map(move |c| {
        let keys: Vec<_> = [(pk.contains(&c.name), "PK"), (c.unique, "UQ"), (c.fk.is_some(), "FK")]
            .into_iter()
            .filter_map(|(on, label)| on.then_some(label))
            .collect();
        let target = match (c.fk, c.reference) {
            (Some(fk), _) => format!("`{fk}`"),
            (None, Some(r)) => format!("`{r} (논리)`"),
            (None, None) => String::new(),
        };
        let mut notes: Vec<String> = c.desc.map(str::to_string).into_iter().collect();
        notes.extend(c.default.map(|d| format!("기본값 {d}")));
        notes.extend(c.generated.map(|_| "생성 컬럼".to_string()));
        format!(
            "| `{}` | {} | {} | {} | {} | {target} | {} |",
            c.name,
            c.kname,
            c.ty,
            if c.required() { "" } else { "Y" },
            keys.join(","),
            notes.join(" ")
        )
    })
}

pub fn markdown(m: &Model) -> String {
    let mut out: Vec<String> = vec![
        "# lifeins 데이터 사전 (테이블/컬럼 정의서)".into(),
        String::new(),
        "자동 생성: `lifeins gen ddl` (원본: `crates/lifeins-model`)".into(),
        String::new(),
        format!("- 스키마 {}개, 테이블 {}개, 컬럼 {}개, 관계 {}개", SCHEMAS.len(), m.tables.len(), m.column_count(), m.relations.len()),
        format!(
            "- 파티션 테이블: {}",
            m.tables.iter().filter(|t| t.partition.is_some()).map(|t| format!("`{}`", t.full())).collect::<Vec<_>>().join(", ")
        ),
        String::new(),
        "## 스키마 개요".into(),
        String::new(),
        "| 스키마 | 한글명 | 설명 | 테이블 수 |".into(),
        "|---|---|---|---|".into(),
    ];
    out.extend(SCHEMAS.iter().map(|s| format!("| `{}` | {} | {} | {} |", s.name, s.kname, s.desc, m.in_schema(s.name).count())));
    out.push(String::new());

    for s in SCHEMAS {
        out.push(format!("## {} ({})", s.name, s.kname));
        out.push(String::new());
        for t in m.in_schema(s.name) {
            let full = t.full();
            out.push(format!("### `{full}` — {}", t.kname));
            out.push(String::new());
            out.push(format!("{}  ", t.desc));
            let mut meta = vec![format!("구분: {}", t.kind.as_str()), format!("SF=1 예상 행수: {}", thousands(t.rows_sf1))];
            if let Some(p) = &t.partition {
                let hash = p.hash.map(|(k, n)| format!(" + HASH({k}) x{n}")).unwrap_or_default();
                meta.push(format!("파티션: RANGE({}) 월별 {} ~ {}{hash} + DEFAULT", p.key, p.start, p.end));
            }
            out.push(meta.join("  \n"));
            out.push(String::new());
            out.push("| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |".into());
            out.push("|---|---|---|---|---|---|---|".into());
            out.extend(column_rows(t));
            let children: Vec<_> = m
                .relations
                .iter()
                .filter(|r| r.parent == full)
                .map(|r| format!("`{}.{}`{}", r.child, r.child_col, if r.hard { "" } else { "(논리)" }))
                .collect();
            if !children.is_empty() {
                out.push(String::new());
                out.push(format!("참조하는 테이블: {}", children.join(", ")));
            }
            out.push(String::new());
        }
    }
    out.join("\n")
}

#[cfg(test)]
mod tests {
    #[test]
    fn thousands_separator() {
        assert_eq!(super::thousands(0), "0");
        assert_eq!(super::thousands(999), "999");
        assert_eq!(super::thousands(1_000), "1,000");
        assert_eq!(super::thousands(10_900_000), "10,900,000");
    }
}
