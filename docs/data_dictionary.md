# lifeins 데이터 사전 (테이블/컬럼 정의서)

자동 생성: `lifeins gen ddl` (원본: `crates/lifeins-model`)

- 스키마 14개, 테이블 83개, 컬럼 860개, 관계 140개
- 파티션 테이블: `customer.customer_change_history`, `policy.policy_status_history`, `policy.policy_change`, `policy.policy_loan_transaction`, `billing.premium_payment`, `claim.claim_payment`, `commission.commission_ledger`, `reinsurance.cession_premium`, `accounting.journal_entry`, `accounting.reserve_snapshot`, `service.contact_history`, `audit.audit_log`, `audit.personal_data_access_log`, `digital.login_history`

## 스키마 개요

| 스키마 | 한글명 | 설명 | 테이블 수 |
|---|---|---|---|
| `common` | 공통 | 공통코드, 행정구역, 시스템 사용자, 배치이력 등 전사 공통 기준정보 | 8 |
| `customer` | 고객 | 개인/법인 고객 마스터, 주소·연락처·동의·관계, 고객정보 변경이력 | 7 |
| `product` | 상품 | 보험상품·상품버전·담보(급부)·보험료율·위험률·인수규칙·준비금계수 | 9 |
| `sales` | 영업조직 | 영업조직 계층, 모집인(설계사), 소속이력, 영업목표 | 4 |
| `underwriting` | 청약/인수심사 | 청약, 청약담보, 계약전 알릴의무(고지), 건강진단, 인수심사 결정 | 7 |
| `policy` | 보험계약/보전 | 보험계약 마스터, 계약관계자, 계약담보, 상태이력, 계약변경(보전), 약관대출, 해지, 부활 | 10 |
| `billing` | 수납 | 납입계좌, 회차별 보험료 수납이력, 환급, 납입최고/실효예고 통지 | 5 |
| `claim` | 보험금지급 | 사고접수/청구, 청구담보, 서류, 심사, 조사, 지급이력 | 6 |
| `commission` | 수수료 | 모집수수료율, 수수료 원장(계산·지급·환수) | 2 |
| `reinsurance` | 재보험 | 재보험사, 재보험특약(출재계약), 출재, 출재보험료/재보험금 정산 | 4 |
| `accounting` | 회계/계리 | 계정과목, 회계분개, IFRS17 계약그룹, 책임준비금 월말 스냅샷 | 4 |
| `service` | 고객서비스 | 고객 상담이력(콜센터/챗봇/앱), 민원 | 2 |
| `audit` | 감사/보안 | 시스템 감사로그, 개인정보 접근기록 | 2 |
| `digital` | 디지털채널 | 온라인회원·로그인·세션, 본인인증, 보험료설계, 온라인청약, 전자서명, 1:1문의, 알림, 공지·FAQ, 상품전시 | 13 |

## common (공통)

### `common.code_group` — 코드그룹

공통코드의 분류 그룹(예: POLICY_STATUS)  
구분: reference  
SF=1 예상 행수: 112

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `code_group_id` | 코드그룹ID | varchar(30) |  | PK |  |  |
| `code_group_name` | 코드그룹명 | varchar(100) |  |  |  |  |
| `description` | 설명 | varchar(500) | Y |  |  |  |
| `use_yn` | 사용여부 | char(1) |  |  |  | 기본값 'Y' |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

참조하는 테이블: `common.code.code_group_id`

### `common.code` — 공통코드

코드그룹별 코드값과 코드명  
구분: reference  
SF=1 예상 행수: 574

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `code_group_id` | 코드그룹ID | varchar(30) |  | PK,FK | `common.code_group.code_group_id` |  |
| `code` | 코드 | varchar(20) |  | PK |  |  |
| `code_name` | 코드명 | varchar(100) |  |  |  |  |
| `code_name_eng` | 코드영문명 | varchar(100) | Y |  |  |  |
| `sort_order` | 정렬순서 | integer |  |  |  | 기본값 0 |
| `attr1` | 추가속성1 | varchar(100) | Y |  |  |  |
| `use_yn` | 사용여부 | char(1) |  |  |  | 기본값 'Y' |

### `common.region` — 행정구역

시도/시군구 단위 행정구역 코드  
구분: reference  
SF=1 예상 행수: 229

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `region_code` | 행정구역코드 | varchar(10) |  | PK |  |  |
| `sido_name` | 시도명 | varchar(20) |  |  |  |  |
| `sigungu_name` | 시군구명 | varchar(30) |  |  |  |  |
| `region_group` | 권역구분 | varchar(2) | Y |  |  | 01 수도권, 02 충청, 03 호남, 04 영남, 05 강원, 06 제주 |
| `zip_prefix` | 우편번호앞2자리 | varchar(2) | Y |  |  | 주소 생성용 대표 우편번호 앞 2자리 |

참조하는 테이블: `customer.customer_address.region_code`, `sales.organization.region_code`

### `common.app_user` — 시스템사용자

내부 업무시스템 사용자(심사자, 보상담당, 상담원 등)  
구분: master  
SF=1 예상 행수: 1,200

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `user_id` | 사용자ID | varchar(30) |  | PK |  |  |
| `user_name` | 사용자명 | varchar(50) |  |  |  |  |
| `dept_name` | 부서명 | varchar(100) | Y |  |  |  |
| `role_code` | 역할코드 | varchar(20) |  |  |  | UNDERWRITER, CLAIM_ADJUSTER, CS_AGENT, ACCOUNTANT, ACTUARY, ADMIN, BRANCH_STAFF |
| `org_id` | 소속조직ID | integer | Y | FK | `sales.organization.org_id` |  |
| `email` | 이메일 | varchar(100) | Y |  |  |  |
| `user_status` | 사용자상태 | varchar(2) |  |  |  | 01 재직, 02 휴직, 03 퇴직 기본값 '01' |
| `last_login_at` | 최종로그인일시 | timestamptz | Y |  |  |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

참조하는 테이블: `common.user_credential.user_id`, `underwriting.application.underwriter_user_id`, `underwriting.underwriting_decision.underwriter_user_id`, `claim.claim.adjuster_user_id`, `claim.claim_assessment.assessor_user_id`, `claim.claim_investigation.investigator_user_id`, `service.complaint.handler_user_id`, `audit.audit_log.user_id`(논리), `audit.personal_data_access_log.user_id`(논리), `digital.web_session.user_id`, `digital.inquiry.answered_by`

### `common.batch_job_log` — 배치작업이력

일/월 배치(수납, 실효처리, 준비금 산출 등) 실행 이력  
구분: history  
SF=1 예상 행수: 7,070

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `job_log_id` | 배치이력ID | bigint |  | PK |  |  |
| `job_name` | 배치작업명 | varchar(100) |  |  |  |  |
| `business_date` | 기준일자 | date |  |  |  |  |
| `started_at` | 시작일시 | timestamptz |  |  |  |  |
| `ended_at` | 종료일시 | timestamptz | Y |  |  |  |
| `job_status` | 실행상태 | varchar(2) |  |  |  | 01 성공, 02 실패, 03 실행중 |
| `processed_count` | 처리건수 | bigint | Y |  |  |  |
| `error_message` | 오류메시지 | varchar(1000) | Y |  |  |  |

### `common.user_credential` — 사용자인증정보

업무시스템 로그인용 비밀번호(Argon2id 해시)와 잠금 상태  
구분: master  
SF=1 예상 행수: 0

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `user_id` | 사용자ID | varchar(30) |  | PK,FK | `common.app_user.user_id` |  |
| `password_hash` | 비밀번호해시 | varchar(200) |  |  |  | Argon2id PHC 문자열 |
| `login_fail_count` | 연속로그인실패횟수 | smallint |  |  |  | 기본값 0 |
| `locked_until` | 잠금해제일시 | timestamptz | Y |  |  |  |
| `password_changed_at` | 비밀번호변경일시 | timestamptz |  |  |  | 기본값 now() |

### `common.business_day` — 영업일

업무 기준일과 마감 상태. 영업중인 날은 항상 하루뿐이다  
구분: transaction  
SF=1 예상 행수: 990

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `business_date` | 영업일자 | date |  | PK |  |  |
| `day_status` | 영업상태 | varchar(2) |  |  |  | 01 영업중, 02 마감 |
| `opened_at` | 개시일시 | timestamptz |  |  |  | 기본값 now() |
| `closed_at` | 마감일시 | timestamptz | Y |  |  |  |
| `closed_by` | 마감처리자 | varchar(30) | Y |  |  |  |

### `common.business_parameter` — 업무파라미터

대출 한도율, 연체이율, 청약철회 기간처럼 정책에 따라 바뀌는 업무 기준값  
구분: reference  
SF=1 예상 행수: 15

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `param_code` | 파라미터코드 | varchar(40) |  | PK |  |  |
| `effective_from` | 적용시작일 | date |  | PK |  |  |
| `effective_to` | 적용종료일 | date | Y |  |  |  |
| `param_name` | 파라미터명 | varchar(100) |  |  |  |  |
| `param_value` | 값 | numeric(18,4) |  |  |  |  |
| `unit` | 단위 | varchar(10) | Y |  |  |  |
| `description` | 설명 | varchar(500) | Y |  |  |  |

## customer (고객)

### `customer.customer` — 고객

개인/법인 고객 마스터(주민번호는 해시·마스킹 저장)  
구분: master  
SF=1 예상 행수: 583,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `customer_id` | 고객ID | bigint |  | PK |  |  |
| `customer_no` | 고객번호 | varchar(12) |  | UQ |  |  |
| `customer_type` | 고객구분 | varchar(2) |  |  |  | 01 개인, 02 법인 |
| `customer_name` | 고객명 | varchar(100) |  |  |  |  |
| `resident_no_hash` | 주민등록번호해시 | varchar(64) | Y |  |  | SHA-256 해시(원문 미저장) |
| `resident_no_masked` | 주민등록번호마스킹 | varchar(14) | Y |  |  | 예: 850312-1****** |
| `birth_date` | 생년월일 | date | Y |  |  |  |
| `gender` | 성별 | char(1) | Y |  |  | M 남, F 여 (법인 NULL) |
| `nationality_code` | 국적코드 | char(2) |  |  |  | 기본값 'KR' |
| `job_code` | 직업코드 | varchar(6) | Y |  |  |  |
| `job_risk_grade` | 직업위험등급 | smallint | Y |  |  | 1(비위험)~5(고위험), 인수심사 참조 |
| `marital_status` | 결혼여부 | varchar(2) | Y |  |  | 01 미혼, 02 기혼, 03 이혼, 04 사별 |
| `smoker_yn` | 흡연여부 | char(1) | Y |  |  |  |
| `income_band` | 소득구간 | varchar(2) | Y |  |  | 01 ~3천만, 02 ~5천만, 03 ~8천만, 04 ~1.2억, 05 1.2억~ |
| `vip_grade` | VIP등급 | varchar(2) | Y |  |  | 01 일반, 02 실버, 03 골드, 04 플래티넘 |
| `customer_status` | 고객상태 | varchar(2) |  |  |  | 01 정상, 02 휴면, 03 사망, 04 거래종료 기본값 '01' |
| `death_date` | 사망일자 | date | Y |  |  |  |
| `acquisition_channel` | 유입채널 | varchar(2) | Y |  |  | sales.organization.channel_type 코드 공용 |
| `first_contract_date` | 최초계약일 | date | Y |  |  |  |
| `marketing_consent_yn` | 마케팅동의여부 | char(1) |  |  |  | 기본값 'N' |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |
| `updated_at` | 수정일시 | timestamptz |  |  |  | 기본값 now() |

참조하는 테이블: `customer.customer_address.customer_id`, `customer.customer_contact.customer_id`, `customer.customer_consent.customer_id`, `customer.corporate_customer.customer_id`, `customer.customer_relation.customer_id`, `customer.customer_relation.related_customer_id`, `customer.customer_change_history.customer_id`(논리), `underwriting.application.policyholder_customer_id`, `underwriting.application.insured_customer_id`, `underwriting.health_disclosure.insured_customer_id`, `underwriting.medical_exam.insured_customer_id`, `underwriting.application_party.customer_id`, `policy.policy.policyholder_customer_id`, `policy.policy.insured_customer_id`, `policy.policy_party.customer_id`, `policy.certificate_issue.customer_id`, `billing.payment_account.customer_id`, `billing.payment_transaction.customer_id`, `claim.claim.insured_customer_id`, `claim.claim.claimant_customer_id`, `claim.claim_payment.payee_customer_id`(논리), `service.contact_history.customer_id`(논리), `service.complaint.customer_id`, `audit.audit_log.customer_id`(논리), `audit.personal_data_access_log.customer_id`(논리), `digital.online_account.customer_id`, `digital.identity_verification.customer_id`, `digital.premium_quote.customer_id`, `digital.application_draft.customer_id`, `digital.electronic_signature.customer_id`, `digital.inquiry.customer_id`, `digital.notification.customer_id`

### `customer.customer_address` — 고객주소

고객별 자택/직장/우편물 수령지 주소(이력 포함)  
구분: master  
SF=1 예상 행수: 734,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `address_id` | 주소ID | bigint |  | PK |  |  |
| `customer_id` | 고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `address_type` | 주소구분 | varchar(2) |  |  |  | 01 자택, 02 직장, 03 우편물수령지 |
| `zip_code` | 우편번호 | varchar(6) | Y |  |  |  |
| `region_code` | 행정구역코드 | varchar(10) | Y | FK | `common.region.region_code` |  |
| `address_line1` | 도로명주소 | varchar(200) |  |  |  |  |
| `address_line2` | 상세주소 | varchar(200) | Y |  |  |  |
| `is_primary` | 대표주소여부 | boolean |  |  |  | 기본값 false |
| `valid_from` | 유효시작일 | date |  |  |  |  |
| `valid_to` | 유효종료일 | date | Y |  |  |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

### `customer.customer_contact` — 고객연락처

휴대폰/전화/이메일 연락처  
구분: master  
SF=1 예상 행수: 1,150,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `contact_id` | 연락처ID | bigint |  | PK |  |  |
| `customer_id` | 고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `contact_type` | 연락처구분 | varchar(2) |  |  |  | 01 휴대폰, 02 자택전화, 03 직장전화, 04 이메일 |
| `contact_value` | 연락처값 | varchar(100) |  |  |  |  |
| `is_primary` | 대표연락처여부 | boolean |  |  |  | 기본값 false |
| `verified_yn` | 인증여부 | char(1) |  |  |  | 기본값 'N' |
| `verified_at` | 인증일시 | timestamptz | Y |  |  |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

### `customer.customer_consent` — 고객동의

개인(신용)정보 수집·이용, 마케팅, 제3자제공, 민감정보 등 동의 내역  
구분: master  
SF=1 예상 행수: 2,000,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `consent_id` | 동의ID | bigint |  | PK |  |  |
| `customer_id` | 고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `consent_type` | 동의유형 | varchar(2) |  |  |  | 01 개인정보 수집이용, 02 마케팅 활용, 03 제3자 제공, 04 민감정보(건강) 처리, 05 전자문서 수신 |
| `consent_yn` | 동의여부 | char(1) |  |  |  |  |
| `consent_at` | 동의일시 | timestamptz |  |  |  |  |
| `channel_code` | 동의채널 | varchar(2) | Y |  |  | 01 서면, 02 전자서명, 03 ARS, 04 모바일앱, 05 홈페이지 |
| `expires_at` | 동의만료일 | date | Y |  |  |  |
| `withdrawn_at` | 철회일시 | timestamptz | Y |  |  |  |

### `customer.corporate_customer` — 법인고객상세

법인 고객(단체보험 계약자)의 사업자 정보  
구분: master  
SF=1 예상 행수: 11,700

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `customer_id` | 고객ID | bigint |  | PK,FK | `customer.customer.customer_id` |  |
| `business_reg_no` | 사업자등록번호 | varchar(12) |  |  |  |  |
| `corp_reg_no` | 법인등록번호 | varchar(14) | Y |  |  |  |
| `industry_code` | 업종코드 | varchar(6) | Y |  |  |  |
| `representative_name` | 대표자명 | varchar(50) | Y |  |  |  |
| `employee_count` | 종업원수 | integer | Y |  |  |  |
| `established_date` | 설립일 | date | Y |  |  |  |
| `annual_revenue` | 연매출액 | numeric(18,0) | Y |  |  |  |

### `customer.customer_relation` — 고객관계

고객 간 가족/법정대리 관계  
구분: master  
SF=1 예상 행수: 554,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `relation_id` | 관계ID | bigint |  | PK |  |  |
| `customer_id` | 고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `related_customer_id` | 관계고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `relation_type` | 관계유형 | varchar(2) |  |  |  | 01 배우자, 02 자녀, 03 부모, 04 형제자매, 05 법정대리인 |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

### `customer.customer_change_history` — 고객정보변경이력

고객 기본정보/주소/연락처 변경 전후 값 이력 (월별 RANGE 파티션)  
구분: history  
SF=1 예상 행수: 1,190,000  
파티션: RANGE(changed_at) 월별 2019-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `history_id` | 이력ID | bigint |  | PK |  |  |
| `customer_id` | 고객ID | bigint |  |  | `customer.customer.customer_id (논리)` |  |
| `changed_at` | 변경일시 | timestamptz |  | PK |  |  |
| `change_type` | 변경유형 | varchar(2) |  |  |  | 01 성명, 02 주소, 03 연락처, 04 직업, 05 상태, 06 동의 |
| `column_name` | 변경항목 | varchar(50) | Y |  |  |  |
| `old_value` | 변경전값 | varchar(500) | Y |  |  |  |
| `new_value` | 변경후값 | varchar(500) | Y |  |  |  |
| `change_channel` | 변경채널 | varchar(2) | Y |  |  | 01 콜센터, 02 모바일앱, 03 홈페이지, 04 지점, 05 배치(공공데이터) |
| `changed_by` | 변경자 | varchar(30) | Y |  |  |  |

## product (상품)

### `product.product` — 보험상품

판매 상품 마스터(종신·정기·건강·암·연금·저축·변액·어린이·실손 등)  
구분: reference  
SF=1 예상 행수: 36

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `product_id` | 상품ID | integer |  | PK |  |  |
| `product_code` | 상품코드 | varchar(10) |  | UQ |  |  |
| `product_name` | 상품명 | varchar(200) |  |  |  |  |
| `product_category` | 상품분류 | varchar(2) |  |  |  | 01 종신, 02 정기, 03 CI/건강, 04 암, 05 연금, 06 저축, 07 변액, 08 어린이, 09 실손의료, 10 치아/간병, 11 단체 |
| `product_type` | 상품유형 | varchar(2) |  |  |  | 01 보장성, 02 저축성, 03 변액 |
| `participating_yn` | 배당여부 | char(1) |  |  |  | Y 유배당, N 무배당 기본값 'N' |
| `renewable_yn` | 갱신형여부 | char(1) |  |  |  | 기본값 'N' |
| `sales_start_date` | 판매개시일 | date |  |  |  |  |
| `sales_end_date` | 판매종료일 | date | Y |  |  |  |
| `product_status` | 상품상태 | varchar(2) |  |  |  | 01 판매중, 02 판매중지, 03 개발중 |
| `currency_code` | 통화코드 | char(3) |  |  |  | 기본값 'KRW' |
| `min_entry_age` | 최소가입연령 | smallint | Y |  |  |  |
| `max_entry_age` | 최대가입연령 | smallint | Y |  |  |  |
| `description` | 상품설명 | varchar(1000) | Y |  |  |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

참조하는 테이블: `product.product_version.product_id`, `product.underwriting_rule.product_id`, `underwriting.application.product_id`, `policy.policy.product_id`, `commission.commission_rate.product_id`, `accounting.ifrs17_contract_group.product_id`, `accounting.reserve_snapshot.product_id`(논리), `digital.premium_quote.product_id`, `digital.application_draft.product_id`, `digital.product_display.product_id`

### `product.product_version` — 상품버전

상품 개정(요율·약관 변경) 버전, 금감원 신고번호 관리  
구분: reference  
SF=1 예상 행수: 102

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `product_version_id` | 상품버전ID | integer |  | PK |  |  |
| `product_id` | 상품ID | integer |  | FK | `product.product.product_id` |  |
| `version_no` | 버전번호 | smallint |  |  |  |  |
| `version_name` | 버전명 | varchar(100) | Y |  |  | 예: 2024.04 개정 |
| `effective_from` | 적용시작일 | date |  |  |  |  |
| `effective_to` | 적용종료일 | date | Y |  |  |  |
| `filing_no` | 상품신고번호 | varchar(30) | Y |  |  |  |
| `assumed_interest_rate` | 예정이율 | numeric(6,4) | Y |  |  |  |
| `expense_loading_rate` | 예정사업비율 | numeric(6,4) | Y |  |  |  |
| `version_status` | 버전상태 | varchar(2) |  |  |  | 01 적용중, 02 종료 |

참조하는 테이블: `product.product_coverage.product_version_id`, `product.premium_rate.product_version_id`, `product.reserve_factor.product_version_id`, `product.product_document.product_version_id`, `underwriting.application.product_version_id`, `policy.policy.product_version_id`, `digital.premium_quote.product_version_id`

### `product.coverage` — 담보(급부)

주계약/특약 담보 마스터(사망·진단·수술·입원·장해·만기·연금·실손·납입면제·간병)  
구분: reference  
SF=1 예상 행수: 61

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `coverage_id` | 담보ID | integer |  | PK |  |  |
| `coverage_code` | 담보코드 | varchar(20) |  | UQ |  |  |
| `coverage_name` | 담보명 | varchar(200) |  |  |  |  |
| `coverage_type` | 담보구분 | varchar(2) |  |  |  | 01 주계약, 02 특약 |
| `benefit_type` | 급부유형 | varchar(2) |  |  |  | 01 사망, 02 진단, 03 수술, 04 입원, 05 장해, 06 만기/생존, 07 연금, 08 실손의료, 09 납입면제, 10 간병(LTC), 11 치아, 12 골절/화상 |
| `benefit_basis` | 급부산정기준 | varchar(2) |  |  |  | 01 정액, 02 실손, 03 일당 |
| `waiting_period_days` | 면책기간(일) | integer |  |  |  | 기본값 0 |
| `max_payment_count` | 최대지급횟수 | integer | Y |  |  |  |
| `renewable_yn` | 갱신형여부 | char(1) |  |  |  | 기본값 'N' |
| `renewal_cycle_years` | 갱신주기(년) | smallint | Y |  |  |  |
| `self_pay_rate` | 자기부담률 | numeric(5,2) | Y |  |  | 실손 담보에서 고객이 부담하는 비율(%). 급여 20, 비급여 30 |
| `self_pay_min` | 최소자기부담금 | numeric(12,0) | Y |  |  | 실손 통원 1회당 최소 공제액. 비율로 계산한 금액과 비교해 큰 쪽을 뺀다 |
| `description` | 담보설명 | varchar(500) | Y |  |  |  |

참조하는 테이블: `product.product_coverage.coverage_id`, `product.premium_rate.coverage_id`, `product.underwriting_rule.coverage_id`, `underwriting.application_coverage.coverage_id`, `underwriting.underwriting_decision.exclusion_coverage_id`, `policy.policy_coverage.coverage_id`, `claim.claim_coverage.coverage_id`, `digital.premium_quote_coverage.coverage_id`

### `product.product_coverage` — 상품담보구성

상품버전별 가입 가능 담보와 가입금액/연령 한도  
구분: reference  
SF=1 예상 행수: 574

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `product_version_id` | 상품버전ID | integer |  | PK,FK | `product.product_version.product_version_id` |  |
| `coverage_id` | 담보ID | integer |  | PK,FK | `product.coverage.coverage_id` |  |
| `is_mandatory` | 필수여부 | boolean |  |  |  | true=주계약(필수) 기본값 false |
| `min_sum_assured` | 최소가입금액 | numeric(15,0) | Y |  |  |  |
| `max_sum_assured` | 최대가입금액 | numeric(15,0) | Y |  |  |  |
| `default_sum_assured` | 기본가입금액 | numeric(15,0) | Y |  |  |  |
| `min_entry_age` | 최소가입연령 | smallint | Y |  |  |  |
| `max_entry_age` | 최대가입연령 | smallint | Y |  |  |  |
| `sort_order` | 정렬순서 | smallint | Y |  |  |  |

### `product.premium_rate` — 보험료율

상품버전·담보·성별·가입연령·보험기간·납입기간·흡연구분별 1,000원당 월보험료  
구분: reference  
SF=1 예상 행수: 316,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `rate_id` | 요율ID | bigint |  | PK |  |  |
| `product_version_id` | 상품버전ID | integer |  | FK | `product.product_version.product_version_id` |  |
| `coverage_id` | 담보ID | integer |  | FK | `product.coverage.coverage_id` |  |
| `gender` | 성별 | char(1) |  |  |  |  |
| `entry_age` | 가입연령 | smallint |  |  |  |  |
| `insurance_term` | 보험기간(년) | smallint |  |  |  | 999 = 종신 |
| `payment_term` | 납입기간(년) | smallint |  |  |  | 0 = 일시납 |
| `smoker_class` | 흡연구분 | char(1) |  |  |  | N 비흡연, S 흡연, A 통합 |
| `rate_per_1000` | 천원당보험료 | numeric(12,4) |  |  |  |  |
| `effective_from` | 적용시작일 | date |  |  |  |  |

### `product.risk_rate_table` — 위험률표

경험생명표(사망률) 및 질병 발생률 등 위험률  
구분: reference  
SF=1 예상 행수: 888

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `table_code` | 위험률표코드 | varchar(10) |  | PK |  |  |
| `gender` | 성별 | char(1) |  | PK |  |  |
| `age` | 연령 | smallint |  | PK |  |  |
| `risk_type` | 위험률유형 | varchar(2) |  |  |  | 01 사망률, 02 암발생률, 03 입원률, 04 수술률 |
| `rate_value` | 위험률 | numeric(10,8) |  |  |  |  |
| `effective_from` | 적용시작일 | date |  |  |  |  |

### `product.underwriting_rule` — 인수심사규칙

자동심사 규칙(연령/가입한도/직업/BMI/고지/흡연 등), 조건은 JSONB  
구분: reference  
SF=1 예상 행수: 20

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `rule_id` | 규칙ID | integer |  | PK |  |  |
| `rule_code` | 규칙코드 | varchar(20) |  | UQ |  |  |
| `rule_name` | 규칙명 | varchar(200) |  |  |  |  |
| `product_id` | 상품ID | integer | Y | FK | `product.product.product_id` | NULL = 전 상품 공통 |
| `coverage_id` | 담보ID | integer | Y | FK | `product.coverage.coverage_id` |  |
| `rule_type` | 규칙유형 | varchar(2) |  |  |  | 01 연령, 02 가입금액한도, 03 직업위험, 04 BMI, 05 고지사항, 06 누적가입금액, 07 흡연 |
| `condition_json` | 조건(JSON) | jsonb |  |  |  |  |
| `action_code` | 조치코드 | varchar(2) |  |  |  | 01 자동승인, 02 언더라이터심사, 03 의무심사(건강진단), 04 거절 |
| `priority` | 우선순위 | integer |  |  |  | 기본값 100 |
| `effective_from` | 적용시작일 | date |  |  |  |  |
| `effective_to` | 적용종료일 | date | Y |  |  |  |
| `use_yn` | 사용여부 | char(1) |  |  |  | 기본값 'Y' |

### `product.reserve_factor` — 준비금계수

상품버전·보험기간·납입기간·경과년도별 준비금율/해약환급률 계수  
구분: reference  
SF=1 예상 행수: 16,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `product_version_id` | 상품버전ID | integer |  | PK,FK | `product.product_version.product_version_id` |  |
| `insurance_term` | 보험기간(년) | smallint |  | PK |  | 999 는 종신 |
| `payment_term` | 납입기간(년) | smallint |  | PK |  | 0 은 일시납 |
| `policy_year` | 경과년도 | smallint |  | PK |  |  |
| `reserve_rate` | 준비금율 | numeric(8,6) |  |  |  | 납입보험료 누계 대비 준비금 비율 |
| `surrender_rate` | 해약환급률 | numeric(8,6) |  |  |  | 납입보험료 누계 대비 해약환급금 비율, 해약공제 반영 |

### `product.product_document` — 상품공시문서

상품버전별 약관·상품요약서·사업방법서·상품설명서(상품공시실 게시)  
구분: reference  
SF=1 예상 행수: 408

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `document_id` | 문서ID | integer |  | PK |  |  |
| `product_version_id` | 상품버전ID | integer |  | FK | `product.product_version.product_version_id` |  |
| `document_type` | 문서유형 | varchar(2) |  |  |  | 01 보험약관, 02 상품요약서, 03 사업방법서, 04 상품설명서 |
| `document_title` | 문서제목 | varchar(200) |  |  |  |  |
| `file_name` | 파일명 | varchar(200) |  |  |  |  |
| `page_count` | 쪽수 | integer | Y |  |  |  |
| `published_date` | 게시일 | date |  |  |  |  |
| `use_yn` | 게시여부 | char(1) |  |  |  | 기본값 'Y' |

## sales (영업조직)

### `sales.organization` — 영업조직

본사-사업본부-지역단-지점 계층 및 채널  
구분: master  
SF=1 예상 행수: 259

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `org_id` | 조직ID | integer |  | PK |  |  |
| `org_code` | 조직코드 | varchar(10) |  | UQ |  |  |
| `org_name` | 조직명 | varchar(100) |  |  |  |  |
| `org_level` | 조직레벨 | varchar(2) |  |  |  | 01 본사, 02 사업본부, 03 지역단, 04 지점 |
| `parent_org_id` | 상위조직ID | integer | Y | FK | `sales.organization.org_id` |  |
| `channel_type` | 채널유형 | varchar(2) |  |  |  | 01 전속FC, 02 GA, 03 방카슈랑스, 04 TM, 05 온라인/다이렉트, 06 법인영업 |
| `region_code` | 행정구역코드 | varchar(10) | Y | FK | `common.region.region_code` |  |
| `open_date` | 개설일 | date |  |  |  |  |
| `close_date` | 폐쇄일 | date | Y |  |  |  |
| `org_status` | 조직상태 | varchar(2) |  |  |  | 01 운영, 02 폐쇄 기본값 '01' |

참조하는 테이블: `common.app_user.org_id`, `sales.organization.parent_org_id`, `sales.agent.org_id`, `sales.agent_assignment_history.org_id`, `sales.sales_target.org_id`, `underwriting.application.org_id`, `policy.policy.org_id`, `commission.commission_ledger.org_id`(논리), `accounting.journal_entry.cost_center_org_id`(논리)

### `sales.agent` — 모집인(설계사)

전속FC/GA/방카/TM 등 모집인 마스터  
구분: master  
SF=1 예상 행수: 20,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `agent_id` | 모집인ID | integer |  | PK |  |  |
| `agent_code` | 모집인코드 | varchar(10) |  | UQ |  |  |
| `agent_name` | 모집인명 | varchar(50) |  |  |  |  |
| `org_id` | 소속조직ID | integer |  | FK | `sales.organization.org_id` |  |
| `channel_type` | 채널유형 | varchar(2) |  |  |  |  |
| `license_no` | 모집자격번호 | varchar(20) | Y |  |  |  |
| `variable_license_yn` | 변액자격여부 | char(1) |  |  |  | 기본값 'N' |
| `appointment_date` | 위촉일 | date |  |  |  |  |
| `termination_date` | 해촉일 | date | Y |  |  |  |
| `agent_status` | 모집인상태 | varchar(2) |  |  |  | 01 활동, 02 휴직, 03 해촉 |
| `agent_grade` | 모집인등급 | varchar(2) | Y |  |  | 01 신인, 02 일반, 03 우수, 04 MDRT |
| `birth_date` | 생년월일 | date | Y |  |  |  |
| `gender` | 성별 | char(1) | Y |  |  |  |
| `mobile_no` | 휴대폰번호 | varchar(20) | Y |  |  |  |
| `email` | 이메일 | varchar(100) | Y |  |  |  |
| `ga_company_name` | GA소속법인명 | varchar(100) | Y |  |  |  |
| `recruiter_agent_id` | 도입모집인ID | integer | Y | FK | `sales.agent.agent_id` |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

참조하는 테이블: `sales.agent.recruiter_agent_id`, `sales.agent_assignment_history.agent_id`, `underwriting.application.agent_id`, `policy.policy.agent_id`, `commission.commission_ledger.agent_id`(논리)

### `sales.agent_assignment_history` — 모집인소속이력

모집인의 조직 이동/소속 변경 이력  
구분: history  
SF=1 예상 행수: 29,500

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `assignment_id` | 소속이력ID | bigint |  | PK |  |  |
| `agent_id` | 모집인ID | integer |  | FK | `sales.agent.agent_id` |  |
| `org_id` | 조직ID | integer |  | FK | `sales.organization.org_id` |  |
| `from_date` | 소속시작일 | date |  |  |  |  |
| `to_date` | 소속종료일 | date | Y |  |  |  |
| `reason_code` | 변경사유 | varchar(2) | Y |  |  | 01 신규위촉, 02 조직개편, 03 전보, 04 승격 |

### `sales.sales_target` — 영업목표

조직·월별 신계약 건수/초회보험료/유지율 목표  
구분: master  
SF=1 예상 행수: 24,200

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `target_id` | 목표ID | bigint |  | PK |  |  |
| `org_id` | 조직ID | integer |  | FK | `sales.organization.org_id` |  |
| `target_month` | 목표월 | date |  |  |  |  |
| `target_type` | 목표유형 | varchar(2) |  |  |  | 01 신계약건수, 02 월납환산초회보험료, 03 13회차유지율 |
| `target_value` | 목표값 | numeric(18,2) |  |  |  |  |

## underwriting (청약/인수심사)

### `underwriting.application` — 청약

보험 청약서(계약자·피보험자·상품·납입조건) 및 인수 진행상태  
구분: transaction  
SF=1 예상 행수: 902,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `application_id` | 청약ID | bigint |  | PK |  |  |
| `application_no` | 청약번호 | varchar(20) |  | UQ |  |  |
| `product_id` | 상품ID | integer |  | FK | `product.product.product_id` |  |
| `product_version_id` | 상품버전ID | integer |  | FK | `product.product_version.product_version_id` |  |
| `policyholder_customer_id` | 계약자고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `insured_customer_id` | 피보험자고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `agent_id` | 모집인ID | integer |  | FK | `sales.agent.agent_id` |  |
| `org_id` | 모집조직ID | integer |  | FK | `sales.organization.org_id` |  |
| `channel_type` | 채널유형 | varchar(2) |  |  |  |  |
| `application_date` | 청약일 | date |  |  |  |  |
| `receipt_date` | 접수일 | date |  |  |  |  |
| `insurance_term` | 보험기간(년) | smallint |  |  |  |  |
| `payment_term` | 납입기간(년) | smallint |  |  |  |  |
| `payment_frequency` | 납입주기 | varchar(2) |  |  |  | 01 월납, 02 3월납, 03 6월납, 04 연납, 05 일시납 |
| `payment_method` | 납입방법 | varchar(2) |  |  |  | 01 자동이체, 02 신용카드, 03 지로, 04 가상계좌, 05 급여이체 |
| `main_sum_assured` | 주계약가입금액 | numeric(15,0) |  |  |  |  |
| `total_premium` | 합계보험료 | numeric(15,0) |  |  |  |  |
| `first_premium_paid_yn` | 초회보험료납입여부 | char(1) |  |  |  | 기본값 'N' |
| `first_premium_paid_at` | 초회보험료납입일시 | timestamptz | Y |  |  |  |
| `is_electronic_yn` | 전자청약여부 | char(1) |  |  |  | 기본값 'N' |
| `application_status` | 청약상태 | varchar(2) |  |  |  | 01 접수, 02 심사중, 03 승낙, 04 조건부승낙, 05 거절, 06 철회, 07 취소 |
| `decision_date` | 심사결정일 | date | Y |  |  |  |
| `underwriter_user_id` | 담당심사자ID | varchar(30) | Y | FK | `common.app_user.user_id` |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |
| `updated_at` | 수정일시 | timestamptz |  |  |  | 기본값 now() |

참조하는 테이블: `underwriting.application_coverage.application_id`, `underwriting.health_disclosure.application_id`, `underwriting.medical_exam.application_id`, `underwriting.underwriting_decision.application_id`, `underwriting.application_party.application_id`, `policy.policy.application_id`, `billing.payment_transaction.application_id`, `digital.premium_quote.application_id`, `digital.application_draft.application_id`

### `underwriting.application_coverage` — 청약담보

청약 시 선택한 주계약/특약 담보와 가입금액·보험료  
구분: transaction  
SF=1 예상 행수: 2,900,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `application_coverage_id` | 청약담보ID | bigint |  | PK |  |  |
| `application_id` | 청약ID | bigint |  | FK | `underwriting.application.application_id` |  |
| `coverage_id` | 담보ID | integer |  | FK | `product.coverage.coverage_id` |  |
| `sum_assured` | 가입금액 | numeric(15,0) |  |  |  |  |
| `premium` | 보험료 | numeric(12,0) |  |  |  |  |
| `insurance_term` | 보험기간(년) | smallint |  |  |  |  |
| `payment_term` | 납입기간(년) | smallint |  |  |  |  |

### `underwriting.health_disclosure` — 계약전알릴의무(고지)

피보험자의 병력·치료·직업·흡연 등 고지 질문 답변  
구분: transaction  
SF=1 예상 행수: 4,260,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `disclosure_id` | 고지ID | bigint |  | PK |  |  |
| `application_id` | 청약ID | bigint |  | FK | `underwriting.application.application_id` |  |
| `insured_customer_id` | 피보험자고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `question_code` | 질문코드 | varchar(10) |  |  |  | Q01 3개월내 진단/투약, Q02 1년내 추가검사, Q03 5년내 입원/수술, Q04 5년내 10대질병, Q05 현재 복용약, Q06 흡연, Q07 음주, Q08 위험직업/취미, Q09 장애, Q10 해외체류 계획, Q11 키·몸무게 |
| `answer_yn` | 답변여부 | char(1) |  |  |  |  |
| `detail_text` | 상세내용 | varchar(500) | Y |  |  |  |
| `disclosed_at` | 고지일시 | timestamptz |  |  |  |  |

### `underwriting.medical_exam` — 건강진단

방문/병원 건강진단 결과(BMI는 생성 컬럼)  
구분: transaction  
SF=1 예상 행수: 236,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `exam_id` | 건강진단ID | bigint |  | PK |  |  |
| `application_id` | 청약ID | bigint |  | FK | `underwriting.application.application_id` |  |
| `insured_customer_id` | 피보험자고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `exam_date` | 진단일 | date |  |  |  |  |
| `exam_type` | 진단유형 | varchar(2) |  |  |  | 01 방문검진(간호사), 02 병원검진, 03 건강검진결과 제출 |
| `hospital_name` | 검진기관명 | varchar(100) | Y |  |  |  |
| `height_cm` | 신장(cm) | numeric(5,1) | Y |  |  |  |
| `weight_kg` | 체중(kg) | numeric(5,1) | Y |  |  |  |
| `bmi` | BMI | numeric(4,1) | Y |  |  | 생성 컬럼 |
| `systolic_bp` | 수축기혈압 | smallint | Y |  |  |  |
| `diastolic_bp` | 이완기혈압 | smallint | Y |  |  |  |
| `fasting_glucose` | 공복혈당 | smallint | Y |  |  |  |
| `total_cholesterol` | 총콜레스테롤 | smallint | Y |  |  |  |
| `result_code` | 판정코드 | varchar(2) |  |  |  | 01 정상, 02 경계, 03 이상소견 |
| `remarks` | 비고 | varchar(500) | Y |  |  |  |

### `underwriting.underwriting_decision` — 인수심사결정

자동/언더라이터/의무심사 결과(표준체·할증·부담보·거절 등)  
구분: transaction  
SF=1 예상 행수: 918,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `decision_id` | 심사결정ID | bigint |  | PK |  |  |
| `application_id` | 청약ID | bigint |  | FK | `underwriting.application.application_id` |  |
| `decision_seq` | 심사차수 | smallint |  |  |  | 기본값 1 |
| `decision_type` | 심사유형 | varchar(2) |  |  |  | 01 자동심사, 02 언더라이터심사, 03 의무심사 |
| `underwriter_user_id` | 심사자ID | varchar(30) | Y | FK | `common.app_user.user_id` |  |
| `decision_code` | 결정코드 | varchar(2) |  |  |  | 01 표준체승낙, 02 할증승낙, 03 부담보승낙, 04 조건부(감액)승낙, 05 거절, 06 보류(추가서류), 07 연기 |
| `loading_rate` | 할증률(%) | numeric(5,2) | Y |  |  |  |
| `exclusion_coverage_id` | 부담보담보ID | integer | Y | FK | `product.coverage.coverage_id` |  |
| `exclusion_period_months` | 부담보기간(월) | smallint | Y |  |  |  |
| `applied_rule_ids` | 적용규칙ID목록 | integer[] | Y |  |  |  |
| `decided_at` | 결정일시 | timestamptz |  |  |  |  |
| `comments` | 심사의견 | varchar(1000) | Y |  |  |  |

### `underwriting.application_party` — 청약관계자

청약서에 지정한 수익자와 지정대리청구인. 계약이 성립하면 계약관계자로 옮긴다  
구분: transaction  
SF=1 예상 행수: 1,020,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `application_party_id` | 청약관계자ID | bigint |  | PK |  |  |
| `application_id` | 청약ID | bigint |  | FK | `underwriting.application.application_id` |  |
| `party_role` | 관계자역할 | varchar(2) |  |  |  | 04 사망수익자, 05 만기/생존수익자, 06 지정대리청구인 |
| `customer_id` | 고객ID | bigint | Y | FK | `customer.customer.customer_id` | 법정상속인으로 지정하면 NULL |
| `party_name` | 관계자명 | varchar(50) |  |  |  |  |
| `relation_to_insured` | 피보험자와의관계 | varchar(2) |  |  |  |  |
| `beneficiary_share_rate` | 수익자지분율(%) | numeric(5,2) | Y |  |  |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

### `underwriting.disclosure_question` — 고지질문

계약 전 알릴의무 질문의 원문과 안내문, 상품유형별 적용 여부  
구분: reference  
SF=1 예상 행수: 11

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `question_code` | 질문코드 | varchar(10) |  | PK |  |  |
| `question_text` | 질문내용 | varchar(500) |  |  |  |  |
| `help_text` | 안내문 | varchar(500) | Y |  |  |  |
| `detail_prompt` | 상세입력안내 | varchar(200) | Y |  |  | '예' 라고 답했을 때 상세 내용을 묻는 문구 |
| `answer_type` | 답변형식 | varchar(2) |  |  |  | 01 예/아니오, 02 수치입력 |
| `protection_yn` | 보장성적용여부 | char(1) |  |  |  | 기본값 'Y' |
| `savings_yn` | 저축성적용여부 | char(1) |  |  |  | 기본값 'N' |
| `sort_order` | 정렬순서 | smallint |  |  |  |  |
| `use_yn` | 사용여부 | char(1) |  |  |  | 기본값 'Y' |

## policy (보험계약/보전)

### `policy.policy` — 보험계약

성립된 보험계약 마스터(계약일·책임개시·만기·납입조건·상태)  
구분: master  
SF=1 예상 행수: 814,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `policy_id` | 계약ID | bigint |  | PK |  |  |
| `policy_no` | 증권번호 | varchar(20) |  | UQ |  |  |
| `application_id` | 청약ID | bigint |  | UQ,FK | `underwriting.application.application_id` |  |
| `product_id` | 상품ID | integer |  | FK | `product.product.product_id` |  |
| `product_version_id` | 상품버전ID | integer |  | FK | `product.product_version.product_version_id` |  |
| `policyholder_customer_id` | 계약자고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `insured_customer_id` | 피보험자고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `agent_id` | 모집인ID | integer |  | FK | `sales.agent.agent_id` |  |
| `org_id` | 모집조직ID | integer |  | FK | `sales.organization.org_id` |  |
| `channel_type` | 채널유형 | varchar(2) |  |  |  |  |
| `ifrs17_group_id` | IFRS17계약그룹ID | integer | Y | FK | `accounting.ifrs17_contract_group.group_id` |  |
| `contract_date` | 계약일 | date |  |  |  |  |
| `issue_date` | 증권발행일 | date | Y |  |  |  |
| `effective_date` | 책임개시일 | date |  |  |  |  |
| `maturity_date` | 만기일 | date | Y |  |  | 종신은 NULL |
| `payment_end_date` | 납입완료예정일 | date | Y |  |  |  |
| `insurance_term` | 보험기간(년) | smallint |  |  |  |  |
| `payment_term` | 납입기간(년) | smallint |  |  |  |  |
| `payment_frequency` | 납입주기 | varchar(2) |  |  |  |  |
| `payment_method` | 납입방법 | varchar(2) |  |  |  |  |
| `premium_amount` | 회당보험료 | numeric(15,0) |  |  |  |  |
| `annualized_premium` | 연환산보험료 | numeric(15,0) |  |  |  |  |
| `main_sum_assured` | 주계약가입금액 | numeric(15,0) |  |  |  |  |
| `policy_status` | 계약상태 | varchar(2) |  |  |  | 01 정상(유지), 02 납입완료, 03 실효, 04 해지, 05 만기, 06 소멸(사망), 07 청약철회/취소 |
| `status_changed_date` | 상태변경일 | date | Y |  |  |  |
| `lapse_date` | 실효일 | date | Y |  |  |  |
| `termination_date` | 종료일 | date | Y |  |  | 해지/만기/소멸일 |
| `termination_reason_code` | 종료사유 | varchar(2) | Y |  |  | 01 임의해지, 02 실효후해지, 03 만기, 04 사망, 05 청약철회, 06 고지의무위반 |
| `paid_installments` | 납입회차 | integer |  |  |  | 기본값 0 |
| `accumulated_premium` | 납입보험료누계 | numeric(18,0) |  |  |  | 기본값 0 |
| `cash_value` | 해약환급금(최근산출) | numeric(15,0) | Y |  |  |  |
| `reinstatement_count` | 부활횟수 | smallint |  |  |  | 기본값 0 |
| `currency_code` | 통화코드 | char(3) |  |  |  | 기본값 'KRW' |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |
| `updated_at` | 수정일시 | timestamptz |  |  |  | 기본값 now() |

참조하는 테이블: `policy.policy_party.policy_id`, `policy.policy_coverage.policy_id`, `policy.policy_status_history.policy_id`(논리), `policy.policy_change.policy_id`(논리), `policy.policy_loan.policy_id`, `policy.policy_loan_transaction.policy_id`(논리), `policy.surrender.policy_id`, `policy.reinstatement.policy_id`, `policy.certificate_issue.policy_id`, `billing.payment_account.policy_id`, `billing.premium_payment.policy_id`(논리), `billing.premium_refund.policy_id`, `billing.lapse_notice.policy_id`, `billing.payment_transaction.policy_id`, `claim.claim.policy_id`, `claim.claim_payment.policy_id`(논리), `commission.commission_ledger.policy_id`(논리), `reinsurance.cession.policy_id`, `reinsurance.cession_premium.policy_id`(논리), `accounting.journal_entry.policy_id`(논리), `accounting.reserve_snapshot.policy_id`(논리), `service.contact_history.policy_id`(논리), `service.complaint.policy_id`, `digital.inquiry.policy_id`

### `policy.policy_party` — 계약관계자

계약자/주피보험자/종피보험자/수익자/지정대리청구인 등 계약 관계자  
구분: master  
SF=1 예상 행수: 2,640,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `policy_party_id` | 계약관계자ID | bigint |  | PK |  |  |
| `policy_id` | 계약ID | bigint |  | FK | `policy.policy.policy_id` |  |
| `customer_id` | 고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `party_role` | 관계자역할 | varchar(2) |  |  |  | 01 계약자, 02 주피보험자, 03 종피보험자, 04 사망수익자, 05 만기/생존수익자, 06 지정대리청구인, 07 친권자/법정대리인 |
| `beneficiary_share_rate` | 수익자지분율(%) | numeric(5,2) | Y |  |  |  |
| `beneficiary_order` | 수익자순위 | smallint | Y |  |  |  |
| `relation_to_insured` | 피보험자와의관계 | varchar(2) | Y |  |  | 01 본인, 02 배우자, 03 자녀, 04 부모, 05 형제자매, 06 법정상속인, 07 기타 |
| `valid_from` | 유효시작일 | date |  |  |  |  |
| `valid_to` | 유효종료일 | date | Y |  |  |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

### `policy.policy_coverage` — 계약담보

계약에 부가된 주계약/특약 담보별 가입금액·보험료·상태  
구분: master  
SF=1 예상 행수: 2,620,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `policy_coverage_id` | 계약담보ID | bigint |  | PK |  |  |
| `policy_id` | 계약ID | bigint |  | FK | `policy.policy.policy_id` |  |
| `coverage_id` | 담보ID | integer |  | FK | `product.coverage.coverage_id` |  |
| `sum_assured` | 가입금액 | numeric(15,0) |  |  |  |  |
| `premium` | 담보보험료 | numeric(12,0) |  |  |  |  |
| `insurance_term` | 보험기간(년) | smallint |  |  |  |  |
| `payment_term` | 납입기간(년) | smallint |  |  |  |  |
| `coverage_start_date` | 보장개시일 | date |  |  |  |  |
| `coverage_end_date` | 보장종료일 | date | Y |  |  |  |
| `coverage_status` | 담보상태 | varchar(2) |  |  |  | 01 유효, 02 해지, 03 소멸, 04 만기 |
| `loading_rate` | 할증률(%) | numeric(5,2) | Y |  |  |  |
| `exclusion_yn` | 부담보여부 | char(1) |  |  |  | 기본값 'N' |
| `exclusion_end_date` | 부담보종료일 | date | Y |  |  |  |
| `renewal_count` | 갱신횟수 | smallint |  |  |  | 기본값 0 |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

참조하는 테이블: `claim.claim_coverage.policy_coverage_id`, `reinsurance.cession.policy_coverage_id`

### `policy.policy_status_history` — 계약상태이력

계약 상태 전이(성립→실효→부활→해지 등) 이력 (월별 RANGE 파티션)  
구분: history  
SF=1 예상 행수: 1,160,000  
파티션: RANGE(changed_at) 월별 2019-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `history_id` | 이력ID | bigint |  | PK |  |  |
| `policy_id` | 계약ID | bigint |  |  | `policy.policy.policy_id (논리)` |  |
| `changed_at` | 변경일시 | timestamptz |  | PK |  |  |
| `old_status` | 변경전상태 | varchar(2) | Y |  |  |  |
| `new_status` | 변경후상태 | varchar(2) |  |  |  |  |
| `reason_code` | 사유코드 | varchar(2) | Y |  |  |  |
| `reason_detail` | 사유상세 | varchar(200) | Y |  |  |  |
| `changed_by` | 변경자 | varchar(30) | Y |  |  | 사용자ID 또는 배치명 |

### `policy.policy_change` — 계약변경(보전)

계약자/수익자/납입방법/감액/특약해지/부활 등 보전 처리 내역, 변경 전후 값 JSONB (월별 RANGE 파티션)  
구분: history  
SF=1 예상 행수: 618,000  
파티션: RANGE(requested_at) 월별 2019-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `change_id` | 변경ID | bigint |  | PK |  |  |
| `policy_id` | 계약ID | bigint |  |  | `policy.policy.policy_id (논리)` |  |
| `change_type` | 변경유형 | varchar(2) |  |  |  | 01 계약자변경, 02 수익자변경, 03 납입방법변경, 04 자동이체계좌변경, 05 보험료감액, 06 특약해지, 07 부활, 08 주소/연락처변경, 09 납입주기변경, 10 연금개시신청, 11 증권재발행, 12 담보추가 |
| `requested_at` | 신청일시 | timestamptz |  | PK |  |  |
| `effective_date` | 변경효력일 | date | Y |  |  |  |
| `change_status` | 처리상태 | varchar(2) |  |  |  | 01 접수, 02 처리완료, 03 반려, 04 취소 |
| `request_channel` | 신청채널 | varchar(2) | Y |  |  | 01 콜센터, 02 모바일앱, 03 홈페이지, 04 지점, 05 설계사 |
| `before_value` | 변경전값 | jsonb | Y |  |  |  |
| `after_value` | 변경후값 | jsonb | Y |  |  |  |
| `handled_by` | 처리자 | varchar(30) | Y |  |  |  |
| `completed_at` | 처리완료일시 | timestamptz | Y |  |  |  |

### `policy.policy_loan` — 약관대출

해약환급금 범위 내 약관대출 원장  
구분: transaction  
SF=1 예상 행수: 18,200

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `loan_id` | 대출ID | bigint |  | PK |  |  |
| `loan_no` | 대출번호 | varchar(20) |  | UQ |  |  |
| `policy_id` | 계약ID | bigint |  | FK | `policy.policy.policy_id` |  |
| `loan_date` | 대출실행일 | date |  |  |  |  |
| `loan_amount` | 대출원금 | numeric(15,0) |  |  |  |  |
| `interest_rate` | 대출이율(%) | numeric(6,4) |  |  |  |  |
| `outstanding_balance` | 대출잔액 | numeric(15,0) |  |  |  |  |
| `accrued_interest` | 미수이자 | numeric(15,0) |  |  |  | 기본값 0 |
| `loan_status` | 대출상태 | varchar(2) |  |  |  | 01 정상, 02 완제, 03 연체, 04 상계처리 |
| `repaid_date` | 완제일 | date | Y |  |  |  |
| `last_interest_date` | 최종이자납입일 | date | Y |  |  |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

참조하는 테이블: `policy.policy_loan_transaction.loan_id`(논리)

### `policy.policy_loan_transaction` — 약관대출거래이력

대출실행/원금상환/이자납입/상계 거래 (월별 RANGE 파티션)  
구분: history  
SF=1 예상 행수: 120,000  
파티션: RANGE(txn_at) 월별 2019-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `txn_id` | 거래ID | bigint |  | PK |  |  |
| `loan_id` | 대출ID | bigint |  |  | `policy.policy_loan.loan_id (논리)` |  |
| `policy_id` | 계약ID | bigint |  |  | `policy.policy.policy_id (논리)` |  |
| `txn_at` | 거래일시 | timestamptz |  | PK |  |  |
| `txn_type` | 거래유형 | varchar(2) |  |  |  | 01 대출실행, 02 원금상환, 03 이자납입, 04 이자원가산입, 05 상계 |
| `amount` | 거래금액 | numeric(15,0) |  |  |  |  |
| `balance_after` | 거래후잔액 | numeric(15,0) |  |  |  |  |
| `channel_code` | 거래채널 | varchar(2) | Y |  |  |  |

### `policy.surrender` — 해지(해약)

임의해지/실효후해지/청약철회 등 계약 해지 및 해약환급금 지급  
구분: transaction  
SF=1 예상 행수: 213,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `surrender_id` | 해지ID | bigint |  | PK |  |  |
| `policy_id` | 계약ID | bigint |  | FK | `policy.policy.policy_id` |  |
| `surrender_date` | 해지일 | date |  |  |  |  |
| `surrender_type` | 해지유형 | varchar(2) |  |  |  | 01 임의해지, 02 실효후해지, 03 청약철회, 04 품질보증해지, 05 고지의무위반해지 |
| `reserve_amount` | 해지시준비금 | numeric(15,0) |  |  |  |  |
| `surrender_charge` | 해약공제액 | numeric(15,0) |  |  |  | 기본값 0 |
| `loan_offset_amount` | 대출상계액 | numeric(15,0) |  |  |  | 기본값 0 |
| `unpaid_premium_offset` | 미납보험료상계액 | numeric(15,0) |  |  |  | 기본값 0 |
| `paid_amount` | 실지급액 | numeric(15,0) |  |  |  |  |
| `paid_at` | 지급일시 | timestamptz | Y |  |  |  |
| `bank_code` | 은행코드 | varchar(3) | Y |  |  |  |
| `account_no_masked` | 계좌번호마스킹 | varchar(30) | Y |  |  |  |
| `reason_code` | 해지사유 | varchar(2) | Y |  |  | 01 경제적사유, 02 타상품가입, 03 보장불필요, 04 불만, 05 기타 |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

### `policy.reinstatement` — 부활

실효 계약의 부활(연체보험료·이자 납입, 재심사)  
구분: transaction  
SF=1 예상 행수: 8,080

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `reinstatement_id` | 부활ID | bigint |  | PK |  |  |
| `policy_id` | 계약ID | bigint |  | FK | `policy.policy.policy_id` |  |
| `lapse_date` | 실효일 | date |  |  |  |  |
| `reinstatement_date` | 부활일 | date |  |  |  |  |
| `overdue_premium` | 연체보험료 | numeric(15,0) |  |  |  |  |
| `overdue_interest` | 연체이자 | numeric(15,0) |  |  |  | 기본값 0 |
| `uw_required_yn` | 재심사필요여부 | char(1) |  |  |  | 기본값 'N' |
| `reinstatement_status` | 부활상태 | varchar(2) |  |  |  | 01 신청, 02 승인, 03 거절 |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

### `policy.certificate_issue` — 증명서발급이력

보험증권·납입증명서·가입확인서 발급 내역  
구분: transaction  
SF=1 예상 행수: 124,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `certificate_id` | 발급ID | bigint |  | PK |  |  |
| `certificate_no` | 발급번호 | varchar(20) |  | UQ |  |  |
| `policy_id` | 계약ID | bigint |  | FK | `policy.policy.policy_id` |  |
| `customer_id` | 신청고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `certificate_type` | 증명서유형 | varchar(2) |  |  |  | 01 보험증권, 02 보험료납입증명서, 03 보험가입확인서, 04 해약환급금확인서 |
| `target_year` | 대상연도 | smallint | Y |  |  | 납입증명서의 납입연도 |
| `issue_channel` | 발급채널 | varchar(2) |  |  |  | 01 콜센터, 02 모바일앱, 03 홈페이지, 04 지점, 05 설계사 |
| `issued_at` | 발급일시 | timestamptz |  |  |  |  |

## billing (수납)

### `billing.payment_account` — 납입계좌

자동이체 계좌/신용카드 등 보험료 결제수단(마스킹 저장)  
구분: master  
SF=1 예상 행수: 766,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `account_id` | 납입계좌ID | bigint |  | PK |  |  |
| `policy_id` | 계약ID | bigint |  | FK | `policy.policy.policy_id` |  |
| `customer_id` | 예금주고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `payment_method` | 결제수단 | varchar(2) |  |  |  | 01 자동이체, 02 신용카드, 05 급여이체 |
| `bank_code` | 은행/카드사코드 | varchar(3) | Y |  |  |  |
| `bank_name` | 은행/카드사명 | varchar(50) | Y |  |  |  |
| `account_no_masked` | 계좌/카드번호마스킹 | varchar(30) |  |  |  |  |
| `account_no_hash` | 계좌/카드번호해시 | varchar(64) | Y |  |  |  |
| `holder_name` | 예금주명 | varchar(50) | Y |  |  |  |
| `transfer_day` | 이체일 | smallint | Y |  |  | 5, 10, 15, 20, 25 |
| `is_active` | 사용중여부 | boolean |  |  |  | 기본값 true |
| `valid_from` | 유효시작일 | date |  |  |  |  |
| `valid_to` | 유효종료일 | date | Y |  |  |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

### `billing.premium_payment` — 보험료수납이력

계약별 회차(납입기일) 단위 수납 원장 — 수납/미납/면제/유예 (월별 RANGE 파티션, 최대 볼륨)  
구분: history  
SF=1 예상 행수: 10,300,000  
파티션: RANGE(due_date) 월별 2024-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `payment_id` | 수납ID | bigint |  | PK |  |  |
| `policy_id` | 계약ID | bigint |  |  | `policy.policy.policy_id (논리)` |  |
| `installment_no` | 납입회차 | integer |  |  |  |  |
| `due_date` | 납입기일 | date |  | PK |  |  |
| `premium_amount` | 청구보험료 | numeric(12,0) |  |  |  |  |
| `paid_amount` | 수납금액 | numeric(12,0) |  |  |  | 기본값 0 |
| `payment_status` | 수납상태 | varchar(2) |  |  |  | 01 수납완료, 02 미납, 03 부분납, 04 납입면제, 05 유예, 06 환급/취소 |
| `paid_at` | 수납일시 | timestamptz | Y |  |  |  |
| `payment_method` | 납입방법 | varchar(2) |  |  |  |  |
| `bank_code` | 은행/카드사코드 | varchar(3) | Y |  |  |  |
| `receipt_no` | 영수번호 | varchar(30) | Y |  |  |  |
| `retry_count` | 재출금시도횟수 | smallint |  |  |  | 기본값 0 |
| `arrears_days` | 연체일수 | smallint |  |  |  | 기본값 0 |

참조하는 테이블: `billing.premium_refund.payment_id`(논리)

### `billing.premium_refund` — 보험료환급

과납/청약철회/무효 등에 따른 보험료 환급  
구분: transaction  
SF=1 예상 행수: 31,100

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `refund_id` | 환급ID | bigint |  | PK |  |  |
| `policy_id` | 계약ID | bigint |  | FK | `policy.policy.policy_id` |  |
| `payment_id` | 원수납ID | bigint | Y |  | `billing.premium_payment.payment_id (논리)` |  |
| `refund_type` | 환급유형 | varchar(2) |  |  |  | 01 과납환급, 02 청약철회환급, 03 계약무효환급, 04 감액환급 |
| `refund_amount` | 환급금액 | numeric(15,0) |  |  |  |  |
| `requested_at` | 요청일시 | timestamptz |  |  |  |  |
| `paid_at` | 지급일시 | timestamptz | Y |  |  |  |
| `refund_status` | 환급상태 | varchar(2) |  |  |  | 01 요청, 02 지급완료, 03 반려 |
| `bank_code` | 은행코드 | varchar(3) | Y |  |  |  |
| `account_no_masked` | 계좌번호마스킹 | varchar(30) | Y |  |  |  |

### `billing.lapse_notice` — 납입최고/실효통지

미납 계약에 대한 납입안내·최고(독촉)·실효예고·실효통지 발송 이력  
구분: transaction  
SF=1 예상 행수: 372,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `notice_id` | 통지ID | bigint |  | PK |  |  |
| `policy_id` | 계약ID | bigint |  | FK | `policy.policy.policy_id` |  |
| `notice_type` | 통지유형 | varchar(2) |  |  |  | 01 납입안내, 02 납입최고(독촉), 03 실효예고, 04 실효통지 |
| `notice_date` | 통지일 | date |  |  |  |  |
| `delivery_channel` | 발송채널 | varchar(2) |  |  |  | 01 우편, 02 SMS, 03 이메일, 04 알림톡 |
| `delivered_yn` | 도달여부 | char(1) |  |  |  | 기본값 'Y' |
| `unpaid_installments` | 미납회차수 | smallint |  |  |  |  |
| `unpaid_amount` | 미납금액 | numeric(15,0) |  |  |  |  |

### `billing.payment_transaction` — 온라인결제거래

홈페이지·앱에서 실시간으로 처리한 결제의 승인·실패 내역  
구분: transaction  
SF=1 예상 행수: 349,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `payment_txn_id` | 결제거래ID | bigint |  | PK |  |  |
| `txn_no` | 결제번호 | varchar(24) |  | UQ |  |  |
| `customer_id` | 고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `policy_id` | 계약ID | bigint | Y | FK | `policy.policy.policy_id` |  |
| `application_id` | 청약ID | bigint | Y | FK | `underwriting.application.application_id` |  |
| `payment_purpose` | 결제목적 | varchar(2) |  |  |  | 01 초회보험료, 02 계속보험료, 03 부활보험료, 04 약관대출상환 |
| `payment_method` | 결제수단 | varchar(2) |  |  |  | 01 계좌이체, 02 신용카드, 03 간편결제 |
| `bank_code` | 은행/카드사코드 | varchar(3) | Y |  |  |  |
| `account_no_masked` | 계좌/카드번호마스킹 | varchar(30) | Y |  |  |  |
| `amount` | 결제금액 | numeric(15,0) |  |  |  |  |
| `txn_status` | 거래상태 | varchar(2) |  |  |  | 01 승인, 02 실패, 03 취소 |
| `approval_no` | 승인번호 | varchar(20) | Y |  |  |  |
| `result_message` | 결과메시지 | varchar(200) | Y |  |  |  |
| `access_channel` | 접속채널 | varchar(2) |  |  |  | 01 PC웹, 02 모바일웹, 03 모바일앱 |
| `requested_at` | 요청일시 | timestamptz |  |  |  |  |
| `approved_at` | 승인일시 | timestamptz | Y |  |  |  |

## claim (보험금지급)

### `claim.claim` — 보험금청구(사고접수)

사망/진단/수술/입원/장해/만기/연금 등 보험금 청구 접수 및 처리상태  
구분: transaction  
SF=1 예상 행수: 112,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `claim_id` | 청구ID | bigint |  | PK |  |  |
| `claim_no` | 청구번호 | varchar(20) |  | UQ |  |  |
| `policy_id` | 계약ID | bigint |  | FK | `policy.policy.policy_id` |  |
| `insured_customer_id` | 피보험자고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `claimant_customer_id` | 청구인고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `claim_type` | 청구유형 | varchar(2) |  |  |  | 01 사망, 02 진단, 03 수술, 04 입원, 05 장해, 06 만기, 07 생존/축하금, 08 연금, 09 실손의료, 10 납입면제 |
| `accident_date` | 사고/진단일 | date |  |  |  |  |
| `accident_type` | 사고유형 | varchar(2) |  |  |  | 01 질병, 02 상해(재해), 03 교통사고, 04 만기/생존 |
| `diagnosis_code` | 진단코드(KCD) | varchar(10) | Y |  |  |  |
| `hospital_name` | 병원명 | varchar(100) | Y |  |  |  |
| `receipt_date` | 접수일 | date |  |  |  |  |
| `receipt_channel` | 접수채널 | varchar(2) |  |  |  | 01 모바일앱, 02 콜센터, 03 방문, 04 팩스/우편, 05 설계사, 06 홈페이지 |
| `claimed_amount` | 청구금액 | numeric(15,0) |  |  |  |  |
| `approved_amount` | 승인금액 | numeric(15,0) | Y |  |  |  |
| `paid_amount` | 지급금액 | numeric(15,0) | Y |  |  |  |
| `claim_status` | 청구상태 | varchar(2) |  |  |  | 01 접수, 02 심사중, 03 조사중, 04 지급결정, 05 지급완료, 06 부지급, 07 일부지급, 08 취하 |
| `decision_date` | 결정일 | date | Y |  |  |  |
| `adjuster_user_id` | 보상담당자ID | varchar(30) | Y | FK | `common.app_user.user_id` |  |
| `fraud_suspicion_yn` | 사기의심여부 | char(1) |  |  |  | 기본값 'N' |
| `accident_detail` | 사고내용 | varchar(500) | Y |  |  | 청구인이 적은 사고·진단 경위 |
| `payout_bank_code` | 수령은행코드 | varchar(3) | Y |  |  |  |
| `payout_account_no_masked` | 수령계좌번호마스킹 | varchar(30) | Y |  |  |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |
| `updated_at` | 수정일시 | timestamptz |  |  |  | 기본값 now() |

참조하는 테이블: `claim.claim_coverage.claim_id`, `claim.claim_document.claim_id`, `claim.claim_assessment.claim_id`, `claim.claim_investigation.claim_id`, `claim.claim_payment.claim_id`(논리), `service.complaint.claim_id`

### `claim.claim_coverage` — 청구담보

청구 건의 담보별 청구/사정/승인 금액 및 면부책 판단  
구분: transaction  
SF=1 예상 행수: 115,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `claim_coverage_id` | 청구담보ID | bigint |  | PK |  |  |
| `claim_id` | 청구ID | bigint |  | FK | `claim.claim.claim_id` |  |
| `policy_coverage_id` | 계약담보ID | bigint |  | FK | `policy.policy_coverage.policy_coverage_id` |  |
| `coverage_id` | 담보ID | integer |  | FK | `product.coverage.coverage_id` |  |
| `medical_expense` | 본인부담의료비 | numeric(15,0) | Y |  |  | 실손 담보만. 영수증에서 고객이 실제로 낸 금액. 자기부담금을 빼면 청구금액이 된다 |
| `claimed_amount` | 청구금액 | numeric(15,0) |  |  |  |  |
| `assessed_amount` | 사정금액 | numeric(15,0) | Y |  |  |  |
| `approved_amount` | 승인금액 | numeric(15,0) | Y |  |  |  |
| `assessment_result` | 사정결과 | varchar(2) | Y |  |  | 01 지급, 02 일부지급, 03 부지급, 04 면책 |
| `rejection_reason_code` | 부지급사유 | varchar(2) | Y |  |  | 01 면책기간, 02 고지의무위반, 03 보장범위외, 04 서류미비, 05 중복청구 |

### `claim.claim_document` — 청구서류

청구서/진단서/영수증/사망진단서 등 접수 서류 메타데이터  
구분: transaction  
SF=1 예상 행수: 489,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `document_id` | 서류ID | bigint |  | PK |  |  |
| `claim_id` | 청구ID | bigint |  | FK | `claim.claim.claim_id` |  |
| `document_type` | 서류유형 | varchar(2) |  |  |  | 01 청구서, 02 진단서, 03 진료비영수증, 04 입퇴원확인서, 05 수술확인서, 06 사망진단서, 07 가족관계증명서, 08 신분증, 09 통장사본, 10 기타 |
| `file_name` | 파일명 | varchar(200) |  |  |  |  |
| `file_size_bytes` | 파일크기(byte) | integer | Y |  |  |  |
| `storage_path` | 저장경로 | varchar(300) | Y |  |  |  |
| `received_at` | 접수일시 | timestamptz |  |  |  |  |
| `verified_yn` | 검증여부 | char(1) |  |  |  | 기본값 'N' |
| `verified_by` | 검증자 | varchar(30) | Y |  |  |  |

### `claim.claim_assessment` — 보험금심사

자동/심사자/의료자문/손해사정 단계별 심사 결과  
구분: transaction  
SF=1 예상 행수: 120,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `assessment_id` | 심사ID | bigint |  | PK |  |  |
| `claim_id` | 청구ID | bigint |  | FK | `claim.claim.claim_id` |  |
| `assessment_seq` | 심사차수 | smallint |  |  |  | 기본값 1 |
| `assessment_type` | 심사유형 | varchar(2) |  |  |  | 01 자동심사, 02 심사자심사, 03 의료자문, 04 손해사정 |
| `assessor_user_id` | 심사자ID | varchar(30) | Y | FK | `common.app_user.user_id` |  |
| `assessment_result` | 심사결과 | varchar(2) |  |  |  | 01 지급, 02 일부지급, 03 부지급, 04 추가조사, 05 보류 |
| `approved_amount` | 승인금액 | numeric(15,0) | Y |  |  |  |
| `medical_advice_yn` | 의료자문여부 | char(1) |  |  |  | 기본값 'N' |
| `assessed_at` | 심사일시 | timestamptz |  |  |  |  |
| `comments` | 심사의견 | varchar(1000) | Y |  |  |  |

### `claim.claim_investigation` — 사고조사

현장/의료기록/특별(SIU) 조사 결과  
구분: transaction  
SF=1 예상 행수: 4,490

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `investigation_id` | 조사ID | bigint |  | PK |  |  |
| `claim_id` | 청구ID | bigint |  | FK | `claim.claim.claim_id` |  |
| `investigator_user_id` | 조사자ID | varchar(30) | Y | FK | `common.app_user.user_id` |  |
| `investigation_type` | 조사유형 | varchar(2) |  |  |  | 01 현장조사, 02 의료기록조사, 03 특별조사(SIU), 04 외부위탁조사 |
| `start_date` | 조사시작일 | date |  |  |  |  |
| `end_date` | 조사종료일 | date | Y |  |  |  |
| `result_code` | 조사결과 | varchar(2) | Y |  |  | 01 이상없음, 02 고지의무위반, 03 보험사기의심, 04 사고경위불일치, 05 진행중 |
| `result_summary` | 조사결과요약 | varchar(2000) | Y |  |  |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

### `claim.claim_payment` — 보험금지급이력

보험금/가지급금/지연이자/환수 지급 트랜잭션 (월별 RANGE 파티션)  
구분: history  
SF=1 예상 행수: 110,000  
파티션: RANGE(paid_at) 월별 2019-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `payment_id` | 지급ID | bigint |  | PK |  |  |
| `claim_id` | 청구ID | bigint |  |  | `claim.claim.claim_id (논리)` |  |
| `policy_id` | 계약ID | bigint |  |  | `policy.policy.policy_id (논리)` |  |
| `paid_at` | 지급일시 | timestamptz |  | PK |  |  |
| `payment_seq` | 지급차수 | smallint |  |  |  | 기본값 1 |
| `payment_type` | 지급유형 | varchar(2) |  |  |  | 01 보험금, 02 가지급금, 03 지연이자, 04 추가지급, 05 환수(음수) |
| `amount` | 지급금액 | numeric(15,0) |  |  |  |  |
| `withholding_tax` | 원천징수세액 | numeric(15,0) |  |  |  | 기본값 0 |
| `net_amount` | 실지급액 | numeric(15,0) |  |  |  |  |
| `payee_customer_id` | 수령인고객ID | bigint |  |  | `customer.customer.customer_id (논리)` |  |
| `bank_code` | 은행코드 | varchar(3) | Y |  |  |  |
| `account_no_masked` | 계좌번호마스킹 | varchar(30) | Y |  |  |  |
| `payment_status` | 지급상태 | varchar(2) |  |  |  | 01 지급완료, 02 지급실패, 03 반환 |

## commission (수수료)

### `commission.commission_rate` — 수수료율

상품·채널·수수료유형·경과년도별 모집수수료율  
구분: reference  
SF=1 예상 행수: 900

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `rate_id` | 수수료율ID | integer |  | PK |  |  |
| `product_id` | 상품ID | integer |  | FK | `product.product.product_id` |  |
| `channel_type` | 채널유형 | varchar(2) |  |  |  |  |
| `commission_type` | 수수료유형 | varchar(2) |  |  |  | 01 초년도(신계약)수수료, 02 계속(유지)수수료, 03 유지율보너스, 04 환수 |
| `policy_year` | 경과년도 | smallint |  |  |  |  |
| `rate` | 수수료율(%) | numeric(7,4) |  |  |  | 월납보험료 대비 % |
| `effective_from` | 적용시작일 | date |  |  |  |  |
| `effective_to` | 적용종료일 | date | Y |  |  |  |

### `commission.commission_ledger` — 수수료원장

모집인·계약·정산월별 수수료 계산/확정/지급/환수 원장 (월별 RANGE 파티션)  
구분: history  
SF=1 예상 행수: 4,210,000  
파티션: RANGE(settlement_month) 월별 2024-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `ledger_id` | 원장ID | bigint |  | PK |  |  |
| `agent_id` | 모집인ID | integer |  |  | `sales.agent.agent_id (논리)` |  |
| `org_id` | 조직ID | integer |  |  | `sales.organization.org_id (논리)` |  |
| `policy_id` | 계약ID | bigint |  |  | `policy.policy.policy_id (논리)` |  |
| `settlement_month` | 정산월 | date |  | PK |  | 해당 월 1일 |
| `commission_type` | 수수료유형 | varchar(2) |  |  |  |  |
| `base_premium` | 기준보험료 | numeric(15,0) |  |  |  |  |
| `rate` | 적용요율(%) | numeric(7,4) |  |  |  |  |
| `commission_amount` | 수수료금액 | numeric(15,0) |  |  |  |  |
| `clawback_amount` | 환수금액 | numeric(15,0) |  |  |  | 기본값 0 |
| `tax_amount` | 원천세액 | numeric(15,0) |  |  |  | 기본값 0 |
| `net_amount` | 실지급액 | numeric(15,0) |  |  |  |  |
| `payment_status` | 지급상태 | varchar(2) |  |  |  | 01 계산, 02 확정, 03 지급완료, 04 보류 |
| `paid_at` | 지급일시 | timestamptz | Y |  |  |  |

## reinsurance (재보험)

### `reinsurance.reinsurer` — 재보험사

출재 대상 재보험사 마스터  
구분: reference  
SF=1 예상 행수: 8

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `reinsurer_id` | 재보험사ID | integer |  | PK |  |  |
| `reinsurer_code` | 재보험사코드 | varchar(10) |  | UQ |  |  |
| `reinsurer_name` | 재보험사명 | varchar(100) |  |  |  |  |
| `country_code` | 국가코드 | char(2) |  |  |  |  |
| `credit_rating` | 신용등급 | varchar(5) | Y |  |  |  |
| `reinsurer_status` | 상태 | varchar(2) |  |  |  | 01 거래중, 02 거래중지 기본값 '01' |

참조하는 테이블: `reinsurance.treaty.reinsurer_id`

### `reinsurance.treaty` — 재보험특약(출재계약)

비례(QS/Surplus)·비비례(XoL)·임의재보험 특약 조건  
구분: reference  
SF=1 예상 행수: 12

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `treaty_id` | 재보험특약ID | integer |  | PK |  |  |
| `treaty_code` | 특약코드 | varchar(20) |  | UQ |  |  |
| `reinsurer_id` | 재보험사ID | integer |  | FK | `reinsurance.reinsurer.reinsurer_id` |  |
| `treaty_name` | 특약명 | varchar(200) |  |  |  |  |
| `treaty_type` | 특약유형 | varchar(2) |  |  |  | 01 비례-Quota Share, 02 비례-Surplus, 03 비비례-XoL, 04 임의재보험(Facultative) |
| `covered_benefit_type` | 대상급부유형 | varchar(2) |  |  |  |  |
| `retention_amount` | 보유한도액 | numeric(15,0) |  |  |  |  |
| `cession_rate` | 출재비율 | numeric(6,4) | Y |  |  | 비례특약의 출재 비율 |
| `treaty_limit` | 특약한도액 | numeric(18,0) | Y |  |  |  |
| `effective_from` | 적용시작일 | date |  |  |  |  |
| `effective_to` | 적용종료일 | date | Y |  |  |  |
| `treaty_status` | 특약상태 | varchar(2) |  |  |  | 01 유효, 02 만료 기본값 '01' |

참조하는 테이블: `reinsurance.cession.treaty_id`, `reinsurance.cession_premium.treaty_id`(논리)

### `reinsurance.cession` — 출재

보유한도 초과 계약담보의 재보험 출재 내역  
구분: transaction  
SF=1 예상 행수: 160,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `cession_id` | 출재ID | bigint |  | PK |  |  |
| `policy_coverage_id` | 계약담보ID | bigint |  | FK | `policy.policy_coverage.policy_coverage_id` |  |
| `policy_id` | 계약ID | bigint |  | FK | `policy.policy.policy_id` |  |
| `treaty_id` | 재보험특약ID | integer |  | FK | `reinsurance.treaty.treaty_id` |  |
| `cession_date` | 출재일 | date |  |  |  |  |
| `ceded_sum_assured` | 출재가입금액 | numeric(15,0) |  |  |  |  |
| `cession_rate` | 출재비율 | numeric(6,4) |  |  |  |  |
| `cession_status` | 출재상태 | varchar(2) |  |  |  | 01 유효, 02 종료 기본값 '01' |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

참조하는 테이블: `reinsurance.cession_premium.cession_id`(논리)

### `reinsurance.cession_premium` — 출재보험료정산

출재건별 분기 정산(출재보험료, 출재수수료, 재보험금 회수) (월별 RANGE 파티션)  
구분: history  
SF=1 예상 행수: 915,000  
파티션: RANGE(settlement_month) 월별 2024-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `cession_premium_id` | 정산ID | bigint |  | PK |  |  |
| `cession_id` | 출재ID | bigint |  |  | `reinsurance.cession.cession_id (논리)` |  |
| `treaty_id` | 재보험특약ID | integer |  |  | `reinsurance.treaty.treaty_id (논리)` |  |
| `policy_id` | 계약ID | bigint |  |  | `policy.policy.policy_id (논리)` |  |
| `settlement_month` | 정산월 | date |  | PK |  |  |
| `ceded_premium` | 출재보험료 | numeric(15,0) |  |  |  |  |
| `ri_commission` | 출재수수료 | numeric(15,0) |  |  |  | 기본값 0 |
| `recovered_claim` | 재보험금회수액 | numeric(15,0) |  |  |  | 기본값 0 |
| `settlement_status` | 정산상태 | varchar(2) |  |  |  | 01 산출, 02 확정, 03 정산완료 |

## accounting (회계/계리)

### `accounting.gl_account` — 계정과목

총계정원장 계정과목 및 IFRS17 분류  
구분: reference  
SF=1 예상 행수: 57

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `account_code` | 계정코드 | varchar(10) |  | PK |  |  |
| `account_name` | 계정과목명 | varchar(100) |  |  |  |  |
| `account_type` | 계정유형 | varchar(2) |  |  |  | 01 자산, 02 부채, 03 자본, 04 수익, 05 비용 |
| `parent_account_code` | 상위계정코드 | varchar(10) | Y | FK | `accounting.gl_account.account_code` |  |
| `ifrs17_category` | IFRS17분류 | varchar(30) | Y |  |  | 보험수익, 보험서비스비용, 보험금융손익, 보험계약부채 등 |
| `use_yn` | 사용여부 | char(1) |  |  |  | 기본값 'Y' |

참조하는 테이블: `accounting.gl_account.parent_account_code`, `accounting.journal_entry.account_code`(논리)

### `accounting.ifrs17_contract_group` — IFRS17계약그룹

상품·발행연도(코호트)·수익성 구분별 보험계약 집합 및 측정모형  
구분: reference  
SF=1 예상 행수: 284

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `group_id` | 계약그룹ID | integer |  | PK |  |  |
| `group_code` | 계약그룹코드 | varchar(30) |  | UQ |  |  |
| `product_id` | 상품ID | integer |  | FK | `product.product.product_id` |  |
| `cohort_year` | 코호트(발행연도) | smallint |  |  |  |  |
| `profitability_bucket` | 수익성구분 | varchar(2) |  |  |  | 01 수익성계약, 02 손실부담계약, 03 기타(손실전환가능) |
| `measurement_model` | 측정모형 | varchar(3) |  |  |  | GMM 일반모형, PAA 보험료배분접근법, VFA 변동수수료접근법 |
| `portfolio_code` | 포트폴리오코드 | varchar(20) |  |  |  |  |

참조하는 테이블: `policy.policy.ifrs17_group_id`, `accounting.reserve_snapshot.ifrs17_group_id`(논리)

### `accounting.journal_entry` — 회계분개

수납/지급/수수료/재보험/계리 소스별 분개 라인 (월별 RANGE 파티션)  
구분: history  
SF=1 예상 행수: 2,530,000  
파티션: RANGE(entry_date) 월별 2024-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `journal_id` | 분개ID | bigint |  | PK |  |  |
| `entry_date` | 회계일자 | date |  | PK |  |  |
| `journal_no` | 전표번호 | varchar(20) |  |  |  |  |
| `line_no` | 라인번호 | smallint |  |  |  |  |
| `account_code` | 계정코드 | varchar(10) |  |  | `accounting.gl_account.account_code (논리)` |  |
| `debit_amount` | 차변금액 | numeric(18,0) |  |  |  | 기본값 0 |
| `credit_amount` | 대변금액 | numeric(18,0) |  |  |  | 기본값 0 |
| `source_system` | 소스시스템 | varchar(20) |  |  |  | BILLING, CLAIM, COMMISSION, REINSURANCE, ACTUARIAL, LOAN, GL |
| `source_ref_type` | 원천참조유형 | varchar(20) | Y |  |  |  |
| `source_ref_id` | 원천참조ID | bigint | Y |  |  |  |
| `policy_id` | 계약ID | bigint | Y |  | `policy.policy.policy_id (논리)` |  |
| `cost_center_org_id` | 원가중심조직ID | integer | Y |  | `sales.organization.org_id (논리)` |  |
| `description` | 적요 | varchar(200) | Y |  |  |  |
| `posted_yn` | 전기여부 | char(1) |  |  |  | 기본값 'Y' |
| `posted_at` | 전기일시 | timestamptz | Y |  |  |  |

### `accounting.reserve_snapshot` — 책임준비금스냅샷

계약별 월말 보험료적립금/미경과보험료/지급준비금/해약환급금 및 IFRS17 BEL·RA·CSM (월별 RANGE 파티션)  
구분: history  
SF=1 예상 행수: 2,870,000  
파티션: RANGE(snapshot_date) 월별 2025-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `snapshot_id` | 스냅샷ID | bigint |  | PK |  |  |
| `snapshot_date` | 기준일(월말) | date |  | PK |  |  |
| `policy_id` | 계약ID | bigint |  |  | `policy.policy.policy_id (논리)` |  |
| `product_id` | 상품ID | integer |  |  | `product.product.product_id (논리)` |  |
| `ifrs17_group_id` | IFRS17계약그룹ID | integer | Y |  | `accounting.ifrs17_contract_group.group_id (논리)` |  |
| `policy_year` | 경과년도 | smallint |  |  |  |  |
| `premium_reserve` | 보험료적립금 | numeric(15,0) |  |  |  |  |
| `unearned_premium_reserve` | 미경과보험료적립금 | numeric(15,0) |  |  |  | 기본값 0 |
| `claim_reserve` | 지급준비금 | numeric(15,0) |  |  |  | 기본값 0 |
| `surrender_value` | 해약환급금 | numeric(15,0) |  |  |  |  |
| `best_estimate_liability` | 최선추정부채(BEL) | numeric(15,0) |  |  |  |  |
| `risk_adjustment` | 위험조정(RA) | numeric(15,0) |  |  |  |  |
| `contractual_service_margin` | 보험계약마진(CSM) | numeric(15,0) |  |  |  |  |

## service (고객서비스)

### `service.contact_history` — 고객상담이력

콜센터/챗봇/앱/방문 상담 이력 (월별 RANGE + 고객ID HASH 2단계 파티션)  
구분: history  
SF=1 예상 행수: 1,790,000  
파티션: RANGE(contact_at) 월별 2024-01-01 ~ 2027-01-01 + HASH(customer_id) x4 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `contact_id` | 상담ID | bigint |  | PK |  |  |
| `customer_id` | 고객ID | bigint |  | PK | `customer.customer.customer_id (논리)` |  |
| `policy_id` | 계약ID | bigint | Y |  | `policy.policy.policy_id (논리)` |  |
| `contact_at` | 상담일시 | timestamptz |  | PK |  |  |
| `channel_code` | 상담채널 | varchar(2) |  |  |  | 01 콜센터인바운드, 02 콜센터아웃바운드, 03 챗봇, 04 채팅상담, 05 방문(고객플라자), 06 모바일앱, 07 이메일, 08 설계사, 09 홈페이지(1:1문의) |
| `contact_category` | 상담유형 | varchar(2) |  |  |  | 01 계약조회, 02 보험료납입/이체, 03 보험금청구, 04 계약변경, 05 해지/환급금, 06 대출, 07 상품문의, 08 불만/민원, 09 주소/연락처변경, 10 증명서발급 |
| `contact_summary` | 상담요약 | varchar(500) | Y |  |  |  |
| `handled_by` | 상담원ID | varchar(30) | Y |  |  |  |
| `handle_duration_sec` | 처리시간(초) | integer | Y |  |  |  |
| `satisfaction_score` | 만족도(1~5) | smallint | Y |  |  |  |
| `follow_up_required_yn` | 후속조치필요여부 | char(1) |  |  |  | 기본값 'N' |

### `service.complaint` — 민원

자체/금감원/소비자원 접수 민원 및 처리 결과  
구분: transaction  
SF=1 예상 행수: 18,200

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `complaint_id` | 민원ID | bigint |  | PK |  |  |
| `complaint_no` | 민원번호 | varchar(20) |  | UQ |  |  |
| `customer_id` | 고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `policy_id` | 계약ID | bigint | Y | FK | `policy.policy.policy_id` |  |
| `claim_id` | 청구ID | bigint | Y | FK | `claim.claim.claim_id` |  |
| `complaint_type` | 민원유형 | varchar(2) |  |  |  | 01 불완전판매, 02 보험금지급지연/부지급, 03 계약변경처리, 04 보험료이체오류, 05 상담불친절, 06 개인정보 |
| `receipt_channel` | 접수경로 | varchar(2) |  |  |  | 01 당사접수, 02 금융감독원, 03 소비자원, 04 온라인 |
| `received_at` | 접수일시 | timestamptz |  |  |  |  |
| `due_date` | 처리기한 | date |  |  |  |  |
| `completed_at` | 처리완료일시 | timestamptz | Y |  |  |  |
| `complaint_status` | 처리상태 | varchar(2) |  |  |  | 01 접수, 02 처리중, 03 완료, 04 이관 |
| `severity` | 중요도 | varchar(2) |  |  |  | 01 일반, 02 중요, 03 긴급 |
| `handler_user_id` | 처리담당자ID | varchar(30) | Y | FK | `common.app_user.user_id` |  |
| `resolution_summary` | 처리결과요약 | varchar(2000) | Y |  |  |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |

## audit (감사/보안)

### `audit.audit_log` — 감사로그

업무시스템 데이터 변경/조회 감사 로그, 변경 전후 JSONB (월별 RANGE 파티션)  
구분: history  
SF=1 예상 행수: 2,380,000  
파티션: RANGE(logged_at) 월별 2024-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `audit_id` | 감사ID | bigint |  | PK |  |  |
| `logged_at` | 기록일시 | timestamptz |  | PK |  |  |
| `user_id` | 사용자ID | varchar(30) |  |  | `common.app_user.user_id (논리)` |  |
| `session_id` | 세션ID | varchar(40) | Y |  |  |  |
| `action_type` | 행위유형 | varchar(10) |  |  |  | SELECT, INSERT, UPDATE, DELETE, LOGIN, LOGOUT, EXPORT, PRINT |
| `target_schema` | 대상스키마 | varchar(30) | Y |  |  |  |
| `target_table` | 대상테이블 | varchar(63) | Y |  |  |  |
| `target_key` | 대상키값 | varchar(100) | Y |  |  |  |
| `customer_id` | 관련고객ID | bigint | Y |  | `customer.customer.customer_id (논리)` |  |
| `client_ip` | 클라이언트IP | inet | Y |  |  |  |
| `app_name` | 애플리케이션명 | varchar(50) | Y |  |  |  |
| `before_data` | 변경전데이터 | jsonb | Y |  |  |  |
| `after_data` | 변경후데이터 | jsonb | Y |  |  |  |
| `result_code` | 결과코드 | varchar(2) |  |  |  | 00 성공, 01 권한없음, 02 오류 기본값 '00' |

### `audit.personal_data_access_log` — 개인정보접근기록

개인(신용)정보 조회/다운로드/출력 접근기록 — 법정 보관 (월별 RANGE 파티션)  
구분: history  
SF=1 예상 행수: 1,750,000  
파티션: RANGE(accessed_at) 월별 2024-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `access_id` | 접근기록ID | bigint |  | PK |  |  |
| `accessed_at` | 접근일시 | timestamptz |  | PK |  |  |
| `user_id` | 사용자ID | varchar(30) |  |  | `common.app_user.user_id (논리)` |  |
| `customer_id` | 대상고객ID | bigint |  |  | `customer.customer.customer_id (논리)` |  |
| `access_type` | 접근유형 | varchar(2) |  |  |  | 01 조회, 02 다운로드, 03 출력, 04 수정, 05 삭제 |
| `purpose_code` | 접근목적 | varchar(2) |  |  |  | 01 계약업무, 02 보험금심사, 03 고객상담, 04 마케팅, 05 감사/검사 |
| `menu_code` | 메뉴코드 | varchar(30) | Y |  |  |  |
| `client_ip` | 클라이언트IP | inet | Y |  |  |  |
| `record_count` | 조회건수 | integer |  |  |  | 기본값 1 |

## digital (디지털채널)

### `digital.online_account` — 온라인회원

홈페이지·앱 로그인 계정. 고객 한 명이 계정 하나를 갖는다  
구분: master  
SF=1 예상 행수: 269,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `account_id` | 회원ID | bigint |  | PK |  |  |
| `customer_id` | 고객ID | bigint |  | UQ,FK | `customer.customer.customer_id` |  |
| `login_id` | 로그인ID | varchar(30) |  | UQ |  | 소문자로 저장 |
| `password_hash` | 비밀번호해시 | varchar(200) | Y |  |  | Argon2id PHC 문자열. NULL 이면 비밀번호 로그인 불가(생성 데이터) |
| `account_status` | 계정상태 | varchar(2) |  |  |  | 01 정상, 02 잠금, 03 휴면, 04 탈퇴 기본값 '01' |
| `join_channel` | 가입채널 | varchar(2) |  |  |  | 01 PC웹, 02 모바일웹, 03 모바일앱 |
| `joined_at` | 가입일시 | timestamptz |  |  |  |  |
| `last_login_at` | 최종로그인일시 | timestamptz | Y |  |  |  |
| `login_fail_count` | 연속로그인실패횟수 | smallint |  |  |  | 기본값 0 |
| `locked_until` | 잠금해제일시 | timestamptz | Y |  |  |  |
| `password_changed_at` | 비밀번호변경일시 | timestamptz | Y |  |  |  |
| `withdrawn_at` | 탈퇴일시 | timestamptz | Y |  |  |  |

참조하는 테이블: `digital.login_history.account_id`(논리), `digital.web_session.account_id`

### `digital.login_history` — 로그인이력

온라인회원 로그인 시도 결과 (월별 RANGE 파티션)  
구분: history  
SF=1 예상 행수: 1,580,000  
파티션: RANGE(logged_in_at) 월별 2024-01-01 ~ 2027-01-01 + DEFAULT

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `login_history_id` | 로그인이력ID | bigint |  | PK |  |  |
| `account_id` | 회원ID | bigint |  |  | `digital.online_account.account_id (논리)` |  |
| `logged_in_at` | 로그인일시 | timestamptz |  | PK |  |  |
| `login_method` | 로그인방법 | varchar(2) |  |  |  | 01 아이디·비밀번호, 02 간편비밀번호, 03 생체인증, 04 간편인증서, 05 체험 로그인 |
| `access_channel` | 접속채널 | varchar(2) |  |  |  | 01 PC웹, 02 모바일웹, 03 모바일앱 |
| `result_code` | 결과코드 | varchar(2) |  |  |  | 00 성공, 01 비밀번호 불일치, 02 계정 잠김 |
| `client_ip` | 클라이언트IP | inet | Y |  |  |  |

### `digital.web_session` — 웹세션

고객·직원 로그인 세션. 쿠키의 토큰은 저장하지 않고 해시만 보관한다  
구분: transaction  
SF=1 예상 행수: 0

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `token_hash` | 토큰해시 | varchar(64) |  | PK |  | SHA-256 |
| `user_type` | 이용자구분 | varchar(2) |  |  |  | 01 고객, 02 직원 |
| `account_id` | 회원ID | bigint | Y | FK | `digital.online_account.account_id` |  |
| `user_id` | 사용자ID | varchar(30) | Y | FK | `common.app_user.user_id` |  |
| `created_at` | 생성일시 | timestamptz |  |  |  | 기본값 now() |
| `last_seen_at` | 최종이용일시 | timestamptz |  |  |  | 기본값 now() |
| `expires_at` | 만료일시 | timestamptz |  |  |  |  |
| `client_ip` | 클라이언트IP | inet | Y |  |  |  |

### `digital.identity_verification` — 본인인증이력

회원가입·청약·보험금청구 등에서 수행한 본인인증 결과  
구분: transaction  
SF=1 예상 행수: 387,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `verification_id` | 본인인증ID | bigint |  | PK |  |  |
| `customer_id` | 고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `purpose_code` | 인증목적 | varchar(2) |  |  |  | 01 회원가입, 02 보험청약, 03 보험금청구, 04 계약변경, 05 대출·해지 |
| `method_code` | 인증수단 | varchar(2) |  |  |  | 01 휴대폰, 02 공동인증서, 03 간편인증서 |
| `result_code` | 인증결과 | varchar(2) |  |  |  | 01 성공, 02 실패 |
| `verified_at` | 인증일시 | timestamptz |  |  |  |  |

### `digital.premium_quote` — 보험료설계

보험료 계산 결과. 저장하거나 청약으로 이어진 설계를 추적한다(최근 12개월 보관)  
구분: transaction  
SF=1 예상 행수: 511,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `quote_id` | 설계ID | bigint |  | PK |  |  |
| `customer_id` | 고객ID | bigint | Y | FK | `customer.customer.customer_id` | 비회원 계산이면 NULL |
| `product_id` | 상품ID | integer |  | FK | `product.product.product_id` |  |
| `product_version_id` | 상품버전ID | integer |  | FK | `product.product_version.product_version_id` |  |
| `quoted_at` | 설계일시 | timestamptz |  |  |  |  |
| `access_channel` | 접속채널 | varchar(2) |  |  |  | 01 PC웹, 02 모바일웹, 03 모바일앱 |
| `insured_birth_date` | 피보험자생년월일 | date |  |  |  |  |
| `gender` | 성별 | char(1) |  |  |  |  |
| `smoker_yn` | 흡연여부 | char(1) |  |  |  |  |
| `insurance_term` | 보험기간(년) | smallint |  |  |  |  |
| `payment_term` | 납입기간(년) | smallint |  |  |  |  |
| `payment_frequency` | 납입주기 | varchar(2) |  |  |  |  |
| `main_sum_assured` | 주계약가입금액 | numeric(15,0) |  |  |  |  |
| `total_premium` | 합계보험료 | numeric(15,0) |  |  |  |  |
| `quote_status` | 설계상태 | varchar(2) |  |  |  | 01 계산, 02 저장, 03 청약전환, 04 만료 |
| `application_id` | 전환청약ID | bigint | Y | FK | `underwriting.application.application_id` |  |

참조하는 테이블: `digital.premium_quote_coverage.quote_id`, `digital.application_draft.quote_id`

### `digital.premium_quote_coverage` — 보험료설계담보

설계에 담은 담보별 가입금액과 보험료  
구분: transaction  
SF=1 예상 행수: 1,100,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `quote_id` | 설계ID | bigint |  | PK,FK | `digital.premium_quote.quote_id` |  |
| `coverage_id` | 담보ID | integer |  | PK,FK | `product.coverage.coverage_id` |  |
| `sum_assured` | 가입금액 | numeric(15,0) |  |  |  |  |
| `premium` | 보험료 | numeric(12,0) |  |  |  |  |

### `digital.application_draft` — 온라인청약진행

온라인 청약서 작성 단계와 임시저장 내용. 제출·만료되면 입력값을 지운다  
구분: transaction  
SF=1 예상 행수: 186,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `draft_id` | 청약진행ID | bigint |  | PK |  |  |
| `draft_key` | 진행키 | uuid |  | UQ |  | 주소에 쓰는 추측할 수 없는 값 기본값 gen_random_uuid() |
| `customer_id` | 고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `product_id` | 상품ID | integer |  | FK | `product.product.product_id` |  |
| `quote_id` | 설계ID | bigint | Y | FK | `digital.premium_quote.quote_id` |  |
| `application_id` | 청약ID | bigint | Y | FK | `underwriting.application.application_id` |  |
| `current_step` | 진행단계 | smallint |  |  |  | 1 가입자정보, 2 계약전알릴의무, 3 약관·서명, 4 심사결과, 5 초회보험료, 6 가입완료 |
| `draft_status` | 진행상태 | varchar(2) |  |  |  | 01 작성중, 02 제출완료, 03 중단 |
| `access_channel` | 접속채널 | varchar(2) |  |  |  | 01 PC웹, 02 모바일웹, 03 모바일앱 |
| `form_data` | 입력값 | jsonb | Y |  |  | 건강정보가 들어 있어 제출·중단 시 NULL 로 비운다 |
| `started_at` | 시작일시 | timestamptz |  |  |  |  |
| `updated_at` | 수정일시 | timestamptz |  |  |  |  |
| `expires_at` | 만료일시 | timestamptz |  |  |  |  |

### `digital.electronic_signature` — 전자서명

온라인 청약·보전·청구 서류의 전자서명 기록  
구분: transaction  
SF=1 예상 행수: 758,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `signature_id` | 전자서명ID | bigint |  | PK |  |  |
| `customer_id` | 서명고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `document_type` | 서명문서 | varchar(2) |  |  |  | 01 청약서, 02 계약전알릴의무 확인, 03 상품설명서 확인, 04 약관 수령, 05 보전신청서, 06 보험금청구서, 07 대출약정서, 08 해지신청서 |
| `target_type` | 대상구분 | varchar(20) |  |  |  | APPLICATION, POLICY, CLAIM, LOAN |
| `target_id` | 대상ID | bigint |  |  |  |  |
| `document_hash` | 문서해시 | varchar(64) |  |  |  | 서명 당시 문서 내용의 SHA-256 |
| `signed_at` | 서명일시 | timestamptz |  |  |  |  |
| `client_ip` | 클라이언트IP | inet | Y |  |  |  |

### `digital.inquiry` — 1:1문의

홈페이지·앱으로 접수한 고객 문의와 답변  
구분: transaction  
SF=1 예상 행수: 43,300

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `inquiry_id` | 문의ID | bigint |  | PK |  |  |
| `customer_id` | 고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `policy_id` | 계약ID | bigint | Y | FK | `policy.policy.policy_id` |  |
| `inquiry_category` | 문의유형 | varchar(2) |  |  |  | 공통코드 CONTACT_CATEGORY |
| `title` | 제목 | varchar(100) |  |  |  |  |
| `content` | 문의내용 | varchar(2000) |  |  |  |  |
| `inquiry_status` | 처리상태 | varchar(2) |  |  |  | 01 접수, 02 답변완료 |
| `inquired_at` | 문의일시 | timestamptz |  |  |  |  |
| `answer` | 답변내용 | varchar(2000) | Y |  |  |  |
| `answered_by` | 답변자ID | varchar(30) | Y | FK | `common.app_user.user_id` |  |
| `answered_at` | 답변일시 | timestamptz | Y |  |  |  |

### `digital.notification` — 알림

회원에게 보낸 업무 알림(최근 90일 보관)  
구분: transaction  
SF=1 예상 행수: 894,000

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `notification_id` | 알림ID | bigint |  | PK |  |  |
| `customer_id` | 고객ID | bigint |  | FK | `customer.customer.customer_id` |  |
| `notification_type` | 알림유형 | varchar(2) |  |  |  | 01 청약, 02 납입, 03 보험금, 04 계약관리, 05 문의답변 |
| `title` | 제목 | varchar(100) |  |  |  |  |
| `body` | 내용 | varchar(500) |  |  |  |  |
| `link_path` | 연결화면 | varchar(200) | Y |  |  |  |
| `sent_at` | 발송일시 | timestamptz |  |  |  |  |
| `read_at` | 확인일시 | timestamptz | Y |  |  |  |

### `digital.notice` — 공지사항

홈페이지 공지  
구분: reference  
SF=1 예상 행수: 8

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `notice_id` | 공지ID | integer |  | PK |  |  |
| `notice_category` | 공지유형 | varchar(2) |  |  |  | 01 안내, 02 상품, 03 시스템, 04 소비자보호 |
| `title` | 제목 | varchar(200) |  |  |  |  |
| `content` | 내용 | varchar(4000) |  |  |  |  |
| `published_date` | 게시일 | date |  |  |  |  |
| `pinned_yn` | 상단고정여부 | char(1) |  |  |  | 기본값 'N' |
| `use_yn` | 게시여부 | char(1) |  |  |  | 기본값 'Y' |

### `digital.faq` — 자주묻는질문

고객센터 FAQ  
구분: reference  
SF=1 예상 행수: 23

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `faq_id` | FAQ ID | integer |  | PK |  |  |
| `faq_category` | 문의유형 | varchar(2) |  |  |  | 공통코드 CONTACT_CATEGORY |
| `question` | 질문 | varchar(200) |  |  |  |  |
| `answer` | 답변 | varchar(2000) |  |  |  |  |
| `sort_order` | 정렬순서 | smallint |  |  |  |  |
| `use_yn` | 게시여부 | char(1) |  |  |  | 기본값 'Y' |

### `digital.product_display` — 온라인상품전시

온라인에서 가입할 수 있는 상품과 전시 문구  
구분: reference  
SF=1 예상 행수: 8

| 컬럼 | 한글명 | 타입 | NULL | 키 | 참조 | 설명 |
|---|---|---|---|---|---|---|
| `product_id` | 상품ID | integer |  | PK,FK | `product.product.product_id` |  |
| `display_name` | 전시명 | varchar(50) |  |  |  | (무) 표기를 뺀 짧은 이름 |
| `headline` | 대표문구 | varchar(100) |  |  |  |  |
| `summary` | 요약설명 | varchar(300) |  |  |  |  |
| `key_points` | 핵심보장 | text[] |  |  |  |  |
| `sort_order` | 정렬순서 | smallint |  |  |  |  |
| `use_yn` | 전시여부 | char(1) |  |  |  | 기본값 'Y' |
