//! 생명보험 데모 데이터베이스(lifeins)의 데이터모델 메타데이터.
//!
//! 이 크레이트 하나가 DDL(`sql/01·02·05·99`), 데이터 사전(`docs/data_dictionary.md`),
//! 논리·물리 ERD(`erd/`)의 공통 소스다. 테이블을 바꾸려면 [`tables`] 아래 파일을 고친 뒤
//! `lifeins gen all` 을 실행한다.

pub mod ddl;
pub mod dictionary;
pub mod dsl;
pub mod erd;
pub mod tables;

use dsl::{Schema, Table};

pub const SCHEMAS: [Schema; 14] = [
    schema("common", "공통", "공통코드, 행정구역, 시스템 사용자, 배치이력 등 전사 공통 기준정보"),
    schema("customer", "고객", "개인/법인 고객 마스터, 주소·연락처·동의·관계, 고객정보 변경이력"),
    schema("product", "상품", "보험상품·상품버전·담보(급부)·보험료율·위험률·인수규칙·준비금계수"),
    schema("sales", "영업조직", "영업조직 계층, 모집인(설계사), 소속이력, 영업목표"),
    schema("underwriting", "청약/인수심사", "청약, 청약담보, 계약전 알릴의무(고지), 건강진단, 인수심사 결정"),
    schema("policy", "보험계약/보전", "보험계약 마스터, 계약관계자, 계약담보, 상태이력, 계약변경(보전), 약관대출, 해지, 부활"),
    schema("billing", "수납", "납입계좌, 회차별 보험료 수납이력, 환급, 납입최고/실효예고 통지"),
    schema("claim", "보험금지급", "사고접수/청구, 청구담보, 서류, 심사, 조사, 지급이력"),
    schema("commission", "수수료", "모집수수료율, 수수료 원장(계산·지급·환수)"),
    schema("reinsurance", "재보험", "재보험사, 재보험특약(출재계약), 출재, 출재보험료/재보험금 정산"),
    schema("accounting", "회계/계리", "계정과목, 회계분개, IFRS17 계약그룹, 책임준비금 월말 스냅샷"),
    schema("service", "고객서비스", "고객 상담이력(콜센터/챗봇/앱), 민원"),
    schema("audit", "감사/보안", "시스템 감사로그, 개인정보 접근기록"),
    schema(
        "digital",
        "디지털채널",
        "온라인회원·로그인·세션, 본인인증, 보험료설계, 온라인청약, 전자서명, 1:1문의, 알림, 공지·FAQ, 상품전시",
    ),
];

const fn schema(name: &'static str, kname: &'static str, desc: &'static str) -> Schema {
    Schema { name, kname, desc }
}

/// 자식 컬럼 → 부모 컬럼 참조
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Relation {
    pub child: String,
    pub child_col: &'static str,
    pub parent: String,
    pub parent_col: &'static str,
    /// `true` = FK 제약, `false` = 논리 참조
    pub hard: bool,
}

/// 모델 전체. 생성기들이 이 값을 받아 산출물을 만든다.
pub struct Model {
    pub tables: Vec<Table>,
    pub relations: Vec<Relation>,
}

impl Model {
    pub fn load() -> Self {
        let tables = tables::all();
        let relations = tables
            .iter()
            .flat_map(|t| {
                t.cols.iter().filter_map(|c| {
                    let (parent, parent_col) = c.target()?.rsplit_once('.').expect("참조는 schema.table.column 형식");
                    Some(Relation { child: t.full(), child_col: c.name, parent: parent.to_string(), parent_col, hard: c.fk.is_some() })
                })
            })
            .collect();
        Model { tables, relations }
    }

    pub fn table(&self, full: &str) -> Option<&Table> {
        self.tables.iter().find(|t| t.full() == full)
    }

    pub fn in_schema<'a>(&'a self, schema: &'a str) -> impl Iterator<Item = &'a Table> + 'a {
        self.tables.iter().filter(move |t| t.schema == schema)
    }

    pub fn column_count(&self) -> usize {
        self.tables.iter().map(|t| t.cols.len()).sum()
    }
}
