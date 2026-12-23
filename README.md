# lifeins — 생명보험사 업무 테스트용 PostgreSQL 데모 데이터베이스

생명보험사의 핵심 업무(고객·상품·영업·청약/인수심사·계약/보전·수납·보험금지급·수수료·재보험·회계/계리·고객서비스·감사)를
13개 스키마 / 62개 테이블로 모델링하고, 스케일 팩터에 따라 **약 10GB(SF=1)** 규모의 가상 데이터를 PostgreSQL 안에서 직접 생성하는 스크립트 묶음입니다.
대량 이력 테이블 13개는 **월별 RANGE 파티션**(1개는 RANGE + HASH 2단계)으로 구성되어 있으며, 논리/물리 ERD 와 데이터 사전이 함께 제공됩니다.

- 대상: **PostgreSQL 16 / 17** (표준 SQL 만 사용 — EDB Postgres Advanced Server 에서도 그대로 동작), 클라이언트 `psql`
- 네이밍: 영문 `snake_case` 테이블/컬럼 + 모든 객체에 한글 `COMMENT`
- 데이터: 전부 난수 기반 가상 데이터(실제 개인정보 없음). 주민등록번호는 해시·마스킹 값만 저장. 기준일(오늘) = **2026-09-15**, `setseed` 로 재현 가능
- 검증: PostgreSQL 16.16(Linux) 에서 SF=0.02 / 0.1 / 1 전 과정 실행·정합성 확인 완료 (생성 로직을 고치기 전 버전은 17.11 에서 SF=0.02 / 0.1 확인)
- 업무용 샘플 쿼리: `queries/` 에 조회 199개와 트랜잭션 예제 5개 ([목록](queries/README.md))

---

## 1. 산출물 구성

```
lifeins_demo/
├─ README.md                      ← 이 문서
├─ run_all.sh                     ← 일괄 구축 스크립트 (Linux/macOS, Windows 는 Git Bash·WSL. psql 필요)
├─ sql/
│  ├─ 00_create_database.sql      데이터베이스 생성 (postgres DB 에서 실행)
│  ├─ 01_schema.sql               스키마 13개 · 테이블 62개 · PK · CHECK · 한글 COMMENT   [자동생성]
│  ├─ 02_partitions.sql           파티션 관리 함수 + 월별 파티션(약 900개) 생성          [자동생성]
│  ├─ 03_reference_data.sql       공통코드 · 행정구역 229 · 상품 31 · 담보 60 · 요율 30만 · 조직 259 · 모집인 · 사용자 등
│  ├─ 04_generate_data.sql        대량 업무 데이터 생성 (psql 변수 sf, reserve_months)
│  ├─ 05_constraints_indexes.sql  UNIQUE · FK · 인덱스(BRIN/GIN/부분 인덱스 포함) · ANALYZE        [자동생성]
│  ├─ 06_views_functions.sql      업무 뷰 · 구체화 뷰 · 함수 · 트리거
│  ├─ 07_verify.sql               행수/용량/파티션/정합성 검증 리포트 + 샘플 쿼리
│  └─ 99_drop_all.sql             전체 삭제                                              [자동생성]
├─ queries/                       업무용 샘플 쿼리 (순수 SQL — DBeaver·pgAdmin 에서도 실행 가능)
│  ├─ README.md                   쿼리 목록과 사용법
│  ├─ 01~13_*.sql                 업무별 조회 (고객·상품·영업·심사·계약·수납·보험금·수수료·재보험·회계·상담·감사)
│  ├─ 20~24_*.sql                 트랜잭션 예제 (신계약·보전·수납·보험금·월마감, 기본값은 ROLLBACK)
│  ├─ 30~32_*.sql                 손익 · 유지율 · 재보험 분석
│  └─ 40_, 41_*.sql               정합성 점검 · DBA
├─ erd/
│  ├─ 00_conceptual_overview.*    주제영역(도메인) 개요
│  ├─ 10_logical_erd_full.*       논리 ERD 전체 (한글 엔터티·속성, 까마귀발)
│  ├─ 20_physical_erd_full.*      물리 ERD 전체 (테이블·컬럼·타입·PK/FK·파티션)
│  ├─ logical/NN_<schema>.*       도메인별 논리 ERD (13개)
│  ├─ physical/NN_<schema>.*      도메인별 물리 ERD (13개)
│  └─ README.md                   표기법 안내            (*.svg / *.png / *.pdf / *.dot)
├─ docs/
│  └─ data_dictionary.md          테이블/컬럼 정의서 (62 테이블 · 674 컬럼 · 110 관계)      [자동생성]
└─ tools/
   ├─ model.py                    데이터모델 메타데이터 (DDL·ERD·사전의 단일 소스)
   ├─ gen_ddl.py                  model.py → 01/02/05/99 SQL + data_dictionary.md
   └─ gen_erd.py                  model.py → ERD (Graphviz dot, Noto Sans CJK 폰트 필요)
```

---

## 2. 빠른 시작

### 2-1. 일괄 실행 (권장)

```bash
cd lifeins_demo
chmod +x run_all.sh

# 약 10GB (SF=1). PGPASSWORD 환경변수 또는 ~/.pgpass 사용
PGPASSWORD=secret ./run_all.sh -h localhost -p 5432 -U postgres -s 1

# 기능 테스트용 소규모 (약 1GB)
./run_all.sh -s 0.1

# 30GB 규모, 준비금 스냅샷 12개월
./run_all.sh -s 3 -m 12

# 기존 lifeins DB 삭제 후 재생성
./run_all.sh --drop -s 1
```

실행 로그는 `build_YYYYMMDD_HHMMSS.log` 로 남고, 마지막에 `07_verify.sql` 리포트(행수·용량·파티션·정합성)가 출력됩니다.
데이터를 넣은 뒤에는 실행일 기준 앞으로 3개월분 파티션도 미리 만듭니다(4장 참고).

### 2-2. 수동 실행 (Windows 등)

**Windows 에서는 먼저 클라이언트 인코딩을 UTF-8 로 맞추세요.** 스크립트는 UTF-8 인데 한글 Windows 의 psql 은 기본값이 UHC(CP949) 라서,
그대로 실행하면 `01_schema.sql` 의 첫 한글 구문부터 인코딩 오류가 나고 테이블이 만들어지지 않습니다. 설정은 그 창에서만 유효하므로 창을 새로 열면 다시 입력합니다.

```bat
:: 명령 프롬프트(cmd)
chcp 65001
set PGCLIENTENCODING=UTF8
```

```powershell
# PowerShell
chcp 65001
$env:PGCLIENTENCODING = "UTF8"
```

- `PGCLIENTENCODING` 은 스크립트를 읽는 인코딩이라 반드시 필요하고, `chcp 65001` 은 화면의 한글이 깨지지 않게 합니다.
- 설정 없이 실행했다가 실패했다면 `psql -U postgres -d postgres -c "DROP DATABASE lifeins"` 로 지우고 처음부터 다시 실행하세요.
- Git Bash 나 WSL 에서는 `run_all.sh` 를 그대로 쓸 수 있습니다(스크립트가 인코딩을 고정합니다).

그다음 이 폴더에서 순서대로 실행합니다. `ON_ERROR_STOP=1` 은 오류가 나면 바로 멈추게 합니다.

```bash
psql -U postgres -d postgres -v ON_ERROR_STOP=1 -f sql/00_create_database.sql
psql -U postgres -d lifeins  -v ON_ERROR_STOP=1 -f sql/01_schema.sql
psql -U postgres -d lifeins  -v ON_ERROR_STOP=1 -f sql/02_partitions.sql
psql -U postgres -d lifeins  -v ON_ERROR_STOP=1 -v sf=1 -f sql/03_reference_data.sql
psql -U postgres -d lifeins  -v ON_ERROR_STOP=1 -v sf=1 -v reserve_months=6 -f sql/04_generate_data.sql
psql -U postgres -d lifeins  -v ON_ERROR_STOP=1 -f sql/05_constraints_indexes.sql
psql -U postgres -d lifeins  -v ON_ERROR_STOP=1 -f sql/06_views_functions.sql
psql -U postgres -d lifeins  -c "DROP SCHEMA gen CASCADE"
psql -U postgres -d lifeins  -c "SELECT * FROM common.fn_ensure_future_partitions(3)"
psql -U postgres -d lifeins  -f sql/07_verify.sql
```

`DROP SCHEMA gen` 은 생성용 헬퍼 스키마를 정리하고, `fn_ensure_future_partitions(3)` 은 실행일 기준 앞으로 3개월분 파티션을 만듭니다.

### 2-3. 스케일 팩터와 소요 자원

| SF | 고객 | 계약 | 보험료수납이력 | 전체 행수 | DB 크기(인덱스 포함) |
|---:|---:|---:|---:|---:|---:|
| 0.1 | 5.8만 | 8.1만 | 102만 | 약 614만 | 약 1.2 GB |
| **1** | **58만** | **81만** | **1,016만** | **약 5,430만** | **약 9.7 GB** |
| 3 | 174만 | 243만 | 3,050만 | 약 1.6억 | 약 30 GB |

- 모집인은 `20,000 × SF`(최소 300명), 영업조직(259)·상품(31)·요율표(30만) 등 기준정보는 SF 와 무관하게 고정입니다.
- 소요 시간(단일 세션): 2코어 Linux 에서 SF=0.1 약 2분, SF=1 약 10분이 걸렸습니다. 디스크가 느리면 더 걸립니다. 대부분 `INSERT … SELECT` 이므로 서버의 `maintenance_work_mem`(1GB 이상 권장), `max_wal_size`(4GB 이상 권장), `checkpoint_timeout` 을 늘리면 빨라집니다. 적재 중에는 `synchronous_commit = off` 를 세션에서 설정합니다.
- 디스크: 최종 크기의 약 1.5배(WAL 포함) 여유를 권장합니다.
- `04_generate_data.sql` 은 `\echo` 로 단계별 진행 상황을 표시하고, 각 단계 소요시간(`\timing`)을 출력합니다.

---

## 3. 데이터 모델 개요

### 3-1. 스키마(주제영역)

| 스키마 | 영역 | 테이블 | 주요 엔터티 |
|---|---|---:|---|
| `common` | 공통 | 5 | 코드그룹, 공통코드, 행정구역, 시스템사용자, 배치작업이력 |
| `customer` | 고객 | 7 | 고객, 고객주소, 고객연락처, 고객동의, 법인고객상세, 고객관계, 고객정보변경이력(P) |
| `product` | 상품 | 8 | 보험상품, 상품버전, 담보(급부), 상품담보구성, 보험료율, 위험률표, 인수심사규칙, 준비금계수 |
| `sales` | 영업조직 | 4 | 영업조직(본사>사업본부>지역단>지점), 모집인(설계사), 모집인소속이력, 영업목표 |
| `underwriting` | 청약/인수심사 | 5 | 청약, 청약담보, 계약전알릴의무(고지), 건강진단, 인수심사결정 |
| `policy` | 보험계약/보전 | 9 | 보험계약, 계약관계자, 계약담보, 계약상태이력(P), 계약변경(보전)(P), 약관대출, 약관대출거래이력(P), 해지(해약), 부활 |
| `billing` | 수납 | 4 | 납입계좌, 보험료수납이력(P), 보험료환급, 납입최고/실효통지 |
| `claim` | 보험금지급 | 6 | 보험금청구(사고접수), 청구담보, 청구서류, 보험금심사, 사고조사, 보험금지급이력(P) |
| `commission` | 수수료 | 2 | 수수료율, 수수료원장(P) |
| `reinsurance` | 재보험 | 4 | 재보험사, 재보험특약(출재계약), 출재, 출재보험료정산(P) |
| `accounting` | 회계/계리 | 4 | 계정과목, IFRS17계약그룹, 회계분개(P), 책임준비금스냅샷(P) |
| `service` | 고객서비스 | 2 | 고객상담이력(P, RANGE+HASH), 민원 |
| `audit` | 감사/보안 | 2 | 감사로그(P), 개인정보접근기록(P) |

(P) = 월별 파티션 테이블. 전체 컬럼 정의는 `docs/data_dictionary.md`, 그림은 `erd/` 를 참고하세요.

### 3-2. 업무 흐름과 데이터 정합성

```mermaid
flowchart LR
  P[상품·담보·요율] --> A[청약 / 고지 / 건강진단]
  C[고객] --> A
  S[영업조직 · 모집인] --> A
  A -->|인수심사 승낙| PO[보험계약 · 계약관계자 · 계약담보]
  PO --> B[회차별 보험료 수납 · 미납 · 최고통지 · 실효]
  PO --> CH[보전: 변경 · 부활 · 약관대출 · 해지]
  PO --> CL[보험금 청구 · 심사 · 조사 · 지급]
  PO --> CM[수수료 계산 · 지급 · 환수]
  PO --> RI[재보험 출재 · 분기 정산]
  B & CL & CM & RI & CH --> GL[회계 분개 · 월말 책임준비금 · IFRS17]
  C & PO & CL --> CS[상담이력 · 민원]
  GL & CS --> AU[감사로그 · 개인정보접근기록]
```

생성 데이터는 업무 규칙에 맞게 서로 연결되어 있습니다.

- 청약 → 승낙/조건부승낙(약 88%)된 청약만 계약이 되고, 조건부 승낙은 할증률·부담보가 계약담보에 반영됩니다. 거절·철회·취소·심사중 청약도 함께 존재합니다.
- 계약 상태 분포(SF=1 기준): 정상 유지 약 59%, 해지 26%, 실효 8%, 납입완료 2%, 만기 3%, 사망소멸 0.4%, 청약철회 1.5%.
- 유지율은 금융감독원이 발표한 2025년 통계 수준에 맞췄습니다: SF=1 에서 13회차 87.5%, 25회차 73.1%, 37회차 59.1%, 61회차 44.7%. 방카슈랑스가 가장 높고 TM 이 가장 낮으며, 계약연도에 따른 인위적인 추세는 없습니다. 곡선은 `04_generate_data.sql` 의 `gen.persistency_curve`, 채널 차이는 `gen.channel_lapse_factor` 에서 바꿉니다.
- 상태 전이는 모두 `policy_status_history` 에 기록되고(신계약 성립 → 실효 → 부활/해지 → 만기 등), 해지 계약은 `surrender`, 실효 계약은 `lapse_notice`(실효예고·실효통지) 와 미납 `premium_payment` 를 갖습니다. 월납은 2회 연속, 그 밖의 주기는 1회 미납되면 실효되고, 유지 중인 계약에는 오래된 미납이 남지 않습니다.
- 수납이력은 계약별 납입주기(월납/3월납/6월납/연납/일시납)에 따라 회차(`installment_no`)와 납입기일을 생성하며, 최근 3년(2024-01 이후) 분만 온라인 보관합니다(이전분은 아카이브 가정).
- 사망보험금 청구는 피보험자가 사망한(소멸) 계약에만, 만기보험금은 저축성 만기 계약에만, 진단·수술·입원·실손 청구는 해당 담보가 붙은 계약의 노출기간 × 발생률로 샘플링됩니다. 발생률은 담보 보험료 × 목표 손해율(`gen.claim_assumption`)로 정하므로 상품별 손해율이 현실적인 범위에 있습니다(2024년 이후 종신 9%, 암 32%, 실손 106% 등). 청구 → 청구담보 → 서류 → 심사(1·2차) → (조사) → 지급이력 → 회계분개 → (부지급 시) 민원까지 날짜 순서대로 연결됩니다.
- 수수료 원장은 2022년 이후 계약의 초년도(1~12회차)·계속(13~24회차) 수수료, 13회차 유지 보너스, 13개월 내 실효/해지 환수를 2024-01 정산월부터 기록합니다. `commission_rate.rate` 는 월환산보험료 대비 **연간** 지급률(%)이고 매월 1/12 씩 지급합니다. 초년도 합계는 전속 700%, GA 805% 로 1,200% 한도 안입니다.
- 재보험은 담보별 보유한도를 초과한 계약담보를 출재하고 분기별로 정산합니다. 사망보장은 3억 초과 QS → 5억 초과 Surplus → 10억 초과 임의재보험처럼 가입금액이 넘긴 한도 중 가장 높은 특약 하나에 출재하고, 실제 지급한 보험금에 출재율을 곱해 회수합니다.
- 회계분개는 일별·지점별 수납 전표, 보험금 지급 건별 전표, 모집인·월별 수수료 전표와 원천세 납부, 해약환급금·약관대출 전표, 월말 보험수익 인식(예상보험금·CSM 상각·RA 해제)과 손실요소, 분기별 재보험 수지와 정산 전표로 구성됩니다. 전표별 차·대변이 일치하고(07_verify), 업무 원장 합계와도 맞습니다(`queries/40_reconciliation.sql`). 그래서 전표만으로 손익계산서를 만들 수 있습니다.
- 보험수익 비율(`gen.revenue_assumption`)과 목표 손해율(`gen.claim_assumption`)은 데모용 가정이며 특정 회사의 실적이 아닙니다.
- 책임준비금 스냅샷은 최근 `reserve_months`(기본 6) 개월의 월말 기준 유효계약에 대해 보험료적립금·해약환급금·BEL·RA·CSM 을 산출합니다.

### 3-3. 설계 포인트 (PostgreSQL 기능 활용)

| 항목 | 적용 내용 |
|---|---|
| 기본키 | 비파티션 테이블: `bigint GENERATED BY DEFAULT AS IDENTITY` / 파티션 테이블: 시퀀스 기본값 + (ID, 파티션키) 복합 PK |
| 파티션 | 월별 `RANGE` 13개 테이블(+DEFAULT 파티션), `service.contact_history` 는 RANGE(월) → HASH(customer_id) 4개 2단계 |
| FK 정책 | 마스터/트랜잭션 테이블 간에는 FK 제약(82개) 생성, **대량 이력(파티션) 테이블은 적재·파티션 관리 성능을 위해 FK 없이 논리 참조**(ERD 점선, 07_verify 로 고아 레코드 0건 확인) |
| 인덱스 | B-tree 복합/부분 인덱스(`WHERE payment_status = '02'`), `BRIN`(수납일시), `GIN`(변경 전후 JSONB), 구체화 뷰 유니크 인덱스 |
| 데이터 타입 | `numeric(15,0)` 원 단위 금액, `timestamptz`, `jsonb`(변경 전후값·감사·인수규칙 조건), `integer[]`(적용 규칙 목록), `inet`(접근 IP), 생성 컬럼(`bmi`) |
| 코드 관리 | 모든 코드 컬럼은 `common.code`(91개 코드그룹, 492개 코드)로 해석 — `common.fn_code_name('POLICY_STATUS', policy_status)` |
| 뷰/함수 | `policy.v_policy_overview`, `billing.v_policy_arrears`, `claim.v_claim_summary`, `accounting.v_reserve_by_product_month`, `sales.v_org_hierarchy`(재귀 CTE), `commission.mv_agent_performance_monthly`(구체화 뷰), `policy.fn_estimate_surrender_value()`, `billing.fn_policy_unpaid_summary()` |
| 트리거 | `policy.policy.policy_status` 변경 시 상태이력 자동 기록, `customer.customer` 수정 시 감사로그·변경이력 기록 |
| 시간대 | DB 기본 `timezone = 'Asia/Seoul'` (파티션 경계·업무일자 기준) |

---

## 4. 파티션 전략

| 테이블 | 파티션 키 | 구간 | 파티션 수 |
|---|---|---|---:|
| `billing.premium_payment` 보험료수납이력 | `due_date` (납입기일) | 2024-01 ~ 2026-12 월별 + DEFAULT | 37 |
| `commission.commission_ledger` 수수료원장 | `settlement_month` | 2024-01 ~ 2026-12 | 37 |
| `reinsurance.cession_premium` 출재보험료정산 | `settlement_month` | 2024-01 ~ 2026-12 | 37 |
| `accounting.journal_entry` 회계분개 | `entry_date` | 2024-01 ~ 2026-12 | 37 |
| `accounting.reserve_snapshot` 책임준비금스냅샷 | `snapshot_date` | 2025-01 ~ 2026-12 | 25 |
| `service.contact_history` 고객상담이력 | `contact_at` → HASH(`customer_id`) | 2024-01 ~ 2026-12 × 4 | 36×4 + 1 |
| `audit.audit_log` 감사로그 | `logged_at` | 2024-01 ~ 2026-12 | 37 |
| `audit.personal_data_access_log` 개인정보접근기록 | `accessed_at` | 2024-01 ~ 2026-12 | 37 |
| `customer.customer_change_history` 고객정보변경이력 | `changed_at` | 2019-01 ~ 2026-12 | 97 |
| `policy.policy_status_history` 계약상태이력 | `changed_at` | 2019-01 ~ 2026-12 | 97 |
| `policy.policy_change` 계약변경(보전) | `requested_at` | 2019-01 ~ 2026-12 | 97 |
| `policy.policy_loan_transaction` 약관대출거래이력 | `txn_at` | 2019-01 ~ 2026-12 | 97 |
| `claim.claim_payment` 보험금지급이력 | `paid_at` | 2019-01 ~ 2026-12 | 97 |

파티션 이름 규칙: `<table>_yYYYYmMM` (예: `premium_payment_y2026m09`), 서브파티션 `_h0 ~ _h3`, 기본 파티션 `<table>_default`.

관리 함수(`02_partitions.sql`):

```sql
-- 특정 테이블에 구간 파티션 생성(멱등)
SELECT common.fn_create_monthly_partitions('billing', 'premium_payment', DATE '2027-01-01', DATE '2027-07-01');

-- 등록부(common.partition_registry)의 모든 파티션 테이블에 향후 3개월 파티션 선생성 (월배치용)
SELECT * FROM common.fn_ensure_future_partitions(3);

-- 보존기간(36개월) 경과 파티션 DETACH → 아카이브 후 DROP
SELECT * FROM common.fn_detach_expired_partitions('audit', 'audit_log', 36);
```

데이터용 파티션은 2026-12 까지입니다. `run_all.sh` 는 마지막에 `fn_ensure_future_partitions(3)` 을 실행해 실행일 기준 앞으로 3개월분을 만들어 두므로, 이후에는 월 1회 같은 함수를 실행하면 됩니다.
파티션이 없는 달의 데이터는 DEFAULT 파티션에 들어가는데, 그러고 나면 그 달의 파티션을 만들 수 없어 행을 먼저 옮겨야 합니다. 준비 상태는 `queries/41_dba.sql` 의 41-04, 41-05 로 확인합니다.

운영 환경에서는 `pg_partman` 으로 대체할 수 있습니다. 파티션 프루닝 확인 예:

```sql
EXPLAIN (COSTS OFF)
SELECT * FROM billing.premium_payment
 WHERE policy_id = 12345 AND due_date BETWEEN DATE '2026-07-01' AND DATE '2026-09-30';
```

---

## 5. 테이블별 규모 (SF = 1 실측, PostgreSQL 16.16)

| 테이블 | 한글명 | 행수 | 용량(인덱스 포함) | 비고 |
|---|---|---:|---:|---|
| `billing.premium_payment` | 보험료수납이력 | 10,200,000 | 1.8 GB | 월별 파티션 |
| `commission.commission_ledger` | 수수료원장 | 6,820,000 | 1.1 GB | 월별 파티션 |
| `audit.audit_log` | 감사로그 | 2,400,000 | 656 MB | 월별 파티션 |
| `accounting.journal_entry` | 회계분개 | 2,560,000 | 562 MB | 월별 파티션 |
| `accounting.reserve_snapshot` | 책임준비금스냅샷 | 2,830,000 | 478 MB | 월별 파티션 |
| `underwriting.application` | 청약 | 901,000 | 435 MB |  |
| `policy.policy_coverage` | 계약담보 | 3,010,000 | 405 MB |  |
| `service.contact_history` | 고객상담이력 | 1,750,000 | 368 MB | 월별 파티션 + HASH |
| `policy.policy_party` | 계약관계자 | 2,620,000 | 339 MB |  |
| `underwriting.application_coverage` | 청약담보 | 3,340,000 | 332 MB |  |
| `audit.personal_data_access_log` | 개인정보접근기록 | 1,750,000 | 318 MB | 월별 파티션 |
| `policy.policy` | 보험계약 | 811,000 | 300 MB |  |
| `customer.customer` | 고객 | 580,000 | 298 MB |  |
| `underwriting.health_disclosure` | 계약전알릴의무(고지) | 2,520,000 | 265 MB |  |
| `customer.customer_consent` | 고객동의 | 1,990,000 | 233 MB |  |
| `customer.customer_change_history` | 고객정보변경이력 | 1,200,000 | 223 MB | 월별 파티션 |
| `policy.policy_status_history` | 계약상태이력 | 1,180,000 | 200 MB | 월별 파티션 |
| `policy.policy_change` | 계약변경(보전) | 614,000 | 191 MB | 월별 파티션 |
| `billing.payment_account` | 납입계좌 | 733,000 | 190 MB |  |
| `customer.customer_contact` | 고객연락처 | 1,080,000 | 168 MB |  |
| `reinsurance.cession_premium` | 출재보험료정산 | 943,000 | 148 MB | 월별 파티션 |
| `underwriting.underwriting_decision` | 인수심사결정 | 914,000 | 143 MB |  |
| `customer.customer_address` | 고객주소 | 729,000 | 136 MB |  |
| `claim.claim_document` | 청구서류 | 472,000 | 90 MB |  |
| `underwriting.medical_exam` | 건강진단 | 245,000 | 44 MB |  |
| `billing.lapse_notice` | 납입최고/실효통지 | 378,000 | 44 MB |  |
| `customer.customer_relation` | 고객관계 | 340,000 | 42 MB |  |
| `product.premium_rate` | 보험료율 | 299,000 | 38 MB |  |
| `policy.surrender` | 해지(해약) | 220,000 | 36 MB |  |
| `claim.claim` | 보험금청구(사고접수) | 109,000 | 33 MB |  |
| `claim.claim_payment` | 보험금지급이력 | 106,000 | 28 MB | 월별 파티션 |
| `policy.policy_loan_transaction` | 약관대출거래이력 | 128,000 | 23 MB | 월별 파티션 |
| `reinsurance.cession` | 출재 | 168,000 | 22 MB |  |
| `claim.claim_assessment` | 보험금심사 | 116,000 | 21 MB |  |
| (기타 29개 테이블) | | | 49 MB | 기준정보·소규모 트랜잭션 |
| **합계** | | **약 54백만** | **약 9.7 GB** | 인덱스 포함, WAL 제외 |

(실제 크기는 PostgreSQL 버전·블록 채움률·인덱스 팩터에 따라 ±10% 정도 달라질 수 있습니다.)

---

## 6. 활용 예시

업무별 쿼리와 트랜잭션 예제는 [`queries/`](queries/README.md) 에 있습니다. 아래는 뷰·함수·인덱스 활용 예입니다.

```sql
-- 계약 종합 조회 (뷰)
SELECT * FROM policy.v_policy_overview WHERE policy_id = 12345;

-- 미납 현황 (부분 인덱스. 뷰에 기간 조건이 없어 모든 월 파티션을 확인한다. 기간을 좁히려면 queries/07_billing.sql 의 07-03 참고)
SELECT * FROM billing.v_policy_arrears WHERE policy_status = '01' ORDER BY unpaid_amount DESC LIMIT 20;

-- 특정 계약의 미납 요약 / 해약환급금 추정
SELECT * FROM billing.fn_policy_unpaid_summary(12345);
SELECT policy.fn_estimate_surrender_value(12345, DATE '2026-09-15');

-- 상품별 청구 지급률
SELECT pr.product_name, count(*) AS claims,
       round(100.0 * count(*) FILTER (WHERE c.claim_status = '05') / count(*), 1) AS paid_pct
FROM claim.claim c JOIN policy.policy p USING (policy_id) JOIN product.product pr USING (product_id)
GROUP BY pr.product_name ORDER BY claims DESC;

-- 모집인 월별 실적 (구체화 뷰)
REFRESH MATERIALIZED VIEW CONCURRENTLY commission.mv_agent_performance_monthly;
SELECT * FROM commission.mv_agent_performance_monthly WHERE perf_month = DATE '2026-08-01' ORDER BY new_annualized_premium DESC LIMIT 10;

-- IFRS17 계약그룹별 월말 부채 구성
SELECT * FROM accounting.v_reserve_by_product_month WHERE snapshot_date = DATE '2026-08-31' ORDER BY bel DESC;

-- 변경 전후 JSONB 검색 (GIN)
SELECT policy_id, requested_at, after_value FROM policy.policy_change WHERE after_value @> '{"payment_method": "02"}' LIMIT 10;

-- 상태 변경 트리거 확인 (확인만 하고 되돌린다)
BEGIN;
UPDATE policy.policy SET policy_status = '04', termination_reason_code = '01', termination_date = current_date WHERE policy_id = 12345;
SELECT * FROM policy.policy_status_history WHERE policy_id = 12345 ORDER BY changed_at;
ROLLBACK;
```

---

## 7. 모델 변경 및 재생성

`tools/model.py` 가 DDL·ERD·데이터 사전의 단일 소스입니다. 테이블/컬럼을 추가·수정한 뒤 아래를 실행하면 `01/02/05/99` SQL, `docs/data_dictionary.md`, `erd/` 가 다시 생성됩니다
(`04_generate_data.sql` 의 컬럼 목록은 수동으로 맞춰 주세요).

```bash
python3 tools/gen_ddl.py          # SQL + 데이터 사전
python3 tools/gen_erd.py          # ERD (graphviz 와 한글 폰트 필요: apt install graphviz fonts-noto-cjk)
```

---

## 8. 참고 사항

- `03`/`04` 스크립트는 psql 전용 메타명령(`\set`, `\gset`, `\if`, `\echo`)을 사용하므로 **psql 로 실행**해야 합니다(pgAdmin 쿼리 창 등에서는 동작하지 않음).
- 생성 과정에서 쓰는 헬퍼 스키마 `gen` 은 적재 후 삭제해도 됩니다(`run_all.sh` 가 자동 삭제). 파티션 테이블의 `pk_*` 는 (ID, 파티션 키) 복합키이므로 이력 테이블을 단독 ID 로 참조할 때는 파티션 키를 함께 사용하세요.
- 스크립트를 다시 실행하려면 `sql/99_drop_all.sql` 로 스키마를 삭제하거나 `run_all.sh --drop` 을 사용하세요.
- 모든 인명·법인명·주소·계좌·진단 내역은 무작위 조합으로 생성된 가상 데이터입니다.
