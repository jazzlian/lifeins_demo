//! 저장소에 있는 산출물이 모델에서 생성한 결과와 같은지 확인한다.
//! 모델을 고친 뒤 `lifeins gen all` 을 잊으면 이 테스트가 실패한다.

use std::path::PathBuf;

use lifeins_model::{Model, SCHEMAS, ddl, dictionary, erd};

fn read(rel: &str) -> String {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..").join(rel);
    // Windows 에서 CRLF 로 체크아웃해도 내용만 비교한다
    std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display())).replace("\r\n", "\n")
}

fn assert_same(rel: &str, generated: &str) {
    let saved = read(rel);
    if saved != generated {
        let line = saved.lines().zip(generated.lines()).position(|(a, b)| a != b).map_or(0, |i| i + 1);
        panic!("{rel} 가 모델과 다릅니다({line}번째 줄). `lifeins gen all` 을 실행하세요.");
    }
}

#[test]
fn model_size() {
    let m = Model::load();
    assert_eq!((SCHEMAS.len(), m.tables.len(), m.column_count(), m.relations.len()), (14, 83, 860, 140));
}

#[test]
fn every_reference_points_to_an_existing_column() {
    let m = Model::load();
    for r in &m.relations {
        let parent = m.table(&r.parent).unwrap_or_else(|| panic!("{} 없음", r.parent));
        assert!(parent.col(r.parent_col).is_some(), "{}.{} 없음", r.parent, r.parent_col);
    }
}

#[test]
fn ddl_and_dictionary_are_current() {
    let m = Model::load();
    assert_same("sql/01_schema.sql", &ddl::schema_sql(&m));
    assert_same("sql/02_partitions.sql", &ddl::partitions_sql(&m));
    assert_same("sql/05_constraints_indexes.sql", &ddl::constraints_sql(&m));
    assert_same("sql/99_drop_all.sql", &ddl::drop_sql());
    assert_same("docs/data_dictionary.md", &dictionary::markdown(&m));
}

#[test]
fn erd_sources_are_current() {
    let m = Model::load();
    let diagrams = erd::diagrams(&m);
    assert_eq!(diagrams.len(), 3 + 2 * SCHEMAS.len());
    for (base, dot) in diagrams {
        assert_same(&format!("erd/{base}.dot"), &dot);
    }
    assert_same("erd/README.md", erd::readme());
}
