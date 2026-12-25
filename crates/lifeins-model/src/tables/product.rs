//! product — 상품: 보험상품·상품버전·담보(급부)·보험료율·위험률·인수규칙·준비금계수

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("product", "product", "보험상품")
            .desc("판매 상품 마스터(종신·정기·건강·암·연금·저축·변액·어린이·실손 등)")
            .kind(Kind::Reference)
            .rows(36)
            .cols([
                col("product_id", "integer", "상품ID").pk().identity(),
                col("product_code", "varchar(10)", "상품코드").nn().unique(),
                col("product_name", "varchar(200)", "상품명").nn(),
                col("product_category", "varchar(2)", "상품분류").nn().desc("01 종신, 02 정기, 03 CI/건강, 04 암, 05 연금, 06 저축, 07 변액, 08 어린이, 09 실손의료, 10 치아/간병, 11 단체"),
                col("product_type", "varchar(2)", "상품유형").nn().desc("01 보장성, 02 저축성, 03 변액"),
                col("participating_yn", "char(1)", "배당여부").nn().default("'N'").desc("Y 유배당, N 무배당"),
                col("renewable_yn", "char(1)", "갱신형여부").nn().default("'N'"),
                col("sales_start_date", "date", "판매개시일").nn(),
                col("sales_end_date", "date", "판매종료일"),
                col("product_status", "varchar(2)", "상품상태").nn().desc("01 판매중, 02 판매중지, 03 개발중"),
                col("currency_code", "char(3)", "통화코드").nn().default("'KRW'"),
                col("min_entry_age", "smallint", "최소가입연령"),
                col("max_entry_age", "smallint", "최대가입연령"),
                col("description", "varchar(1000)", "상품설명"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ]),
        table("product", "product_version", "상품버전")
            .desc("상품 개정(요율·약관 변경) 버전, 금감원 신고번호 관리")
            .kind(Kind::Reference)
            .rows(102)
            .cols([
                col("product_version_id", "integer", "상품버전ID").pk().identity(),
                col("product_id", "integer", "상품ID").nn().fk("product.product.product_id"),
                col("version_no", "smallint", "버전번호").nn(),
                col("version_name", "varchar(100)", "버전명").desc("예: 2024.04 개정"),
                col("effective_from", "date", "적용시작일").nn(),
                col("effective_to", "date", "적용종료일"),
                col("filing_no", "varchar(30)", "상품신고번호"),
                col("assumed_interest_rate", "numeric(6,4)", "예정이율"),
                col("expense_loading_rate", "numeric(6,4)", "예정사업비율"),
                col("version_status", "varchar(2)", "버전상태").nn().desc("01 적용중, 02 종료"),
            ])
            .unique(["product_id", "version_no"]),
        table("product", "coverage", "담보(급부)")
            .desc("주계약/특약 담보 마스터(사망·진단·수술·입원·장해·만기·연금·실손·납입면제·간병)")
            .kind(Kind::Reference)
            .rows(61)
            .cols([
                col("coverage_id", "integer", "담보ID").pk().identity(),
                col("coverage_code", "varchar(20)", "담보코드").nn().unique(),
                col("coverage_name", "varchar(200)", "담보명").nn(),
                col("coverage_type", "varchar(2)", "담보구분").nn().desc("01 주계약, 02 특약"),
                col("benefit_type", "varchar(2)", "급부유형").nn().desc("01 사망, 02 진단, 03 수술, 04 입원, 05 장해, 06 만기/생존, 07 연금, 08 실손의료, 09 납입면제, 10 간병(LTC), 11 치아, 12 골절/화상"),
                col("benefit_basis", "varchar(2)", "급부산정기준").nn().desc("01 정액, 02 실손, 03 일당"),
                col("waiting_period_days", "integer", "면책기간(일)").nn().default("0"),
                col("max_payment_count", "integer", "최대지급횟수"),
                col("renewable_yn", "char(1)", "갱신형여부").nn().default("'N'"),
                col("renewal_cycle_years", "smallint", "갱신주기(년)"),
                col("self_pay_rate", "numeric(5,2)", "자기부담률").desc("실손 담보에서 고객이 부담하는 비율(%). 급여 20, 비급여 30"),
                col("self_pay_min", "numeric(12,0)", "최소자기부담금").desc("실손 통원 1회당 최소 공제액. 비율로 계산한 금액과 비교해 큰 쪽을 뺀다"),
                col("description", "varchar(500)", "담보설명"),
            ]),
        table("product", "product_coverage", "상품담보구성")
            .desc("상품버전별 가입 가능 담보와 가입금액/연령 한도")
            .kind(Kind::Reference)
            .rows(574)
            .cols([
                col("product_version_id", "integer", "상품버전ID").pk().fk("product.product_version.product_version_id"),
                col("coverage_id", "integer", "담보ID").pk().fk("product.coverage.coverage_id"),
                col("is_mandatory", "boolean", "필수여부").nn().default("false").desc("true=주계약(필수)"),
                col("min_sum_assured", "numeric(15,0)", "최소가입금액"),
                col("max_sum_assured", "numeric(15,0)", "최대가입금액"),
                col("default_sum_assured", "numeric(15,0)", "기본가입금액"),
                col("min_entry_age", "smallint", "최소가입연령"),
                col("max_entry_age", "smallint", "최대가입연령"),
                col("sort_order", "smallint", "정렬순서"),
            ]),
        table("product", "premium_rate", "보험료율")
            .desc("상품버전·담보·성별·가입연령·보험기간·납입기간·흡연구분별 1,000원당 월보험료")
            .kind(Kind::Reference)
            .rows(316_000)
            .cols([
                col("rate_id", "bigint", "요율ID").pk().identity(),
                col("product_version_id", "integer", "상품버전ID").nn().fk("product.product_version.product_version_id"),
                col("coverage_id", "integer", "담보ID").nn().fk("product.coverage.coverage_id"),
                col("gender", "char(1)", "성별").nn(),
                col("entry_age", "smallint", "가입연령").nn(),
                col("insurance_term", "smallint", "보험기간(년)").nn().desc("999 = 종신"),
                col("payment_term", "smallint", "납입기간(년)").nn().desc("0 = 일시납"),
                col("smoker_class", "char(1)", "흡연구분").nn().desc("N 비흡연, S 흡연, A 통합"),
                col("rate_per_1000", "numeric(12,4)", "천원당보험료").nn(),
                col("effective_from", "date", "적용시작일").nn(),
            ])
            .unique(["product_version_id", "coverage_id", "gender", "entry_age", "insurance_term", "payment_term", "smoker_class"]),
        table("product", "risk_rate_table", "위험률표")
            .desc("경험생명표(사망률) 및 질병 발생률 등 위험률")
            .kind(Kind::Reference)
            .rows(888)
            .cols([
                col("table_code", "varchar(10)", "위험률표코드").pk(),
                col("gender", "char(1)", "성별").pk(),
                col("age", "smallint", "연령").pk(),
                col("risk_type", "varchar(2)", "위험률유형").nn().desc("01 사망률, 02 암발생률, 03 입원률, 04 수술률"),
                col("rate_value", "numeric(10,8)", "위험률").nn(),
                col("effective_from", "date", "적용시작일").nn(),
            ]),
        table("product", "underwriting_rule", "인수심사규칙")
            .desc("자동심사 규칙(연령/가입한도/직업/BMI/고지/흡연 등), 조건은 JSONB")
            .kind(Kind::Reference)
            .rows(20)
            .cols([
                col("rule_id", "integer", "규칙ID").pk().identity(),
                col("rule_code", "varchar(20)", "규칙코드").nn().unique(),
                col("rule_name", "varchar(200)", "규칙명").nn(),
                col("product_id", "integer", "상품ID").fk("product.product.product_id").desc("NULL = 전 상품 공통"),
                col("coverage_id", "integer", "담보ID").fk("product.coverage.coverage_id"),
                col("rule_type", "varchar(2)", "규칙유형").nn().desc("01 연령, 02 가입금액한도, 03 직업위험, 04 BMI, 05 고지사항, 06 누적가입금액, 07 흡연"),
                col("condition_json", "jsonb", "조건(JSON)").nn(),
                col("action_code", "varchar(2)", "조치코드").nn().desc("01 자동승인, 02 언더라이터심사, 03 의무심사(건강진단), 04 거절"),
                col("priority", "integer", "우선순위").nn().default("100"),
                col("effective_from", "date", "적용시작일").nn(),
                col("effective_to", "date", "적용종료일"),
                col("use_yn", "char(1)", "사용여부").nn().default("'Y'"),
            ]),
        table("product", "reserve_factor", "준비금계수")
            .desc("상품버전·보험기간·납입기간·경과년도별 준비금율/해약환급률 계수")
            .kind(Kind::Reference)
            .rows(16_000)
            .cols([
                col("product_version_id", "integer", "상품버전ID").pk().fk("product.product_version.product_version_id"),
                col("insurance_term", "smallint", "보험기간(년)").pk().desc("999 는 종신"),
                col("payment_term", "smallint", "납입기간(년)").pk().desc("0 은 일시납"),
                col("policy_year", "smallint", "경과년도").pk(),
                col("reserve_rate", "numeric(8,6)", "준비금율").nn().desc("납입보험료 누계 대비 준비금 비율"),
                col("surrender_rate", "numeric(8,6)", "해약환급률").nn().desc("납입보험료 누계 대비 해약환급금 비율, 해약공제 반영"),
            ]),
        table("product", "product_document", "상품공시문서")
            .desc("상품버전별 약관·상품요약서·사업방법서·상품설명서(상품공시실 게시)")
            .kind(Kind::Reference)
            .rows(408)
            .cols([
                col("document_id", "integer", "문서ID").pk().identity(),
                col("product_version_id", "integer", "상품버전ID").nn().fk("product.product_version.product_version_id"),
                col("document_type", "varchar(2)", "문서유형").nn().desc("01 보험약관, 02 상품요약서, 03 사업방법서, 04 상품설명서"),
                col("document_title", "varchar(200)", "문서제목").nn(),
                col("file_name", "varchar(200)", "파일명").nn(),
                col("page_count", "integer", "쪽수"),
                col("published_date", "date", "게시일").nn(),
                col("use_yn", "char(1)", "게시여부").nn().default("'Y'"),
            ])
            .unique(["product_version_id", "document_type"]),
    ]
}
