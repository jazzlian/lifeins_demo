//! service — 고객서비스: 고객 상담이력(콜센터/챗봇/앱), 민원

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("service", "contact_history", "고객상담이력")
            .desc("콜센터/챗봇/앱/방문 상담 이력 (월별 RANGE + 고객ID HASH 2단계 파티션)")
            .kind(Kind::History)
            .rows(1_790_000)
            .partition(monthly("contact_at", WIN_RECENT).hash("customer_id", 4))
            .cols([
                col("contact_id", "bigint", "상담ID").pk().seq(),
                col("customer_id", "bigint", "고객ID").nn().reference("customer.customer.customer_id"),
                col("policy_id", "bigint", "계약ID").reference("policy.policy.policy_id"),
                col("contact_at", "timestamptz", "상담일시").nn(),
                col("channel_code", "varchar(2)", "상담채널").nn().desc("01 콜센터인바운드, 02 콜센터아웃바운드, 03 챗봇, 04 채팅상담, 05 방문(고객플라자), 06 모바일앱, 07 이메일, 08 설계사, 09 홈페이지(1:1문의)"),
                col("contact_category", "varchar(2)", "상담유형").nn().desc("01 계약조회, 02 보험료납입/이체, 03 보험금청구, 04 계약변경, 05 해지/환급금, 06 대출, 07 상품문의, 08 불만/민원, 09 주소/연락처변경, 10 증명서발급"),
                col("contact_summary", "varchar(500)", "상담요약"),
                col("handled_by", "varchar(30)", "상담원ID"),
                col("handle_duration_sec", "integer", "처리시간(초)"),
                col("satisfaction_score", "smallint", "만족도(1~5)"),
                col("follow_up_required_yn", "char(1)", "후속조치필요여부").nn().default("'N'"),
            ])
            .index(index(["customer_id", "contact_at"]))
            .index(index(["policy_id"]).filter("policy_id IS NOT NULL")),
        table("service", "complaint", "민원")
            .desc("자체/금감원/소비자원 접수 민원 및 처리 결과")
            .kind(Kind::Transaction)
            .rows(18_200)
            .cols([
                col("complaint_id", "bigint", "민원ID").pk().identity(),
                col("complaint_no", "varchar(20)", "민원번호").nn().unique(),
                col("customer_id", "bigint", "고객ID").nn().fk("customer.customer.customer_id"),
                col("policy_id", "bigint", "계약ID").fk("policy.policy.policy_id"),
                col("claim_id", "bigint", "청구ID").fk("claim.claim.claim_id"),
                col("complaint_type", "varchar(2)", "민원유형").nn().desc("01 불완전판매, 02 보험금지급지연/부지급, 03 계약변경처리, 04 보험료이체오류, 05 상담불친절, 06 개인정보"),
                col("receipt_channel", "varchar(2)", "접수경로").nn().desc("01 당사접수, 02 금융감독원, 03 소비자원, 04 온라인"),
                col("received_at", "timestamptz", "접수일시").nn(),
                col("due_date", "date", "처리기한").nn(),
                col("completed_at", "timestamptz", "처리완료일시"),
                col("complaint_status", "varchar(2)", "처리상태").nn().desc("01 접수, 02 처리중, 03 완료, 04 이관"),
                col("severity", "varchar(2)", "중요도").nn().desc("01 일반, 02 중요, 03 긴급"),
                col("handler_user_id", "varchar(30)", "처리담당자ID").fk("common.app_user.user_id"),
                col("resolution_summary", "varchar(2000)", "처리결과요약"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["customer_id"]))
            .index(index(["received_at"])),
    ]
}
