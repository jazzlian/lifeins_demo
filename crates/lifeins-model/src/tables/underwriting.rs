//! underwriting — 청약/인수심사: 청약, 청약담보, 계약전 알릴의무(고지), 건강진단, 인수심사 결정

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("underwriting", "application", "청약")
            .desc("보험 청약서(계약자·피보험자·상품·납입조건) 및 인수 진행상태")
            .kind(Kind::Transaction)
            .rows(902_000)
            .cols([
                col("application_id", "bigint", "청약ID").pk().identity(),
                col("application_no", "varchar(20)", "청약번호").nn().unique(),
                col("product_id", "integer", "상품ID").nn().fk("product.product.product_id"),
                col("product_version_id", "integer", "상품버전ID").nn().fk("product.product_version.product_version_id"),
                col("policyholder_customer_id", "bigint", "계약자고객ID").nn().fk("customer.customer.customer_id"),
                col("insured_customer_id", "bigint", "피보험자고객ID").nn().fk("customer.customer.customer_id"),
                col("agent_id", "integer", "모집인ID").nn().fk("sales.agent.agent_id"),
                col("org_id", "integer", "모집조직ID").nn().fk("sales.organization.org_id"),
                col("channel_type", "varchar(2)", "채널유형").nn(),
                col("application_date", "date", "청약일").nn(),
                col("receipt_date", "date", "접수일").nn(),
                col("insurance_term", "smallint", "보험기간(년)").nn(),
                col("payment_term", "smallint", "납입기간(년)").nn(),
                col("payment_frequency", "varchar(2)", "납입주기").nn().desc("01 월납, 02 3월납, 03 6월납, 04 연납, 05 일시납"),
                col("payment_method", "varchar(2)", "납입방법").nn().desc("01 자동이체, 02 신용카드, 03 지로, 04 가상계좌, 05 급여이체"),
                col("main_sum_assured", "numeric(15,0)", "주계약가입금액").nn(),
                col("total_premium", "numeric(15,0)", "합계보험료").nn(),
                col("first_premium_paid_yn", "char(1)", "초회보험료납입여부").nn().default("'N'"),
                col("first_premium_paid_at", "timestamptz", "초회보험료납입일시"),
                col("is_electronic_yn", "char(1)", "전자청약여부").nn().default("'N'"),
                col("application_status", "varchar(2)", "청약상태").nn().desc("01 접수, 02 심사중, 03 승낙, 04 조건부승낙, 05 거절, 06 철회, 07 취소"),
                col("decision_date", "date", "심사결정일"),
                col("underwriter_user_id", "varchar(30)", "담당심사자ID").fk("common.app_user.user_id"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
                col("updated_at", "timestamptz", "수정일시").nn().default("now()"),
            ])
            .index(index(["policyholder_customer_id"]))
            .index(index(["insured_customer_id"]))
            .index(index(["agent_id", "application_date"]))
            .index(index(["application_date"]))
            .index(index(["application_status"]).filter("application_status IN ('01','02')")),
        table("underwriting", "application_coverage", "청약담보")
            .desc("청약 시 선택한 주계약/특약 담보와 가입금액·보험료")
            .kind(Kind::Transaction)
            .rows(2_900_000)
            .cols([
                col("application_coverage_id", "bigint", "청약담보ID").pk().identity(),
                col("application_id", "bigint", "청약ID").nn().fk("underwriting.application.application_id"),
                col("coverage_id", "integer", "담보ID").nn().fk("product.coverage.coverage_id"),
                col("sum_assured", "numeric(15,0)", "가입금액").nn(),
                col("premium", "numeric(12,0)", "보험료").nn(),
                col("insurance_term", "smallint", "보험기간(년)").nn(),
                col("payment_term", "smallint", "납입기간(년)").nn(),
            ])
            .index(index(["application_id"])),
        table("underwriting", "health_disclosure", "계약전알릴의무(고지)")
            .desc("피보험자의 병력·치료·직업·흡연 등 고지 질문 답변")
            .kind(Kind::Transaction)
            .rows(4_260_000)
            .cols([
                col("disclosure_id", "bigint", "고지ID").pk().identity(),
                col("application_id", "bigint", "청약ID").nn().fk("underwriting.application.application_id"),
                col("insured_customer_id", "bigint", "피보험자고객ID").nn().fk("customer.customer.customer_id"),
                col("question_code", "varchar(10)", "질문코드").nn().desc("Q01 3개월내 진단/투약, Q02 1년내 추가검사, Q03 5년내 입원/수술, Q04 5년내 10대질병, Q05 현재 복용약, Q06 흡연, Q07 음주, Q08 위험직업/취미, Q09 장애, Q10 해외체류 계획, Q11 키·몸무게"),
                col("answer_yn", "char(1)", "답변여부").nn(),
                col("detail_text", "varchar(500)", "상세내용"),
                col("disclosed_at", "timestamptz", "고지일시").nn(),
            ])
            .index(index(["application_id"])),
        table("underwriting", "medical_exam", "건강진단")
            .desc("방문/병원 건강진단 결과(BMI는 생성 컬럼)")
            .kind(Kind::Transaction)
            .rows(236_000)
            .cols([
                col("exam_id", "bigint", "건강진단ID").pk().identity(),
                col("application_id", "bigint", "청약ID").nn().fk("underwriting.application.application_id"),
                col("insured_customer_id", "bigint", "피보험자고객ID").nn().fk("customer.customer.customer_id"),
                col("exam_date", "date", "진단일").nn(),
                col("exam_type", "varchar(2)", "진단유형").nn().desc("01 방문검진(간호사), 02 병원검진, 03 건강검진결과 제출"),
                col("hospital_name", "varchar(100)", "검진기관명"),
                col("height_cm", "numeric(5,1)", "신장(cm)"),
                col("weight_kg", "numeric(5,1)", "체중(kg)"),
                col("bmi", "numeric(4,1)", "BMI").generated("round((weight_kg / ((height_cm / 100) * (height_cm / 100)))::numeric, 1)"),
                col("systolic_bp", "smallint", "수축기혈압"),
                col("diastolic_bp", "smallint", "이완기혈압"),
                col("fasting_glucose", "smallint", "공복혈당"),
                col("total_cholesterol", "smallint", "총콜레스테롤"),
                col("result_code", "varchar(2)", "판정코드").nn().desc("01 정상, 02 경계, 03 이상소견"),
                col("remarks", "varchar(500)", "비고"),
            ])
            .index(index(["application_id"])),
        table("underwriting", "underwriting_decision", "인수심사결정")
            .desc("자동/언더라이터/의무심사 결과(표준체·할증·부담보·거절 등)")
            .kind(Kind::Transaction)
            .rows(918_000)
            .cols([
                col("decision_id", "bigint", "심사결정ID").pk().identity(),
                col("application_id", "bigint", "청약ID").nn().fk("underwriting.application.application_id"),
                col("decision_seq", "smallint", "심사차수").nn().default("1"),
                col("decision_type", "varchar(2)", "심사유형").nn().desc("01 자동심사, 02 언더라이터심사, 03 의무심사"),
                col("underwriter_user_id", "varchar(30)", "심사자ID").fk("common.app_user.user_id"),
                col("decision_code", "varchar(2)", "결정코드").nn().desc("01 표준체승낙, 02 할증승낙, 03 부담보승낙, 04 조건부(감액)승낙, 05 거절, 06 보류(추가서류), 07 연기"),
                col("loading_rate", "numeric(5,2)", "할증률(%)"),
                col("exclusion_coverage_id", "integer", "부담보담보ID").fk("product.coverage.coverage_id"),
                col("exclusion_period_months", "smallint", "부담보기간(월)"),
                col("applied_rule_ids", "integer[]", "적용규칙ID목록"),
                col("decided_at", "timestamptz", "결정일시").nn(),
                col("comments", "varchar(1000)", "심사의견"),
            ])
            .unique(["application_id", "decision_seq"]),
        table("underwriting", "application_party", "청약관계자")
            .desc("청약서에 지정한 수익자와 지정대리청구인. 계약이 성립하면 계약관계자로 옮긴다")
            .kind(Kind::Transaction)
            .rows(1_020_000)
            .cols([
                col("application_party_id", "bigint", "청약관계자ID").pk().identity(),
                col("application_id", "bigint", "청약ID").nn().fk("underwriting.application.application_id"),
                col("party_role", "varchar(2)", "관계자역할").nn().desc("04 사망수익자, 05 만기/생존수익자, 06 지정대리청구인"),
                col("customer_id", "bigint", "고객ID").fk("customer.customer.customer_id").desc("법정상속인으로 지정하면 NULL"),
                col("party_name", "varchar(50)", "관계자명").nn(),
                col("relation_to_insured", "varchar(2)", "피보험자와의관계").nn(),
                col("beneficiary_share_rate", "numeric(5,2)", "수익자지분율(%)"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["application_id"])),
        table("underwriting", "disclosure_question", "고지질문")
            .desc("계약 전 알릴의무 질문의 원문과 안내문, 상품유형별 적용 여부")
            .kind(Kind::Reference)
            .rows(11)
            .cols([
                col("question_code", "varchar(10)", "질문코드").pk(),
                col("question_text", "varchar(500)", "질문내용").nn(),
                col("help_text", "varchar(500)", "안내문"),
                col("detail_prompt", "varchar(200)", "상세입력안내").desc("'예' 라고 답했을 때 상세 내용을 묻는 문구"),
                col("answer_type", "varchar(2)", "답변형식").nn().desc("01 예/아니오, 02 수치입력"),
                col("protection_yn", "char(1)", "보장성적용여부").nn().default("'Y'"),
                col("savings_yn", "char(1)", "저축성적용여부").nn().default("'N'"),
                col("sort_order", "smallint", "정렬순서").nn(),
                col("use_yn", "char(1)", "사용여부").nn().default("'Y'"),
            ]),
    ]
}
