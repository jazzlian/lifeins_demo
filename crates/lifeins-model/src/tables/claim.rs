//! claim — 보험금지급: 사고접수/청구, 청구담보, 서류, 심사, 조사, 지급이력

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("claim", "claim", "보험금청구(사고접수)")
            .desc("사망/진단/수술/입원/장해/만기/연금 등 보험금 청구 접수 및 처리상태")
            .kind(Kind::Transaction)
            .rows(112_000)
            .cols([
                col("claim_id", "bigint", "청구ID").pk().identity(),
                col("claim_no", "varchar(20)", "청구번호").nn().unique(),
                col("policy_id", "bigint", "계약ID").nn().fk("policy.policy.policy_id"),
                col("insured_customer_id", "bigint", "피보험자고객ID").nn().fk("customer.customer.customer_id"),
                col("claimant_customer_id", "bigint", "청구인고객ID").nn().fk("customer.customer.customer_id"),
                col("claim_type", "varchar(2)", "청구유형").nn().desc("01 사망, 02 진단, 03 수술, 04 입원, 05 장해, 06 만기, 07 생존/축하금, 08 연금, 09 실손의료, 10 납입면제"),
                col("accident_date", "date", "사고/진단일").nn(),
                col("accident_type", "varchar(2)", "사고유형").nn().desc("01 질병, 02 상해(재해), 03 교통사고, 04 만기/생존"),
                col("diagnosis_code", "varchar(10)", "진단코드(KCD)"),
                col("hospital_name", "varchar(100)", "병원명"),
                col("receipt_date", "date", "접수일").nn(),
                col("receipt_channel", "varchar(2)", "접수채널").nn().desc("01 모바일앱, 02 콜센터, 03 방문, 04 팩스/우편, 05 설계사, 06 홈페이지"),
                col("claimed_amount", "numeric(15,0)", "청구금액").nn(),
                col("approved_amount", "numeric(15,0)", "승인금액"),
                col("paid_amount", "numeric(15,0)", "지급금액"),
                col("claim_status", "varchar(2)", "청구상태").nn().desc("01 접수, 02 심사중, 03 조사중, 04 지급결정, 05 지급완료, 06 부지급, 07 일부지급, 08 취하"),
                col("decision_date", "date", "결정일"),
                col("adjuster_user_id", "varchar(30)", "보상담당자ID").fk("common.app_user.user_id"),
                col("fraud_suspicion_yn", "char(1)", "사기의심여부").nn().default("'N'"),
                col("accident_detail", "varchar(500)", "사고내용").desc("청구인이 적은 사고·진단 경위"),
                col("payout_bank_code", "varchar(3)", "수령은행코드"),
                col("payout_account_no_masked", "varchar(30)", "수령계좌번호마스킹"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
                col("updated_at", "timestamptz", "수정일시").nn().default("now()"),
            ])
            .index(index(["policy_id"]))
            .index(index(["insured_customer_id"]))
            .index(index(["receipt_date"]))
            .index(index(["claim_status"]).filter("claim_status IN ('01','02','03')"))
            .index(index(["diagnosis_code"])),
        table("claim", "claim_coverage", "청구담보")
            .desc("청구 건의 담보별 청구/사정/승인 금액 및 면부책 판단")
            .kind(Kind::Transaction)
            .rows(115_000)
            .cols([
                col("claim_coverage_id", "bigint", "청구담보ID").pk().identity(),
                col("claim_id", "bigint", "청구ID").nn().fk("claim.claim.claim_id"),
                col("policy_coverage_id", "bigint", "계약담보ID").nn().fk("policy.policy_coverage.policy_coverage_id"),
                col("coverage_id", "integer", "담보ID").nn().fk("product.coverage.coverage_id"),
                col("medical_expense", "numeric(15,0)", "본인부담의료비").desc("실손 담보만. 영수증에서 고객이 실제로 낸 금액. 자기부담금을 빼면 청구금액이 된다"),
                col("claimed_amount", "numeric(15,0)", "청구금액").nn(),
                col("assessed_amount", "numeric(15,0)", "사정금액"),
                col("approved_amount", "numeric(15,0)", "승인금액"),
                col("assessment_result", "varchar(2)", "사정결과").desc("01 지급, 02 일부지급, 03 부지급, 04 면책"),
                col("rejection_reason_code", "varchar(2)", "부지급사유").desc("01 면책기간, 02 고지의무위반, 03 보장범위외, 04 서류미비, 05 중복청구"),
            ])
            .index(index(["claim_id"]))
            .index(index(["policy_coverage_id"])),
        table("claim", "claim_document", "청구서류")
            .desc("청구서/진단서/영수증/사망진단서 등 접수 서류 메타데이터")
            .kind(Kind::Transaction)
            .rows(489_000)
            .cols([
                col("document_id", "bigint", "서류ID").pk().identity(),
                col("claim_id", "bigint", "청구ID").nn().fk("claim.claim.claim_id"),
                col("document_type", "varchar(2)", "서류유형").nn().desc("01 청구서, 02 진단서, 03 진료비영수증, 04 입퇴원확인서, 05 수술확인서, 06 사망진단서, 07 가족관계증명서, 08 신분증, 09 통장사본, 10 기타"),
                col("file_name", "varchar(200)", "파일명").nn(),
                col("file_size_bytes", "integer", "파일크기(byte)"),
                col("storage_path", "varchar(300)", "저장경로"),
                col("received_at", "timestamptz", "접수일시").nn(),
                col("verified_yn", "char(1)", "검증여부").nn().default("'N'"),
                col("verified_by", "varchar(30)", "검증자"),
            ])
            .index(index(["claim_id"])),
        table("claim", "claim_assessment", "보험금심사")
            .desc("자동/심사자/의료자문/손해사정 단계별 심사 결과")
            .kind(Kind::Transaction)
            .rows(120_000)
            .cols([
                col("assessment_id", "bigint", "심사ID").pk().identity(),
                col("claim_id", "bigint", "청구ID").nn().fk("claim.claim.claim_id"),
                col("assessment_seq", "smallint", "심사차수").nn().default("1"),
                col("assessment_type", "varchar(2)", "심사유형").nn().desc("01 자동심사, 02 심사자심사, 03 의료자문, 04 손해사정"),
                col("assessor_user_id", "varchar(30)", "심사자ID").fk("common.app_user.user_id"),
                col("assessment_result", "varchar(2)", "심사결과").nn().desc("01 지급, 02 일부지급, 03 부지급, 04 추가조사, 05 보류"),
                col("approved_amount", "numeric(15,0)", "승인금액"),
                col("medical_advice_yn", "char(1)", "의료자문여부").nn().default("'N'"),
                col("assessed_at", "timestamptz", "심사일시").nn(),
                col("comments", "varchar(1000)", "심사의견"),
            ])
            .unique(["claim_id", "assessment_seq"]),
        table("claim", "claim_investigation", "사고조사")
            .desc("현장/의료기록/특별(SIU) 조사 결과")
            .kind(Kind::Transaction)
            .rows(4_490)
            .cols([
                col("investigation_id", "bigint", "조사ID").pk().identity(),
                col("claim_id", "bigint", "청구ID").nn().fk("claim.claim.claim_id"),
                col("investigator_user_id", "varchar(30)", "조사자ID").fk("common.app_user.user_id"),
                col("investigation_type", "varchar(2)", "조사유형").nn().desc("01 현장조사, 02 의료기록조사, 03 특별조사(SIU), 04 외부위탁조사"),
                col("start_date", "date", "조사시작일").nn(),
                col("end_date", "date", "조사종료일"),
                col("result_code", "varchar(2)", "조사결과").desc("01 이상없음, 02 고지의무위반, 03 보험사기의심, 04 사고경위불일치, 05 진행중"),
                col("result_summary", "varchar(2000)", "조사결과요약"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["claim_id"])),
        table("claim", "claim_payment", "보험금지급이력")
            .desc("보험금/가지급금/지연이자/환수 지급 트랜잭션 (월별 RANGE 파티션)")
            .kind(Kind::History)
            .rows(110_000)
            .partition(monthly("paid_at", WIN_FULL))
            .cols([
                col("payment_id", "bigint", "지급ID").pk().seq(),
                col("claim_id", "bigint", "청구ID").nn().reference("claim.claim.claim_id"),
                col("policy_id", "bigint", "계약ID").nn().reference("policy.policy.policy_id"),
                col("paid_at", "timestamptz", "지급일시").nn(),
                col("payment_seq", "smallint", "지급차수").nn().default("1"),
                col("payment_type", "varchar(2)", "지급유형").nn().desc("01 보험금, 02 가지급금, 03 지연이자, 04 추가지급, 05 환수(음수)"),
                col("amount", "numeric(15,0)", "지급금액").nn(),
                col("withholding_tax", "numeric(15,0)", "원천징수세액").nn().default("0"),
                col("net_amount", "numeric(15,0)", "실지급액").nn(),
                col("payee_customer_id", "bigint", "수령인고객ID").nn().reference("customer.customer.customer_id"),
                col("bank_code", "varchar(3)", "은행코드"),
                col("account_no_masked", "varchar(30)", "계좌번호마스킹"),
                col("payment_status", "varchar(2)", "지급상태").nn().desc("01 지급완료, 02 지급실패, 03 반환"),
            ])
            .index(index(["claim_id"]))
            .index(index(["policy_id", "paid_at"])),
    ]
}
