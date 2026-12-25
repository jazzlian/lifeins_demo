//! common — 공통: 공통코드, 행정구역, 시스템 사용자, 배치이력 등 전사 공통 기준정보

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("common", "code_group", "코드그룹").desc("공통코드의 분류 그룹(예: POLICY_STATUS)").kind(Kind::Reference).rows(112).cols([
            col("code_group_id", "varchar(30)", "코드그룹ID").pk(),
            col("code_group_name", "varchar(100)", "코드그룹명").nn(),
            col("description", "varchar(500)", "설명"),
            col("use_yn", "char(1)", "사용여부").nn().default("'Y'"),
            col("created_at", "timestamptz", "생성일시").nn().default("now()"),
        ]),
        table("common", "code", "공통코드").desc("코드그룹별 코드값과 코드명").kind(Kind::Reference).rows(574).cols([
            col("code_group_id", "varchar(30)", "코드그룹ID").pk().fk("common.code_group.code_group_id"),
            col("code", "varchar(20)", "코드").pk(),
            col("code_name", "varchar(100)", "코드명").nn(),
            col("code_name_eng", "varchar(100)", "코드영문명"),
            col("sort_order", "integer", "정렬순서").nn().default("0"),
            col("attr1", "varchar(100)", "추가속성1"),
            col("use_yn", "char(1)", "사용여부").nn().default("'Y'"),
        ]),
        table("common", "region", "행정구역").desc("시도/시군구 단위 행정구역 코드").kind(Kind::Reference).rows(229).cols([
            col("region_code", "varchar(10)", "행정구역코드").pk(),
            col("sido_name", "varchar(20)", "시도명").nn(),
            col("sigungu_name", "varchar(30)", "시군구명").nn(),
            col("region_group", "varchar(2)", "권역구분").desc("01 수도권, 02 충청, 03 호남, 04 영남, 05 강원, 06 제주"),
            col("zip_prefix", "varchar(2)", "우편번호앞2자리").desc("주소 생성용 대표 우편번호 앞 2자리"),
        ]),
        table("common", "app_user", "시스템사용자")
            .desc("내부 업무시스템 사용자(심사자, 보상담당, 상담원 등)")
            .kind(Kind::Master)
            .rows(1_200)
            .cols([
                col("user_id", "varchar(30)", "사용자ID").pk(),
                col("user_name", "varchar(50)", "사용자명").nn(),
                col("dept_name", "varchar(100)", "부서명"),
                col("role_code", "varchar(20)", "역할코드")
                    .nn()
                    .desc("UNDERWRITER, CLAIM_ADJUSTER, CS_AGENT, ACCOUNTANT, ACTUARY, ADMIN, BRANCH_STAFF"),
                col("org_id", "integer", "소속조직ID").fk("sales.organization.org_id"),
                col("email", "varchar(100)", "이메일"),
                col("user_status", "varchar(2)", "사용자상태").nn().default("'01'").desc("01 재직, 02 휴직, 03 퇴직"),
                col("last_login_at", "timestamptz", "최종로그인일시"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ]),
        table("common", "batch_job_log", "배치작업이력")
            .desc("일/월 배치(수납, 실효처리, 준비금 산출 등) 실행 이력")
            .kind(Kind::History)
            .rows(7_070)
            .cols([
                col("job_log_id", "bigint", "배치이력ID").pk().identity(),
                col("job_name", "varchar(100)", "배치작업명").nn(),
                col("business_date", "date", "기준일자").nn(),
                col("started_at", "timestamptz", "시작일시").nn(),
                col("ended_at", "timestamptz", "종료일시"),
                col("job_status", "varchar(2)", "실행상태").nn().desc("01 성공, 02 실패, 03 실행중"),
                col("processed_count", "bigint", "처리건수"),
                col("error_message", "varchar(1000)", "오류메시지"),
            ])
            .index(index(["job_name", "business_date"])),
        table("common", "user_credential", "사용자인증정보")
            .desc("업무시스템 로그인용 비밀번호(Argon2id 해시)와 잠금 상태")
            .kind(Kind::Master)
            .rows(0)
            .cols([
                col("user_id", "varchar(30)", "사용자ID").pk().fk("common.app_user.user_id"),
                col("password_hash", "varchar(200)", "비밀번호해시").nn().desc("Argon2id PHC 문자열"),
                col("login_fail_count", "smallint", "연속로그인실패횟수").nn().default("0"),
                col("locked_until", "timestamptz", "잠금해제일시"),
                col("password_changed_at", "timestamptz", "비밀번호변경일시").nn().default("now()"),
            ]),
        table("common", "business_day", "영업일")
            .desc("업무 기준일과 마감 상태. 영업중인 날은 항상 하루뿐이다")
            .kind(Kind::Transaction)
            .rows(990)
            .cols([
                col("business_date", "date", "영업일자").pk(),
                col("day_status", "varchar(2)", "영업상태").nn().desc("01 영업중, 02 마감"),
                col("opened_at", "timestamptz", "개시일시").nn().default("now()"),
                col("closed_at", "timestamptz", "마감일시"),
                col("closed_by", "varchar(30)", "마감처리자"),
            ])
            .index(index(["day_status"]).unique().filter("day_status = '01'")),
        table("common", "business_parameter", "업무파라미터")
            .desc("대출 한도율, 연체이율, 청약철회 기간처럼 정책에 따라 바뀌는 업무 기준값")
            .kind(Kind::Reference)
            .rows(15)
            .cols([
                col("param_code", "varchar(40)", "파라미터코드").pk(),
                col("effective_from", "date", "적용시작일").pk(),
                col("effective_to", "date", "적용종료일"),
                col("param_name", "varchar(100)", "파라미터명").nn(),
                col("param_value", "numeric(18,4)", "값").nn(),
                col("unit", "varchar(10)", "단위"),
                col("description", "varchar(500)", "설명"),
            ]),
    ]
}
