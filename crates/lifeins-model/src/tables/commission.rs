//! commission — 수수료: 모집수수료율, 수수료 원장(계산·지급·환수)

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("commission", "commission_rate", "수수료율")
            .desc("상품·채널·수수료유형·경과년도별 모집수수료율")
            .kind(Kind::Reference)
            .rows(900)
            .cols([
                col("rate_id", "integer", "수수료율ID").pk().identity(),
                col("product_id", "integer", "상품ID").nn().fk("product.product.product_id"),
                col("channel_type", "varchar(2)", "채널유형").nn(),
                col("commission_type", "varchar(2)", "수수료유형")
                    .nn()
                    .desc("01 초년도(신계약)수수료, 02 계속(유지)수수료, 03 유지율보너스, 04 환수"),
                col("policy_year", "smallint", "경과년도").nn(),
                col("rate", "numeric(7,4)", "수수료율(%)").nn().desc("월납보험료 대비 %"),
                col("effective_from", "date", "적용시작일").nn(),
                col("effective_to", "date", "적용종료일"),
            ])
            .unique(["product_id", "channel_type", "commission_type", "policy_year", "effective_from"]),
        table("commission", "commission_ledger", "수수료원장")
            .desc("모집인·계약·정산월별 수수료 계산/확정/지급/환수 원장 (월별 RANGE 파티션)")
            .kind(Kind::History)
            .rows(4_210_000)
            .partition(monthly("settlement_month", WIN_RECENT))
            .cols([
                col("ledger_id", "bigint", "원장ID").pk().seq(),
                col("agent_id", "integer", "모집인ID").nn().reference("sales.agent.agent_id"),
                col("org_id", "integer", "조직ID").nn().reference("sales.organization.org_id"),
                col("policy_id", "bigint", "계약ID").nn().reference("policy.policy.policy_id"),
                col("settlement_month", "date", "정산월").nn().desc("해당 월 1일"),
                col("commission_type", "varchar(2)", "수수료유형").nn(),
                col("base_premium", "numeric(15,0)", "기준보험료").nn(),
                col("rate", "numeric(7,4)", "적용요율(%)").nn(),
                col("commission_amount", "numeric(15,0)", "수수료금액").nn(),
                col("clawback_amount", "numeric(15,0)", "환수금액").nn().default("0"),
                col("tax_amount", "numeric(15,0)", "원천세액").nn().default("0"),
                col("net_amount", "numeric(15,0)", "실지급액").nn(),
                col("payment_status", "varchar(2)", "지급상태").nn().desc("01 계산, 02 확정, 03 지급완료, 04 보류"),
                col("paid_at", "timestamptz", "지급일시"),
            ])
            .index(index(["agent_id", "settlement_month"]))
            .index(index(["policy_id"])),
    ]
}
