//! billing — 수납: 납입계좌, 회차별 보험료 수납이력, 환급, 납입최고/실효예고 통지

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("billing", "payment_account", "납입계좌")
            .desc("자동이체 계좌/신용카드 등 보험료 결제수단(마스킹 저장)")
            .kind(Kind::Master)
            .rows(766_000)
            .cols([
                col("account_id", "bigint", "납입계좌ID").pk().identity(),
                col("policy_id", "bigint", "계약ID").nn().fk("policy.policy.policy_id"),
                col("customer_id", "bigint", "예금주고객ID").nn().fk("customer.customer.customer_id"),
                col("payment_method", "varchar(2)", "결제수단").nn().desc("01 자동이체, 02 신용카드, 05 급여이체"),
                col("bank_code", "varchar(3)", "은행/카드사코드"),
                col("bank_name", "varchar(50)", "은행/카드사명"),
                col("account_no_masked", "varchar(30)", "계좌/카드번호마스킹").nn(),
                col("account_no_hash", "varchar(64)", "계좌/카드번호해시"),
                col("holder_name", "varchar(50)", "예금주명"),
                col("transfer_day", "smallint", "이체일").desc("5, 10, 15, 20, 25"),
                col("is_active", "boolean", "사용중여부").nn().default("true"),
                col("valid_from", "date", "유효시작일").nn(),
                col("valid_to", "date", "유효종료일"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["policy_id"]))
            .index(index(["customer_id"])),
        table("billing", "premium_payment", "보험료수납이력")
            .desc("계약별 회차(납입기일) 단위 수납 원장 — 수납/미납/면제/유예 (월별 RANGE 파티션, 최대 볼륨)")
            .kind(Kind::History)
            .rows(10_300_000)
            .partition(monthly("due_date", WIN_RECENT))
            .cols([
                col("payment_id", "bigint", "수납ID").pk().seq(),
                col("policy_id", "bigint", "계약ID").nn().reference("policy.policy.policy_id"),
                col("installment_no", "integer", "납입회차").nn(),
                col("due_date", "date", "납입기일").nn(),
                col("premium_amount", "numeric(12,0)", "청구보험료").nn(),
                col("paid_amount", "numeric(12,0)", "수납금액").nn().default("0"),
                col("payment_status", "varchar(2)", "수납상태")
                    .nn()
                    .desc("01 수납완료, 02 미납, 03 부분납, 04 납입면제, 05 유예, 06 환급/취소"),
                col("paid_at", "timestamptz", "수납일시"),
                col("payment_method", "varchar(2)", "납입방법").nn(),
                col("bank_code", "varchar(3)", "은행/카드사코드"),
                col("receipt_no", "varchar(30)", "영수번호"),
                col("retry_count", "smallint", "재출금시도횟수").nn().default("0"),
                col("arrears_days", "smallint", "연체일수").nn().default("0"),
            ])
            .index(index(["policy_id", "due_date"]))
            .index(index(["paid_at"]).using("brin"))
            .index(index(["payment_status", "due_date"]).filter("payment_status = '02'")),
        table("billing", "premium_refund", "보험료환급")
            .desc("과납/청약철회/무효 등에 따른 보험료 환급")
            .kind(Kind::Transaction)
            .rows(31_100)
            .cols([
                col("refund_id", "bigint", "환급ID").pk().identity(),
                col("policy_id", "bigint", "계약ID").nn().fk("policy.policy.policy_id"),
                col("payment_id", "bigint", "원수납ID").reference("billing.premium_payment.payment_id"),
                col("refund_type", "varchar(2)", "환급유형").nn().desc("01 과납환급, 02 청약철회환급, 03 계약무효환급, 04 감액환급"),
                col("refund_amount", "numeric(15,0)", "환급금액").nn(),
                col("requested_at", "timestamptz", "요청일시").nn(),
                col("paid_at", "timestamptz", "지급일시"),
                col("refund_status", "varchar(2)", "환급상태").nn().desc("01 요청, 02 지급완료, 03 반려"),
                col("bank_code", "varchar(3)", "은행코드"),
                col("account_no_masked", "varchar(30)", "계좌번호마스킹"),
            ])
            .index(index(["policy_id"])),
        table("billing", "lapse_notice", "납입최고/실효통지")
            .desc("미납 계약에 대한 납입안내·최고(독촉)·실효예고·실효통지 발송 이력")
            .kind(Kind::Transaction)
            .rows(372_000)
            .cols([
                col("notice_id", "bigint", "통지ID").pk().identity(),
                col("policy_id", "bigint", "계약ID").nn().fk("policy.policy.policy_id"),
                col("notice_type", "varchar(2)", "통지유형").nn().desc("01 납입안내, 02 납입최고(독촉), 03 실효예고, 04 실효통지"),
                col("notice_date", "date", "통지일").nn(),
                col("delivery_channel", "varchar(2)", "발송채널").nn().desc("01 우편, 02 SMS, 03 이메일, 04 알림톡"),
                col("delivered_yn", "char(1)", "도달여부").nn().default("'Y'"),
                col("unpaid_installments", "smallint", "미납회차수").nn(),
                col("unpaid_amount", "numeric(15,0)", "미납금액").nn(),
            ])
            .index(index(["policy_id", "notice_date"])),
        table("billing", "payment_transaction", "온라인결제거래")
            .desc("홈페이지·앱에서 실시간으로 처리한 결제의 승인·실패 내역")
            .kind(Kind::Transaction)
            .rows(349_000)
            .cols([
                col("payment_txn_id", "bigint", "결제거래ID").pk().identity(),
                col("txn_no", "varchar(24)", "결제번호").nn().unique(),
                col("customer_id", "bigint", "고객ID").nn().fk("customer.customer.customer_id"),
                col("policy_id", "bigint", "계약ID").fk("policy.policy.policy_id"),
                col("application_id", "bigint", "청약ID").fk("underwriting.application.application_id"),
                col("payment_purpose", "varchar(2)", "결제목적").nn().desc("01 초회보험료, 02 계속보험료, 03 부활보험료, 04 약관대출상환"),
                col("payment_method", "varchar(2)", "결제수단").nn().desc("01 계좌이체, 02 신용카드, 03 간편결제"),
                col("bank_code", "varchar(3)", "은행/카드사코드"),
                col("account_no_masked", "varchar(30)", "계좌/카드번호마스킹"),
                col("amount", "numeric(15,0)", "결제금액").nn(),
                col("txn_status", "varchar(2)", "거래상태").nn().desc("01 승인, 02 실패, 03 취소"),
                col("approval_no", "varchar(20)", "승인번호"),
                col("result_message", "varchar(200)", "결과메시지"),
                col("access_channel", "varchar(2)", "접속채널").nn().desc("01 PC웹, 02 모바일웹, 03 모바일앱"),
                col("requested_at", "timestamptz", "요청일시").nn(),
                col("approved_at", "timestamptz", "승인일시"),
            ])
            .index(index(["customer_id", "requested_at"]))
            .index(index(["policy_id"]))
            .index(index(["application_id"])),
    ]
}
