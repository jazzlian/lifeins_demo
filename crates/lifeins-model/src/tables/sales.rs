//! sales — 영업조직: 영업조직 계층, 모집인(설계사), 소속이력, 영업목표

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("sales", "organization", "영업조직").desc("본사-사업본부-지역단-지점 계층 및 채널").kind(Kind::Master).rows(259).cols([
            col("org_id", "integer", "조직ID").pk().identity(),
            col("org_code", "varchar(10)", "조직코드").nn().unique(),
            col("org_name", "varchar(100)", "조직명").nn(),
            col("org_level", "varchar(2)", "조직레벨").nn().desc("01 본사, 02 사업본부, 03 지역단, 04 지점"),
            col("parent_org_id", "integer", "상위조직ID").fk("sales.organization.org_id"),
            col("channel_type", "varchar(2)", "채널유형")
                .nn()
                .desc("01 전속FC, 02 GA, 03 방카슈랑스, 04 TM, 05 온라인/다이렉트, 06 법인영업"),
            col("region_code", "varchar(10)", "행정구역코드").fk("common.region.region_code"),
            col("open_date", "date", "개설일").nn(),
            col("close_date", "date", "폐쇄일"),
            col("org_status", "varchar(2)", "조직상태").nn().default("'01'").desc("01 운영, 02 폐쇄"),
        ]),
        table("sales", "agent", "모집인(설계사)")
            .desc("전속FC/GA/방카/TM 등 모집인 마스터")
            .kind(Kind::Master)
            .rows(20_000)
            .cols([
                col("agent_id", "integer", "모집인ID").pk().identity(),
                col("agent_code", "varchar(10)", "모집인코드").nn().unique(),
                col("agent_name", "varchar(50)", "모집인명").nn(),
                col("org_id", "integer", "소속조직ID").nn().fk("sales.organization.org_id"),
                col("channel_type", "varchar(2)", "채널유형").nn(),
                col("license_no", "varchar(20)", "모집자격번호"),
                col("variable_license_yn", "char(1)", "변액자격여부").nn().default("'N'"),
                col("appointment_date", "date", "위촉일").nn(),
                col("termination_date", "date", "해촉일"),
                col("agent_status", "varchar(2)", "모집인상태").nn().desc("01 활동, 02 휴직, 03 해촉"),
                col("agent_grade", "varchar(2)", "모집인등급").desc("01 신인, 02 일반, 03 우수, 04 MDRT"),
                col("birth_date", "date", "생년월일"),
                col("gender", "char(1)", "성별"),
                col("mobile_no", "varchar(20)", "휴대폰번호"),
                col("email", "varchar(100)", "이메일"),
                col("ga_company_name", "varchar(100)", "GA소속법인명"),
                col("recruiter_agent_id", "integer", "도입모집인ID").fk("sales.agent.agent_id"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["org_id"]))
            .index(index(["agent_name"])),
        table("sales", "agent_assignment_history", "모집인소속이력")
            .desc("모집인의 조직 이동/소속 변경 이력")
            .kind(Kind::History)
            .rows(29_500)
            .cols([
                col("assignment_id", "bigint", "소속이력ID").pk().identity(),
                col("agent_id", "integer", "모집인ID").nn().fk("sales.agent.agent_id"),
                col("org_id", "integer", "조직ID").nn().fk("sales.organization.org_id"),
                col("from_date", "date", "소속시작일").nn(),
                col("to_date", "date", "소속종료일"),
                col("reason_code", "varchar(2)", "변경사유").desc("01 신규위촉, 02 조직개편, 03 전보, 04 승격"),
            ])
            .index(index(["agent_id", "from_date"])),
        table("sales", "sales_target", "영업목표")
            .desc("조직·월별 신계약 건수/초회보험료/유지율 목표")
            .kind(Kind::Master)
            .rows(24_200)
            .cols([
                col("target_id", "bigint", "목표ID").pk().identity(),
                col("org_id", "integer", "조직ID").nn().fk("sales.organization.org_id"),
                col("target_month", "date", "목표월").nn(),
                col("target_type", "varchar(2)", "목표유형").nn().desc("01 신계약건수, 02 월납환산초회보험료, 03 13회차유지율"),
                col("target_value", "numeric(18,2)", "목표값").nn(),
            ])
            .unique(["org_id", "target_month", "target_type"]),
    ]
}
