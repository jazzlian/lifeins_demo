//! customer — 고객: 개인/법인 고객 마스터, 주소·연락처·동의·관계, 고객정보 변경이력

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("customer", "customer", "고객")
            .desc("개인/법인 고객 마스터(주민번호는 해시·마스킹 저장)")
            .kind(Kind::Master)
            .rows(583_000)
            .cols([
                col("customer_id", "bigint", "고객ID").pk().identity(),
                col("customer_no", "varchar(12)", "고객번호").nn().unique(),
                col("customer_type", "varchar(2)", "고객구분").nn().desc("01 개인, 02 법인"),
                col("customer_name", "varchar(100)", "고객명").nn(),
                col("resident_no_hash", "varchar(64)", "주민등록번호해시").desc("SHA-256 해시(원문 미저장)"),
                col("resident_no_masked", "varchar(14)", "주민등록번호마스킹").desc("예: 850312-1******"),
                col("birth_date", "date", "생년월일"),
                col("gender", "char(1)", "성별").desc("M 남, F 여 (법인 NULL)"),
                col("nationality_code", "char(2)", "국적코드").nn().default("'KR'"),
                col("job_code", "varchar(6)", "직업코드"),
                col("job_risk_grade", "smallint", "직업위험등급").desc("1(비위험)~5(고위험), 인수심사 참조"),
                col("marital_status", "varchar(2)", "결혼여부").desc("01 미혼, 02 기혼, 03 이혼, 04 사별"),
                col("smoker_yn", "char(1)", "흡연여부"),
                col("income_band", "varchar(2)", "소득구간").desc("01 ~3천만, 02 ~5천만, 03 ~8천만, 04 ~1.2억, 05 1.2억~"),
                col("vip_grade", "varchar(2)", "VIP등급").desc("01 일반, 02 실버, 03 골드, 04 플래티넘"),
                col("customer_status", "varchar(2)", "고객상태").nn().default("'01'").desc("01 정상, 02 휴면, 03 사망, 04 거래종료"),
                col("death_date", "date", "사망일자"),
                col("acquisition_channel", "varchar(2)", "유입채널").desc("sales.organization.channel_type 코드 공용"),
                col("first_contract_date", "date", "최초계약일"),
                col("marketing_consent_yn", "char(1)", "마케팅동의여부").nn().default("'N'"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
                col("updated_at", "timestamptz", "수정일시").nn().default("now()"),
            ])
            .index(index(["customer_name"]))
            .index(index(["birth_date"]))
            .index(index(["resident_no_hash"]))
            .check("customer_type IN ('01','02')")
            .check("gender IS NULL OR gender IN ('M','F')"),
        table("customer", "customer_address", "고객주소")
            .desc("고객별 자택/직장/우편물 수령지 주소(이력 포함)")
            .kind(Kind::Master)
            .rows(734_000)
            .cols([
                col("address_id", "bigint", "주소ID").pk().identity(),
                col("customer_id", "bigint", "고객ID").nn().fk("customer.customer.customer_id"),
                col("address_type", "varchar(2)", "주소구분").nn().desc("01 자택, 02 직장, 03 우편물수령지"),
                col("zip_code", "varchar(6)", "우편번호"),
                col("region_code", "varchar(10)", "행정구역코드").fk("common.region.region_code"),
                col("address_line1", "varchar(200)", "도로명주소").nn(),
                col("address_line2", "varchar(200)", "상세주소"),
                col("is_primary", "boolean", "대표주소여부").nn().default("false"),
                col("valid_from", "date", "유효시작일").nn(),
                col("valid_to", "date", "유효종료일"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["customer_id"]))
            .index(index(["region_code"])),
        table("customer", "customer_contact", "고객연락처")
            .desc("휴대폰/전화/이메일 연락처")
            .kind(Kind::Master)
            .rows(1_150_000)
            .cols([
                col("contact_id", "bigint", "연락처ID").pk().identity(),
                col("customer_id", "bigint", "고객ID").nn().fk("customer.customer.customer_id"),
                col("contact_type", "varchar(2)", "연락처구분").nn().desc("01 휴대폰, 02 자택전화, 03 직장전화, 04 이메일"),
                col("contact_value", "varchar(100)", "연락처값").nn(),
                col("is_primary", "boolean", "대표연락처여부").nn().default("false"),
                col("verified_yn", "char(1)", "인증여부").nn().default("'N'"),
                col("verified_at", "timestamptz", "인증일시"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["customer_id"]))
            .index(index(["contact_value"])),
        table("customer", "customer_consent", "고객동의")
            .desc("개인(신용)정보 수집·이용, 마케팅, 제3자제공, 민감정보 등 동의 내역")
            .kind(Kind::Master)
            .rows(2_000_000)
            .cols([
                col("consent_id", "bigint", "동의ID").pk().identity(),
                col("customer_id", "bigint", "고객ID").nn().fk("customer.customer.customer_id"),
                col("consent_type", "varchar(2)", "동의유형")
                    .nn()
                    .desc("01 개인정보 수집이용, 02 마케팅 활용, 03 제3자 제공, 04 민감정보(건강) 처리, 05 전자문서 수신"),
                col("consent_yn", "char(1)", "동의여부").nn(),
                col("consent_at", "timestamptz", "동의일시").nn(),
                col("channel_code", "varchar(2)", "동의채널").desc("01 서면, 02 전자서명, 03 ARS, 04 모바일앱, 05 홈페이지"),
                col("expires_at", "date", "동의만료일"),
                col("withdrawn_at", "timestamptz", "철회일시"),
            ])
            .index(index(["customer_id", "consent_type"])),
        table("customer", "corporate_customer", "법인고객상세")
            .desc("법인 고객(단체보험 계약자)의 사업자 정보")
            .kind(Kind::Master)
            .rows(11_700)
            .cols([
                col("customer_id", "bigint", "고객ID").pk().fk("customer.customer.customer_id"),
                col("business_reg_no", "varchar(12)", "사업자등록번호").nn(),
                col("corp_reg_no", "varchar(14)", "법인등록번호"),
                col("industry_code", "varchar(6)", "업종코드"),
                col("representative_name", "varchar(50)", "대표자명"),
                col("employee_count", "integer", "종업원수"),
                col("established_date", "date", "설립일"),
                col("annual_revenue", "numeric(18,0)", "연매출액"),
            ]),
        table("customer", "customer_relation", "고객관계")
            .desc("고객 간 가족/법정대리 관계")
            .kind(Kind::Master)
            .rows(554_000)
            .cols([
                col("relation_id", "bigint", "관계ID").pk().identity(),
                col("customer_id", "bigint", "고객ID").nn().fk("customer.customer.customer_id"),
                col("related_customer_id", "bigint", "관계고객ID").nn().fk("customer.customer.customer_id"),
                col("relation_type", "varchar(2)", "관계유형").nn().desc("01 배우자, 02 자녀, 03 부모, 04 형제자매, 05 법정대리인"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["customer_id"]))
            .index(index(["related_customer_id"])),
        table("customer", "customer_change_history", "고객정보변경이력")
            .desc("고객 기본정보/주소/연락처 변경 전후 값 이력 (월별 RANGE 파티션)")
            .kind(Kind::History)
            .rows(1_190_000)
            .partition(monthly("changed_at", WIN_FULL))
            .cols([
                col("history_id", "bigint", "이력ID").pk().seq(),
                col("customer_id", "bigint", "고객ID").nn().reference("customer.customer.customer_id"),
                col("changed_at", "timestamptz", "변경일시").nn(),
                col("change_type", "varchar(2)", "변경유형").nn().desc("01 성명, 02 주소, 03 연락처, 04 직업, 05 상태, 06 동의"),
                col("column_name", "varchar(50)", "변경항목"),
                col("old_value", "varchar(500)", "변경전값"),
                col("new_value", "varchar(500)", "변경후값"),
                col("change_channel", "varchar(2)", "변경채널").desc("01 콜센터, 02 모바일앱, 03 홈페이지, 04 지점, 05 배치(공공데이터)"),
                col("changed_by", "varchar(30)", "변경자"),
            ])
            .index(index(["customer_id", "changed_at"])),
    ]
}
