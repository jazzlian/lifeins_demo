//! audit — 감사/보안: 시스템 감사로그, 개인정보 접근기록

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("audit", "audit_log", "감사로그")
            .desc("업무시스템 데이터 변경/조회 감사 로그, 변경 전후 JSONB (월별 RANGE 파티션)")
            .kind(Kind::History)
            .rows(2_380_000)
            .partition(monthly("logged_at", WIN_RECENT))
            .cols([
                col("audit_id", "bigint", "감사ID").pk().seq(),
                col("logged_at", "timestamptz", "기록일시").nn(),
                col("user_id", "varchar(30)", "사용자ID").nn().reference("common.app_user.user_id"),
                col("session_id", "varchar(40)", "세션ID"),
                col("action_type", "varchar(10)", "행위유형").nn().desc("SELECT, INSERT, UPDATE, DELETE, LOGIN, LOGOUT, EXPORT, PRINT"),
                col("target_schema", "varchar(30)", "대상스키마"),
                col("target_table", "varchar(63)", "대상테이블"),
                col("target_key", "varchar(100)", "대상키값"),
                col("customer_id", "bigint", "관련고객ID").reference("customer.customer.customer_id"),
                col("client_ip", "inet", "클라이언트IP"),
                col("app_name", "varchar(50)", "애플리케이션명"),
                col("before_data", "jsonb", "변경전데이터"),
                col("after_data", "jsonb", "변경후데이터"),
                col("result_code", "varchar(2)", "결과코드").nn().default("'00'").desc("00 성공, 01 권한없음, 02 오류"),
            ])
            .index(index(["user_id", "logged_at"]))
            .index(index(["target_table", "logged_at"]))
            .index(index(["customer_id"]).filter("customer_id IS NOT NULL")),
        table("audit", "personal_data_access_log", "개인정보접근기록")
            .desc("개인(신용)정보 조회/다운로드/출력 접근기록 — 법정 보관 (월별 RANGE 파티션)")
            .kind(Kind::History)
            .rows(1_750_000)
            .partition(monthly("accessed_at", WIN_RECENT))
            .cols([
                col("access_id", "bigint", "접근기록ID").pk().seq(),
                col("accessed_at", "timestamptz", "접근일시").nn(),
                col("user_id", "varchar(30)", "사용자ID").nn().reference("common.app_user.user_id"),
                col("customer_id", "bigint", "대상고객ID").nn().reference("customer.customer.customer_id"),
                col("access_type", "varchar(2)", "접근유형").nn().desc("01 조회, 02 다운로드, 03 출력, 04 수정, 05 삭제"),
                col("purpose_code", "varchar(2)", "접근목적").nn().desc("01 계약업무, 02 보험금심사, 03 고객상담, 04 마케팅, 05 감사/검사"),
                col("menu_code", "varchar(30)", "메뉴코드"),
                col("client_ip", "inet", "클라이언트IP"),
                col("record_count", "integer", "조회건수").nn().default("1"),
            ])
            .index(index(["customer_id", "accessed_at"]))
            .index(index(["user_id", "accessed_at"])),
    ]
}
