-- ============================================================================
--  lifeins : 생명보험사 업무 테스트용 데모 데이터베이스
--  01. 스키마 / 테이블 / 기본키 / COMMENT
--  (자동 생성: lifeins gen ddl — 수정은 crates/lifeins-model 에서)
--  대상: PostgreSQL 16 이상
-- ============================================================================
\set ON_ERROR_STOP on
SET client_min_messages = warning;
SET timezone TO 'Asia/Seoul';


-- ---- 스키마 ----------------------------------------------------------------
CREATE SCHEMA IF NOT EXISTS common;
COMMENT ON SCHEMA common IS '공통 - 공통코드, 행정구역, 시스템 사용자, 배치이력 등 전사 공통 기준정보';
CREATE SCHEMA IF NOT EXISTS customer;
COMMENT ON SCHEMA customer IS '고객 - 개인/법인 고객 마스터, 주소·연락처·동의·관계, 고객정보 변경이력';
CREATE SCHEMA IF NOT EXISTS product;
COMMENT ON SCHEMA product IS '상품 - 보험상품·상품버전·담보(급부)·보험료율·위험률·인수규칙·준비금계수';
CREATE SCHEMA IF NOT EXISTS sales;
COMMENT ON SCHEMA sales IS '영업조직 - 영업조직 계층, 모집인(설계사), 소속이력, 영업목표';
CREATE SCHEMA IF NOT EXISTS underwriting;
COMMENT ON SCHEMA underwriting IS '청약/인수심사 - 청약, 청약담보, 계약전 알릴의무(고지), 건강진단, 인수심사 결정';
CREATE SCHEMA IF NOT EXISTS policy;
COMMENT ON SCHEMA policy IS '보험계약/보전 - 보험계약 마스터, 계약관계자, 계약담보, 상태이력, 계약변경(보전), 약관대출, 해지, 부활';
CREATE SCHEMA IF NOT EXISTS billing;
COMMENT ON SCHEMA billing IS '수납 - 납입계좌, 회차별 보험료 수납이력, 환급, 납입최고/실효예고 통지';
CREATE SCHEMA IF NOT EXISTS claim;
COMMENT ON SCHEMA claim IS '보험금지급 - 사고접수/청구, 청구담보, 서류, 심사, 조사, 지급이력';
CREATE SCHEMA IF NOT EXISTS commission;
COMMENT ON SCHEMA commission IS '수수료 - 모집수수료율, 수수료 원장(계산·지급·환수)';
CREATE SCHEMA IF NOT EXISTS reinsurance;
COMMENT ON SCHEMA reinsurance IS '재보험 - 재보험사, 재보험특약(출재계약), 출재, 출재보험료/재보험금 정산';
CREATE SCHEMA IF NOT EXISTS accounting;
COMMENT ON SCHEMA accounting IS '회계/계리 - 계정과목, 회계분개, IFRS17 계약그룹, 책임준비금 월말 스냅샷';
CREATE SCHEMA IF NOT EXISTS service;
COMMENT ON SCHEMA service IS '고객서비스 - 고객 상담이력(콜센터/챗봇/앱), 민원';
CREATE SCHEMA IF NOT EXISTS audit;
COMMENT ON SCHEMA audit IS '감사/보안 - 시스템 감사로그, 개인정보 접근기록';
CREATE SCHEMA IF NOT EXISTS digital;
COMMENT ON SCHEMA digital IS '디지털채널 - 온라인회원·로그인·세션, 본인인증, 보험료설계, 온라인청약, 전자서명, 1:1문의, 알림, 공지·FAQ, 상품전시';
CREATE SCHEMA IF NOT EXISTS gen;
COMMENT ON SCHEMA gen IS '데모 데이터 생성용 헬퍼(적재 완료 후 삭제 가능)';

-- ============================== common (공통) ==============================
-- 코드그룹 : 공통코드의 분류 그룹(예: POLICY_STATUS)
CREATE TABLE common.code_group (
    code_group_id                varchar(30) NOT NULL,
    code_group_name              varchar(100) NOT NULL,
    description                  varchar(500),
    use_yn                       char(1) NOT NULL DEFAULT 'Y',
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_code_group PRIMARY KEY (code_group_id)
);
COMMENT ON TABLE common.code_group IS '코드그룹 - 공통코드의 분류 그룹(예: POLICY_STATUS)';
COMMENT ON COLUMN common.code_group.code_group_id IS '코드그룹ID';
COMMENT ON COLUMN common.code_group.code_group_name IS '코드그룹명';
COMMENT ON COLUMN common.code_group.description IS '설명';
COMMENT ON COLUMN common.code_group.use_yn IS '사용여부';
COMMENT ON COLUMN common.code_group.created_at IS '생성일시';

-- 공통코드 : 코드그룹별 코드값과 코드명
CREATE TABLE common.code (
    code_group_id                varchar(30) NOT NULL,
    code                         varchar(20) NOT NULL,
    code_name                    varchar(100) NOT NULL,
    code_name_eng                varchar(100),
    sort_order                   integer NOT NULL DEFAULT 0,
    attr1                        varchar(100),
    use_yn                       char(1) NOT NULL DEFAULT 'Y',
    CONSTRAINT pk_code PRIMARY KEY (code_group_id, code)
);
COMMENT ON TABLE common.code IS '공통코드 - 코드그룹별 코드값과 코드명';
COMMENT ON COLUMN common.code.code_group_id IS '코드그룹ID';
COMMENT ON COLUMN common.code.code IS '코드';
COMMENT ON COLUMN common.code.code_name IS '코드명';
COMMENT ON COLUMN common.code.code_name_eng IS '코드영문명';
COMMENT ON COLUMN common.code.sort_order IS '정렬순서';
COMMENT ON COLUMN common.code.attr1 IS '추가속성1';
COMMENT ON COLUMN common.code.use_yn IS '사용여부';

-- 행정구역 : 시도/시군구 단위 행정구역 코드
CREATE TABLE common.region (
    region_code                  varchar(10) NOT NULL,
    sido_name                    varchar(20) NOT NULL,
    sigungu_name                 varchar(30) NOT NULL,
    region_group                 varchar(2),
    zip_prefix                   varchar(2),
    CONSTRAINT pk_region PRIMARY KEY (region_code)
);
COMMENT ON TABLE common.region IS '행정구역 - 시도/시군구 단위 행정구역 코드';
COMMENT ON COLUMN common.region.region_code IS '행정구역코드';
COMMENT ON COLUMN common.region.sido_name IS '시도명';
COMMENT ON COLUMN common.region.sigungu_name IS '시군구명';
COMMENT ON COLUMN common.region.region_group IS '권역구분 (01 수도권, 02 충청, 03 호남, 04 영남, 05 강원, 06 제주)';
COMMENT ON COLUMN common.region.zip_prefix IS '우편번호앞2자리 (주소 생성용 대표 우편번호 앞 2자리)';

-- 시스템사용자 : 내부 업무시스템 사용자(심사자, 보상담당, 상담원 등)
CREATE TABLE common.app_user (
    user_id                      varchar(30) NOT NULL,
    user_name                    varchar(50) NOT NULL,
    dept_name                    varchar(100),
    role_code                    varchar(20) NOT NULL,
    org_id                       integer,
    email                        varchar(100),
    user_status                  varchar(2) NOT NULL DEFAULT '01',
    last_login_at                timestamptz,
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_app_user PRIMARY KEY (user_id)
);
COMMENT ON TABLE common.app_user IS '시스템사용자 - 내부 업무시스템 사용자(심사자, 보상담당, 상담원 등)';
COMMENT ON COLUMN common.app_user.user_id IS '사용자ID';
COMMENT ON COLUMN common.app_user.user_name IS '사용자명';
COMMENT ON COLUMN common.app_user.dept_name IS '부서명';
COMMENT ON COLUMN common.app_user.role_code IS '역할코드 (UNDERWRITER, CLAIM_ADJUSTER, CS_AGENT, ACCOUNTANT, ACTUARY, ADMIN, BRANCH_STAFF)';
COMMENT ON COLUMN common.app_user.org_id IS '소속조직ID';
COMMENT ON COLUMN common.app_user.email IS '이메일';
COMMENT ON COLUMN common.app_user.user_status IS '사용자상태 (01 재직, 02 휴직, 03 퇴직)';
COMMENT ON COLUMN common.app_user.last_login_at IS '최종로그인일시';
COMMENT ON COLUMN common.app_user.created_at IS '생성일시';

-- 배치작업이력 : 일/월 배치(수납, 실효처리, 준비금 산출 등) 실행 이력
CREATE TABLE common.batch_job_log (
    job_log_id                   bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    job_name                     varchar(100) NOT NULL,
    business_date                date NOT NULL,
    started_at                   timestamptz NOT NULL,
    ended_at                     timestamptz,
    job_status                   varchar(2) NOT NULL,
    processed_count              bigint,
    error_message                varchar(1000),
    CONSTRAINT pk_batch_job_log PRIMARY KEY (job_log_id)
);
COMMENT ON TABLE common.batch_job_log IS '배치작업이력 - 일/월 배치(수납, 실효처리, 준비금 산출 등) 실행 이력';
COMMENT ON COLUMN common.batch_job_log.job_log_id IS '배치이력ID';
COMMENT ON COLUMN common.batch_job_log.job_name IS '배치작업명';
COMMENT ON COLUMN common.batch_job_log.business_date IS '기준일자';
COMMENT ON COLUMN common.batch_job_log.started_at IS '시작일시';
COMMENT ON COLUMN common.batch_job_log.ended_at IS '종료일시';
COMMENT ON COLUMN common.batch_job_log.job_status IS '실행상태 (01 성공, 02 실패, 03 실행중)';
COMMENT ON COLUMN common.batch_job_log.processed_count IS '처리건수';
COMMENT ON COLUMN common.batch_job_log.error_message IS '오류메시지';

-- 사용자인증정보 : 업무시스템 로그인용 비밀번호(Argon2id 해시)와 잠금 상태
CREATE TABLE common.user_credential (
    user_id                      varchar(30) NOT NULL,
    password_hash                varchar(200) NOT NULL,
    login_fail_count             smallint NOT NULL DEFAULT 0,
    locked_until                 timestamptz,
    password_changed_at          timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_user_credential PRIMARY KEY (user_id)
);
COMMENT ON TABLE common.user_credential IS '사용자인증정보 - 업무시스템 로그인용 비밀번호(Argon2id 해시)와 잠금 상태';
COMMENT ON COLUMN common.user_credential.user_id IS '사용자ID';
COMMENT ON COLUMN common.user_credential.password_hash IS '비밀번호해시 (Argon2id PHC 문자열)';
COMMENT ON COLUMN common.user_credential.login_fail_count IS '연속로그인실패횟수';
COMMENT ON COLUMN common.user_credential.locked_until IS '잠금해제일시';
COMMENT ON COLUMN common.user_credential.password_changed_at IS '비밀번호변경일시';

-- 영업일 : 업무 기준일과 마감 상태. 영업중인 날은 항상 하루뿐이다
CREATE TABLE common.business_day (
    business_date                date NOT NULL,
    day_status                   varchar(2) NOT NULL,
    opened_at                    timestamptz NOT NULL DEFAULT now(),
    closed_at                    timestamptz,
    closed_by                    varchar(30),
    CONSTRAINT pk_business_day PRIMARY KEY (business_date)
);
COMMENT ON TABLE common.business_day IS '영업일 - 업무 기준일과 마감 상태. 영업중인 날은 항상 하루뿐이다';
COMMENT ON COLUMN common.business_day.business_date IS '영업일자';
COMMENT ON COLUMN common.business_day.day_status IS '영업상태 (01 영업중, 02 마감)';
COMMENT ON COLUMN common.business_day.opened_at IS '개시일시';
COMMENT ON COLUMN common.business_day.closed_at IS '마감일시';
COMMENT ON COLUMN common.business_day.closed_by IS '마감처리자';

-- 업무파라미터 : 대출 한도율, 연체이율, 청약철회 기간처럼 정책에 따라 바뀌는 업무 기준값
CREATE TABLE common.business_parameter (
    param_code                   varchar(40) NOT NULL,
    effective_from               date NOT NULL,
    effective_to                 date,
    param_name                   varchar(100) NOT NULL,
    param_value                  numeric(18,4) NOT NULL,
    unit                         varchar(10),
    description                  varchar(500),
    CONSTRAINT pk_business_parameter PRIMARY KEY (param_code, effective_from)
);
COMMENT ON TABLE common.business_parameter IS '업무파라미터 - 대출 한도율, 연체이율, 청약철회 기간처럼 정책에 따라 바뀌는 업무 기준값';
COMMENT ON COLUMN common.business_parameter.param_code IS '파라미터코드';
COMMENT ON COLUMN common.business_parameter.effective_from IS '적용시작일';
COMMENT ON COLUMN common.business_parameter.effective_to IS '적용종료일';
COMMENT ON COLUMN common.business_parameter.param_name IS '파라미터명';
COMMENT ON COLUMN common.business_parameter.param_value IS '값';
COMMENT ON COLUMN common.business_parameter.unit IS '단위';
COMMENT ON COLUMN common.business_parameter.description IS '설명';

-- ============================== customer (고객) ==============================
-- 고객 : 개인/법인 고객 마스터(주민번호는 해시·마스킹 저장)
CREATE TABLE customer.customer (
    customer_id                  bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    customer_no                  varchar(12) NOT NULL,
    customer_type                varchar(2) NOT NULL,
    customer_name                varchar(100) NOT NULL,
    resident_no_hash             varchar(64),
    resident_no_masked           varchar(14),
    birth_date                   date,
    gender                       char(1),
    nationality_code             char(2) NOT NULL DEFAULT 'KR',
    job_code                     varchar(6),
    job_risk_grade               smallint,
    marital_status               varchar(2),
    smoker_yn                    char(1),
    income_band                  varchar(2),
    vip_grade                    varchar(2),
    customer_status              varchar(2) NOT NULL DEFAULT '01',
    death_date                   date,
    acquisition_channel          varchar(2),
    first_contract_date          date,
    marketing_consent_yn         char(1) NOT NULL DEFAULT 'N',
    created_at                   timestamptz NOT NULL DEFAULT now(),
    updated_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_customer PRIMARY KEY (customer_id),
    CONSTRAINT ck_customer_1 CHECK (customer_type IN ('01','02')),
    CONSTRAINT ck_customer_2 CHECK (gender IS NULL OR gender IN ('M','F'))
);
COMMENT ON TABLE customer.customer IS '고객 - 개인/법인 고객 마스터(주민번호는 해시·마스킹 저장)';
COMMENT ON COLUMN customer.customer.customer_id IS '고객ID';
COMMENT ON COLUMN customer.customer.customer_no IS '고객번호';
COMMENT ON COLUMN customer.customer.customer_type IS '고객구분 (01 개인, 02 법인)';
COMMENT ON COLUMN customer.customer.customer_name IS '고객명';
COMMENT ON COLUMN customer.customer.resident_no_hash IS '주민등록번호해시 (SHA-256 해시(원문 미저장))';
COMMENT ON COLUMN customer.customer.resident_no_masked IS '주민등록번호마스킹 (예: 850312-1******)';
COMMENT ON COLUMN customer.customer.birth_date IS '생년월일';
COMMENT ON COLUMN customer.customer.gender IS '성별 (M 남, F 여 (법인 NULL))';
COMMENT ON COLUMN customer.customer.nationality_code IS '국적코드';
COMMENT ON COLUMN customer.customer.job_code IS '직업코드';
COMMENT ON COLUMN customer.customer.job_risk_grade IS '직업위험등급 (1(비위험)~5(고위험), 인수심사 참조)';
COMMENT ON COLUMN customer.customer.marital_status IS '결혼여부 (01 미혼, 02 기혼, 03 이혼, 04 사별)';
COMMENT ON COLUMN customer.customer.smoker_yn IS '흡연여부';
COMMENT ON COLUMN customer.customer.income_band IS '소득구간 (01 ~3천만, 02 ~5천만, 03 ~8천만, 04 ~1.2억, 05 1.2억~)';
COMMENT ON COLUMN customer.customer.vip_grade IS 'VIP등급 (01 일반, 02 실버, 03 골드, 04 플래티넘)';
COMMENT ON COLUMN customer.customer.customer_status IS '고객상태 (01 정상, 02 휴면, 03 사망, 04 거래종료)';
COMMENT ON COLUMN customer.customer.death_date IS '사망일자';
COMMENT ON COLUMN customer.customer.acquisition_channel IS '유입채널 (sales.organization.channel_type 코드 공용)';
COMMENT ON COLUMN customer.customer.first_contract_date IS '최초계약일';
COMMENT ON COLUMN customer.customer.marketing_consent_yn IS '마케팅동의여부';
COMMENT ON COLUMN customer.customer.created_at IS '생성일시';
COMMENT ON COLUMN customer.customer.updated_at IS '수정일시';

-- 고객주소 : 고객별 자택/직장/우편물 수령지 주소(이력 포함)
CREATE TABLE customer.customer_address (
    address_id                   bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    customer_id                  bigint NOT NULL,
    address_type                 varchar(2) NOT NULL,
    zip_code                     varchar(6),
    region_code                  varchar(10),
    address_line1                varchar(200) NOT NULL,
    address_line2                varchar(200),
    is_primary                   boolean NOT NULL DEFAULT false,
    valid_from                   date NOT NULL,
    valid_to                     date,
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_customer_address PRIMARY KEY (address_id)
);
COMMENT ON TABLE customer.customer_address IS '고객주소 - 고객별 자택/직장/우편물 수령지 주소(이력 포함)';
COMMENT ON COLUMN customer.customer_address.address_id IS '주소ID';
COMMENT ON COLUMN customer.customer_address.customer_id IS '고객ID';
COMMENT ON COLUMN customer.customer_address.address_type IS '주소구분 (01 자택, 02 직장, 03 우편물수령지)';
COMMENT ON COLUMN customer.customer_address.zip_code IS '우편번호';
COMMENT ON COLUMN customer.customer_address.region_code IS '행정구역코드';
COMMENT ON COLUMN customer.customer_address.address_line1 IS '도로명주소';
COMMENT ON COLUMN customer.customer_address.address_line2 IS '상세주소';
COMMENT ON COLUMN customer.customer_address.is_primary IS '대표주소여부';
COMMENT ON COLUMN customer.customer_address.valid_from IS '유효시작일';
COMMENT ON COLUMN customer.customer_address.valid_to IS '유효종료일';
COMMENT ON COLUMN customer.customer_address.created_at IS '생성일시';

-- 고객연락처 : 휴대폰/전화/이메일 연락처
CREATE TABLE customer.customer_contact (
    contact_id                   bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    customer_id                  bigint NOT NULL,
    contact_type                 varchar(2) NOT NULL,
    contact_value                varchar(100) NOT NULL,
    is_primary                   boolean NOT NULL DEFAULT false,
    verified_yn                  char(1) NOT NULL DEFAULT 'N',
    verified_at                  timestamptz,
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_customer_contact PRIMARY KEY (contact_id)
);
COMMENT ON TABLE customer.customer_contact IS '고객연락처 - 휴대폰/전화/이메일 연락처';
COMMENT ON COLUMN customer.customer_contact.contact_id IS '연락처ID';
COMMENT ON COLUMN customer.customer_contact.customer_id IS '고객ID';
COMMENT ON COLUMN customer.customer_contact.contact_type IS '연락처구분 (01 휴대폰, 02 자택전화, 03 직장전화, 04 이메일)';
COMMENT ON COLUMN customer.customer_contact.contact_value IS '연락처값';
COMMENT ON COLUMN customer.customer_contact.is_primary IS '대표연락처여부';
COMMENT ON COLUMN customer.customer_contact.verified_yn IS '인증여부';
COMMENT ON COLUMN customer.customer_contact.verified_at IS '인증일시';
COMMENT ON COLUMN customer.customer_contact.created_at IS '생성일시';

-- 고객동의 : 개인(신용)정보 수집·이용, 마케팅, 제3자제공, 민감정보 등 동의 내역
CREATE TABLE customer.customer_consent (
    consent_id                   bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    customer_id                  bigint NOT NULL,
    consent_type                 varchar(2) NOT NULL,
    consent_yn                   char(1) NOT NULL,
    consent_at                   timestamptz NOT NULL,
    channel_code                 varchar(2),
    expires_at                   date,
    withdrawn_at                 timestamptz,
    CONSTRAINT pk_customer_consent PRIMARY KEY (consent_id)
);
COMMENT ON TABLE customer.customer_consent IS '고객동의 - 개인(신용)정보 수집·이용, 마케팅, 제3자제공, 민감정보 등 동의 내역';
COMMENT ON COLUMN customer.customer_consent.consent_id IS '동의ID';
COMMENT ON COLUMN customer.customer_consent.customer_id IS '고객ID';
COMMENT ON COLUMN customer.customer_consent.consent_type IS '동의유형 (01 개인정보 수집이용, 02 마케팅 활용, 03 제3자 제공, 04 민감정보(건강) 처리, 05 전자문서 수신)';
COMMENT ON COLUMN customer.customer_consent.consent_yn IS '동의여부';
COMMENT ON COLUMN customer.customer_consent.consent_at IS '동의일시';
COMMENT ON COLUMN customer.customer_consent.channel_code IS '동의채널 (01 서면, 02 전자서명, 03 ARS, 04 모바일앱, 05 홈페이지)';
COMMENT ON COLUMN customer.customer_consent.expires_at IS '동의만료일';
COMMENT ON COLUMN customer.customer_consent.withdrawn_at IS '철회일시';

-- 법인고객상세 : 법인 고객(단체보험 계약자)의 사업자 정보
CREATE TABLE customer.corporate_customer (
    customer_id                  bigint NOT NULL,
    business_reg_no              varchar(12) NOT NULL,
    corp_reg_no                  varchar(14),
    industry_code                varchar(6),
    representative_name          varchar(50),
    employee_count               integer,
    established_date             date,
    annual_revenue               numeric(18,0),
    CONSTRAINT pk_corporate_customer PRIMARY KEY (customer_id)
);
COMMENT ON TABLE customer.corporate_customer IS '법인고객상세 - 법인 고객(단체보험 계약자)의 사업자 정보';
COMMENT ON COLUMN customer.corporate_customer.customer_id IS '고객ID';
COMMENT ON COLUMN customer.corporate_customer.business_reg_no IS '사업자등록번호';
COMMENT ON COLUMN customer.corporate_customer.corp_reg_no IS '법인등록번호';
COMMENT ON COLUMN customer.corporate_customer.industry_code IS '업종코드';
COMMENT ON COLUMN customer.corporate_customer.representative_name IS '대표자명';
COMMENT ON COLUMN customer.corporate_customer.employee_count IS '종업원수';
COMMENT ON COLUMN customer.corporate_customer.established_date IS '설립일';
COMMENT ON COLUMN customer.corporate_customer.annual_revenue IS '연매출액';

-- 고객관계 : 고객 간 가족/법정대리 관계
CREATE TABLE customer.customer_relation (
    relation_id                  bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    customer_id                  bigint NOT NULL,
    related_customer_id          bigint NOT NULL,
    relation_type                varchar(2) NOT NULL,
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_customer_relation PRIMARY KEY (relation_id)
);
COMMENT ON TABLE customer.customer_relation IS '고객관계 - 고객 간 가족/법정대리 관계';
COMMENT ON COLUMN customer.customer_relation.relation_id IS '관계ID';
COMMENT ON COLUMN customer.customer_relation.customer_id IS '고객ID';
COMMENT ON COLUMN customer.customer_relation.related_customer_id IS '관계고객ID';
COMMENT ON COLUMN customer.customer_relation.relation_type IS '관계유형 (01 배우자, 02 자녀, 03 부모, 04 형제자매, 05 법정대리인)';
COMMENT ON COLUMN customer.customer_relation.created_at IS '생성일시';

-- 고객정보변경이력 : 고객 기본정보/주소/연락처 변경 전후 값 이력 (월별 RANGE 파티션)
CREATE SEQUENCE customer.customer_change_history_history_id_seq;
CREATE TABLE customer.customer_change_history (
    history_id                   bigint NOT NULL DEFAULT nextval('customer.customer_change_history_history_id_seq'),
    customer_id                  bigint NOT NULL,
    changed_at                   timestamptz NOT NULL,
    change_type                  varchar(2) NOT NULL,
    column_name                  varchar(50),
    old_value                    varchar(500),
    new_value                    varchar(500),
    change_channel               varchar(2),
    changed_by                   varchar(30),
    CONSTRAINT pk_customer_change_history PRIMARY KEY (history_id, changed_at)
) PARTITION BY RANGE (changed_at);
ALTER SEQUENCE customer.customer_change_history_history_id_seq OWNED BY customer.customer_change_history.history_id;
COMMENT ON TABLE customer.customer_change_history IS '고객정보변경이력 - 고객 기본정보/주소/연락처 변경 전후 값 이력 (월별 RANGE 파티션)';
COMMENT ON COLUMN customer.customer_change_history.history_id IS '이력ID';
COMMENT ON COLUMN customer.customer_change_history.customer_id IS '고객ID';
COMMENT ON COLUMN customer.customer_change_history.changed_at IS '변경일시';
COMMENT ON COLUMN customer.customer_change_history.change_type IS '변경유형 (01 성명, 02 주소, 03 연락처, 04 직업, 05 상태, 06 동의)';
COMMENT ON COLUMN customer.customer_change_history.column_name IS '변경항목';
COMMENT ON COLUMN customer.customer_change_history.old_value IS '변경전값';
COMMENT ON COLUMN customer.customer_change_history.new_value IS '변경후값';
COMMENT ON COLUMN customer.customer_change_history.change_channel IS '변경채널 (01 콜센터, 02 모바일앱, 03 홈페이지, 04 지점, 05 배치(공공데이터))';
COMMENT ON COLUMN customer.customer_change_history.changed_by IS '변경자';

-- ============================== product (상품) ==============================
-- 보험상품 : 판매 상품 마스터(종신·정기·건강·암·연금·저축·변액·어린이·실손 등)
CREATE TABLE product.product (
    product_id                   integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    product_code                 varchar(10) NOT NULL,
    product_name                 varchar(200) NOT NULL,
    product_category             varchar(2) NOT NULL,
    product_type                 varchar(2) NOT NULL,
    participating_yn             char(1) NOT NULL DEFAULT 'N',
    renewable_yn                 char(1) NOT NULL DEFAULT 'N',
    sales_start_date             date NOT NULL,
    sales_end_date               date,
    product_status               varchar(2) NOT NULL,
    currency_code                char(3) NOT NULL DEFAULT 'KRW',
    min_entry_age                smallint,
    max_entry_age                smallint,
    description                  varchar(1000),
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_product PRIMARY KEY (product_id)
);
COMMENT ON TABLE product.product IS '보험상품 - 판매 상품 마스터(종신·정기·건강·암·연금·저축·변액·어린이·실손 등)';
COMMENT ON COLUMN product.product.product_id IS '상품ID';
COMMENT ON COLUMN product.product.product_code IS '상품코드';
COMMENT ON COLUMN product.product.product_name IS '상품명';
COMMENT ON COLUMN product.product.product_category IS '상품분류 (01 종신, 02 정기, 03 CI/건강, 04 암, 05 연금, 06 저축, 07 변액, 08 어린이, 09 실손의료, 10 치아/간병, 11 단체)';
COMMENT ON COLUMN product.product.product_type IS '상품유형 (01 보장성, 02 저축성, 03 변액)';
COMMENT ON COLUMN product.product.participating_yn IS '배당여부 (Y 유배당, N 무배당)';
COMMENT ON COLUMN product.product.renewable_yn IS '갱신형여부';
COMMENT ON COLUMN product.product.sales_start_date IS '판매개시일';
COMMENT ON COLUMN product.product.sales_end_date IS '판매종료일';
COMMENT ON COLUMN product.product.product_status IS '상품상태 (01 판매중, 02 판매중지, 03 개발중)';
COMMENT ON COLUMN product.product.currency_code IS '통화코드';
COMMENT ON COLUMN product.product.min_entry_age IS '최소가입연령';
COMMENT ON COLUMN product.product.max_entry_age IS '최대가입연령';
COMMENT ON COLUMN product.product.description IS '상품설명';
COMMENT ON COLUMN product.product.created_at IS '생성일시';

-- 상품버전 : 상품 개정(요율·약관 변경) 버전, 금감원 신고번호 관리
CREATE TABLE product.product_version (
    product_version_id           integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    product_id                   integer NOT NULL,
    version_no                   smallint NOT NULL,
    version_name                 varchar(100),
    effective_from               date NOT NULL,
    effective_to                 date,
    filing_no                    varchar(30),
    assumed_interest_rate        numeric(6,4),
    expense_loading_rate         numeric(6,4),
    version_status               varchar(2) NOT NULL,
    CONSTRAINT pk_product_version PRIMARY KEY (product_version_id)
);
COMMENT ON TABLE product.product_version IS '상품버전 - 상품 개정(요율·약관 변경) 버전, 금감원 신고번호 관리';
COMMENT ON COLUMN product.product_version.product_version_id IS '상품버전ID';
COMMENT ON COLUMN product.product_version.product_id IS '상품ID';
COMMENT ON COLUMN product.product_version.version_no IS '버전번호';
COMMENT ON COLUMN product.product_version.version_name IS '버전명 (예: 2024.04 개정)';
COMMENT ON COLUMN product.product_version.effective_from IS '적용시작일';
COMMENT ON COLUMN product.product_version.effective_to IS '적용종료일';
COMMENT ON COLUMN product.product_version.filing_no IS '상품신고번호';
COMMENT ON COLUMN product.product_version.assumed_interest_rate IS '예정이율';
COMMENT ON COLUMN product.product_version.expense_loading_rate IS '예정사업비율';
COMMENT ON COLUMN product.product_version.version_status IS '버전상태 (01 적용중, 02 종료)';

-- 담보(급부) : 주계약/특약 담보 마스터(사망·진단·수술·입원·장해·만기·연금·실손·납입면제·간병)
CREATE TABLE product.coverage (
    coverage_id                  integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    coverage_code                varchar(20) NOT NULL,
    coverage_name                varchar(200) NOT NULL,
    coverage_type                varchar(2) NOT NULL,
    benefit_type                 varchar(2) NOT NULL,
    benefit_basis                varchar(2) NOT NULL,
    waiting_period_days          integer NOT NULL DEFAULT 0,
    max_payment_count            integer,
    renewable_yn                 char(1) NOT NULL DEFAULT 'N',
    renewal_cycle_years          smallint,
    self_pay_rate                numeric(5,2),
    self_pay_min                 numeric(12,0),
    description                  varchar(500),
    CONSTRAINT pk_coverage PRIMARY KEY (coverage_id)
);
COMMENT ON TABLE product.coverage IS '담보(급부) - 주계약/특약 담보 마스터(사망·진단·수술·입원·장해·만기·연금·실손·납입면제·간병)';
COMMENT ON COLUMN product.coverage.coverage_id IS '담보ID';
COMMENT ON COLUMN product.coverage.coverage_code IS '담보코드';
COMMENT ON COLUMN product.coverage.coverage_name IS '담보명';
COMMENT ON COLUMN product.coverage.coverage_type IS '담보구분 (01 주계약, 02 특약)';
COMMENT ON COLUMN product.coverage.benefit_type IS '급부유형 (01 사망, 02 진단, 03 수술, 04 입원, 05 장해, 06 만기/생존, 07 연금, 08 실손의료, 09 납입면제, 10 간병(LTC), 11 치아, 12 골절/화상)';
COMMENT ON COLUMN product.coverage.benefit_basis IS '급부산정기준 (01 정액, 02 실손, 03 일당)';
COMMENT ON COLUMN product.coverage.waiting_period_days IS '면책기간(일)';
COMMENT ON COLUMN product.coverage.max_payment_count IS '최대지급횟수';
COMMENT ON COLUMN product.coverage.renewable_yn IS '갱신형여부';
COMMENT ON COLUMN product.coverage.renewal_cycle_years IS '갱신주기(년)';
COMMENT ON COLUMN product.coverage.self_pay_rate IS '자기부담률 (실손 담보에서 고객이 부담하는 비율(%). 급여 20, 비급여 30)';
COMMENT ON COLUMN product.coverage.self_pay_min IS '최소자기부담금 (실손 통원 1회당 최소 공제액. 비율로 계산한 금액과 비교해 큰 쪽을 뺀다)';
COMMENT ON COLUMN product.coverage.description IS '담보설명';

-- 상품담보구성 : 상품버전별 가입 가능 담보와 가입금액/연령 한도
CREATE TABLE product.product_coverage (
    product_version_id           integer NOT NULL,
    coverage_id                  integer NOT NULL,
    is_mandatory                 boolean NOT NULL DEFAULT false,
    min_sum_assured              numeric(15,0),
    max_sum_assured              numeric(15,0),
    default_sum_assured          numeric(15,0),
    min_entry_age                smallint,
    max_entry_age                smallint,
    sort_order                   smallint,
    CONSTRAINT pk_product_coverage PRIMARY KEY (product_version_id, coverage_id)
);
COMMENT ON TABLE product.product_coverage IS '상품담보구성 - 상품버전별 가입 가능 담보와 가입금액/연령 한도';
COMMENT ON COLUMN product.product_coverage.product_version_id IS '상품버전ID';
COMMENT ON COLUMN product.product_coverage.coverage_id IS '담보ID';
COMMENT ON COLUMN product.product_coverage.is_mandatory IS '필수여부 (true=주계약(필수))';
COMMENT ON COLUMN product.product_coverage.min_sum_assured IS '최소가입금액';
COMMENT ON COLUMN product.product_coverage.max_sum_assured IS '최대가입금액';
COMMENT ON COLUMN product.product_coverage.default_sum_assured IS '기본가입금액';
COMMENT ON COLUMN product.product_coverage.min_entry_age IS '최소가입연령';
COMMENT ON COLUMN product.product_coverage.max_entry_age IS '최대가입연령';
COMMENT ON COLUMN product.product_coverage.sort_order IS '정렬순서';

-- 보험료율 : 상품버전·담보·성별·가입연령·보험기간·납입기간·흡연구분별 1,000원당 월보험료
CREATE TABLE product.premium_rate (
    rate_id                      bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    product_version_id           integer NOT NULL,
    coverage_id                  integer NOT NULL,
    gender                       char(1) NOT NULL,
    entry_age                    smallint NOT NULL,
    insurance_term               smallint NOT NULL,
    payment_term                 smallint NOT NULL,
    smoker_class                 char(1) NOT NULL,
    rate_per_1000                numeric(12,4) NOT NULL,
    effective_from               date NOT NULL,
    CONSTRAINT pk_premium_rate PRIMARY KEY (rate_id)
);
COMMENT ON TABLE product.premium_rate IS '보험료율 - 상품버전·담보·성별·가입연령·보험기간·납입기간·흡연구분별 1,000원당 월보험료';
COMMENT ON COLUMN product.premium_rate.rate_id IS '요율ID';
COMMENT ON COLUMN product.premium_rate.product_version_id IS '상품버전ID';
COMMENT ON COLUMN product.premium_rate.coverage_id IS '담보ID';
COMMENT ON COLUMN product.premium_rate.gender IS '성별';
COMMENT ON COLUMN product.premium_rate.entry_age IS '가입연령';
COMMENT ON COLUMN product.premium_rate.insurance_term IS '보험기간(년) (999 = 종신)';
COMMENT ON COLUMN product.premium_rate.payment_term IS '납입기간(년) (0 = 일시납)';
COMMENT ON COLUMN product.premium_rate.smoker_class IS '흡연구분 (N 비흡연, S 흡연, A 통합)';
COMMENT ON COLUMN product.premium_rate.rate_per_1000 IS '천원당보험료';
COMMENT ON COLUMN product.premium_rate.effective_from IS '적용시작일';

-- 위험률표 : 경험생명표(사망률) 및 질병 발생률 등 위험률
CREATE TABLE product.risk_rate_table (
    table_code                   varchar(10) NOT NULL,
    gender                       char(1) NOT NULL,
    age                          smallint NOT NULL,
    risk_type                    varchar(2) NOT NULL,
    rate_value                   numeric(10,8) NOT NULL,
    effective_from               date NOT NULL,
    CONSTRAINT pk_risk_rate_table PRIMARY KEY (table_code, gender, age)
);
COMMENT ON TABLE product.risk_rate_table IS '위험률표 - 경험생명표(사망률) 및 질병 발생률 등 위험률';
COMMENT ON COLUMN product.risk_rate_table.table_code IS '위험률표코드';
COMMENT ON COLUMN product.risk_rate_table.gender IS '성별';
COMMENT ON COLUMN product.risk_rate_table.age IS '연령';
COMMENT ON COLUMN product.risk_rate_table.risk_type IS '위험률유형 (01 사망률, 02 암발생률, 03 입원률, 04 수술률)';
COMMENT ON COLUMN product.risk_rate_table.rate_value IS '위험률';
COMMENT ON COLUMN product.risk_rate_table.effective_from IS '적용시작일';

-- 인수심사규칙 : 자동심사 규칙(연령/가입한도/직업/BMI/고지/흡연 등), 조건은 JSONB
CREATE TABLE product.underwriting_rule (
    rule_id                      integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    rule_code                    varchar(20) NOT NULL,
    rule_name                    varchar(200) NOT NULL,
    product_id                   integer,
    coverage_id                  integer,
    rule_type                    varchar(2) NOT NULL,
    condition_json               jsonb NOT NULL,
    action_code                  varchar(2) NOT NULL,
    priority                     integer NOT NULL DEFAULT 100,
    effective_from               date NOT NULL,
    effective_to                 date,
    use_yn                       char(1) NOT NULL DEFAULT 'Y',
    CONSTRAINT pk_underwriting_rule PRIMARY KEY (rule_id)
);
COMMENT ON TABLE product.underwriting_rule IS '인수심사규칙 - 자동심사 규칙(연령/가입한도/직업/BMI/고지/흡연 등), 조건은 JSONB';
COMMENT ON COLUMN product.underwriting_rule.rule_id IS '규칙ID';
COMMENT ON COLUMN product.underwriting_rule.rule_code IS '규칙코드';
COMMENT ON COLUMN product.underwriting_rule.rule_name IS '규칙명';
COMMENT ON COLUMN product.underwriting_rule.product_id IS '상품ID (NULL = 전 상품 공통)';
COMMENT ON COLUMN product.underwriting_rule.coverage_id IS '담보ID';
COMMENT ON COLUMN product.underwriting_rule.rule_type IS '규칙유형 (01 연령, 02 가입금액한도, 03 직업위험, 04 BMI, 05 고지사항, 06 누적가입금액, 07 흡연)';
COMMENT ON COLUMN product.underwriting_rule.condition_json IS '조건(JSON)';
COMMENT ON COLUMN product.underwriting_rule.action_code IS '조치코드 (01 자동승인, 02 언더라이터심사, 03 의무심사(건강진단), 04 거절)';
COMMENT ON COLUMN product.underwriting_rule.priority IS '우선순위';
COMMENT ON COLUMN product.underwriting_rule.effective_from IS '적용시작일';
COMMENT ON COLUMN product.underwriting_rule.effective_to IS '적용종료일';
COMMENT ON COLUMN product.underwriting_rule.use_yn IS '사용여부';

-- 준비금계수 : 상품버전·보험기간·납입기간·경과년도별 준비금율/해약환급률 계수
CREATE TABLE product.reserve_factor (
    product_version_id           integer NOT NULL,
    insurance_term               smallint NOT NULL,
    payment_term                 smallint NOT NULL,
    policy_year                  smallint NOT NULL,
    reserve_rate                 numeric(8,6) NOT NULL,
    surrender_rate               numeric(8,6) NOT NULL,
    CONSTRAINT pk_reserve_factor PRIMARY KEY (product_version_id, insurance_term, payment_term, policy_year)
);
COMMENT ON TABLE product.reserve_factor IS '준비금계수 - 상품버전·보험기간·납입기간·경과년도별 준비금율/해약환급률 계수';
COMMENT ON COLUMN product.reserve_factor.product_version_id IS '상품버전ID';
COMMENT ON COLUMN product.reserve_factor.insurance_term IS '보험기간(년) (999 는 종신)';
COMMENT ON COLUMN product.reserve_factor.payment_term IS '납입기간(년) (0 은 일시납)';
COMMENT ON COLUMN product.reserve_factor.policy_year IS '경과년도';
COMMENT ON COLUMN product.reserve_factor.reserve_rate IS '준비금율 (납입보험료 누계 대비 준비금 비율)';
COMMENT ON COLUMN product.reserve_factor.surrender_rate IS '해약환급률 (납입보험료 누계 대비 해약환급금 비율, 해약공제 반영)';

-- 상품공시문서 : 상품버전별 약관·상품요약서·사업방법서·상품설명서(상품공시실 게시)
CREATE TABLE product.product_document (
    document_id                  integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    product_version_id           integer NOT NULL,
    document_type                varchar(2) NOT NULL,
    document_title               varchar(200) NOT NULL,
    file_name                    varchar(200) NOT NULL,
    page_count                   integer,
    published_date               date NOT NULL,
    use_yn                       char(1) NOT NULL DEFAULT 'Y',
    CONSTRAINT pk_product_document PRIMARY KEY (document_id)
);
COMMENT ON TABLE product.product_document IS '상품공시문서 - 상품버전별 약관·상품요약서·사업방법서·상품설명서(상품공시실 게시)';
COMMENT ON COLUMN product.product_document.document_id IS '문서ID';
COMMENT ON COLUMN product.product_document.product_version_id IS '상품버전ID';
COMMENT ON COLUMN product.product_document.document_type IS '문서유형 (01 보험약관, 02 상품요약서, 03 사업방법서, 04 상품설명서)';
COMMENT ON COLUMN product.product_document.document_title IS '문서제목';
COMMENT ON COLUMN product.product_document.file_name IS '파일명';
COMMENT ON COLUMN product.product_document.page_count IS '쪽수';
COMMENT ON COLUMN product.product_document.published_date IS '게시일';
COMMENT ON COLUMN product.product_document.use_yn IS '게시여부';

-- ============================== sales (영업조직) ==============================
-- 영업조직 : 본사-사업본부-지역단-지점 계층 및 채널
CREATE TABLE sales.organization (
    org_id                       integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    org_code                     varchar(10) NOT NULL,
    org_name                     varchar(100) NOT NULL,
    org_level                    varchar(2) NOT NULL,
    parent_org_id                integer,
    channel_type                 varchar(2) NOT NULL,
    region_code                  varchar(10),
    open_date                    date NOT NULL,
    close_date                   date,
    org_status                   varchar(2) NOT NULL DEFAULT '01',
    CONSTRAINT pk_organization PRIMARY KEY (org_id)
);
COMMENT ON TABLE sales.organization IS '영업조직 - 본사-사업본부-지역단-지점 계층 및 채널';
COMMENT ON COLUMN sales.organization.org_id IS '조직ID';
COMMENT ON COLUMN sales.organization.org_code IS '조직코드';
COMMENT ON COLUMN sales.organization.org_name IS '조직명';
COMMENT ON COLUMN sales.organization.org_level IS '조직레벨 (01 본사, 02 사업본부, 03 지역단, 04 지점)';
COMMENT ON COLUMN sales.organization.parent_org_id IS '상위조직ID';
COMMENT ON COLUMN sales.organization.channel_type IS '채널유형 (01 전속FC, 02 GA, 03 방카슈랑스, 04 TM, 05 온라인/다이렉트, 06 법인영업)';
COMMENT ON COLUMN sales.organization.region_code IS '행정구역코드';
COMMENT ON COLUMN sales.organization.open_date IS '개설일';
COMMENT ON COLUMN sales.organization.close_date IS '폐쇄일';
COMMENT ON COLUMN sales.organization.org_status IS '조직상태 (01 운영, 02 폐쇄)';

-- 모집인(설계사) : 전속FC/GA/방카/TM 등 모집인 마스터
CREATE TABLE sales.agent (
    agent_id                     integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    agent_code                   varchar(10) NOT NULL,
    agent_name                   varchar(50) NOT NULL,
    org_id                       integer NOT NULL,
    channel_type                 varchar(2) NOT NULL,
    license_no                   varchar(20),
    variable_license_yn          char(1) NOT NULL DEFAULT 'N',
    appointment_date             date NOT NULL,
    termination_date             date,
    agent_status                 varchar(2) NOT NULL,
    agent_grade                  varchar(2),
    birth_date                   date,
    gender                       char(1),
    mobile_no                    varchar(20),
    email                        varchar(100),
    ga_company_name              varchar(100),
    recruiter_agent_id           integer,
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_agent PRIMARY KEY (agent_id)
);
COMMENT ON TABLE sales.agent IS '모집인(설계사) - 전속FC/GA/방카/TM 등 모집인 마스터';
COMMENT ON COLUMN sales.agent.agent_id IS '모집인ID';
COMMENT ON COLUMN sales.agent.agent_code IS '모집인코드';
COMMENT ON COLUMN sales.agent.agent_name IS '모집인명';
COMMENT ON COLUMN sales.agent.org_id IS '소속조직ID';
COMMENT ON COLUMN sales.agent.channel_type IS '채널유형';
COMMENT ON COLUMN sales.agent.license_no IS '모집자격번호';
COMMENT ON COLUMN sales.agent.variable_license_yn IS '변액자격여부';
COMMENT ON COLUMN sales.agent.appointment_date IS '위촉일';
COMMENT ON COLUMN sales.agent.termination_date IS '해촉일';
COMMENT ON COLUMN sales.agent.agent_status IS '모집인상태 (01 활동, 02 휴직, 03 해촉)';
COMMENT ON COLUMN sales.agent.agent_grade IS '모집인등급 (01 신인, 02 일반, 03 우수, 04 MDRT)';
COMMENT ON COLUMN sales.agent.birth_date IS '생년월일';
COMMENT ON COLUMN sales.agent.gender IS '성별';
COMMENT ON COLUMN sales.agent.mobile_no IS '휴대폰번호';
COMMENT ON COLUMN sales.agent.email IS '이메일';
COMMENT ON COLUMN sales.agent.ga_company_name IS 'GA소속법인명';
COMMENT ON COLUMN sales.agent.recruiter_agent_id IS '도입모집인ID';
COMMENT ON COLUMN sales.agent.created_at IS '생성일시';

-- 모집인소속이력 : 모집인의 조직 이동/소속 변경 이력
CREATE TABLE sales.agent_assignment_history (
    assignment_id                bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    agent_id                     integer NOT NULL,
    org_id                       integer NOT NULL,
    from_date                    date NOT NULL,
    to_date                      date,
    reason_code                  varchar(2),
    CONSTRAINT pk_agent_assignment_history PRIMARY KEY (assignment_id)
);
COMMENT ON TABLE sales.agent_assignment_history IS '모집인소속이력 - 모집인의 조직 이동/소속 변경 이력';
COMMENT ON COLUMN sales.agent_assignment_history.assignment_id IS '소속이력ID';
COMMENT ON COLUMN sales.agent_assignment_history.agent_id IS '모집인ID';
COMMENT ON COLUMN sales.agent_assignment_history.org_id IS '조직ID';
COMMENT ON COLUMN sales.agent_assignment_history.from_date IS '소속시작일';
COMMENT ON COLUMN sales.agent_assignment_history.to_date IS '소속종료일';
COMMENT ON COLUMN sales.agent_assignment_history.reason_code IS '변경사유 (01 신규위촉, 02 조직개편, 03 전보, 04 승격)';

-- 영업목표 : 조직·월별 신계약 건수/초회보험료/유지율 목표
CREATE TABLE sales.sales_target (
    target_id                    bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    org_id                       integer NOT NULL,
    target_month                 date NOT NULL,
    target_type                  varchar(2) NOT NULL,
    target_value                 numeric(18,2) NOT NULL,
    CONSTRAINT pk_sales_target PRIMARY KEY (target_id)
);
COMMENT ON TABLE sales.sales_target IS '영업목표 - 조직·월별 신계약 건수/초회보험료/유지율 목표';
COMMENT ON COLUMN sales.sales_target.target_id IS '목표ID';
COMMENT ON COLUMN sales.sales_target.org_id IS '조직ID';
COMMENT ON COLUMN sales.sales_target.target_month IS '목표월';
COMMENT ON COLUMN sales.sales_target.target_type IS '목표유형 (01 신계약건수, 02 월납환산초회보험료, 03 13회차유지율)';
COMMENT ON COLUMN sales.sales_target.target_value IS '목표값';

-- ============================== underwriting (청약/인수심사) ==============================
-- 청약 : 보험 청약서(계약자·피보험자·상품·납입조건) 및 인수 진행상태
CREATE TABLE underwriting.application (
    application_id               bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    application_no               varchar(20) NOT NULL,
    product_id                   integer NOT NULL,
    product_version_id           integer NOT NULL,
    policyholder_customer_id     bigint NOT NULL,
    insured_customer_id          bigint NOT NULL,
    agent_id                     integer NOT NULL,
    org_id                       integer NOT NULL,
    channel_type                 varchar(2) NOT NULL,
    application_date             date NOT NULL,
    receipt_date                 date NOT NULL,
    insurance_term               smallint NOT NULL,
    payment_term                 smallint NOT NULL,
    payment_frequency            varchar(2) NOT NULL,
    payment_method               varchar(2) NOT NULL,
    main_sum_assured             numeric(15,0) NOT NULL,
    total_premium                numeric(15,0) NOT NULL,
    first_premium_paid_yn        char(1) NOT NULL DEFAULT 'N',
    first_premium_paid_at        timestamptz,
    is_electronic_yn             char(1) NOT NULL DEFAULT 'N',
    application_status           varchar(2) NOT NULL,
    decision_date                date,
    underwriter_user_id          varchar(30),
    created_at                   timestamptz NOT NULL DEFAULT now(),
    updated_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_application PRIMARY KEY (application_id)
);
COMMENT ON TABLE underwriting.application IS '청약 - 보험 청약서(계약자·피보험자·상품·납입조건) 및 인수 진행상태';
COMMENT ON COLUMN underwriting.application.application_id IS '청약ID';
COMMENT ON COLUMN underwriting.application.application_no IS '청약번호';
COMMENT ON COLUMN underwriting.application.product_id IS '상품ID';
COMMENT ON COLUMN underwriting.application.product_version_id IS '상품버전ID';
COMMENT ON COLUMN underwriting.application.policyholder_customer_id IS '계약자고객ID';
COMMENT ON COLUMN underwriting.application.insured_customer_id IS '피보험자고객ID';
COMMENT ON COLUMN underwriting.application.agent_id IS '모집인ID';
COMMENT ON COLUMN underwriting.application.org_id IS '모집조직ID';
COMMENT ON COLUMN underwriting.application.channel_type IS '채널유형';
COMMENT ON COLUMN underwriting.application.application_date IS '청약일';
COMMENT ON COLUMN underwriting.application.receipt_date IS '접수일';
COMMENT ON COLUMN underwriting.application.insurance_term IS '보험기간(년)';
COMMENT ON COLUMN underwriting.application.payment_term IS '납입기간(년)';
COMMENT ON COLUMN underwriting.application.payment_frequency IS '납입주기 (01 월납, 02 3월납, 03 6월납, 04 연납, 05 일시납)';
COMMENT ON COLUMN underwriting.application.payment_method IS '납입방법 (01 자동이체, 02 신용카드, 03 지로, 04 가상계좌, 05 급여이체)';
COMMENT ON COLUMN underwriting.application.main_sum_assured IS '주계약가입금액';
COMMENT ON COLUMN underwriting.application.total_premium IS '합계보험료';
COMMENT ON COLUMN underwriting.application.first_premium_paid_yn IS '초회보험료납입여부';
COMMENT ON COLUMN underwriting.application.first_premium_paid_at IS '초회보험료납입일시';
COMMENT ON COLUMN underwriting.application.is_electronic_yn IS '전자청약여부';
COMMENT ON COLUMN underwriting.application.application_status IS '청약상태 (01 접수, 02 심사중, 03 승낙, 04 조건부승낙, 05 거절, 06 철회, 07 취소)';
COMMENT ON COLUMN underwriting.application.decision_date IS '심사결정일';
COMMENT ON COLUMN underwriting.application.underwriter_user_id IS '담당심사자ID';
COMMENT ON COLUMN underwriting.application.created_at IS '생성일시';
COMMENT ON COLUMN underwriting.application.updated_at IS '수정일시';

-- 청약담보 : 청약 시 선택한 주계약/특약 담보와 가입금액·보험료
CREATE TABLE underwriting.application_coverage (
    application_coverage_id      bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    application_id               bigint NOT NULL,
    coverage_id                  integer NOT NULL,
    sum_assured                  numeric(15,0) NOT NULL,
    premium                      numeric(12,0) NOT NULL,
    insurance_term               smallint NOT NULL,
    payment_term                 smallint NOT NULL,
    CONSTRAINT pk_application_coverage PRIMARY KEY (application_coverage_id)
);
COMMENT ON TABLE underwriting.application_coverage IS '청약담보 - 청약 시 선택한 주계약/특약 담보와 가입금액·보험료';
COMMENT ON COLUMN underwriting.application_coverage.application_coverage_id IS '청약담보ID';
COMMENT ON COLUMN underwriting.application_coverage.application_id IS '청약ID';
COMMENT ON COLUMN underwriting.application_coverage.coverage_id IS '담보ID';
COMMENT ON COLUMN underwriting.application_coverage.sum_assured IS '가입금액';
COMMENT ON COLUMN underwriting.application_coverage.premium IS '보험료';
COMMENT ON COLUMN underwriting.application_coverage.insurance_term IS '보험기간(년)';
COMMENT ON COLUMN underwriting.application_coverage.payment_term IS '납입기간(년)';

-- 계약전알릴의무(고지) : 피보험자의 병력·치료·직업·흡연 등 고지 질문 답변
CREATE TABLE underwriting.health_disclosure (
    disclosure_id                bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    application_id               bigint NOT NULL,
    insured_customer_id          bigint NOT NULL,
    question_code                varchar(10) NOT NULL,
    answer_yn                    char(1) NOT NULL,
    detail_text                  varchar(500),
    disclosed_at                 timestamptz NOT NULL,
    CONSTRAINT pk_health_disclosure PRIMARY KEY (disclosure_id)
);
COMMENT ON TABLE underwriting.health_disclosure IS '계약전알릴의무(고지) - 피보험자의 병력·치료·직업·흡연 등 고지 질문 답변';
COMMENT ON COLUMN underwriting.health_disclosure.disclosure_id IS '고지ID';
COMMENT ON COLUMN underwriting.health_disclosure.application_id IS '청약ID';
COMMENT ON COLUMN underwriting.health_disclosure.insured_customer_id IS '피보험자고객ID';
COMMENT ON COLUMN underwriting.health_disclosure.question_code IS '질문코드 (Q01 3개월내 진단/투약, Q02 1년내 추가검사, Q03 5년내 입원/수술, Q04 5년내 10대질병, Q05 현재 복용약, Q06 흡연, Q07 음주, Q08 위험직업/취미, Q09 장애, Q10 해외체류 계획, Q11 키·몸무게)';
COMMENT ON COLUMN underwriting.health_disclosure.answer_yn IS '답변여부';
COMMENT ON COLUMN underwriting.health_disclosure.detail_text IS '상세내용';
COMMENT ON COLUMN underwriting.health_disclosure.disclosed_at IS '고지일시';

-- 건강진단 : 방문/병원 건강진단 결과(BMI는 생성 컬럼)
CREATE TABLE underwriting.medical_exam (
    exam_id                      bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    application_id               bigint NOT NULL,
    insured_customer_id          bigint NOT NULL,
    exam_date                    date NOT NULL,
    exam_type                    varchar(2) NOT NULL,
    hospital_name                varchar(100),
    height_cm                    numeric(5,1),
    weight_kg                    numeric(5,1),
    bmi                          numeric(4,1) GENERATED ALWAYS AS (round((weight_kg / ((height_cm / 100) * (height_cm / 100)))::numeric, 1)) STORED,
    systolic_bp                  smallint,
    diastolic_bp                 smallint,
    fasting_glucose              smallint,
    total_cholesterol            smallint,
    result_code                  varchar(2) NOT NULL,
    remarks                      varchar(500),
    CONSTRAINT pk_medical_exam PRIMARY KEY (exam_id)
);
COMMENT ON TABLE underwriting.medical_exam IS '건강진단 - 방문/병원 건강진단 결과(BMI는 생성 컬럼)';
COMMENT ON COLUMN underwriting.medical_exam.exam_id IS '건강진단ID';
COMMENT ON COLUMN underwriting.medical_exam.application_id IS '청약ID';
COMMENT ON COLUMN underwriting.medical_exam.insured_customer_id IS '피보험자고객ID';
COMMENT ON COLUMN underwriting.medical_exam.exam_date IS '진단일';
COMMENT ON COLUMN underwriting.medical_exam.exam_type IS '진단유형 (01 방문검진(간호사), 02 병원검진, 03 건강검진결과 제출)';
COMMENT ON COLUMN underwriting.medical_exam.hospital_name IS '검진기관명';
COMMENT ON COLUMN underwriting.medical_exam.height_cm IS '신장(cm)';
COMMENT ON COLUMN underwriting.medical_exam.weight_kg IS '체중(kg)';
COMMENT ON COLUMN underwriting.medical_exam.bmi IS 'BMI';
COMMENT ON COLUMN underwriting.medical_exam.systolic_bp IS '수축기혈압';
COMMENT ON COLUMN underwriting.medical_exam.diastolic_bp IS '이완기혈압';
COMMENT ON COLUMN underwriting.medical_exam.fasting_glucose IS '공복혈당';
COMMENT ON COLUMN underwriting.medical_exam.total_cholesterol IS '총콜레스테롤';
COMMENT ON COLUMN underwriting.medical_exam.result_code IS '판정코드 (01 정상, 02 경계, 03 이상소견)';
COMMENT ON COLUMN underwriting.medical_exam.remarks IS '비고';

-- 인수심사결정 : 자동/언더라이터/의무심사 결과(표준체·할증·부담보·거절 등)
CREATE TABLE underwriting.underwriting_decision (
    decision_id                  bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    application_id               bigint NOT NULL,
    decision_seq                 smallint NOT NULL DEFAULT 1,
    decision_type                varchar(2) NOT NULL,
    underwriter_user_id          varchar(30),
    decision_code                varchar(2) NOT NULL,
    loading_rate                 numeric(5,2),
    exclusion_coverage_id        integer,
    exclusion_period_months      smallint,
    applied_rule_ids             integer[],
    decided_at                   timestamptz NOT NULL,
    comments                     varchar(1000),
    CONSTRAINT pk_underwriting_decision PRIMARY KEY (decision_id)
);
COMMENT ON TABLE underwriting.underwriting_decision IS '인수심사결정 - 자동/언더라이터/의무심사 결과(표준체·할증·부담보·거절 등)';
COMMENT ON COLUMN underwriting.underwriting_decision.decision_id IS '심사결정ID';
COMMENT ON COLUMN underwriting.underwriting_decision.application_id IS '청약ID';
COMMENT ON COLUMN underwriting.underwriting_decision.decision_seq IS '심사차수';
COMMENT ON COLUMN underwriting.underwriting_decision.decision_type IS '심사유형 (01 자동심사, 02 언더라이터심사, 03 의무심사)';
COMMENT ON COLUMN underwriting.underwriting_decision.underwriter_user_id IS '심사자ID';
COMMENT ON COLUMN underwriting.underwriting_decision.decision_code IS '결정코드 (01 표준체승낙, 02 할증승낙, 03 부담보승낙, 04 조건부(감액)승낙, 05 거절, 06 보류(추가서류), 07 연기)';
COMMENT ON COLUMN underwriting.underwriting_decision.loading_rate IS '할증률(%)';
COMMENT ON COLUMN underwriting.underwriting_decision.exclusion_coverage_id IS '부담보담보ID';
COMMENT ON COLUMN underwriting.underwriting_decision.exclusion_period_months IS '부담보기간(월)';
COMMENT ON COLUMN underwriting.underwriting_decision.applied_rule_ids IS '적용규칙ID목록';
COMMENT ON COLUMN underwriting.underwriting_decision.decided_at IS '결정일시';
COMMENT ON COLUMN underwriting.underwriting_decision.comments IS '심사의견';

-- 청약관계자 : 청약서에 지정한 수익자와 지정대리청구인. 계약이 성립하면 계약관계자로 옮긴다
CREATE TABLE underwriting.application_party (
    application_party_id         bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    application_id               bigint NOT NULL,
    party_role                   varchar(2) NOT NULL,
    customer_id                  bigint,
    party_name                   varchar(50) NOT NULL,
    relation_to_insured          varchar(2) NOT NULL,
    beneficiary_share_rate       numeric(5,2),
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_application_party PRIMARY KEY (application_party_id)
);
COMMENT ON TABLE underwriting.application_party IS '청약관계자 - 청약서에 지정한 수익자와 지정대리청구인. 계약이 성립하면 계약관계자로 옮긴다';
COMMENT ON COLUMN underwriting.application_party.application_party_id IS '청약관계자ID';
COMMENT ON COLUMN underwriting.application_party.application_id IS '청약ID';
COMMENT ON COLUMN underwriting.application_party.party_role IS '관계자역할 (04 사망수익자, 05 만기/생존수익자, 06 지정대리청구인)';
COMMENT ON COLUMN underwriting.application_party.customer_id IS '고객ID (법정상속인으로 지정하면 NULL)';
COMMENT ON COLUMN underwriting.application_party.party_name IS '관계자명';
COMMENT ON COLUMN underwriting.application_party.relation_to_insured IS '피보험자와의관계';
COMMENT ON COLUMN underwriting.application_party.beneficiary_share_rate IS '수익자지분율(%)';
COMMENT ON COLUMN underwriting.application_party.created_at IS '생성일시';

-- 고지질문 : 계약 전 알릴의무 질문의 원문과 안내문, 상품유형별 적용 여부
CREATE TABLE underwriting.disclosure_question (
    question_code                varchar(10) NOT NULL,
    question_text                varchar(500) NOT NULL,
    help_text                    varchar(500),
    detail_prompt                varchar(200),
    answer_type                  varchar(2) NOT NULL,
    protection_yn                char(1) NOT NULL DEFAULT 'Y',
    savings_yn                   char(1) NOT NULL DEFAULT 'N',
    sort_order                   smallint NOT NULL,
    use_yn                       char(1) NOT NULL DEFAULT 'Y',
    CONSTRAINT pk_disclosure_question PRIMARY KEY (question_code)
);
COMMENT ON TABLE underwriting.disclosure_question IS '고지질문 - 계약 전 알릴의무 질문의 원문과 안내문, 상품유형별 적용 여부';
COMMENT ON COLUMN underwriting.disclosure_question.question_code IS '질문코드';
COMMENT ON COLUMN underwriting.disclosure_question.question_text IS '질문내용';
COMMENT ON COLUMN underwriting.disclosure_question.help_text IS '안내문';
COMMENT ON COLUMN underwriting.disclosure_question.detail_prompt IS '상세입력안내 (''예'' 라고 답했을 때 상세 내용을 묻는 문구)';
COMMENT ON COLUMN underwriting.disclosure_question.answer_type IS '답변형식 (01 예/아니오, 02 수치입력)';
COMMENT ON COLUMN underwriting.disclosure_question.protection_yn IS '보장성적용여부';
COMMENT ON COLUMN underwriting.disclosure_question.savings_yn IS '저축성적용여부';
COMMENT ON COLUMN underwriting.disclosure_question.sort_order IS '정렬순서';
COMMENT ON COLUMN underwriting.disclosure_question.use_yn IS '사용여부';

-- ============================== policy (보험계약/보전) ==============================
-- 보험계약 : 성립된 보험계약 마스터(계약일·책임개시·만기·납입조건·상태)
CREATE TABLE policy.policy (
    policy_id                    bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    policy_no                    varchar(20) NOT NULL,
    application_id               bigint NOT NULL,
    product_id                   integer NOT NULL,
    product_version_id           integer NOT NULL,
    policyholder_customer_id     bigint NOT NULL,
    insured_customer_id          bigint NOT NULL,
    agent_id                     integer NOT NULL,
    org_id                       integer NOT NULL,
    channel_type                 varchar(2) NOT NULL,
    ifrs17_group_id              integer,
    contract_date                date NOT NULL,
    issue_date                   date,
    effective_date               date NOT NULL,
    maturity_date                date,
    payment_end_date             date,
    insurance_term               smallint NOT NULL,
    payment_term                 smallint NOT NULL,
    payment_frequency            varchar(2) NOT NULL,
    payment_method               varchar(2) NOT NULL,
    premium_amount               numeric(15,0) NOT NULL,
    annualized_premium           numeric(15,0) NOT NULL,
    main_sum_assured             numeric(15,0) NOT NULL,
    policy_status                varchar(2) NOT NULL,
    status_changed_date          date,
    lapse_date                   date,
    termination_date             date,
    termination_reason_code      varchar(2),
    paid_installments            integer NOT NULL DEFAULT 0,
    accumulated_premium          numeric(18,0) NOT NULL DEFAULT 0,
    cash_value                   numeric(15,0),
    reinstatement_count          smallint NOT NULL DEFAULT 0,
    currency_code                char(3) NOT NULL DEFAULT 'KRW',
    created_at                   timestamptz NOT NULL DEFAULT now(),
    updated_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_policy PRIMARY KEY (policy_id),
    CONSTRAINT ck_policy_1 CHECK (payment_frequency IN ('01','02','03','04','05')),
    CONSTRAINT ck_policy_2 CHECK (policy_status IN ('01','02','03','04','05','06','07'))
);
COMMENT ON TABLE policy.policy IS '보험계약 - 성립된 보험계약 마스터(계약일·책임개시·만기·납입조건·상태)';
COMMENT ON COLUMN policy.policy.policy_id IS '계약ID';
COMMENT ON COLUMN policy.policy.policy_no IS '증권번호';
COMMENT ON COLUMN policy.policy.application_id IS '청약ID';
COMMENT ON COLUMN policy.policy.product_id IS '상품ID';
COMMENT ON COLUMN policy.policy.product_version_id IS '상품버전ID';
COMMENT ON COLUMN policy.policy.policyholder_customer_id IS '계약자고객ID';
COMMENT ON COLUMN policy.policy.insured_customer_id IS '피보험자고객ID';
COMMENT ON COLUMN policy.policy.agent_id IS '모집인ID';
COMMENT ON COLUMN policy.policy.org_id IS '모집조직ID';
COMMENT ON COLUMN policy.policy.channel_type IS '채널유형';
COMMENT ON COLUMN policy.policy.ifrs17_group_id IS 'IFRS17계약그룹ID';
COMMENT ON COLUMN policy.policy.contract_date IS '계약일';
COMMENT ON COLUMN policy.policy.issue_date IS '증권발행일';
COMMENT ON COLUMN policy.policy.effective_date IS '책임개시일';
COMMENT ON COLUMN policy.policy.maturity_date IS '만기일 (종신은 NULL)';
COMMENT ON COLUMN policy.policy.payment_end_date IS '납입완료예정일';
COMMENT ON COLUMN policy.policy.insurance_term IS '보험기간(년)';
COMMENT ON COLUMN policy.policy.payment_term IS '납입기간(년)';
COMMENT ON COLUMN policy.policy.payment_frequency IS '납입주기';
COMMENT ON COLUMN policy.policy.payment_method IS '납입방법';
COMMENT ON COLUMN policy.policy.premium_amount IS '회당보험료';
COMMENT ON COLUMN policy.policy.annualized_premium IS '연환산보험료';
COMMENT ON COLUMN policy.policy.main_sum_assured IS '주계약가입금액';
COMMENT ON COLUMN policy.policy.policy_status IS '계약상태 (01 정상(유지), 02 납입완료, 03 실효, 04 해지, 05 만기, 06 소멸(사망), 07 청약철회/취소)';
COMMENT ON COLUMN policy.policy.status_changed_date IS '상태변경일';
COMMENT ON COLUMN policy.policy.lapse_date IS '실효일';
COMMENT ON COLUMN policy.policy.termination_date IS '종료일 (해지/만기/소멸일)';
COMMENT ON COLUMN policy.policy.termination_reason_code IS '종료사유 (01 임의해지, 02 실효후해지, 03 만기, 04 사망, 05 청약철회, 06 고지의무위반)';
COMMENT ON COLUMN policy.policy.paid_installments IS '납입회차';
COMMENT ON COLUMN policy.policy.accumulated_premium IS '납입보험료누계';
COMMENT ON COLUMN policy.policy.cash_value IS '해약환급금(최근산출)';
COMMENT ON COLUMN policy.policy.reinstatement_count IS '부활횟수';
COMMENT ON COLUMN policy.policy.currency_code IS '통화코드';
COMMENT ON COLUMN policy.policy.created_at IS '생성일시';
COMMENT ON COLUMN policy.policy.updated_at IS '수정일시';

-- 계약관계자 : 계약자/주피보험자/종피보험자/수익자/지정대리청구인 등 계약 관계자
CREATE TABLE policy.policy_party (
    policy_party_id              bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    policy_id                    bigint NOT NULL,
    customer_id                  bigint NOT NULL,
    party_role                   varchar(2) NOT NULL,
    beneficiary_share_rate       numeric(5,2),
    beneficiary_order            smallint,
    relation_to_insured          varchar(2),
    valid_from                   date NOT NULL,
    valid_to                     date,
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_policy_party PRIMARY KEY (policy_party_id)
);
COMMENT ON TABLE policy.policy_party IS '계약관계자 - 계약자/주피보험자/종피보험자/수익자/지정대리청구인 등 계약 관계자';
COMMENT ON COLUMN policy.policy_party.policy_party_id IS '계약관계자ID';
COMMENT ON COLUMN policy.policy_party.policy_id IS '계약ID';
COMMENT ON COLUMN policy.policy_party.customer_id IS '고객ID';
COMMENT ON COLUMN policy.policy_party.party_role IS '관계자역할 (01 계약자, 02 주피보험자, 03 종피보험자, 04 사망수익자, 05 만기/생존수익자, 06 지정대리청구인, 07 친권자/법정대리인)';
COMMENT ON COLUMN policy.policy_party.beneficiary_share_rate IS '수익자지분율(%)';
COMMENT ON COLUMN policy.policy_party.beneficiary_order IS '수익자순위';
COMMENT ON COLUMN policy.policy_party.relation_to_insured IS '피보험자와의관계 (01 본인, 02 배우자, 03 자녀, 04 부모, 05 형제자매, 06 법정상속인, 07 기타)';
COMMENT ON COLUMN policy.policy_party.valid_from IS '유효시작일';
COMMENT ON COLUMN policy.policy_party.valid_to IS '유효종료일';
COMMENT ON COLUMN policy.policy_party.created_at IS '생성일시';

-- 계약담보 : 계약에 부가된 주계약/특약 담보별 가입금액·보험료·상태
CREATE TABLE policy.policy_coverage (
    policy_coverage_id           bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    policy_id                    bigint NOT NULL,
    coverage_id                  integer NOT NULL,
    sum_assured                  numeric(15,0) NOT NULL,
    premium                      numeric(12,0) NOT NULL,
    insurance_term               smallint NOT NULL,
    payment_term                 smallint NOT NULL,
    coverage_start_date          date NOT NULL,
    coverage_end_date            date,
    coverage_status              varchar(2) NOT NULL,
    loading_rate                 numeric(5,2),
    exclusion_yn                 char(1) NOT NULL DEFAULT 'N',
    exclusion_end_date           date,
    renewal_count                smallint NOT NULL DEFAULT 0,
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_policy_coverage PRIMARY KEY (policy_coverage_id)
);
COMMENT ON TABLE policy.policy_coverage IS '계약담보 - 계약에 부가된 주계약/특약 담보별 가입금액·보험료·상태';
COMMENT ON COLUMN policy.policy_coverage.policy_coverage_id IS '계약담보ID';
COMMENT ON COLUMN policy.policy_coverage.policy_id IS '계약ID';
COMMENT ON COLUMN policy.policy_coverage.coverage_id IS '담보ID';
COMMENT ON COLUMN policy.policy_coverage.sum_assured IS '가입금액';
COMMENT ON COLUMN policy.policy_coverage.premium IS '담보보험료';
COMMENT ON COLUMN policy.policy_coverage.insurance_term IS '보험기간(년)';
COMMENT ON COLUMN policy.policy_coverage.payment_term IS '납입기간(년)';
COMMENT ON COLUMN policy.policy_coverage.coverage_start_date IS '보장개시일';
COMMENT ON COLUMN policy.policy_coverage.coverage_end_date IS '보장종료일';
COMMENT ON COLUMN policy.policy_coverage.coverage_status IS '담보상태 (01 유효, 02 해지, 03 소멸, 04 만기)';
COMMENT ON COLUMN policy.policy_coverage.loading_rate IS '할증률(%)';
COMMENT ON COLUMN policy.policy_coverage.exclusion_yn IS '부담보여부';
COMMENT ON COLUMN policy.policy_coverage.exclusion_end_date IS '부담보종료일';
COMMENT ON COLUMN policy.policy_coverage.renewal_count IS '갱신횟수';
COMMENT ON COLUMN policy.policy_coverage.created_at IS '생성일시';

-- 계약상태이력 : 계약 상태 전이(성립→실효→부활→해지 등) 이력 (월별 RANGE 파티션)
CREATE SEQUENCE policy.policy_status_history_history_id_seq;
CREATE TABLE policy.policy_status_history (
    history_id                   bigint NOT NULL DEFAULT nextval('policy.policy_status_history_history_id_seq'),
    policy_id                    bigint NOT NULL,
    changed_at                   timestamptz NOT NULL,
    old_status                   varchar(2),
    new_status                   varchar(2) NOT NULL,
    reason_code                  varchar(2),
    reason_detail                varchar(200),
    changed_by                   varchar(30),
    CONSTRAINT pk_policy_status_history PRIMARY KEY (history_id, changed_at)
) PARTITION BY RANGE (changed_at);
ALTER SEQUENCE policy.policy_status_history_history_id_seq OWNED BY policy.policy_status_history.history_id;
COMMENT ON TABLE policy.policy_status_history IS '계약상태이력 - 계약 상태 전이(성립→실효→부활→해지 등) 이력 (월별 RANGE 파티션)';
COMMENT ON COLUMN policy.policy_status_history.history_id IS '이력ID';
COMMENT ON COLUMN policy.policy_status_history.policy_id IS '계약ID';
COMMENT ON COLUMN policy.policy_status_history.changed_at IS '변경일시';
COMMENT ON COLUMN policy.policy_status_history.old_status IS '변경전상태';
COMMENT ON COLUMN policy.policy_status_history.new_status IS '변경후상태';
COMMENT ON COLUMN policy.policy_status_history.reason_code IS '사유코드';
COMMENT ON COLUMN policy.policy_status_history.reason_detail IS '사유상세';
COMMENT ON COLUMN policy.policy_status_history.changed_by IS '변경자 (사용자ID 또는 배치명)';

-- 계약변경(보전) : 계약자/수익자/납입방법/감액/특약해지/부활 등 보전 처리 내역, 변경 전후 값 JSONB (월별 RANGE 파티션)
CREATE SEQUENCE policy.policy_change_change_id_seq;
CREATE TABLE policy.policy_change (
    change_id                    bigint NOT NULL DEFAULT nextval('policy.policy_change_change_id_seq'),
    policy_id                    bigint NOT NULL,
    change_type                  varchar(2) NOT NULL,
    requested_at                 timestamptz NOT NULL,
    effective_date               date,
    change_status                varchar(2) NOT NULL,
    request_channel              varchar(2),
    before_value                 jsonb,
    after_value                  jsonb,
    handled_by                   varchar(30),
    completed_at                 timestamptz,
    CONSTRAINT pk_policy_change PRIMARY KEY (change_id, requested_at)
) PARTITION BY RANGE (requested_at);
ALTER SEQUENCE policy.policy_change_change_id_seq OWNED BY policy.policy_change.change_id;
COMMENT ON TABLE policy.policy_change IS '계약변경(보전) - 계약자/수익자/납입방법/감액/특약해지/부활 등 보전 처리 내역, 변경 전후 값 JSONB (월별 RANGE 파티션)';
COMMENT ON COLUMN policy.policy_change.change_id IS '변경ID';
COMMENT ON COLUMN policy.policy_change.policy_id IS '계약ID';
COMMENT ON COLUMN policy.policy_change.change_type IS '변경유형 (01 계약자변경, 02 수익자변경, 03 납입방법변경, 04 자동이체계좌변경, 05 보험료감액, 06 특약해지, 07 부활, 08 주소/연락처변경, 09 납입주기변경, 10 연금개시신청, 11 증권재발행, 12 담보추가)';
COMMENT ON COLUMN policy.policy_change.requested_at IS '신청일시';
COMMENT ON COLUMN policy.policy_change.effective_date IS '변경효력일';
COMMENT ON COLUMN policy.policy_change.change_status IS '처리상태 (01 접수, 02 처리완료, 03 반려, 04 취소)';
COMMENT ON COLUMN policy.policy_change.request_channel IS '신청채널 (01 콜센터, 02 모바일앱, 03 홈페이지, 04 지점, 05 설계사)';
COMMENT ON COLUMN policy.policy_change.before_value IS '변경전값';
COMMENT ON COLUMN policy.policy_change.after_value IS '변경후값';
COMMENT ON COLUMN policy.policy_change.handled_by IS '처리자';
COMMENT ON COLUMN policy.policy_change.completed_at IS '처리완료일시';

-- 약관대출 : 해약환급금 범위 내 약관대출 원장
CREATE TABLE policy.policy_loan (
    loan_id                      bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    loan_no                      varchar(20) NOT NULL,
    policy_id                    bigint NOT NULL,
    loan_date                    date NOT NULL,
    loan_amount                  numeric(15,0) NOT NULL,
    interest_rate                numeric(6,4) NOT NULL,
    outstanding_balance          numeric(15,0) NOT NULL,
    accrued_interest             numeric(15,0) NOT NULL DEFAULT 0,
    loan_status                  varchar(2) NOT NULL,
    repaid_date                  date,
    last_interest_date           date,
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_policy_loan PRIMARY KEY (loan_id)
);
COMMENT ON TABLE policy.policy_loan IS '약관대출 - 해약환급금 범위 내 약관대출 원장';
COMMENT ON COLUMN policy.policy_loan.loan_id IS '대출ID';
COMMENT ON COLUMN policy.policy_loan.loan_no IS '대출번호';
COMMENT ON COLUMN policy.policy_loan.policy_id IS '계약ID';
COMMENT ON COLUMN policy.policy_loan.loan_date IS '대출실행일';
COMMENT ON COLUMN policy.policy_loan.loan_amount IS '대출원금';
COMMENT ON COLUMN policy.policy_loan.interest_rate IS '대출이율(%)';
COMMENT ON COLUMN policy.policy_loan.outstanding_balance IS '대출잔액';
COMMENT ON COLUMN policy.policy_loan.accrued_interest IS '미수이자';
COMMENT ON COLUMN policy.policy_loan.loan_status IS '대출상태 (01 정상, 02 완제, 03 연체, 04 상계처리)';
COMMENT ON COLUMN policy.policy_loan.repaid_date IS '완제일';
COMMENT ON COLUMN policy.policy_loan.last_interest_date IS '최종이자납입일';
COMMENT ON COLUMN policy.policy_loan.created_at IS '생성일시';

-- 약관대출거래이력 : 대출실행/원금상환/이자납입/상계 거래 (월별 RANGE 파티션)
CREATE SEQUENCE policy.policy_loan_transaction_txn_id_seq;
CREATE TABLE policy.policy_loan_transaction (
    txn_id                       bigint NOT NULL DEFAULT nextval('policy.policy_loan_transaction_txn_id_seq'),
    loan_id                      bigint NOT NULL,
    policy_id                    bigint NOT NULL,
    txn_at                       timestamptz NOT NULL,
    txn_type                     varchar(2) NOT NULL,
    amount                       numeric(15,0) NOT NULL,
    balance_after                numeric(15,0) NOT NULL,
    channel_code                 varchar(2),
    CONSTRAINT pk_policy_loan_transaction PRIMARY KEY (txn_id, txn_at)
) PARTITION BY RANGE (txn_at);
ALTER SEQUENCE policy.policy_loan_transaction_txn_id_seq OWNED BY policy.policy_loan_transaction.txn_id;
COMMENT ON TABLE policy.policy_loan_transaction IS '약관대출거래이력 - 대출실행/원금상환/이자납입/상계 거래 (월별 RANGE 파티션)';
COMMENT ON COLUMN policy.policy_loan_transaction.txn_id IS '거래ID';
COMMENT ON COLUMN policy.policy_loan_transaction.loan_id IS '대출ID';
COMMENT ON COLUMN policy.policy_loan_transaction.policy_id IS '계약ID';
COMMENT ON COLUMN policy.policy_loan_transaction.txn_at IS '거래일시';
COMMENT ON COLUMN policy.policy_loan_transaction.txn_type IS '거래유형 (01 대출실행, 02 원금상환, 03 이자납입, 04 이자원가산입, 05 상계)';
COMMENT ON COLUMN policy.policy_loan_transaction.amount IS '거래금액';
COMMENT ON COLUMN policy.policy_loan_transaction.balance_after IS '거래후잔액';
COMMENT ON COLUMN policy.policy_loan_transaction.channel_code IS '거래채널';

-- 해지(해약) : 임의해지/실효후해지/청약철회 등 계약 해지 및 해약환급금 지급
CREATE TABLE policy.surrender (
    surrender_id                 bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    policy_id                    bigint NOT NULL,
    surrender_date               date NOT NULL,
    surrender_type               varchar(2) NOT NULL,
    reserve_amount               numeric(15,0) NOT NULL,
    surrender_charge             numeric(15,0) NOT NULL DEFAULT 0,
    loan_offset_amount           numeric(15,0) NOT NULL DEFAULT 0,
    unpaid_premium_offset        numeric(15,0) NOT NULL DEFAULT 0,
    paid_amount                  numeric(15,0) NOT NULL,
    paid_at                      timestamptz,
    bank_code                    varchar(3),
    account_no_masked            varchar(30),
    reason_code                  varchar(2),
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_surrender PRIMARY KEY (surrender_id)
);
COMMENT ON TABLE policy.surrender IS '해지(해약) - 임의해지/실효후해지/청약철회 등 계약 해지 및 해약환급금 지급';
COMMENT ON COLUMN policy.surrender.surrender_id IS '해지ID';
COMMENT ON COLUMN policy.surrender.policy_id IS '계약ID';
COMMENT ON COLUMN policy.surrender.surrender_date IS '해지일';
COMMENT ON COLUMN policy.surrender.surrender_type IS '해지유형 (01 임의해지, 02 실효후해지, 03 청약철회, 04 품질보증해지, 05 고지의무위반해지)';
COMMENT ON COLUMN policy.surrender.reserve_amount IS '해지시준비금';
COMMENT ON COLUMN policy.surrender.surrender_charge IS '해약공제액';
COMMENT ON COLUMN policy.surrender.loan_offset_amount IS '대출상계액';
COMMENT ON COLUMN policy.surrender.unpaid_premium_offset IS '미납보험료상계액';
COMMENT ON COLUMN policy.surrender.paid_amount IS '실지급액';
COMMENT ON COLUMN policy.surrender.paid_at IS '지급일시';
COMMENT ON COLUMN policy.surrender.bank_code IS '은행코드';
COMMENT ON COLUMN policy.surrender.account_no_masked IS '계좌번호마스킹';
COMMENT ON COLUMN policy.surrender.reason_code IS '해지사유 (01 경제적사유, 02 타상품가입, 03 보장불필요, 04 불만, 05 기타)';
COMMENT ON COLUMN policy.surrender.created_at IS '생성일시';

-- 부활 : 실효 계약의 부활(연체보험료·이자 납입, 재심사)
CREATE TABLE policy.reinstatement (
    reinstatement_id             bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    policy_id                    bigint NOT NULL,
    lapse_date                   date NOT NULL,
    reinstatement_date           date NOT NULL,
    overdue_premium              numeric(15,0) NOT NULL,
    overdue_interest             numeric(15,0) NOT NULL DEFAULT 0,
    uw_required_yn               char(1) NOT NULL DEFAULT 'N',
    reinstatement_status         varchar(2) NOT NULL,
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_reinstatement PRIMARY KEY (reinstatement_id)
);
COMMENT ON TABLE policy.reinstatement IS '부활 - 실효 계약의 부활(연체보험료·이자 납입, 재심사)';
COMMENT ON COLUMN policy.reinstatement.reinstatement_id IS '부활ID';
COMMENT ON COLUMN policy.reinstatement.policy_id IS '계약ID';
COMMENT ON COLUMN policy.reinstatement.lapse_date IS '실효일';
COMMENT ON COLUMN policy.reinstatement.reinstatement_date IS '부활일';
COMMENT ON COLUMN policy.reinstatement.overdue_premium IS '연체보험료';
COMMENT ON COLUMN policy.reinstatement.overdue_interest IS '연체이자';
COMMENT ON COLUMN policy.reinstatement.uw_required_yn IS '재심사필요여부';
COMMENT ON COLUMN policy.reinstatement.reinstatement_status IS '부활상태 (01 신청, 02 승인, 03 거절)';
COMMENT ON COLUMN policy.reinstatement.created_at IS '생성일시';

-- 증명서발급이력 : 보험증권·납입증명서·가입확인서 발급 내역
CREATE TABLE policy.certificate_issue (
    certificate_id               bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    certificate_no               varchar(20) NOT NULL,
    policy_id                    bigint NOT NULL,
    customer_id                  bigint NOT NULL,
    certificate_type             varchar(2) NOT NULL,
    target_year                  smallint,
    issue_channel                varchar(2) NOT NULL,
    issued_at                    timestamptz NOT NULL,
    CONSTRAINT pk_certificate_issue PRIMARY KEY (certificate_id)
);
COMMENT ON TABLE policy.certificate_issue IS '증명서발급이력 - 보험증권·납입증명서·가입확인서 발급 내역';
COMMENT ON COLUMN policy.certificate_issue.certificate_id IS '발급ID';
COMMENT ON COLUMN policy.certificate_issue.certificate_no IS '발급번호';
COMMENT ON COLUMN policy.certificate_issue.policy_id IS '계약ID';
COMMENT ON COLUMN policy.certificate_issue.customer_id IS '신청고객ID';
COMMENT ON COLUMN policy.certificate_issue.certificate_type IS '증명서유형 (01 보험증권, 02 보험료납입증명서, 03 보험가입확인서, 04 해약환급금확인서)';
COMMENT ON COLUMN policy.certificate_issue.target_year IS '대상연도 (납입증명서의 납입연도)';
COMMENT ON COLUMN policy.certificate_issue.issue_channel IS '발급채널 (01 콜센터, 02 모바일앱, 03 홈페이지, 04 지점, 05 설계사)';
COMMENT ON COLUMN policy.certificate_issue.issued_at IS '발급일시';

-- ============================== billing (수납) ==============================
-- 납입계좌 : 자동이체 계좌/신용카드 등 보험료 결제수단(마스킹 저장)
CREATE TABLE billing.payment_account (
    account_id                   bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    policy_id                    bigint NOT NULL,
    customer_id                  bigint NOT NULL,
    payment_method               varchar(2) NOT NULL,
    bank_code                    varchar(3),
    bank_name                    varchar(50),
    account_no_masked            varchar(30) NOT NULL,
    account_no_hash              varchar(64),
    holder_name                  varchar(50),
    transfer_day                 smallint,
    is_active                    boolean NOT NULL DEFAULT true,
    valid_from                   date NOT NULL,
    valid_to                     date,
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_payment_account PRIMARY KEY (account_id)
);
COMMENT ON TABLE billing.payment_account IS '납입계좌 - 자동이체 계좌/신용카드 등 보험료 결제수단(마스킹 저장)';
COMMENT ON COLUMN billing.payment_account.account_id IS '납입계좌ID';
COMMENT ON COLUMN billing.payment_account.policy_id IS '계약ID';
COMMENT ON COLUMN billing.payment_account.customer_id IS '예금주고객ID';
COMMENT ON COLUMN billing.payment_account.payment_method IS '결제수단 (01 자동이체, 02 신용카드, 05 급여이체)';
COMMENT ON COLUMN billing.payment_account.bank_code IS '은행/카드사코드';
COMMENT ON COLUMN billing.payment_account.bank_name IS '은행/카드사명';
COMMENT ON COLUMN billing.payment_account.account_no_masked IS '계좌/카드번호마스킹';
COMMENT ON COLUMN billing.payment_account.account_no_hash IS '계좌/카드번호해시';
COMMENT ON COLUMN billing.payment_account.holder_name IS '예금주명';
COMMENT ON COLUMN billing.payment_account.transfer_day IS '이체일 (5, 10, 15, 20, 25)';
COMMENT ON COLUMN billing.payment_account.is_active IS '사용중여부';
COMMENT ON COLUMN billing.payment_account.valid_from IS '유효시작일';
COMMENT ON COLUMN billing.payment_account.valid_to IS '유효종료일';
COMMENT ON COLUMN billing.payment_account.created_at IS '생성일시';

-- 보험료수납이력 : 계약별 회차(납입기일) 단위 수납 원장 — 수납/미납/면제/유예 (월별 RANGE 파티션, 최대 볼륨)
CREATE SEQUENCE billing.premium_payment_payment_id_seq;
CREATE TABLE billing.premium_payment (
    payment_id                   bigint NOT NULL DEFAULT nextval('billing.premium_payment_payment_id_seq'),
    policy_id                    bigint NOT NULL,
    installment_no               integer NOT NULL,
    due_date                     date NOT NULL,
    premium_amount               numeric(12,0) NOT NULL,
    paid_amount                  numeric(12,0) NOT NULL DEFAULT 0,
    payment_status               varchar(2) NOT NULL,
    paid_at                      timestamptz,
    payment_method               varchar(2) NOT NULL,
    bank_code                    varchar(3),
    receipt_no                   varchar(30),
    retry_count                  smallint NOT NULL DEFAULT 0,
    arrears_days                 smallint NOT NULL DEFAULT 0,
    CONSTRAINT pk_premium_payment PRIMARY KEY (payment_id, due_date)
) PARTITION BY RANGE (due_date);
ALTER SEQUENCE billing.premium_payment_payment_id_seq OWNED BY billing.premium_payment.payment_id;
COMMENT ON TABLE billing.premium_payment IS '보험료수납이력 - 계약별 회차(납입기일) 단위 수납 원장 — 수납/미납/면제/유예 (월별 RANGE 파티션, 최대 볼륨)';
COMMENT ON COLUMN billing.premium_payment.payment_id IS '수납ID';
COMMENT ON COLUMN billing.premium_payment.policy_id IS '계약ID';
COMMENT ON COLUMN billing.premium_payment.installment_no IS '납입회차';
COMMENT ON COLUMN billing.premium_payment.due_date IS '납입기일';
COMMENT ON COLUMN billing.premium_payment.premium_amount IS '청구보험료';
COMMENT ON COLUMN billing.premium_payment.paid_amount IS '수납금액';
COMMENT ON COLUMN billing.premium_payment.payment_status IS '수납상태 (01 수납완료, 02 미납, 03 부분납, 04 납입면제, 05 유예, 06 환급/취소)';
COMMENT ON COLUMN billing.premium_payment.paid_at IS '수납일시';
COMMENT ON COLUMN billing.premium_payment.payment_method IS '납입방법';
COMMENT ON COLUMN billing.premium_payment.bank_code IS '은행/카드사코드';
COMMENT ON COLUMN billing.premium_payment.receipt_no IS '영수번호';
COMMENT ON COLUMN billing.premium_payment.retry_count IS '재출금시도횟수';
COMMENT ON COLUMN billing.premium_payment.arrears_days IS '연체일수';

-- 보험료환급 : 과납/청약철회/무효 등에 따른 보험료 환급
CREATE TABLE billing.premium_refund (
    refund_id                    bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    policy_id                    bigint NOT NULL,
    payment_id                   bigint,
    refund_type                  varchar(2) NOT NULL,
    refund_amount                numeric(15,0) NOT NULL,
    requested_at                 timestamptz NOT NULL,
    paid_at                      timestamptz,
    refund_status                varchar(2) NOT NULL,
    bank_code                    varchar(3),
    account_no_masked            varchar(30),
    CONSTRAINT pk_premium_refund PRIMARY KEY (refund_id)
);
COMMENT ON TABLE billing.premium_refund IS '보험료환급 - 과납/청약철회/무효 등에 따른 보험료 환급';
COMMENT ON COLUMN billing.premium_refund.refund_id IS '환급ID';
COMMENT ON COLUMN billing.premium_refund.policy_id IS '계약ID';
COMMENT ON COLUMN billing.premium_refund.payment_id IS '원수납ID';
COMMENT ON COLUMN billing.premium_refund.refund_type IS '환급유형 (01 과납환급, 02 청약철회환급, 03 계약무효환급, 04 감액환급)';
COMMENT ON COLUMN billing.premium_refund.refund_amount IS '환급금액';
COMMENT ON COLUMN billing.premium_refund.requested_at IS '요청일시';
COMMENT ON COLUMN billing.premium_refund.paid_at IS '지급일시';
COMMENT ON COLUMN billing.premium_refund.refund_status IS '환급상태 (01 요청, 02 지급완료, 03 반려)';
COMMENT ON COLUMN billing.premium_refund.bank_code IS '은행코드';
COMMENT ON COLUMN billing.premium_refund.account_no_masked IS '계좌번호마스킹';

-- 납입최고/실효통지 : 미납 계약에 대한 납입안내·최고(독촉)·실효예고·실효통지 발송 이력
CREATE TABLE billing.lapse_notice (
    notice_id                    bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    policy_id                    bigint NOT NULL,
    notice_type                  varchar(2) NOT NULL,
    notice_date                  date NOT NULL,
    delivery_channel             varchar(2) NOT NULL,
    delivered_yn                 char(1) NOT NULL DEFAULT 'Y',
    unpaid_installments          smallint NOT NULL,
    unpaid_amount                numeric(15,0) NOT NULL,
    CONSTRAINT pk_lapse_notice PRIMARY KEY (notice_id)
);
COMMENT ON TABLE billing.lapse_notice IS '납입최고/실효통지 - 미납 계약에 대한 납입안내·최고(독촉)·실효예고·실효통지 발송 이력';
COMMENT ON COLUMN billing.lapse_notice.notice_id IS '통지ID';
COMMENT ON COLUMN billing.lapse_notice.policy_id IS '계약ID';
COMMENT ON COLUMN billing.lapse_notice.notice_type IS '통지유형 (01 납입안내, 02 납입최고(독촉), 03 실효예고, 04 실효통지)';
COMMENT ON COLUMN billing.lapse_notice.notice_date IS '통지일';
COMMENT ON COLUMN billing.lapse_notice.delivery_channel IS '발송채널 (01 우편, 02 SMS, 03 이메일, 04 알림톡)';
COMMENT ON COLUMN billing.lapse_notice.delivered_yn IS '도달여부';
COMMENT ON COLUMN billing.lapse_notice.unpaid_installments IS '미납회차수';
COMMENT ON COLUMN billing.lapse_notice.unpaid_amount IS '미납금액';

-- 온라인결제거래 : 홈페이지·앱에서 실시간으로 처리한 결제의 승인·실패 내역
CREATE TABLE billing.payment_transaction (
    payment_txn_id               bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    txn_no                       varchar(24) NOT NULL,
    customer_id                  bigint NOT NULL,
    policy_id                    bigint,
    application_id               bigint,
    payment_purpose              varchar(2) NOT NULL,
    payment_method               varchar(2) NOT NULL,
    bank_code                    varchar(3),
    account_no_masked            varchar(30),
    amount                       numeric(15,0) NOT NULL,
    txn_status                   varchar(2) NOT NULL,
    approval_no                  varchar(20),
    result_message               varchar(200),
    access_channel               varchar(2) NOT NULL,
    requested_at                 timestamptz NOT NULL,
    approved_at                  timestamptz,
    CONSTRAINT pk_payment_transaction PRIMARY KEY (payment_txn_id)
);
COMMENT ON TABLE billing.payment_transaction IS '온라인결제거래 - 홈페이지·앱에서 실시간으로 처리한 결제의 승인·실패 내역';
COMMENT ON COLUMN billing.payment_transaction.payment_txn_id IS '결제거래ID';
COMMENT ON COLUMN billing.payment_transaction.txn_no IS '결제번호';
COMMENT ON COLUMN billing.payment_transaction.customer_id IS '고객ID';
COMMENT ON COLUMN billing.payment_transaction.policy_id IS '계약ID';
COMMENT ON COLUMN billing.payment_transaction.application_id IS '청약ID';
COMMENT ON COLUMN billing.payment_transaction.payment_purpose IS '결제목적 (01 초회보험료, 02 계속보험료, 03 부활보험료, 04 약관대출상환)';
COMMENT ON COLUMN billing.payment_transaction.payment_method IS '결제수단 (01 계좌이체, 02 신용카드, 03 간편결제)';
COMMENT ON COLUMN billing.payment_transaction.bank_code IS '은행/카드사코드';
COMMENT ON COLUMN billing.payment_transaction.account_no_masked IS '계좌/카드번호마스킹';
COMMENT ON COLUMN billing.payment_transaction.amount IS '결제금액';
COMMENT ON COLUMN billing.payment_transaction.txn_status IS '거래상태 (01 승인, 02 실패, 03 취소)';
COMMENT ON COLUMN billing.payment_transaction.approval_no IS '승인번호';
COMMENT ON COLUMN billing.payment_transaction.result_message IS '결과메시지';
COMMENT ON COLUMN billing.payment_transaction.access_channel IS '접속채널 (01 PC웹, 02 모바일웹, 03 모바일앱)';
COMMENT ON COLUMN billing.payment_transaction.requested_at IS '요청일시';
COMMENT ON COLUMN billing.payment_transaction.approved_at IS '승인일시';

-- ============================== claim (보험금지급) ==============================
-- 보험금청구(사고접수) : 사망/진단/수술/입원/장해/만기/연금 등 보험금 청구 접수 및 처리상태
CREATE TABLE claim.claim (
    claim_id                     bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    claim_no                     varchar(20) NOT NULL,
    policy_id                    bigint NOT NULL,
    insured_customer_id          bigint NOT NULL,
    claimant_customer_id         bigint NOT NULL,
    claim_type                   varchar(2) NOT NULL,
    accident_date                date NOT NULL,
    accident_type                varchar(2) NOT NULL,
    diagnosis_code               varchar(10),
    hospital_name                varchar(100),
    receipt_date                 date NOT NULL,
    receipt_channel              varchar(2) NOT NULL,
    claimed_amount               numeric(15,0) NOT NULL,
    approved_amount              numeric(15,0),
    paid_amount                  numeric(15,0),
    claim_status                 varchar(2) NOT NULL,
    decision_date                date,
    adjuster_user_id             varchar(30),
    fraud_suspicion_yn           char(1) NOT NULL DEFAULT 'N',
    accident_detail              varchar(500),
    payout_bank_code             varchar(3),
    payout_account_no_masked     varchar(30),
    created_at                   timestamptz NOT NULL DEFAULT now(),
    updated_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_claim PRIMARY KEY (claim_id)
);
COMMENT ON TABLE claim.claim IS '보험금청구(사고접수) - 사망/진단/수술/입원/장해/만기/연금 등 보험금 청구 접수 및 처리상태';
COMMENT ON COLUMN claim.claim.claim_id IS '청구ID';
COMMENT ON COLUMN claim.claim.claim_no IS '청구번호';
COMMENT ON COLUMN claim.claim.policy_id IS '계약ID';
COMMENT ON COLUMN claim.claim.insured_customer_id IS '피보험자고객ID';
COMMENT ON COLUMN claim.claim.claimant_customer_id IS '청구인고객ID';
COMMENT ON COLUMN claim.claim.claim_type IS '청구유형 (01 사망, 02 진단, 03 수술, 04 입원, 05 장해, 06 만기, 07 생존/축하금, 08 연금, 09 실손의료, 10 납입면제)';
COMMENT ON COLUMN claim.claim.accident_date IS '사고/진단일';
COMMENT ON COLUMN claim.claim.accident_type IS '사고유형 (01 질병, 02 상해(재해), 03 교통사고, 04 만기/생존)';
COMMENT ON COLUMN claim.claim.diagnosis_code IS '진단코드(KCD)';
COMMENT ON COLUMN claim.claim.hospital_name IS '병원명';
COMMENT ON COLUMN claim.claim.receipt_date IS '접수일';
COMMENT ON COLUMN claim.claim.receipt_channel IS '접수채널 (01 모바일앱, 02 콜센터, 03 방문, 04 팩스/우편, 05 설계사, 06 홈페이지)';
COMMENT ON COLUMN claim.claim.claimed_amount IS '청구금액';
COMMENT ON COLUMN claim.claim.approved_amount IS '승인금액';
COMMENT ON COLUMN claim.claim.paid_amount IS '지급금액';
COMMENT ON COLUMN claim.claim.claim_status IS '청구상태 (01 접수, 02 심사중, 03 조사중, 04 지급결정, 05 지급완료, 06 부지급, 07 일부지급, 08 취하)';
COMMENT ON COLUMN claim.claim.decision_date IS '결정일';
COMMENT ON COLUMN claim.claim.adjuster_user_id IS '보상담당자ID';
COMMENT ON COLUMN claim.claim.fraud_suspicion_yn IS '사기의심여부';
COMMENT ON COLUMN claim.claim.accident_detail IS '사고내용 (청구인이 적은 사고·진단 경위)';
COMMENT ON COLUMN claim.claim.payout_bank_code IS '수령은행코드';
COMMENT ON COLUMN claim.claim.payout_account_no_masked IS '수령계좌번호마스킹';
COMMENT ON COLUMN claim.claim.created_at IS '생성일시';
COMMENT ON COLUMN claim.claim.updated_at IS '수정일시';

-- 청구담보 : 청구 건의 담보별 청구/사정/승인 금액 및 면부책 판단
CREATE TABLE claim.claim_coverage (
    claim_coverage_id            bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    claim_id                     bigint NOT NULL,
    policy_coverage_id           bigint NOT NULL,
    coverage_id                  integer NOT NULL,
    medical_expense              numeric(15,0),
    claimed_amount               numeric(15,0) NOT NULL,
    assessed_amount              numeric(15,0),
    approved_amount              numeric(15,0),
    assessment_result            varchar(2),
    rejection_reason_code        varchar(2),
    CONSTRAINT pk_claim_coverage PRIMARY KEY (claim_coverage_id)
);
COMMENT ON TABLE claim.claim_coverage IS '청구담보 - 청구 건의 담보별 청구/사정/승인 금액 및 면부책 판단';
COMMENT ON COLUMN claim.claim_coverage.claim_coverage_id IS '청구담보ID';
COMMENT ON COLUMN claim.claim_coverage.claim_id IS '청구ID';
COMMENT ON COLUMN claim.claim_coverage.policy_coverage_id IS '계약담보ID';
COMMENT ON COLUMN claim.claim_coverage.coverage_id IS '담보ID';
COMMENT ON COLUMN claim.claim_coverage.medical_expense IS '본인부담의료비 (실손 담보만. 영수증에서 고객이 실제로 낸 금액. 자기부담금을 빼면 청구금액이 된다)';
COMMENT ON COLUMN claim.claim_coverage.claimed_amount IS '청구금액';
COMMENT ON COLUMN claim.claim_coverage.assessed_amount IS '사정금액';
COMMENT ON COLUMN claim.claim_coverage.approved_amount IS '승인금액';
COMMENT ON COLUMN claim.claim_coverage.assessment_result IS '사정결과 (01 지급, 02 일부지급, 03 부지급, 04 면책)';
COMMENT ON COLUMN claim.claim_coverage.rejection_reason_code IS '부지급사유 (01 면책기간, 02 고지의무위반, 03 보장범위외, 04 서류미비, 05 중복청구)';

-- 청구서류 : 청구서/진단서/영수증/사망진단서 등 접수 서류 메타데이터
CREATE TABLE claim.claim_document (
    document_id                  bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    claim_id                     bigint NOT NULL,
    document_type                varchar(2) NOT NULL,
    file_name                    varchar(200) NOT NULL,
    file_size_bytes              integer,
    storage_path                 varchar(300),
    received_at                  timestamptz NOT NULL,
    verified_yn                  char(1) NOT NULL DEFAULT 'N',
    verified_by                  varchar(30),
    CONSTRAINT pk_claim_document PRIMARY KEY (document_id)
);
COMMENT ON TABLE claim.claim_document IS '청구서류 - 청구서/진단서/영수증/사망진단서 등 접수 서류 메타데이터';
COMMENT ON COLUMN claim.claim_document.document_id IS '서류ID';
COMMENT ON COLUMN claim.claim_document.claim_id IS '청구ID';
COMMENT ON COLUMN claim.claim_document.document_type IS '서류유형 (01 청구서, 02 진단서, 03 진료비영수증, 04 입퇴원확인서, 05 수술확인서, 06 사망진단서, 07 가족관계증명서, 08 신분증, 09 통장사본, 10 기타)';
COMMENT ON COLUMN claim.claim_document.file_name IS '파일명';
COMMENT ON COLUMN claim.claim_document.file_size_bytes IS '파일크기(byte)';
COMMENT ON COLUMN claim.claim_document.storage_path IS '저장경로';
COMMENT ON COLUMN claim.claim_document.received_at IS '접수일시';
COMMENT ON COLUMN claim.claim_document.verified_yn IS '검증여부';
COMMENT ON COLUMN claim.claim_document.verified_by IS '검증자';

-- 보험금심사 : 자동/심사자/의료자문/손해사정 단계별 심사 결과
CREATE TABLE claim.claim_assessment (
    assessment_id                bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    claim_id                     bigint NOT NULL,
    assessment_seq               smallint NOT NULL DEFAULT 1,
    assessment_type              varchar(2) NOT NULL,
    assessor_user_id             varchar(30),
    assessment_result            varchar(2) NOT NULL,
    approved_amount              numeric(15,0),
    medical_advice_yn            char(1) NOT NULL DEFAULT 'N',
    assessed_at                  timestamptz NOT NULL,
    comments                     varchar(1000),
    CONSTRAINT pk_claim_assessment PRIMARY KEY (assessment_id)
);
COMMENT ON TABLE claim.claim_assessment IS '보험금심사 - 자동/심사자/의료자문/손해사정 단계별 심사 결과';
COMMENT ON COLUMN claim.claim_assessment.assessment_id IS '심사ID';
COMMENT ON COLUMN claim.claim_assessment.claim_id IS '청구ID';
COMMENT ON COLUMN claim.claim_assessment.assessment_seq IS '심사차수';
COMMENT ON COLUMN claim.claim_assessment.assessment_type IS '심사유형 (01 자동심사, 02 심사자심사, 03 의료자문, 04 손해사정)';
COMMENT ON COLUMN claim.claim_assessment.assessor_user_id IS '심사자ID';
COMMENT ON COLUMN claim.claim_assessment.assessment_result IS '심사결과 (01 지급, 02 일부지급, 03 부지급, 04 추가조사, 05 보류)';
COMMENT ON COLUMN claim.claim_assessment.approved_amount IS '승인금액';
COMMENT ON COLUMN claim.claim_assessment.medical_advice_yn IS '의료자문여부';
COMMENT ON COLUMN claim.claim_assessment.assessed_at IS '심사일시';
COMMENT ON COLUMN claim.claim_assessment.comments IS '심사의견';

-- 사고조사 : 현장/의료기록/특별(SIU) 조사 결과
CREATE TABLE claim.claim_investigation (
    investigation_id             bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    claim_id                     bigint NOT NULL,
    investigator_user_id         varchar(30),
    investigation_type           varchar(2) NOT NULL,
    start_date                   date NOT NULL,
    end_date                     date,
    result_code                  varchar(2),
    result_summary               varchar(2000),
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_claim_investigation PRIMARY KEY (investigation_id)
);
COMMENT ON TABLE claim.claim_investigation IS '사고조사 - 현장/의료기록/특별(SIU) 조사 결과';
COMMENT ON COLUMN claim.claim_investigation.investigation_id IS '조사ID';
COMMENT ON COLUMN claim.claim_investigation.claim_id IS '청구ID';
COMMENT ON COLUMN claim.claim_investigation.investigator_user_id IS '조사자ID';
COMMENT ON COLUMN claim.claim_investigation.investigation_type IS '조사유형 (01 현장조사, 02 의료기록조사, 03 특별조사(SIU), 04 외부위탁조사)';
COMMENT ON COLUMN claim.claim_investigation.start_date IS '조사시작일';
COMMENT ON COLUMN claim.claim_investigation.end_date IS '조사종료일';
COMMENT ON COLUMN claim.claim_investigation.result_code IS '조사결과 (01 이상없음, 02 고지의무위반, 03 보험사기의심, 04 사고경위불일치, 05 진행중)';
COMMENT ON COLUMN claim.claim_investigation.result_summary IS '조사결과요약';
COMMENT ON COLUMN claim.claim_investigation.created_at IS '생성일시';

-- 보험금지급이력 : 보험금/가지급금/지연이자/환수 지급 트랜잭션 (월별 RANGE 파티션)
CREATE SEQUENCE claim.claim_payment_payment_id_seq;
CREATE TABLE claim.claim_payment (
    payment_id                   bigint NOT NULL DEFAULT nextval('claim.claim_payment_payment_id_seq'),
    claim_id                     bigint NOT NULL,
    policy_id                    bigint NOT NULL,
    paid_at                      timestamptz NOT NULL,
    payment_seq                  smallint NOT NULL DEFAULT 1,
    payment_type                 varchar(2) NOT NULL,
    amount                       numeric(15,0) NOT NULL,
    withholding_tax              numeric(15,0) NOT NULL DEFAULT 0,
    net_amount                   numeric(15,0) NOT NULL,
    payee_customer_id            bigint NOT NULL,
    bank_code                    varchar(3),
    account_no_masked            varchar(30),
    payment_status               varchar(2) NOT NULL,
    CONSTRAINT pk_claim_payment PRIMARY KEY (payment_id, paid_at)
) PARTITION BY RANGE (paid_at);
ALTER SEQUENCE claim.claim_payment_payment_id_seq OWNED BY claim.claim_payment.payment_id;
COMMENT ON TABLE claim.claim_payment IS '보험금지급이력 - 보험금/가지급금/지연이자/환수 지급 트랜잭션 (월별 RANGE 파티션)';
COMMENT ON COLUMN claim.claim_payment.payment_id IS '지급ID';
COMMENT ON COLUMN claim.claim_payment.claim_id IS '청구ID';
COMMENT ON COLUMN claim.claim_payment.policy_id IS '계약ID';
COMMENT ON COLUMN claim.claim_payment.paid_at IS '지급일시';
COMMENT ON COLUMN claim.claim_payment.payment_seq IS '지급차수';
COMMENT ON COLUMN claim.claim_payment.payment_type IS '지급유형 (01 보험금, 02 가지급금, 03 지연이자, 04 추가지급, 05 환수(음수))';
COMMENT ON COLUMN claim.claim_payment.amount IS '지급금액';
COMMENT ON COLUMN claim.claim_payment.withholding_tax IS '원천징수세액';
COMMENT ON COLUMN claim.claim_payment.net_amount IS '실지급액';
COMMENT ON COLUMN claim.claim_payment.payee_customer_id IS '수령인고객ID';
COMMENT ON COLUMN claim.claim_payment.bank_code IS '은행코드';
COMMENT ON COLUMN claim.claim_payment.account_no_masked IS '계좌번호마스킹';
COMMENT ON COLUMN claim.claim_payment.payment_status IS '지급상태 (01 지급완료, 02 지급실패, 03 반환)';

-- ============================== commission (수수료) ==============================
-- 수수료율 : 상품·채널·수수료유형·경과년도별 모집수수료율
CREATE TABLE commission.commission_rate (
    rate_id                      integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    product_id                   integer NOT NULL,
    channel_type                 varchar(2) NOT NULL,
    commission_type              varchar(2) NOT NULL,
    policy_year                  smallint NOT NULL,
    rate                         numeric(7,4) NOT NULL,
    effective_from               date NOT NULL,
    effective_to                 date,
    CONSTRAINT pk_commission_rate PRIMARY KEY (rate_id)
);
COMMENT ON TABLE commission.commission_rate IS '수수료율 - 상품·채널·수수료유형·경과년도별 모집수수료율';
COMMENT ON COLUMN commission.commission_rate.rate_id IS '수수료율ID';
COMMENT ON COLUMN commission.commission_rate.product_id IS '상품ID';
COMMENT ON COLUMN commission.commission_rate.channel_type IS '채널유형';
COMMENT ON COLUMN commission.commission_rate.commission_type IS '수수료유형 (01 초년도(신계약)수수료, 02 계속(유지)수수료, 03 유지율보너스, 04 환수)';
COMMENT ON COLUMN commission.commission_rate.policy_year IS '경과년도';
COMMENT ON COLUMN commission.commission_rate.rate IS '수수료율(%) (월납보험료 대비 %)';
COMMENT ON COLUMN commission.commission_rate.effective_from IS '적용시작일';
COMMENT ON COLUMN commission.commission_rate.effective_to IS '적용종료일';

-- 수수료원장 : 모집인·계약·정산월별 수수료 계산/확정/지급/환수 원장 (월별 RANGE 파티션)
CREATE SEQUENCE commission.commission_ledger_ledger_id_seq;
CREATE TABLE commission.commission_ledger (
    ledger_id                    bigint NOT NULL DEFAULT nextval('commission.commission_ledger_ledger_id_seq'),
    agent_id                     integer NOT NULL,
    org_id                       integer NOT NULL,
    policy_id                    bigint NOT NULL,
    settlement_month             date NOT NULL,
    commission_type              varchar(2) NOT NULL,
    base_premium                 numeric(15,0) NOT NULL,
    rate                         numeric(7,4) NOT NULL,
    commission_amount            numeric(15,0) NOT NULL,
    clawback_amount              numeric(15,0) NOT NULL DEFAULT 0,
    tax_amount                   numeric(15,0) NOT NULL DEFAULT 0,
    net_amount                   numeric(15,0) NOT NULL,
    payment_status               varchar(2) NOT NULL,
    paid_at                      timestamptz,
    CONSTRAINT pk_commission_ledger PRIMARY KEY (ledger_id, settlement_month)
) PARTITION BY RANGE (settlement_month);
ALTER SEQUENCE commission.commission_ledger_ledger_id_seq OWNED BY commission.commission_ledger.ledger_id;
COMMENT ON TABLE commission.commission_ledger IS '수수료원장 - 모집인·계약·정산월별 수수료 계산/확정/지급/환수 원장 (월별 RANGE 파티션)';
COMMENT ON COLUMN commission.commission_ledger.ledger_id IS '원장ID';
COMMENT ON COLUMN commission.commission_ledger.agent_id IS '모집인ID';
COMMENT ON COLUMN commission.commission_ledger.org_id IS '조직ID';
COMMENT ON COLUMN commission.commission_ledger.policy_id IS '계약ID';
COMMENT ON COLUMN commission.commission_ledger.settlement_month IS '정산월 (해당 월 1일)';
COMMENT ON COLUMN commission.commission_ledger.commission_type IS '수수료유형';
COMMENT ON COLUMN commission.commission_ledger.base_premium IS '기준보험료';
COMMENT ON COLUMN commission.commission_ledger.rate IS '적용요율(%)';
COMMENT ON COLUMN commission.commission_ledger.commission_amount IS '수수료금액';
COMMENT ON COLUMN commission.commission_ledger.clawback_amount IS '환수금액';
COMMENT ON COLUMN commission.commission_ledger.tax_amount IS '원천세액';
COMMENT ON COLUMN commission.commission_ledger.net_amount IS '실지급액';
COMMENT ON COLUMN commission.commission_ledger.payment_status IS '지급상태 (01 계산, 02 확정, 03 지급완료, 04 보류)';
COMMENT ON COLUMN commission.commission_ledger.paid_at IS '지급일시';

-- ============================== reinsurance (재보험) ==============================
-- 재보험사 : 출재 대상 재보험사 마스터
CREATE TABLE reinsurance.reinsurer (
    reinsurer_id                 integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    reinsurer_code               varchar(10) NOT NULL,
    reinsurer_name               varchar(100) NOT NULL,
    country_code                 char(2) NOT NULL,
    credit_rating                varchar(5),
    reinsurer_status             varchar(2) NOT NULL DEFAULT '01',
    CONSTRAINT pk_reinsurer PRIMARY KEY (reinsurer_id)
);
COMMENT ON TABLE reinsurance.reinsurer IS '재보험사 - 출재 대상 재보험사 마스터';
COMMENT ON COLUMN reinsurance.reinsurer.reinsurer_id IS '재보험사ID';
COMMENT ON COLUMN reinsurance.reinsurer.reinsurer_code IS '재보험사코드';
COMMENT ON COLUMN reinsurance.reinsurer.reinsurer_name IS '재보험사명';
COMMENT ON COLUMN reinsurance.reinsurer.country_code IS '국가코드';
COMMENT ON COLUMN reinsurance.reinsurer.credit_rating IS '신용등급';
COMMENT ON COLUMN reinsurance.reinsurer.reinsurer_status IS '상태 (01 거래중, 02 거래중지)';

-- 재보험특약(출재계약) : 비례(QS/Surplus)·비비례(XoL)·임의재보험 특약 조건
CREATE TABLE reinsurance.treaty (
    treaty_id                    integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    treaty_code                  varchar(20) NOT NULL,
    reinsurer_id                 integer NOT NULL,
    treaty_name                  varchar(200) NOT NULL,
    treaty_type                  varchar(2) NOT NULL,
    covered_benefit_type         varchar(2) NOT NULL,
    retention_amount             numeric(15,0) NOT NULL,
    cession_rate                 numeric(6,4),
    treaty_limit                 numeric(18,0),
    effective_from               date NOT NULL,
    effective_to                 date,
    treaty_status                varchar(2) NOT NULL DEFAULT '01',
    CONSTRAINT pk_treaty PRIMARY KEY (treaty_id)
);
COMMENT ON TABLE reinsurance.treaty IS '재보험특약(출재계약) - 비례(QS/Surplus)·비비례(XoL)·임의재보험 특약 조건';
COMMENT ON COLUMN reinsurance.treaty.treaty_id IS '재보험특약ID';
COMMENT ON COLUMN reinsurance.treaty.treaty_code IS '특약코드';
COMMENT ON COLUMN reinsurance.treaty.reinsurer_id IS '재보험사ID';
COMMENT ON COLUMN reinsurance.treaty.treaty_name IS '특약명';
COMMENT ON COLUMN reinsurance.treaty.treaty_type IS '특약유형 (01 비례-Quota Share, 02 비례-Surplus, 03 비비례-XoL, 04 임의재보험(Facultative))';
COMMENT ON COLUMN reinsurance.treaty.covered_benefit_type IS '대상급부유형';
COMMENT ON COLUMN reinsurance.treaty.retention_amount IS '보유한도액';
COMMENT ON COLUMN reinsurance.treaty.cession_rate IS '출재비율 (비례특약의 출재 비율)';
COMMENT ON COLUMN reinsurance.treaty.treaty_limit IS '특약한도액';
COMMENT ON COLUMN reinsurance.treaty.effective_from IS '적용시작일';
COMMENT ON COLUMN reinsurance.treaty.effective_to IS '적용종료일';
COMMENT ON COLUMN reinsurance.treaty.treaty_status IS '특약상태 (01 유효, 02 만료)';

-- 출재 : 보유한도 초과 계약담보의 재보험 출재 내역
CREATE TABLE reinsurance.cession (
    cession_id                   bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    policy_coverage_id           bigint NOT NULL,
    policy_id                    bigint NOT NULL,
    treaty_id                    integer NOT NULL,
    cession_date                 date NOT NULL,
    ceded_sum_assured            numeric(15,0) NOT NULL,
    cession_rate                 numeric(6,4) NOT NULL,
    cession_status               varchar(2) NOT NULL DEFAULT '01',
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_cession PRIMARY KEY (cession_id)
);
COMMENT ON TABLE reinsurance.cession IS '출재 - 보유한도 초과 계약담보의 재보험 출재 내역';
COMMENT ON COLUMN reinsurance.cession.cession_id IS '출재ID';
COMMENT ON COLUMN reinsurance.cession.policy_coverage_id IS '계약담보ID';
COMMENT ON COLUMN reinsurance.cession.policy_id IS '계약ID';
COMMENT ON COLUMN reinsurance.cession.treaty_id IS '재보험특약ID';
COMMENT ON COLUMN reinsurance.cession.cession_date IS '출재일';
COMMENT ON COLUMN reinsurance.cession.ceded_sum_assured IS '출재가입금액';
COMMENT ON COLUMN reinsurance.cession.cession_rate IS '출재비율';
COMMENT ON COLUMN reinsurance.cession.cession_status IS '출재상태 (01 유효, 02 종료)';
COMMENT ON COLUMN reinsurance.cession.created_at IS '생성일시';

-- 출재보험료정산 : 출재건별 분기 정산(출재보험료, 출재수수료, 재보험금 회수) (월별 RANGE 파티션)
CREATE SEQUENCE reinsurance.cession_premium_cession_premium_id_seq;
CREATE TABLE reinsurance.cession_premium (
    cession_premium_id           bigint NOT NULL DEFAULT nextval('reinsurance.cession_premium_cession_premium_id_seq'),
    cession_id                   bigint NOT NULL,
    treaty_id                    integer NOT NULL,
    policy_id                    bigint NOT NULL,
    settlement_month             date NOT NULL,
    ceded_premium                numeric(15,0) NOT NULL,
    ri_commission                numeric(15,0) NOT NULL DEFAULT 0,
    recovered_claim              numeric(15,0) NOT NULL DEFAULT 0,
    settlement_status            varchar(2) NOT NULL,
    CONSTRAINT pk_cession_premium PRIMARY KEY (cession_premium_id, settlement_month)
) PARTITION BY RANGE (settlement_month);
ALTER SEQUENCE reinsurance.cession_premium_cession_premium_id_seq OWNED BY reinsurance.cession_premium.cession_premium_id;
COMMENT ON TABLE reinsurance.cession_premium IS '출재보험료정산 - 출재건별 분기 정산(출재보험료, 출재수수료, 재보험금 회수) (월별 RANGE 파티션)';
COMMENT ON COLUMN reinsurance.cession_premium.cession_premium_id IS '정산ID';
COMMENT ON COLUMN reinsurance.cession_premium.cession_id IS '출재ID';
COMMENT ON COLUMN reinsurance.cession_premium.treaty_id IS '재보험특약ID';
COMMENT ON COLUMN reinsurance.cession_premium.policy_id IS '계약ID';
COMMENT ON COLUMN reinsurance.cession_premium.settlement_month IS '정산월';
COMMENT ON COLUMN reinsurance.cession_premium.ceded_premium IS '출재보험료';
COMMENT ON COLUMN reinsurance.cession_premium.ri_commission IS '출재수수료';
COMMENT ON COLUMN reinsurance.cession_premium.recovered_claim IS '재보험금회수액';
COMMENT ON COLUMN reinsurance.cession_premium.settlement_status IS '정산상태 (01 산출, 02 확정, 03 정산완료)';

-- ============================== accounting (회계/계리) ==============================
-- 계정과목 : 총계정원장 계정과목 및 IFRS17 분류
CREATE TABLE accounting.gl_account (
    account_code                 varchar(10) NOT NULL,
    account_name                 varchar(100) NOT NULL,
    account_type                 varchar(2) NOT NULL,
    parent_account_code          varchar(10),
    ifrs17_category              varchar(30),
    use_yn                       char(1) NOT NULL DEFAULT 'Y',
    CONSTRAINT pk_gl_account PRIMARY KEY (account_code)
);
COMMENT ON TABLE accounting.gl_account IS '계정과목 - 총계정원장 계정과목 및 IFRS17 분류';
COMMENT ON COLUMN accounting.gl_account.account_code IS '계정코드';
COMMENT ON COLUMN accounting.gl_account.account_name IS '계정과목명';
COMMENT ON COLUMN accounting.gl_account.account_type IS '계정유형 (01 자산, 02 부채, 03 자본, 04 수익, 05 비용)';
COMMENT ON COLUMN accounting.gl_account.parent_account_code IS '상위계정코드';
COMMENT ON COLUMN accounting.gl_account.ifrs17_category IS 'IFRS17분류 (보험수익, 보험서비스비용, 보험금융손익, 보험계약부채 등)';
COMMENT ON COLUMN accounting.gl_account.use_yn IS '사용여부';

-- IFRS17계약그룹 : 상품·발행연도(코호트)·수익성 구분별 보험계약 집합 및 측정모형
CREATE TABLE accounting.ifrs17_contract_group (
    group_id                     integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    group_code                   varchar(30) NOT NULL,
    product_id                   integer NOT NULL,
    cohort_year                  smallint NOT NULL,
    profitability_bucket         varchar(2) NOT NULL,
    measurement_model            varchar(3) NOT NULL,
    portfolio_code               varchar(20) NOT NULL,
    CONSTRAINT pk_ifrs17_contract_group PRIMARY KEY (group_id)
);
COMMENT ON TABLE accounting.ifrs17_contract_group IS 'IFRS17계약그룹 - 상품·발행연도(코호트)·수익성 구분별 보험계약 집합 및 측정모형';
COMMENT ON COLUMN accounting.ifrs17_contract_group.group_id IS '계약그룹ID';
COMMENT ON COLUMN accounting.ifrs17_contract_group.group_code IS '계약그룹코드';
COMMENT ON COLUMN accounting.ifrs17_contract_group.product_id IS '상품ID';
COMMENT ON COLUMN accounting.ifrs17_contract_group.cohort_year IS '코호트(발행연도)';
COMMENT ON COLUMN accounting.ifrs17_contract_group.profitability_bucket IS '수익성구분 (01 수익성계약, 02 손실부담계약, 03 기타(손실전환가능))';
COMMENT ON COLUMN accounting.ifrs17_contract_group.measurement_model IS '측정모형 (GMM 일반모형, PAA 보험료배분접근법, VFA 변동수수료접근법)';
COMMENT ON COLUMN accounting.ifrs17_contract_group.portfolio_code IS '포트폴리오코드';

-- 회계분개 : 수납/지급/수수료/재보험/계리 소스별 분개 라인 (월별 RANGE 파티션)
CREATE SEQUENCE accounting.journal_entry_journal_id_seq;
CREATE TABLE accounting.journal_entry (
    journal_id                   bigint NOT NULL DEFAULT nextval('accounting.journal_entry_journal_id_seq'),
    entry_date                   date NOT NULL,
    journal_no                   varchar(20) NOT NULL,
    line_no                      smallint NOT NULL,
    account_code                 varchar(10) NOT NULL,
    debit_amount                 numeric(18,0) NOT NULL DEFAULT 0,
    credit_amount                numeric(18,0) NOT NULL DEFAULT 0,
    source_system                varchar(20) NOT NULL,
    source_ref_type              varchar(20),
    source_ref_id                bigint,
    policy_id                    bigint,
    cost_center_org_id           integer,
    description                  varchar(200),
    posted_yn                    char(1) NOT NULL DEFAULT 'Y',
    posted_at                    timestamptz,
    CONSTRAINT pk_journal_entry PRIMARY KEY (journal_id, entry_date)
) PARTITION BY RANGE (entry_date);
ALTER SEQUENCE accounting.journal_entry_journal_id_seq OWNED BY accounting.journal_entry.journal_id;
COMMENT ON TABLE accounting.journal_entry IS '회계분개 - 수납/지급/수수료/재보험/계리 소스별 분개 라인 (월별 RANGE 파티션)';
COMMENT ON COLUMN accounting.journal_entry.journal_id IS '분개ID';
COMMENT ON COLUMN accounting.journal_entry.entry_date IS '회계일자';
COMMENT ON COLUMN accounting.journal_entry.journal_no IS '전표번호';
COMMENT ON COLUMN accounting.journal_entry.line_no IS '라인번호';
COMMENT ON COLUMN accounting.journal_entry.account_code IS '계정코드';
COMMENT ON COLUMN accounting.journal_entry.debit_amount IS '차변금액';
COMMENT ON COLUMN accounting.journal_entry.credit_amount IS '대변금액';
COMMENT ON COLUMN accounting.journal_entry.source_system IS '소스시스템 (BILLING, CLAIM, COMMISSION, REINSURANCE, ACTUARIAL, LOAN, GL)';
COMMENT ON COLUMN accounting.journal_entry.source_ref_type IS '원천참조유형';
COMMENT ON COLUMN accounting.journal_entry.source_ref_id IS '원천참조ID';
COMMENT ON COLUMN accounting.journal_entry.policy_id IS '계약ID';
COMMENT ON COLUMN accounting.journal_entry.cost_center_org_id IS '원가중심조직ID';
COMMENT ON COLUMN accounting.journal_entry.description IS '적요';
COMMENT ON COLUMN accounting.journal_entry.posted_yn IS '전기여부';
COMMENT ON COLUMN accounting.journal_entry.posted_at IS '전기일시';

-- 책임준비금스냅샷 : 계약별 월말 보험료적립금/미경과보험료/지급준비금/해약환급금 및 IFRS17 BEL·RA·CSM (월별 RANGE 파티션)
CREATE SEQUENCE accounting.reserve_snapshot_snapshot_id_seq;
CREATE TABLE accounting.reserve_snapshot (
    snapshot_id                  bigint NOT NULL DEFAULT nextval('accounting.reserve_snapshot_snapshot_id_seq'),
    snapshot_date                date NOT NULL,
    policy_id                    bigint NOT NULL,
    product_id                   integer NOT NULL,
    ifrs17_group_id              integer,
    policy_year                  smallint NOT NULL,
    premium_reserve              numeric(15,0) NOT NULL,
    unearned_premium_reserve     numeric(15,0) NOT NULL DEFAULT 0,
    claim_reserve                numeric(15,0) NOT NULL DEFAULT 0,
    surrender_value              numeric(15,0) NOT NULL,
    best_estimate_liability      numeric(15,0) NOT NULL,
    risk_adjustment              numeric(15,0) NOT NULL,
    contractual_service_margin   numeric(15,0) NOT NULL,
    CONSTRAINT pk_reserve_snapshot PRIMARY KEY (snapshot_id, snapshot_date)
) PARTITION BY RANGE (snapshot_date);
ALTER SEQUENCE accounting.reserve_snapshot_snapshot_id_seq OWNED BY accounting.reserve_snapshot.snapshot_id;
COMMENT ON TABLE accounting.reserve_snapshot IS '책임준비금스냅샷 - 계약별 월말 보험료적립금/미경과보험료/지급준비금/해약환급금 및 IFRS17 BEL·RA·CSM (월별 RANGE 파티션)';
COMMENT ON COLUMN accounting.reserve_snapshot.snapshot_id IS '스냅샷ID';
COMMENT ON COLUMN accounting.reserve_snapshot.snapshot_date IS '기준일(월말)';
COMMENT ON COLUMN accounting.reserve_snapshot.policy_id IS '계약ID';
COMMENT ON COLUMN accounting.reserve_snapshot.product_id IS '상품ID';
COMMENT ON COLUMN accounting.reserve_snapshot.ifrs17_group_id IS 'IFRS17계약그룹ID';
COMMENT ON COLUMN accounting.reserve_snapshot.policy_year IS '경과년도';
COMMENT ON COLUMN accounting.reserve_snapshot.premium_reserve IS '보험료적립금';
COMMENT ON COLUMN accounting.reserve_snapshot.unearned_premium_reserve IS '미경과보험료적립금';
COMMENT ON COLUMN accounting.reserve_snapshot.claim_reserve IS '지급준비금';
COMMENT ON COLUMN accounting.reserve_snapshot.surrender_value IS '해약환급금';
COMMENT ON COLUMN accounting.reserve_snapshot.best_estimate_liability IS '최선추정부채(BEL)';
COMMENT ON COLUMN accounting.reserve_snapshot.risk_adjustment IS '위험조정(RA)';
COMMENT ON COLUMN accounting.reserve_snapshot.contractual_service_margin IS '보험계약마진(CSM)';

-- ============================== service (고객서비스) ==============================
-- 고객상담이력 : 콜센터/챗봇/앱/방문 상담 이력 (월별 RANGE + 고객ID HASH 2단계 파티션)
CREATE SEQUENCE service.contact_history_contact_id_seq;
CREATE TABLE service.contact_history (
    contact_id                   bigint NOT NULL DEFAULT nextval('service.contact_history_contact_id_seq'),
    customer_id                  bigint NOT NULL,
    policy_id                    bigint,
    contact_at                   timestamptz NOT NULL,
    channel_code                 varchar(2) NOT NULL,
    contact_category             varchar(2) NOT NULL,
    contact_summary              varchar(500),
    handled_by                   varchar(30),
    handle_duration_sec          integer,
    satisfaction_score           smallint,
    follow_up_required_yn        char(1) NOT NULL DEFAULT 'N',
    CONSTRAINT pk_contact_history PRIMARY KEY (contact_id, contact_at, customer_id)
) PARTITION BY RANGE (contact_at);
ALTER SEQUENCE service.contact_history_contact_id_seq OWNED BY service.contact_history.contact_id;
COMMENT ON TABLE service.contact_history IS '고객상담이력 - 콜센터/챗봇/앱/방문 상담 이력 (월별 RANGE + 고객ID HASH 2단계 파티션)';
COMMENT ON COLUMN service.contact_history.contact_id IS '상담ID';
COMMENT ON COLUMN service.contact_history.customer_id IS '고객ID';
COMMENT ON COLUMN service.contact_history.policy_id IS '계약ID';
COMMENT ON COLUMN service.contact_history.contact_at IS '상담일시';
COMMENT ON COLUMN service.contact_history.channel_code IS '상담채널 (01 콜센터인바운드, 02 콜센터아웃바운드, 03 챗봇, 04 채팅상담, 05 방문(고객플라자), 06 모바일앱, 07 이메일, 08 설계사, 09 홈페이지(1:1문의))';
COMMENT ON COLUMN service.contact_history.contact_category IS '상담유형 (01 계약조회, 02 보험료납입/이체, 03 보험금청구, 04 계약변경, 05 해지/환급금, 06 대출, 07 상품문의, 08 불만/민원, 09 주소/연락처변경, 10 증명서발급)';
COMMENT ON COLUMN service.contact_history.contact_summary IS '상담요약';
COMMENT ON COLUMN service.contact_history.handled_by IS '상담원ID';
COMMENT ON COLUMN service.contact_history.handle_duration_sec IS '처리시간(초)';
COMMENT ON COLUMN service.contact_history.satisfaction_score IS '만족도(1~5)';
COMMENT ON COLUMN service.contact_history.follow_up_required_yn IS '후속조치필요여부';

-- 민원 : 자체/금감원/소비자원 접수 민원 및 처리 결과
CREATE TABLE service.complaint (
    complaint_id                 bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    complaint_no                 varchar(20) NOT NULL,
    customer_id                  bigint NOT NULL,
    policy_id                    bigint,
    claim_id                     bigint,
    complaint_type               varchar(2) NOT NULL,
    receipt_channel              varchar(2) NOT NULL,
    received_at                  timestamptz NOT NULL,
    due_date                     date NOT NULL,
    completed_at                 timestamptz,
    complaint_status             varchar(2) NOT NULL,
    severity                     varchar(2) NOT NULL,
    handler_user_id              varchar(30),
    resolution_summary           varchar(2000),
    created_at                   timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT pk_complaint PRIMARY KEY (complaint_id)
);
COMMENT ON TABLE service.complaint IS '민원 - 자체/금감원/소비자원 접수 민원 및 처리 결과';
COMMENT ON COLUMN service.complaint.complaint_id IS '민원ID';
COMMENT ON COLUMN service.complaint.complaint_no IS '민원번호';
COMMENT ON COLUMN service.complaint.customer_id IS '고객ID';
COMMENT ON COLUMN service.complaint.policy_id IS '계약ID';
COMMENT ON COLUMN service.complaint.claim_id IS '청구ID';
COMMENT ON COLUMN service.complaint.complaint_type IS '민원유형 (01 불완전판매, 02 보험금지급지연/부지급, 03 계약변경처리, 04 보험료이체오류, 05 상담불친절, 06 개인정보)';
COMMENT ON COLUMN service.complaint.receipt_channel IS '접수경로 (01 당사접수, 02 금융감독원, 03 소비자원, 04 온라인)';
COMMENT ON COLUMN service.complaint.received_at IS '접수일시';
COMMENT ON COLUMN service.complaint.due_date IS '처리기한';
COMMENT ON COLUMN service.complaint.completed_at IS '처리완료일시';
COMMENT ON COLUMN service.complaint.complaint_status IS '처리상태 (01 접수, 02 처리중, 03 완료, 04 이관)';
COMMENT ON COLUMN service.complaint.severity IS '중요도 (01 일반, 02 중요, 03 긴급)';
COMMENT ON COLUMN service.complaint.handler_user_id IS '처리담당자ID';
COMMENT ON COLUMN service.complaint.resolution_summary IS '처리결과요약';
COMMENT ON COLUMN service.complaint.created_at IS '생성일시';

-- ============================== audit (감사/보안) ==============================
-- 감사로그 : 업무시스템 데이터 변경/조회 감사 로그, 변경 전후 JSONB (월별 RANGE 파티션)
CREATE SEQUENCE audit.audit_log_audit_id_seq;
CREATE TABLE audit.audit_log (
    audit_id                     bigint NOT NULL DEFAULT nextval('audit.audit_log_audit_id_seq'),
    logged_at                    timestamptz NOT NULL,
    user_id                      varchar(30) NOT NULL,
    session_id                   varchar(40),
    action_type                  varchar(10) NOT NULL,
    target_schema                varchar(30),
    target_table                 varchar(63),
    target_key                   varchar(100),
    customer_id                  bigint,
    client_ip                    inet,
    app_name                     varchar(50),
    before_data                  jsonb,
    after_data                   jsonb,
    result_code                  varchar(2) NOT NULL DEFAULT '00',
    CONSTRAINT pk_audit_log PRIMARY KEY (audit_id, logged_at)
) PARTITION BY RANGE (logged_at);
ALTER SEQUENCE audit.audit_log_audit_id_seq OWNED BY audit.audit_log.audit_id;
COMMENT ON TABLE audit.audit_log IS '감사로그 - 업무시스템 데이터 변경/조회 감사 로그, 변경 전후 JSONB (월별 RANGE 파티션)';
COMMENT ON COLUMN audit.audit_log.audit_id IS '감사ID';
COMMENT ON COLUMN audit.audit_log.logged_at IS '기록일시';
COMMENT ON COLUMN audit.audit_log.user_id IS '사용자ID';
COMMENT ON COLUMN audit.audit_log.session_id IS '세션ID';
COMMENT ON COLUMN audit.audit_log.action_type IS '행위유형 (SELECT, INSERT, UPDATE, DELETE, LOGIN, LOGOUT, EXPORT, PRINT)';
COMMENT ON COLUMN audit.audit_log.target_schema IS '대상스키마';
COMMENT ON COLUMN audit.audit_log.target_table IS '대상테이블';
COMMENT ON COLUMN audit.audit_log.target_key IS '대상키값';
COMMENT ON COLUMN audit.audit_log.customer_id IS '관련고객ID';
COMMENT ON COLUMN audit.audit_log.client_ip IS '클라이언트IP';
COMMENT ON COLUMN audit.audit_log.app_name IS '애플리케이션명';
COMMENT ON COLUMN audit.audit_log.before_data IS '변경전데이터';
COMMENT ON COLUMN audit.audit_log.after_data IS '변경후데이터';
COMMENT ON COLUMN audit.audit_log.result_code IS '결과코드 (00 성공, 01 권한없음, 02 오류)';

-- 개인정보접근기록 : 개인(신용)정보 조회/다운로드/출력 접근기록 — 법정 보관 (월별 RANGE 파티션)
CREATE SEQUENCE audit.personal_data_access_log_access_id_seq;
CREATE TABLE audit.personal_data_access_log (
    access_id                    bigint NOT NULL DEFAULT nextval('audit.personal_data_access_log_access_id_seq'),
    accessed_at                  timestamptz NOT NULL,
    user_id                      varchar(30) NOT NULL,
    customer_id                  bigint NOT NULL,
    access_type                  varchar(2) NOT NULL,
    purpose_code                 varchar(2) NOT NULL,
    menu_code                    varchar(30),
    client_ip                    inet,
    record_count                 integer NOT NULL DEFAULT 1,
    CONSTRAINT pk_personal_data_access_log PRIMARY KEY (access_id, accessed_at)
) PARTITION BY RANGE (accessed_at);
ALTER SEQUENCE audit.personal_data_access_log_access_id_seq OWNED BY audit.personal_data_access_log.access_id;
COMMENT ON TABLE audit.personal_data_access_log IS '개인정보접근기록 - 개인(신용)정보 조회/다운로드/출력 접근기록 — 법정 보관 (월별 RANGE 파티션)';
COMMENT ON COLUMN audit.personal_data_access_log.access_id IS '접근기록ID';
COMMENT ON COLUMN audit.personal_data_access_log.accessed_at IS '접근일시';
COMMENT ON COLUMN audit.personal_data_access_log.user_id IS '사용자ID';
COMMENT ON COLUMN audit.personal_data_access_log.customer_id IS '대상고객ID';
COMMENT ON COLUMN audit.personal_data_access_log.access_type IS '접근유형 (01 조회, 02 다운로드, 03 출력, 04 수정, 05 삭제)';
COMMENT ON COLUMN audit.personal_data_access_log.purpose_code IS '접근목적 (01 계약업무, 02 보험금심사, 03 고객상담, 04 마케팅, 05 감사/검사)';
COMMENT ON COLUMN audit.personal_data_access_log.menu_code IS '메뉴코드';
COMMENT ON COLUMN audit.personal_data_access_log.client_ip IS '클라이언트IP';
COMMENT ON COLUMN audit.personal_data_access_log.record_count IS '조회건수';

-- ============================== digital (디지털채널) ==============================
-- 온라인회원 : 홈페이지·앱 로그인 계정. 고객 한 명이 계정 하나를 갖는다
CREATE TABLE digital.online_account (
    account_id                   bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    customer_id                  bigint NOT NULL,
    login_id                     varchar(30) NOT NULL,
    password_hash                varchar(200),
    account_status               varchar(2) NOT NULL DEFAULT '01',
    join_channel                 varchar(2) NOT NULL,
    joined_at                    timestamptz NOT NULL,
    last_login_at                timestamptz,
    login_fail_count             smallint NOT NULL DEFAULT 0,
    locked_until                 timestamptz,
    password_changed_at          timestamptz,
    withdrawn_at                 timestamptz,
    CONSTRAINT pk_online_account PRIMARY KEY (account_id),
    CONSTRAINT ck_online_account_1 CHECK (login_id = lower(login_id))
);
COMMENT ON TABLE digital.online_account IS '온라인회원 - 홈페이지·앱 로그인 계정. 고객 한 명이 계정 하나를 갖는다';
COMMENT ON COLUMN digital.online_account.account_id IS '회원ID';
COMMENT ON COLUMN digital.online_account.customer_id IS '고객ID';
COMMENT ON COLUMN digital.online_account.login_id IS '로그인ID (소문자로 저장)';
COMMENT ON COLUMN digital.online_account.password_hash IS '비밀번호해시 (Argon2id PHC 문자열. NULL 이면 비밀번호 로그인 불가(생성 데이터))';
COMMENT ON COLUMN digital.online_account.account_status IS '계정상태 (01 정상, 02 잠금, 03 휴면, 04 탈퇴)';
COMMENT ON COLUMN digital.online_account.join_channel IS '가입채널 (01 PC웹, 02 모바일웹, 03 모바일앱)';
COMMENT ON COLUMN digital.online_account.joined_at IS '가입일시';
COMMENT ON COLUMN digital.online_account.last_login_at IS '최종로그인일시';
COMMENT ON COLUMN digital.online_account.login_fail_count IS '연속로그인실패횟수';
COMMENT ON COLUMN digital.online_account.locked_until IS '잠금해제일시';
COMMENT ON COLUMN digital.online_account.password_changed_at IS '비밀번호변경일시';
COMMENT ON COLUMN digital.online_account.withdrawn_at IS '탈퇴일시';

-- 로그인이력 : 온라인회원 로그인 시도 결과 (월별 RANGE 파티션)
CREATE SEQUENCE digital.login_history_login_history_id_seq;
CREATE TABLE digital.login_history (
    login_history_id             bigint NOT NULL DEFAULT nextval('digital.login_history_login_history_id_seq'),
    account_id                   bigint NOT NULL,
    logged_in_at                 timestamptz NOT NULL,
    login_method                 varchar(2) NOT NULL,
    access_channel               varchar(2) NOT NULL,
    result_code                  varchar(2) NOT NULL,
    client_ip                    inet,
    CONSTRAINT pk_login_history PRIMARY KEY (login_history_id, logged_in_at)
) PARTITION BY RANGE (logged_in_at);
ALTER SEQUENCE digital.login_history_login_history_id_seq OWNED BY digital.login_history.login_history_id;
COMMENT ON TABLE digital.login_history IS '로그인이력 - 온라인회원 로그인 시도 결과 (월별 RANGE 파티션)';
COMMENT ON COLUMN digital.login_history.login_history_id IS '로그인이력ID';
COMMENT ON COLUMN digital.login_history.account_id IS '회원ID';
COMMENT ON COLUMN digital.login_history.logged_in_at IS '로그인일시';
COMMENT ON COLUMN digital.login_history.login_method IS '로그인방법 (01 아이디·비밀번호, 02 간편비밀번호, 03 생체인증, 04 간편인증서, 05 체험 로그인)';
COMMENT ON COLUMN digital.login_history.access_channel IS '접속채널 (01 PC웹, 02 모바일웹, 03 모바일앱)';
COMMENT ON COLUMN digital.login_history.result_code IS '결과코드 (00 성공, 01 비밀번호 불일치, 02 계정 잠김)';
COMMENT ON COLUMN digital.login_history.client_ip IS '클라이언트IP';

-- 웹세션 : 고객·직원 로그인 세션. 쿠키의 토큰은 저장하지 않고 해시만 보관한다
CREATE TABLE digital.web_session (
    token_hash                   varchar(64) NOT NULL,
    user_type                    varchar(2) NOT NULL,
    account_id                   bigint,
    user_id                      varchar(30),
    created_at                   timestamptz NOT NULL DEFAULT now(),
    last_seen_at                 timestamptz NOT NULL DEFAULT now(),
    expires_at                   timestamptz NOT NULL,
    client_ip                    inet,
    CONSTRAINT pk_web_session PRIMARY KEY (token_hash),
    CONSTRAINT ck_web_session_1 CHECK ((user_type = '01' AND account_id IS NOT NULL) OR (user_type = '02' AND user_id IS NOT NULL))
);
COMMENT ON TABLE digital.web_session IS '웹세션 - 고객·직원 로그인 세션. 쿠키의 토큰은 저장하지 않고 해시만 보관한다';
COMMENT ON COLUMN digital.web_session.token_hash IS '토큰해시 (SHA-256)';
COMMENT ON COLUMN digital.web_session.user_type IS '이용자구분 (01 고객, 02 직원)';
COMMENT ON COLUMN digital.web_session.account_id IS '회원ID';
COMMENT ON COLUMN digital.web_session.user_id IS '사용자ID';
COMMENT ON COLUMN digital.web_session.created_at IS '생성일시';
COMMENT ON COLUMN digital.web_session.last_seen_at IS '최종이용일시';
COMMENT ON COLUMN digital.web_session.expires_at IS '만료일시';
COMMENT ON COLUMN digital.web_session.client_ip IS '클라이언트IP';

-- 본인인증이력 : 회원가입·청약·보험금청구 등에서 수행한 본인인증 결과
CREATE TABLE digital.identity_verification (
    verification_id              bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    customer_id                  bigint NOT NULL,
    purpose_code                 varchar(2) NOT NULL,
    method_code                  varchar(2) NOT NULL,
    result_code                  varchar(2) NOT NULL,
    verified_at                  timestamptz NOT NULL,
    CONSTRAINT pk_identity_verification PRIMARY KEY (verification_id)
);
COMMENT ON TABLE digital.identity_verification IS '본인인증이력 - 회원가입·청약·보험금청구 등에서 수행한 본인인증 결과';
COMMENT ON COLUMN digital.identity_verification.verification_id IS '본인인증ID';
COMMENT ON COLUMN digital.identity_verification.customer_id IS '고객ID';
COMMENT ON COLUMN digital.identity_verification.purpose_code IS '인증목적 (01 회원가입, 02 보험청약, 03 보험금청구, 04 계약변경, 05 대출·해지)';
COMMENT ON COLUMN digital.identity_verification.method_code IS '인증수단 (01 휴대폰, 02 공동인증서, 03 간편인증서)';
COMMENT ON COLUMN digital.identity_verification.result_code IS '인증결과 (01 성공, 02 실패)';
COMMENT ON COLUMN digital.identity_verification.verified_at IS '인증일시';

-- 보험료설계 : 보험료 계산 결과. 저장하거나 청약으로 이어진 설계를 추적한다(최근 12개월 보관)
CREATE TABLE digital.premium_quote (
    quote_id                     bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    customer_id                  bigint,
    product_id                   integer NOT NULL,
    product_version_id           integer NOT NULL,
    quoted_at                    timestamptz NOT NULL,
    access_channel               varchar(2) NOT NULL,
    insured_birth_date           date NOT NULL,
    gender                       char(1) NOT NULL,
    smoker_yn                    char(1) NOT NULL,
    insurance_term               smallint NOT NULL,
    payment_term                 smallint NOT NULL,
    payment_frequency            varchar(2) NOT NULL,
    main_sum_assured             numeric(15,0) NOT NULL,
    total_premium                numeric(15,0) NOT NULL,
    quote_status                 varchar(2) NOT NULL,
    application_id               bigint,
    CONSTRAINT pk_premium_quote PRIMARY KEY (quote_id)
);
COMMENT ON TABLE digital.premium_quote IS '보험료설계 - 보험료 계산 결과. 저장하거나 청약으로 이어진 설계를 추적한다(최근 12개월 보관)';
COMMENT ON COLUMN digital.premium_quote.quote_id IS '설계ID';
COMMENT ON COLUMN digital.premium_quote.customer_id IS '고객ID (비회원 계산이면 NULL)';
COMMENT ON COLUMN digital.premium_quote.product_id IS '상품ID';
COMMENT ON COLUMN digital.premium_quote.product_version_id IS '상품버전ID';
COMMENT ON COLUMN digital.premium_quote.quoted_at IS '설계일시';
COMMENT ON COLUMN digital.premium_quote.access_channel IS '접속채널 (01 PC웹, 02 모바일웹, 03 모바일앱)';
COMMENT ON COLUMN digital.premium_quote.insured_birth_date IS '피보험자생년월일';
COMMENT ON COLUMN digital.premium_quote.gender IS '성별';
COMMENT ON COLUMN digital.premium_quote.smoker_yn IS '흡연여부';
COMMENT ON COLUMN digital.premium_quote.insurance_term IS '보험기간(년)';
COMMENT ON COLUMN digital.premium_quote.payment_term IS '납입기간(년)';
COMMENT ON COLUMN digital.premium_quote.payment_frequency IS '납입주기';
COMMENT ON COLUMN digital.premium_quote.main_sum_assured IS '주계약가입금액';
COMMENT ON COLUMN digital.premium_quote.total_premium IS '합계보험료';
COMMENT ON COLUMN digital.premium_quote.quote_status IS '설계상태 (01 계산, 02 저장, 03 청약전환, 04 만료)';
COMMENT ON COLUMN digital.premium_quote.application_id IS '전환청약ID';

-- 보험료설계담보 : 설계에 담은 담보별 가입금액과 보험료
CREATE TABLE digital.premium_quote_coverage (
    quote_id                     bigint NOT NULL,
    coverage_id                  integer NOT NULL,
    sum_assured                  numeric(15,0) NOT NULL,
    premium                      numeric(12,0) NOT NULL,
    CONSTRAINT pk_premium_quote_coverage PRIMARY KEY (quote_id, coverage_id)
);
COMMENT ON TABLE digital.premium_quote_coverage IS '보험료설계담보 - 설계에 담은 담보별 가입금액과 보험료';
COMMENT ON COLUMN digital.premium_quote_coverage.quote_id IS '설계ID';
COMMENT ON COLUMN digital.premium_quote_coverage.coverage_id IS '담보ID';
COMMENT ON COLUMN digital.premium_quote_coverage.sum_assured IS '가입금액';
COMMENT ON COLUMN digital.premium_quote_coverage.premium IS '보험료';

-- 온라인청약진행 : 온라인 청약서 작성 단계와 임시저장 내용. 제출·만료되면 입력값을 지운다
CREATE TABLE digital.application_draft (
    draft_id                     bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    draft_key                    uuid NOT NULL DEFAULT gen_random_uuid(),
    customer_id                  bigint NOT NULL,
    product_id                   integer NOT NULL,
    quote_id                     bigint,
    application_id               bigint,
    current_step                 smallint NOT NULL,
    draft_status                 varchar(2) NOT NULL,
    access_channel               varchar(2) NOT NULL,
    form_data                    jsonb,
    started_at                   timestamptz NOT NULL,
    updated_at                   timestamptz NOT NULL,
    expires_at                   timestamptz NOT NULL,
    CONSTRAINT pk_application_draft PRIMARY KEY (draft_id)
);
COMMENT ON TABLE digital.application_draft IS '온라인청약진행 - 온라인 청약서 작성 단계와 임시저장 내용. 제출·만료되면 입력값을 지운다';
COMMENT ON COLUMN digital.application_draft.draft_id IS '청약진행ID';
COMMENT ON COLUMN digital.application_draft.draft_key IS '진행키 (주소에 쓰는 추측할 수 없는 값)';
COMMENT ON COLUMN digital.application_draft.customer_id IS '고객ID';
COMMENT ON COLUMN digital.application_draft.product_id IS '상품ID';
COMMENT ON COLUMN digital.application_draft.quote_id IS '설계ID';
COMMENT ON COLUMN digital.application_draft.application_id IS '청약ID';
COMMENT ON COLUMN digital.application_draft.current_step IS '진행단계 (1 가입자정보, 2 계약전알릴의무, 3 약관·서명, 4 심사결과, 5 초회보험료, 6 가입완료)';
COMMENT ON COLUMN digital.application_draft.draft_status IS '진행상태 (01 작성중, 02 제출완료, 03 중단)';
COMMENT ON COLUMN digital.application_draft.access_channel IS '접속채널 (01 PC웹, 02 모바일웹, 03 모바일앱)';
COMMENT ON COLUMN digital.application_draft.form_data IS '입력값 (건강정보가 들어 있어 제출·중단 시 NULL 로 비운다)';
COMMENT ON COLUMN digital.application_draft.started_at IS '시작일시';
COMMENT ON COLUMN digital.application_draft.updated_at IS '수정일시';
COMMENT ON COLUMN digital.application_draft.expires_at IS '만료일시';

-- 전자서명 : 온라인 청약·보전·청구 서류의 전자서명 기록
CREATE TABLE digital.electronic_signature (
    signature_id                 bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    customer_id                  bigint NOT NULL,
    document_type                varchar(2) NOT NULL,
    target_type                  varchar(20) NOT NULL,
    target_id                    bigint NOT NULL,
    document_hash                varchar(64) NOT NULL,
    signed_at                    timestamptz NOT NULL,
    client_ip                    inet,
    CONSTRAINT pk_electronic_signature PRIMARY KEY (signature_id)
);
COMMENT ON TABLE digital.electronic_signature IS '전자서명 - 온라인 청약·보전·청구 서류의 전자서명 기록';
COMMENT ON COLUMN digital.electronic_signature.signature_id IS '전자서명ID';
COMMENT ON COLUMN digital.electronic_signature.customer_id IS '서명고객ID';
COMMENT ON COLUMN digital.electronic_signature.document_type IS '서명문서 (01 청약서, 02 계약전알릴의무 확인, 03 상품설명서 확인, 04 약관 수령, 05 보전신청서, 06 보험금청구서, 07 대출약정서, 08 해지신청서)';
COMMENT ON COLUMN digital.electronic_signature.target_type IS '대상구분 (APPLICATION, POLICY, CLAIM, LOAN)';
COMMENT ON COLUMN digital.electronic_signature.target_id IS '대상ID';
COMMENT ON COLUMN digital.electronic_signature.document_hash IS '문서해시 (서명 당시 문서 내용의 SHA-256)';
COMMENT ON COLUMN digital.electronic_signature.signed_at IS '서명일시';
COMMENT ON COLUMN digital.electronic_signature.client_ip IS '클라이언트IP';

-- 1:1문의 : 홈페이지·앱으로 접수한 고객 문의와 답변
CREATE TABLE digital.inquiry (
    inquiry_id                   bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    customer_id                  bigint NOT NULL,
    policy_id                    bigint,
    inquiry_category             varchar(2) NOT NULL,
    title                        varchar(100) NOT NULL,
    content                      varchar(2000) NOT NULL,
    inquiry_status               varchar(2) NOT NULL,
    inquired_at                  timestamptz NOT NULL,
    answer                       varchar(2000),
    answered_by                  varchar(30),
    answered_at                  timestamptz,
    CONSTRAINT pk_inquiry PRIMARY KEY (inquiry_id)
);
COMMENT ON TABLE digital.inquiry IS '1:1문의 - 홈페이지·앱으로 접수한 고객 문의와 답변';
COMMENT ON COLUMN digital.inquiry.inquiry_id IS '문의ID';
COMMENT ON COLUMN digital.inquiry.customer_id IS '고객ID';
COMMENT ON COLUMN digital.inquiry.policy_id IS '계약ID';
COMMENT ON COLUMN digital.inquiry.inquiry_category IS '문의유형 (공통코드 CONTACT_CATEGORY)';
COMMENT ON COLUMN digital.inquiry.title IS '제목';
COMMENT ON COLUMN digital.inquiry.content IS '문의내용';
COMMENT ON COLUMN digital.inquiry.inquiry_status IS '처리상태 (01 접수, 02 답변완료)';
COMMENT ON COLUMN digital.inquiry.inquired_at IS '문의일시';
COMMENT ON COLUMN digital.inquiry.answer IS '답변내용';
COMMENT ON COLUMN digital.inquiry.answered_by IS '답변자ID';
COMMENT ON COLUMN digital.inquiry.answered_at IS '답변일시';

-- 알림 : 회원에게 보낸 업무 알림(최근 90일 보관)
CREATE TABLE digital.notification (
    notification_id              bigint NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    customer_id                  bigint NOT NULL,
    notification_type            varchar(2) NOT NULL,
    title                        varchar(100) NOT NULL,
    body                         varchar(500) NOT NULL,
    link_path                    varchar(200),
    sent_at                      timestamptz NOT NULL,
    read_at                      timestamptz,
    CONSTRAINT pk_notification PRIMARY KEY (notification_id)
);
COMMENT ON TABLE digital.notification IS '알림 - 회원에게 보낸 업무 알림(최근 90일 보관)';
COMMENT ON COLUMN digital.notification.notification_id IS '알림ID';
COMMENT ON COLUMN digital.notification.customer_id IS '고객ID';
COMMENT ON COLUMN digital.notification.notification_type IS '알림유형 (01 청약, 02 납입, 03 보험금, 04 계약관리, 05 문의답변)';
COMMENT ON COLUMN digital.notification.title IS '제목';
COMMENT ON COLUMN digital.notification.body IS '내용';
COMMENT ON COLUMN digital.notification.link_path IS '연결화면';
COMMENT ON COLUMN digital.notification.sent_at IS '발송일시';
COMMENT ON COLUMN digital.notification.read_at IS '확인일시';

-- 공지사항 : 홈페이지 공지
CREATE TABLE digital.notice (
    notice_id                    integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    notice_category              varchar(2) NOT NULL,
    title                        varchar(200) NOT NULL,
    content                      varchar(4000) NOT NULL,
    published_date               date NOT NULL,
    pinned_yn                    char(1) NOT NULL DEFAULT 'N',
    use_yn                       char(1) NOT NULL DEFAULT 'Y',
    CONSTRAINT pk_notice PRIMARY KEY (notice_id)
);
COMMENT ON TABLE digital.notice IS '공지사항 - 홈페이지 공지';
COMMENT ON COLUMN digital.notice.notice_id IS '공지ID';
COMMENT ON COLUMN digital.notice.notice_category IS '공지유형 (01 안내, 02 상품, 03 시스템, 04 소비자보호)';
COMMENT ON COLUMN digital.notice.title IS '제목';
COMMENT ON COLUMN digital.notice.content IS '내용';
COMMENT ON COLUMN digital.notice.published_date IS '게시일';
COMMENT ON COLUMN digital.notice.pinned_yn IS '상단고정여부';
COMMENT ON COLUMN digital.notice.use_yn IS '게시여부';

-- 자주묻는질문 : 고객센터 FAQ
CREATE TABLE digital.faq (
    faq_id                       integer NOT NULL GENERATED BY DEFAULT AS IDENTITY,
    faq_category                 varchar(2) NOT NULL,
    question                     varchar(200) NOT NULL,
    answer                       varchar(2000) NOT NULL,
    sort_order                   smallint NOT NULL,
    use_yn                       char(1) NOT NULL DEFAULT 'Y',
    CONSTRAINT pk_faq PRIMARY KEY (faq_id)
);
COMMENT ON TABLE digital.faq IS '자주묻는질문 - 고객센터 FAQ';
COMMENT ON COLUMN digital.faq.faq_id IS 'FAQ ID';
COMMENT ON COLUMN digital.faq.faq_category IS '문의유형 (공통코드 CONTACT_CATEGORY)';
COMMENT ON COLUMN digital.faq.question IS '질문';
COMMENT ON COLUMN digital.faq.answer IS '답변';
COMMENT ON COLUMN digital.faq.sort_order IS '정렬순서';
COMMENT ON COLUMN digital.faq.use_yn IS '게시여부';

-- 온라인상품전시 : 온라인에서 가입할 수 있는 상품과 전시 문구
CREATE TABLE digital.product_display (
    product_id                   integer NOT NULL,
    display_name                 varchar(50) NOT NULL,
    headline                     varchar(100) NOT NULL,
    summary                      varchar(300) NOT NULL,
    key_points                   text[] NOT NULL,
    sort_order                   smallint NOT NULL,
    use_yn                       char(1) NOT NULL DEFAULT 'Y',
    CONSTRAINT pk_product_display PRIMARY KEY (product_id)
);
COMMENT ON TABLE digital.product_display IS '온라인상품전시 - 온라인에서 가입할 수 있는 상품과 전시 문구';
COMMENT ON COLUMN digital.product_display.product_id IS '상품ID';
COMMENT ON COLUMN digital.product_display.display_name IS '전시명 ((무) 표기를 뺀 짧은 이름)';
COMMENT ON COLUMN digital.product_display.headline IS '대표문구';
COMMENT ON COLUMN digital.product_display.summary IS '요약설명';
COMMENT ON COLUMN digital.product_display.key_points IS '핵심보장';
COMMENT ON COLUMN digital.product_display.sort_order IS '정렬순서';
COMMENT ON COLUMN digital.product_display.use_yn IS '전시여부';

-- 완료: 스키마/테이블 생성