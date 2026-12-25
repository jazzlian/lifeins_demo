//! reinsurance — 재보험: 재보험사, 재보험특약(출재계약), 출재, 출재보험료/재보험금 정산

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("reinsurance", "reinsurer", "재보험사").desc("출재 대상 재보험사 마스터").kind(Kind::Reference).rows(8).cols([
            col("reinsurer_id", "integer", "재보험사ID").pk().identity(),
            col("reinsurer_code", "varchar(10)", "재보험사코드").nn().unique(),
            col("reinsurer_name", "varchar(100)", "재보험사명").nn(),
            col("country_code", "char(2)", "국가코드").nn(),
            col("credit_rating", "varchar(5)", "신용등급"),
            col("reinsurer_status", "varchar(2)", "상태").nn().default("'01'").desc("01 거래중, 02 거래중지"),
        ]),
        table("reinsurance", "treaty", "재보험특약(출재계약)")
            .desc("비례(QS/Surplus)·비비례(XoL)·임의재보험 특약 조건")
            .kind(Kind::Reference)
            .rows(12)
            .cols([
                col("treaty_id", "integer", "재보험특약ID").pk().identity(),
                col("treaty_code", "varchar(20)", "특약코드").nn().unique(),
                col("reinsurer_id", "integer", "재보험사ID").nn().fk("reinsurance.reinsurer.reinsurer_id"),
                col("treaty_name", "varchar(200)", "특약명").nn(),
                col("treaty_type", "varchar(2)", "특약유형")
                    .nn()
                    .desc("01 비례-Quota Share, 02 비례-Surplus, 03 비비례-XoL, 04 임의재보험(Facultative)"),
                col("covered_benefit_type", "varchar(2)", "대상급부유형").nn(),
                col("retention_amount", "numeric(15,0)", "보유한도액").nn(),
                col("cession_rate", "numeric(6,4)", "출재비율").desc("비례특약의 출재 비율"),
                col("treaty_limit", "numeric(18,0)", "특약한도액"),
                col("effective_from", "date", "적용시작일").nn(),
                col("effective_to", "date", "적용종료일"),
                col("treaty_status", "varchar(2)", "특약상태").nn().default("'01'").desc("01 유효, 02 만료"),
            ]),
        table("reinsurance", "cession", "출재")
            .desc("보유한도 초과 계약담보의 재보험 출재 내역")
            .kind(Kind::Transaction)
            .rows(160_000)
            .cols([
                col("cession_id", "bigint", "출재ID").pk().identity(),
                col("policy_coverage_id", "bigint", "계약담보ID").nn().fk("policy.policy_coverage.policy_coverage_id"),
                col("policy_id", "bigint", "계약ID").nn().fk("policy.policy.policy_id"),
                col("treaty_id", "integer", "재보험특약ID").nn().fk("reinsurance.treaty.treaty_id"),
                col("cession_date", "date", "출재일").nn(),
                col("ceded_sum_assured", "numeric(15,0)", "출재가입금액").nn(),
                col("cession_rate", "numeric(6,4)", "출재비율").nn(),
                col("cession_status", "varchar(2)", "출재상태").nn().default("'01'").desc("01 유효, 02 종료"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["policy_id"]))
            .index(index(["treaty_id"])),
        table("reinsurance", "cession_premium", "출재보험료정산")
            .desc("출재건별 분기 정산(출재보험료, 출재수수료, 재보험금 회수) (월별 RANGE 파티션)")
            .kind(Kind::History)
            .rows(915_000)
            .partition(monthly("settlement_month", WIN_RECENT))
            .cols([
                col("cession_premium_id", "bigint", "정산ID").pk().seq(),
                col("cession_id", "bigint", "출재ID").nn().reference("reinsurance.cession.cession_id"),
                col("treaty_id", "integer", "재보험특약ID").nn().reference("reinsurance.treaty.treaty_id"),
                col("policy_id", "bigint", "계약ID").nn().reference("policy.policy.policy_id"),
                col("settlement_month", "date", "정산월").nn(),
                col("ceded_premium", "numeric(15,0)", "출재보험료").nn(),
                col("ri_commission", "numeric(15,0)", "출재수수료").nn().default("0"),
                col("recovered_claim", "numeric(15,0)", "재보험금회수액").nn().default("0"),
                col("settlement_status", "varchar(2)", "정산상태").nn().desc("01 산출, 02 확정, 03 정산완료"),
            ])
            .index(index(["cession_id", "settlement_month"]))
            .index(index(["treaty_id", "settlement_month"])),
    ]
}
