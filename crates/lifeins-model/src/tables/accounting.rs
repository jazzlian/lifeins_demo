//! accounting — 회계/계리: 계정과목, 회계분개, IFRS17 계약그룹, 책임준비금 월말 스냅샷

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("accounting", "gl_account", "계정과목").desc("총계정원장 계정과목 및 IFRS17 분류").kind(Kind::Reference).rows(57).cols([
            col("account_code", "varchar(10)", "계정코드").pk(),
            col("account_name", "varchar(100)", "계정과목명").nn(),
            col("account_type", "varchar(2)", "계정유형").nn().desc("01 자산, 02 부채, 03 자본, 04 수익, 05 비용"),
            col("parent_account_code", "varchar(10)", "상위계정코드").fk("accounting.gl_account.account_code"),
            col("ifrs17_category", "varchar(30)", "IFRS17분류").desc("보험수익, 보험서비스비용, 보험금융손익, 보험계약부채 등"),
            col("use_yn", "char(1)", "사용여부").nn().default("'Y'"),
        ]),
        table("accounting", "ifrs17_contract_group", "IFRS17계약그룹")
            .desc("상품·발행연도(코호트)·수익성 구분별 보험계약 집합 및 측정모형")
            .kind(Kind::Reference)
            .rows(284)
            .cols([
                col("group_id", "integer", "계약그룹ID").pk().identity(),
                col("group_code", "varchar(30)", "계약그룹코드").nn().unique(),
                col("product_id", "integer", "상품ID").nn().fk("product.product.product_id"),
                col("cohort_year", "smallint", "코호트(발행연도)").nn(),
                col("profitability_bucket", "varchar(2)", "수익성구분").nn().desc("01 수익성계약, 02 손실부담계약, 03 기타(손실전환가능)"),
                col("measurement_model", "varchar(3)", "측정모형").nn().desc("GMM 일반모형, PAA 보험료배분접근법, VFA 변동수수료접근법"),
                col("portfolio_code", "varchar(20)", "포트폴리오코드").nn(),
            ]),
        table("accounting", "journal_entry", "회계분개")
            .desc("수납/지급/수수료/재보험/계리 소스별 분개 라인 (월별 RANGE 파티션)")
            .kind(Kind::History)
            .rows(2_530_000)
            .partition(monthly("entry_date", WIN_RECENT))
            .cols([
                col("journal_id", "bigint", "분개ID").pk().seq(),
                col("entry_date", "date", "회계일자").nn(),
                col("journal_no", "varchar(20)", "전표번호").nn(),
                col("line_no", "smallint", "라인번호").nn(),
                col("account_code", "varchar(10)", "계정코드").nn().reference("accounting.gl_account.account_code"),
                col("debit_amount", "numeric(18,0)", "차변금액").nn().default("0"),
                col("credit_amount", "numeric(18,0)", "대변금액").nn().default("0"),
                col("source_system", "varchar(20)", "소스시스템").nn().desc("BILLING, CLAIM, COMMISSION, REINSURANCE, ACTUARIAL, LOAN, GL"),
                col("source_ref_type", "varchar(20)", "원천참조유형"),
                col("source_ref_id", "bigint", "원천참조ID"),
                col("policy_id", "bigint", "계약ID").reference("policy.policy.policy_id"),
                col("cost_center_org_id", "integer", "원가중심조직ID").reference("sales.organization.org_id"),
                col("description", "varchar(200)", "적요"),
                col("posted_yn", "char(1)", "전기여부").nn().default("'Y'"),
                col("posted_at", "timestamptz", "전기일시"),
            ])
            .index(index(["journal_no", "entry_date"]))
            .index(index(["account_code", "entry_date"]))
            .index(index(["policy_id"]).filter("policy_id IS NOT NULL")),
        table("accounting", "reserve_snapshot", "책임준비금스냅샷")
            .desc("계약별 월말 보험료적립금/미경과보험료/지급준비금/해약환급금 및 IFRS17 BEL·RA·CSM (월별 RANGE 파티션)")
            .kind(Kind::History)
            .rows(2_870_000)
            .partition(monthly("snapshot_date", ("2025-01-01", "2027-01-01")))
            .cols([
                col("snapshot_id", "bigint", "스냅샷ID").pk().seq(),
                col("snapshot_date", "date", "기준일(월말)").nn(),
                col("policy_id", "bigint", "계약ID").nn().reference("policy.policy.policy_id"),
                col("product_id", "integer", "상품ID").nn().reference("product.product.product_id"),
                col("ifrs17_group_id", "integer", "IFRS17계약그룹ID").reference("accounting.ifrs17_contract_group.group_id"),
                col("policy_year", "smallint", "경과년도").nn(),
                col("premium_reserve", "numeric(15,0)", "보험료적립금").nn(),
                col("unearned_premium_reserve", "numeric(15,0)", "미경과보험료적립금").nn().default("0"),
                col("claim_reserve", "numeric(15,0)", "지급준비금").nn().default("0"),
                col("surrender_value", "numeric(15,0)", "해약환급금").nn(),
                col("best_estimate_liability", "numeric(15,0)", "최선추정부채(BEL)").nn(),
                col("risk_adjustment", "numeric(15,0)", "위험조정(RA)").nn(),
                col("contractual_service_margin", "numeric(15,0)", "보험계약마진(CSM)").nn(),
            ])
            .index(index(["policy_id", "snapshot_date"]))
            .index(index(["ifrs17_group_id", "snapshot_date"])),
    ]
}
