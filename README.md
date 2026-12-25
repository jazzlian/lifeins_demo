# 클라우드브로생명 — 생명보험 데모 데이터베이스와 인터넷 보험 사이트

가상의 생명보험사 **클라우드브로생명** 을 통째로 만들어 보는 프로젝트입니다. Rust 실행 파일 하나(`lifeins`)로 두 가지를 합니다.

1. **데이터 구축** — PostgreSQL 안에 고객·계약·수납·보험금·회계까지 이어진 가상 데이터를 규모에 맞춰 만듭니다(SF=1 이면 약 10.7 GB).
2. **인터넷 보험 사이트** — 그 데이터로 돌아가는 고객 사이트와 직원 업무화면입니다. 보험료를 계산하고, 가입하고, 보험금을 청구하면 같은 데이터베이스에 계약과 전표가 쌓입니다.

- 대상: PostgreSQL 16 이상(16.16, 17.12, 18.7, 19.0 에서 구축과 시험을 마쳤습니다), Rust 1.88 이상. `psql`, Python, Node.js 는 필요 없습니다.
- 데이터: 전부 난수로 만든 가상 데이터입니다. 전화번호는 배정되지 않은 국번(010-0xxx, 010-1xxx), 이메일은 `example.com` 계열만 쓰고, 주민등록번호는 해시와 마스킹 값만 저장합니다.
- 기준일: 데이터는 **2026-09-15** 까지 있고, 사이트의 오늘은 다음 영업일인 **2026-09-16** 에서 시작합니다. 같은 서버에서 같은 규모로 다시 만들면 같은 데이터가 나옵니다(서버 버전이나 설정이 다르면 난수가 일부 다르게 배정됩니다).
- 회사도 상품도 실제로 없습니다. 사이트는 체험용이며 본인인증과 결제는 흉내만 냅니다.

---

## 1. 빠른 시작

Docker 가 있으면 Rust 와 PostgreSQL 을 설치하지 않고 [1-5](#1-5-docker-로-띄우기) 의 명령 하나로 끝납니다. 직접 설치해 쓰려면 1-1 부터 따라 하세요.

### 1-1. 준비

- [Rust](https://rustup.rs) 1.88 이상. Windows 에서는 설치할 때 안내하는 Visual Studio C++ 빌드 도구도 필요합니다.
- PostgreSQL 16 이상 서버와 데이터베이스를 만들 수 있는 계정

### 1-2. 빌드

```powershell
cd lifeins_demo
cargo build --release
copy .env.example .env      # 접속 정보를 적어 두면 옵션을 생략할 수 있습니다
```

Linux 와 macOS 에서는 `cp .env.example .env` 를 쓰고, 아래 명령의 `.\target\release\lifeins` 를 `./target/release/lifeins` 로 바꾸면 됩니다.

### 1-3. 데이터 만들기

```powershell
.\target\release\lifeins build -s 0.1            # 약 1.3 GB, 처음 써 볼 때 알맞은 크기
.\target\release\lifeins build -s 1 --drop       # 기존 lifeins DB 를 지우고 약 10.7 GB 로 다시 만들기
```

`PGPASSWORD` 를 정하지 않았으면 비밀번호를 물어봅니다. 끝나면 행수·용량·분포 리포트와 원장 대사 결과가 나오고, 실행 기록은 `build_날짜_시각.log` 로 남습니다.

### 1-4. 사이트 열기

```powershell
.\target\release\lifeins serve
```

- 고객 화면: <http://127.0.0.1:8080/>
- 직원 화면: <http://127.0.0.1:8080/staff>

내 컴퓨터에서만 열리는 동안에는 비밀번호 없이 들어가는 **체험 로그인** 이 켜져 있어 바로 써 볼 수 있습니다.

### 1-5. Docker 로 띄우기

1-1 부터 1-4 까지를 컨테이너로 한 번에 합니다. 처음에는 이미지를 빌드하고 데이터(SF 0.1)를 만드느라 몇 분 걸립니다.

```powershell
docker compose up -d --build     # 이미지 빌드, 데이터 만들기(처음 한 번), 사이트 열기
docker compose run --rm test     # 통합 시험. 일회용 데이터베이스를 따로 씁니다
docker compose down              # 끄기. 데이터는 남습니다
```

주소는 1-4 와 같고, 데이터베이스는 `127.0.0.1:15432` 로 열립니다(사용자 `postgres`, 비밀번호 `lifeins`). `docker compose down -v` 는 데이터베이스와 올린 서류까지 지우므로 처음부터 다시 만들 때만 쓰세요.

데이터 규모와 PostgreSQL 버전 바꾸기, 코드를 고치면서 보기, 문제 해결은 [docker/README.md](docker/README.md) 에 있습니다.

---

## 2. 사이트 둘러보기

### 2-1. 고객 화면

| 화면 | 할 수 있는 일 |
|---|---|
| 첫 화면 · 보험상품 | 생년월일과 성별만 넣으면 실제 요율로 보험료를 계산하고, 그 조건의 증권 견본을 보여 줍니다. 다이렉트 상품 7종과 실손의료비보험을 팝니다 |
| 가입하기 | 가입자정보 → 알릴의무 → 약관·서명 → 자동심사 → 첫 보험료 → 증권 발행. 쓰던 청약서는 7일 동안 보관합니다 |
| 내 보험 | 계약과 보장 합계, 밀린 보험료 납입, 계좌·이체일·수익자 변경, 약관대출과 상환, 계약 부활, 청약 철회, 해지 |
| 증명서 | 보험증권, 납입증명서, 가입확인서, 해약환급금 확인서를 인쇄하거나 PDF 로 저장 |
| 보험금 청구 | 담보를 고르고 서류(PDF·JPG·PNG)를 올립니다. 30만 원 이하 실손은 규칙에 맞으면 그 자리에서 지급합니다 |
| 고객센터 | 공지사항, 자주 묻는 질문, 1:1 문의 |

로그인 화면의 **체험 고객** 은 상황이 서로 다릅니다. 보험이 여러 개인 고객, 보험료가 밀린 고객, 막 가입해 철회할 수 있는 고객, 실효된 계약을 되살릴 고객, 약관대출을 받을 고객, 아이 보험이 있는 부모입니다.
직접 회원가입을 해도 되고, 만들어진 고객의 증권번호·이름·생년월일로 "클라우드브로생명 보험이 있습니다" 를 골라 가입할 수도 있습니다.

결제 실패도 시험할 수 있습니다. 계좌번호 끝 네 자리를 `0000` 으로 바꾸면 잔액 부족으로 실패합니다.

### 2-2. 직원 화면

| 역할 | 업무 |
|---|---|
| 인수심사자 | 자동심사에 걸린 청약의 승낙·할증·부담보·거절, 부활 신청 심사 |
| 보상심사자 | 지급 사유 7가지 자동 점검, 담보별 지급액 결정, 사고조사 의뢰, 지급 |
| 상담원 | 1:1 문의 답변, 고객 조회, 상담 이력 등록 |
| 시스템관리자 | 위 업무 전부와 영업일 마감, 개인정보 접근기록 조회 |

첫 화면에는 처리할 일과 이번 달 실적, 월별 신계약, 청약 단계별 건수, 보험금 처리 기간이 나옵니다. 직원이 고객 정보를 열 때마다 접근기록이 남습니다.

**영업일 마감** 을 누르면 하루가 지나갑니다. 납입기일이 된 보험료를 청구해 출금하고, 미납 안내를 보내고, 두 달 밀린 계약을 실효시키고, 만기와 납입완료를 처리하고, 결정된 보험금을 지급합니다. 월말이면 책임준비금 스냅샷도 만듭니다. 한 주나 한 달을 한 번에 넘길 수 있습니다.

### 2-3. 실행 옵션

옵션은 명령줄, 환경변수, `.env` 가운데 편한 곳에 적습니다. 전체 목록은 `lifeins serve --help` 로 봅니다.

| 옵션 | 환경변수 | 뜻 |
|---|---|---|
| `-l 127.0.0.1:8080` | `LIFEINS_LISTEN` | 접속을 받을 주소. 다른 컴퓨터에서도 열려면 `0.0.0.0:8080` |
| `--demo-login true\|false` | `LIFEINS_DEMO_LOGIN` | 체험 로그인. 정하지 않으면 이 컴퓨터에서만 열 때 켜집니다 |
| `--secure-cookie` | `LIFEINS_SECURE_COOKIE` | 쿠키를 HTTPS 로만 보냅니다. HTTPS 프록시 뒤에서 돌릴 때 켭니다 |
| `--upload-dir uploads` | `LIFEINS_UPLOAD_DIR` | 보험금 청구 서류를 저장할 폴더 |

체험 로그인을 끄면 고객은 회원가입한 아이디로, 직원은 사번과 비밀번호로 들어갑니다. 직원 비밀번호는 처음에 비어 있으므로 명령으로 정합니다.

```powershell
.\target\release\lifeins staff-password U00741   # U00741~U00760 이 시스템관리자
```

사번 범위: 인수심사자 U00001~U00120, 보상심사자 U00121~U00270, 상담원 U00271~U00670, 시스템관리자 U00741~U00760.

> 인터넷에 공개할 목적으로 만든 사이트가 아닙니다. 본인인증과 결제가 가짜이고, HTTPS 와 접속 제한은 앞단의 프록시가 맡아야 합니다. 여러 사람이 함께 쓰려면 사내망에서 체험 로그인을 끄고 쓰세요.

---

## 3. 산출물 구성

```
lifeins_demo/
├─ README.md                      이 문서
├─ .env.example                   접속 정보 견본
├─ Cargo.toml                     작업공간
├─ Dockerfile, compose.yaml       컨테이너 이미지와 실행 구성 (1-5)
├─ docker/                        컨테이너에서 쓰는 스크립트와 설명서
├─ crates/
│  ├─ lifeins/                    실행 파일: build · verify · serve · staff-password · query · gen
│  ├─ lifeins-model/              데이터모델(테이블 83개의 단일 소스)과 DDL · 데이터 사전 · ERD 생성기
│  ├─ lifeins-build/              psql 문법을 이해하는 SQL 실행기, 구축 순서, 대사, 샘플 쿼리 실행
│  └─ lifeins-web/                인터넷 보험 사이트 (axum · askama)
│     ├─ src/domain/              업무 규칙: 보험료 계산, 인수심사, 청약, 수납, 계약관리, 보험금, 영업일 마감
│     ├─ src/pages/               고객 화면과 직원 화면(staff/)
│     ├─ templates/, static/      HTML 템플릿, 스타일, 글꼴 — 실행 파일 안에 들어간다
│     └─ tests/                   데이터베이스에 대고 돌리는 통합 시험
├─ sql/
│  ├─ 00_create_database.sql      데이터베이스 생성
│  ├─ 01_schema.sql               스키마 14개 · 테이블 83개 · PK · CHECK · 한글 COMMENT        [자동생성]
│  ├─ 02_partitions.sql           파티션 관리 함수와 월별 파티션                               [자동생성]
│  ├─ 03_reference_data.sql       공통코드 · 행정구역 229 · 상품 36 · 담보 61 · 요율 31만 · 조직 259 · 모집인 · 사용자
│  ├─ 04_generate_data.sql        대량 업무 데이터 생성
│  ├─ 05_constraints_indexes.sql  UNIQUE · FK · 인덱스(BRIN/GIN/부분 인덱스 포함) · ANALYZE    [자동생성]
│  ├─ 06_views_functions.sql      업무 뷰 · 구체화 뷰 · 함수 · 트리거
│  ├─ 07_verify.sql               행수·용량·파티션·분포 리포트
│  └─ 99_drop_all.sql             전체 삭제                                                   [자동생성]
├─ queries/                       업무용 샘플 쿼리 212개와 트랜잭션 예제 5개 ([목록](queries/README.md))
├─ erd/                           개요 · 논리 · 물리 ERD (svg · png · pdf · dot)
└─ docs/data_dictionary.md        테이블·컬럼 정의서 (83 테이블 · 860 컬럼 · 140 관계)           [자동생성]
```

SQL 과 쿼리는 실행 파일 안에 들어 있습니다. `sql/` 을 고쳤으면 `cargo build --release` 를 다시 해야 반영됩니다.

---

## 4. 데이터 규모와 구축 시간

| SF | 고객 | 계약 | 보험료수납이력 | 전체 행수 | DB 크기(인덱스 포함) | 구축 시간 |
|---:|---:|---:|---:|---:|---:|---:|
| 0.1 | 5.8만 | 8.1만 | 104만 | 약 671만 | 약 1.3 GB | 약 1분 |
| **1** | **58.0만** | **81.2만** | **1,032만** | **약 6,035만** | **약 10.7 GB** | **약 9분** |
| 3 | 174만 | 244만 | 3,096만 | 약 1.8억 | 약 32 GB | 재 보지 않음 |

- 구축 시간은 2코어 Linux 에서 PostgreSQL 16 으로 잰 값입니다. 대부분 `INSERT … SELECT` 라서 서버의 `maintenance_work_mem`(1GB 이상), `max_wal_size`(4GB 이상), `checkpoint_timeout` 을 늘리면 빨라집니다.
- 모집인은 `20,000 × SF`(최소 300명)이고, 영업조직·상품·요율표 같은 기준정보는 SF 와 상관없이 같습니다.
- 디스크는 최종 크기의 1.5배쯤 비워 두세요(WAL 포함).
- 준비금 스냅샷을 더 길게 만들려면 `-m 12` 처럼 개월 수를 정합니다(기본 6개월).
- 구축이 끝나면 실행일 기준 앞으로 3개월분 파티션도 함께 만들어 둡니다.

`lifeins build` 를 쓰지 않고 `psql` 로 직접 실행할 수도 있습니다. `sql/` 의 번호 순서대로 `-v ON_ERROR_STOP=1 -v sf=0.1 -v reserve_months=6` 을 붙여 실행하고, 마지막에 `DROP SCHEMA gen CASCADE` 와 `SELECT * FROM common.fn_ensure_future_partitions(3)` 를 실행하세요. 한글 Windows 에서는 먼저 `PGCLIENTENCODING=UTF8` 을 설정해야 합니다.

### 4-1. 테이블별 규모 (SF = 1 실측)

| 테이블 | 한글명 | 행수 | 용량(인덱스 포함) | 비고 |
|---|---|---:|---:|---|
| `billing.premium_payment` | 보험료수납이력 | 10,300,000 | 1.8 GB | 월별 파티션 |
| `commission.commission_ledger` | 수수료원장 | 4,210,000 | 695 MB | 월별 파티션 |
| `audit.audit_log` | 감사로그 | 2,400,000 | 656 MB | 월별 파티션 |
| `accounting.journal_entry` | 회계분개 | 2,530,000 | 555 MB | 월별 파티션 |
| `accounting.reserve_snapshot` | 책임준비금스냅샷 | 2,870,000 | 482 MB | 월별 파티션 |
| `underwriting.application` | 청약 | 897,000 | 435 MB |  |
| `underwriting.health_disclosure` | 계약전알릴의무(고지) | 4,260,000 | 433 MB |  |
| `customer.customer` | 고객 | 580,000 | 383 MB |  |
| `service.contact_history` | 고객상담이력 | 1,790,000 | 378 MB | 월별 파티션 + HASH |
| `policy.policy_coverage` | 계약담보 | 2,620,000 | 357 MB |  |
| `policy.policy_party` | 계약관계자 | 2,620,000 | 339 MB |  |
| `audit.personal_data_access_log` | 개인정보접근기록 | 1,750,000 | 318 MB | 월별 파티션 |
| `policy.policy` | 보험계약 | 812,000 | 294 MB |  |
| `underwriting.application_coverage` | 청약담보 | 2,900,000 | 291 MB |  |
| `customer.customer_consent` | 고객동의 | 1,990,000 | 233 MB |  |
| `customer.customer_change_history` | 고객정보변경이력 | 1,200,000 | 223 MB | 월별 파티션 |
| `digital.login_history` | 로그인이력 | 1,580,000 | 200 MB | 월별 파티션 |
| `billing.payment_account` | 납입계좌 | 766,000 | 198 MB |  |
| `policy.policy_status_history` | 계약상태이력 | 1,170,000 | 198 MB | 월별 파티션 |
| `digital.notification` | 알림 | 894,000 | 195 MB |  |
| `policy.policy_change` | 계약변경(보전) | 613,000 | 191 MB | 월별 파티션 |
| `customer.customer_contact` | 고객연락처 | 1,150,000 | 181 MB |  |
| `digital.electronic_signature` | 전자서명 | 759,000 | 151 MB |  |
| `underwriting.underwriting_decision` | 인수심사결정 | 915,000 | 143 MB |  |
| `reinsurance.cession_premium` | 출재보험료정산 | 915,000 | 137 MB | 월별 파티션 |
| `customer.customer_address` | 고객주소 | 729,000 | 136 MB |  |
| `underwriting.application_party` | 청약관계자 | 1,020,000 | 130 MB |  |
| `digital.premium_quote_coverage` | 보험료설계담보 | 1,100,000 | 97 MB |  |
| `billing.payment_transaction` | 온라인결제거래 | 349,000 | 96 MB |  |
| `claim.claim_document` | 청구서류 | 489,000 | 93 MB |  |
| `digital.premium_quote` | 보험료설계 | 511,000 | 91 MB |  |
| `digital.online_account` | 온라인회원 | 269,000 | 75 MB |  |
| `customer.customer_relation` | 고객관계 | 554,000 | 69 MB |  |
| `digital.identity_verification` | 본인인증이력 | 386,000 | 45 MB |  |
| `billing.lapse_notice` | 납입최고/실효통지 | 372,000 | 43 MB |  |
| `underwriting.medical_exam` | 건강진단 | 236,000 | 43 MB |  |
| `claim.claim` | 보험금청구(사고접수) | 112,000 | 41 MB |  |
| `digital.application_draft` | 온라인청약진행 | 186,000 | 40 MB |  |
| `product.premium_rate` | 보험료율 | 316,000 | 40 MB |  |
| `policy.surrender` | 해지(해약) | 213,000 | 36 MB |  |
| `claim.claim_payment` | 보험금지급이력 | 110,000 | 29 MB | 월별 파티션 |
| `policy.certificate_issue` | 증명서발급이력 | 124,000 | 24 MB |  |
| `policy.policy_loan_transaction` | 약관대출거래이력 | 119,000 | 22 MB | 월별 파티션 |
| `claim.claim_assessment` | 보험금심사 | 120,000 | 22 MB |  |
| `reinsurance.cession` | 출재 | 160,000 | 21 MB |  |
| (기타 39개 테이블) | | | 68 MB | 기준정보·소규모 트랜잭션 |
| **합계** | | **약 60백만** | **약 10.7 GB** | 인덱스 포함, WAL 제외 |

---

## 5. 데이터 모델

### 5-1. 스키마(주제영역)

| 스키마 | 영역 | 테이블 | 주요 엔터티 |
|---|---|---:|---|
| `common` | 공통 | 8 | 코드그룹, 공통코드, 행정구역, 시스템사용자, 배치작업이력, 사용자인증정보, 영업일, 업무파라미터 |
| `customer` | 고객 | 7 | 고객, 고객주소, 고객연락처, 고객동의, 법인고객상세, 고객관계, 고객정보변경이력(P) |
| `product` | 상품 | 9 | 보험상품, 상품버전, 담보(급부), 상품담보구성, 보험료율, 위험률표, 인수심사규칙, 준비금계수, 상품공시문서 |
| `sales` | 영업조직 | 4 | 영업조직(본사>사업본부>지역단>지점), 모집인(설계사), 모집인소속이력, 영업목표 |
| `underwriting` | 청약/인수심사 | 7 | 청약, 청약담보, 청약관계자, 고지질문, 계약전알릴의무(고지), 건강진단, 인수심사결정 |
| `policy` | 보험계약/보전 | 10 | 보험계약, 계약관계자, 계약담보, 계약상태이력(P), 계약변경(보전)(P), 약관대출, 약관대출거래이력(P), 해지(해약), 부활, 증명서발급이력 |
| `billing` | 수납 | 5 | 납입계좌, 보험료수납이력(P), 온라인결제거래, 보험료환급, 납입최고/실효통지 |
| `claim` | 보험금지급 | 6 | 보험금청구(사고접수), 청구담보, 청구서류, 보험금심사, 사고조사, 보험금지급이력(P) |
| `commission` | 수수료 | 2 | 수수료율, 수수료원장(P) |
| `reinsurance` | 재보험 | 4 | 재보험사, 재보험특약(출재계약), 출재, 출재보험료정산(P) |
| `accounting` | 회계/계리 | 4 | 계정과목, IFRS17계약그룹, 회계분개(P), 책임준비금스냅샷(P) |
| `service` | 고객서비스 | 2 | 고객상담이력(P, RANGE+HASH), 민원 |
| `audit` | 감사/보안 | 2 | 감사로그(P), 개인정보접근기록(P) |
| `digital` | 디지털채널 | 13 | 온라인회원, 로그인이력(P), 웹세션, 본인인증이력, 보험료설계, 보험료설계담보, 온라인청약진행, 전자서명, 1:1문의, 알림, 공지사항, 자주묻는질문, 온라인상품전시 |

(P) = 월별 파티션 테이블. 전체 컬럼 정의는 `docs/data_dictionary.md`, 그림은 `erd/` 를 참고하세요.

### 5-2. 업무 흐름

```mermaid
flowchart LR
  W[사이트: 회원 · 설계 · 청약서 · 전자서명] --> A
  P[상품·담보·요율] --> A[청약 / 고지 / 건강진단]
  C[고객] --> A
  S[영업조직 · 모집인] --> A
  A -->|자동심사 · 인수심사 승낙| PO[보험계약 · 계약관계자 · 계약담보]
  PO --> B[회차별 보험료 수납 · 미납 · 최고통지 · 실효]
  PO --> CH[보전: 변경 · 부활 · 약관대출 · 해지]
  PO --> CL[보험금 청구 · 심사 · 조사 · 지급]
  PO --> CM[수수료 계산 · 지급 · 환수]
  PO --> RI[재보험 출재 · 분기 정산]
  B & CL & CM & RI & CH --> GL[회계 분개 · 월말 책임준비금 · IFRS17]
  C & PO & CL --> CS[상담이력 · 민원 · 1:1문의]
  GL & CS --> AU[감사로그 · 개인정보접근기록]
```

생성 데이터는 업무 규칙에 맞게 서로 연결되어 있고, 사이트에서 하는 일도 같은 규칙을 따릅니다. 그래서 가입·청구·마감을 한 뒤에도 `lifeins verify --reconcile-only` 의 대사 41개 항목이 모두 맞습니다.

- **청약과 계약** — 승낙·조건부승낙된 청약만 계약이 되고, 할증률·부담보는 계약담보에 반영됩니다. 거절·철회·취소·심사중 청약도 함께 있습니다.
- **나이와 가족** — 피보험자는 상품의 가입나이 안에 있고, 어린이보험은 부모가 계약자, 자녀가 피보험자입니다. 배우자·자녀 관계는 고객관계와 계약관계자에 똑같이 들어 있습니다. 실손의료비보험은 한 사람이 하나만 가입합니다.
- **온라인 채널** — 2019년 이후 온라인 비중이 해마다 커집니다(2019년 신계약의 9%, 2026년 48%). 온라인 계약에는 회원, 설계, 청약서 진행, 전자서명, 결제 기록이 이어져 있습니다.
- **유지율** — 금융감독원이 발표한 2025년 통계 수준에 맞췄습니다: SF=1 에서 13회차 88.0%, 25회차 73.9%, 37회차 60.1%, 61회차 45.5%. 곡선은 `04_generate_data.sql` 의 `gen.persistency_curve`, 채널 차이는 `gen.channel_lapse_factor` 에서 바꿉니다.
- **계약 상태** — SF=1 기준 정상 유지 60.5%, 해지 24.8%, 실효 7.4%, 만기 3.5%, 납입완료 1.8%, 청약철회 1.5%, 사망소멸 0.5%. 상태가 바뀔 때마다 `policy_status_history` 에 남고, 월납은 2회 연속, 그 밖의 주기는 1회 미납되면 실효됩니다.
- **해약환급금** — `product.reserve_factor` 가 보험기간·납입기간·경과년도별 비율을 갖습니다. 실손은 환급금이 없고, 정기보험처럼 기간이 정해진 보장성은 중간에 쌓였다가 만기에 0 이 되며, 저축·연금은 몇 해 지나면 낸 돈을 넘습니다.
- **보험금** — 사망보험금은 소멸 계약에만, 만기보험금은 저축성 만기 계약에만 있습니다. 진단·수술·입원·실손은 담보 보험료 × 목표 손해율(`gen.claim_assumption`)로 발생률을 정해 상품별 손해율이 현실적인 범위에 있습니다(2024년 이후 종신 10%, 정기 41%, 암 39%, 실손 107%).
- **수수료와 재보험** — 수수료 원장은 초년도·계속 수수료, 13회차 유지 보너스, 환수를 기록합니다. 재보험은 담보별 보유한도를 넘긴 계약담보를 출재하고 분기마다 정산합니다.
- **회계** — 수납·보험금·수수료·환급금·대출·재보험·보험수익이 모두 전표로 이어지고, 전표 합계가 업무 원장과 맞습니다. 보험수익 비율(`gen.revenue_assumption`)과 목표 손해율은 데모용 가정이며 특정 회사의 실적이 아닙니다.

### 5-3. 설계 포인트 (PostgreSQL 기능 활용)

| 항목 | 적용 내용 |
|---|---|
| 기본키 | 비파티션 테이블: `bigint GENERATED BY DEFAULT AS IDENTITY` / 파티션 테이블: 시퀀스 기본값 + (ID, 파티션키) 복합 PK |
| 파티션 | 월별 `RANGE` 14개 테이블(+DEFAULT 파티션), `service.contact_history` 는 RANGE(월) → HASH(customer_id) 4개 2단계 |
| FK 정책 | 마스터/트랜잭션 테이블 사이에는 FK 제약 111개, **대량 이력(파티션) 테이블은 적재와 파티션 관리를 위해 FK 없이 논리 참조**(ERD 점선, 대사 쿼리로 고아 레코드 0건 확인) |
| 인덱스 | B-tree 복합/부분 인덱스(`WHERE payment_status = '02'`), `BRIN`(수납일시), `GIN`(변경 전후 JSONB), 구체화 뷰 유니크 인덱스 |
| 데이터 타입 | `numeric(15,0)` 원 단위 금액, `timestamptz`, `jsonb`(변경 전후값·감사·인수규칙 조건), `integer[]`(적용 규칙 목록), `inet`(접근 IP), 생성 컬럼(`bmi`) |
| 코드 관리 | 모든 코드 컬럼은 `common.code`(112개 코드그룹, 574개 코드)로 해석 — `common.fn_code_name('POLICY_STATUS', policy_status)` |
| 영업일 | `common.fn_business_date()`, `fn_business_now()` 가 업무의 오늘을 정합니다. 서버 날짜와 상관없이 데이터의 시간이 이어집니다 |
| 업무 파라미터 | 약관대출 한도율, 청약철회 기간, 자동지급 한도 같은 값은 `common.business_parameter` 에서 적용일자별로 관리하고 `common.fn_param('LOAN_LIMIT_RATE')` 로 읽습니다 |
| 뷰/함수 | `policy.v_policy_overview`, `billing.v_policy_arrears`, `claim.v_claim_summary`, `accounting.v_reserve_by_product_month`, `sales.v_org_hierarchy`(재귀 CTE), `digital.v_funnel_monthly`, `commission.mv_agent_performance_monthly`(구체화 뷰), `policy.fn_estimate_surrender_value()`, `billing.fn_policy_unpaid_summary()` |
| 트리거 | `policy.policy.policy_status` 변경 시 상태이력 자동 기록, `customer.customer` 수정 시 감사로그·변경이력 기록. 처리자는 `SET LOCAL lifeins.user_id` 로 넘깁니다 |
| 시간대 | DB 기본 `timezone = 'Asia/Seoul'` (파티션 경계·업무일자 기준) |

### 5-4. 파티션 전략

| 테이블 | 파티션 키 | 구간 |
|---|---|---|
| `billing.premium_payment` 보험료수납이력 | `due_date` (납입기일) | 2024-01 ~ 2026-12 월별 + DEFAULT |
| `commission.commission_ledger` 수수료원장 | `settlement_month` | 2024-01 ~ 2026-12 |
| `reinsurance.cession_premium` 출재보험료정산 | `settlement_month` | 2024-01 ~ 2026-12 |
| `accounting.journal_entry` 회계분개 | `entry_date` | 2024-01 ~ 2026-12 |
| `accounting.reserve_snapshot` 책임준비금스냅샷 | `snapshot_date` | 2025-01 ~ 2026-12 |
| `service.contact_history` 고객상담이력 | `contact_at` → HASH(`customer_id`) | 2024-01 ~ 2026-12 × 4 |
| `digital.login_history` 로그인이력 | `logged_in_at` | 2024-01 ~ 2026-12 |
| `audit.audit_log` 감사로그 | `logged_at` | 2024-01 ~ 2026-12 |
| `audit.personal_data_access_log` 개인정보접근기록 | `accessed_at` | 2024-01 ~ 2026-12 |
| `customer.customer_change_history` 고객정보변경이력 | `changed_at` | 2019-01 ~ 2026-12 |
| `policy.policy_status_history` 계약상태이력 | `changed_at` | 2019-01 ~ 2026-12 |
| `policy.policy_change` 계약변경(보전) | `requested_at` | 2019-01 ~ 2026-12 |
| `policy.policy_loan_transaction` 약관대출거래이력 | `txn_at` | 2019-01 ~ 2026-12 |
| `claim.claim_payment` 보험금지급이력 | `paid_at` | 2019-01 ~ 2026-12 |

파티션 이름 규칙: `<table>_yYYYYmMM` (예: `premium_payment_y2026m09`), 서브파티션 `_h0 ~ _h3`, 기본 파티션 `<table>_default`.

```sql
-- 특정 테이블에 구간 파티션 생성(멱등)
SELECT common.fn_create_monthly_partitions('billing', 'premium_payment', DATE '2027-01-01', DATE '2027-07-01');

-- 등록부(common.partition_registry)의 모든 파티션 테이블에 향후 3개월 파티션 선생성 (월배치용)
SELECT * FROM common.fn_ensure_future_partitions(3);

-- 보존기간(36개월) 경과 파티션 DETACH → 아카이브 후 DROP
SELECT * FROM common.fn_detach_expired_partitions('audit', 'audit_log', 36);
```

파티션이 없는 달의 데이터는 DEFAULT 파티션에 들어가고, 그러고 나면 그 달의 파티션을 만들 수 없어 행을 먼저 옮겨야 합니다. 구축할 때와 월말 마감 때 다음 3개월분을 미리 만들며, 준비 상태는 `lifeins query 41-04`, `41-05` 로 확인합니다. 운영 환경에서는 `pg_partman` 으로 대체할 수 있습니다.

---

## 6. 쿼리와 검증

```powershell
.\target\release\lifeins query              # 쿼리 목록
.\target\release\lifeins query 06-06        # 해약환급금 조회와 예상 실수령액
.\target\release\lifeins query 14-01        # 월별 온라인 청약 퍼널
.\target\release\lifeins verify             # 리포트와 대사
.\target\release\lifeins verify --reconcile-only
```

쿼리는 메타명령이 없는 순수 SQL 이라 DBeaver 나 pgAdmin 에 붙여 넣어도 됩니다. 뷰와 함수를 쓰는 예:

```sql
-- 계약 종합 조회 (뷰)
SELECT * FROM policy.v_policy_overview WHERE policy_id = 12345;

-- 특정 계약의 미납 요약 / 해약환급금 추정
SELECT * FROM billing.fn_policy_unpaid_summary(12345);
SELECT policy.fn_estimate_surrender_value(12345);

-- 월별 온라인 청약 퍼널
SELECT * FROM digital.v_funnel_monthly ORDER BY 1 DESC LIMIT 12;

-- 파티션 프루닝 확인
EXPLAIN (COSTS OFF)
SELECT * FROM billing.premium_payment
 WHERE policy_id = 12345 AND due_date BETWEEN DATE '2026-07-01' AND DATE '2026-09-30';
```

---

## 7. 고치고 시험하기

### 7-1. 테이블을 고칠 때

`crates/lifeins-model/src/tables/` 가 DDL·ERD·데이터 사전의 단일 소스입니다. 고친 뒤 아래를 실행하면 `01/02/05/99` SQL, `docs/data_dictionary.md`, `erd/` 가 다시 만들어집니다(`03`, `04` 의 컬럼 목록은 직접 맞춰야 합니다).

```bash
cargo run -- gen ddl      # SQL 과 데이터 사전
cargo run -- gen erd      # ERD (Graphviz 의 dot 과 Noto Sans CJK 글꼴 필요)
```

### 7-2. 시험

```bash
cargo test --workspace                                    # 데이터베이스가 필요 없는 시험

# 사이트 통합 시험. 계약을 만들고 영업일도 넘기므로 지워도 되는 DB 를 따로 만들어 쓴다
cargo run -- build -s 0.02 -d lifeins_test --drop
LIFEINS_TEST_DB=lifeins_test cargo test -p lifeins-web --test site
```

PowerShell 에서는 `$env:LIFEINS_TEST_DB = "lifeins_test"` 를 먼저 실행합니다. 통합 시험은 이런 것을 확인합니다.

- 사이트의 보험료 계산이 데이터 생성기가 만든 청약의 담보별 보험료와 1원까지 같은지
- 가입 → 청구 → 자동지급, 약관대출 → 상환 → 철회, 대출이 남은 계약의 해지
- 남의 계약·청구·증명서를 주소로 열 수 없는지, 직원이 맡은 업무만 할 수 있는지, 다른 사이트에서 보낸 요청을 막는지, 비밀번호를 여러 번 틀리면 잠기는지
- 한 주를 마감한 뒤에도 업무 원장과 전표가 맞는지

---

## 8. 참고 사항

- 구축에 실패했거나 처음부터 다시 만들려면 `lifeins build --drop` 을 쓰세요. 스키마만 지우려면 `sql/99_drop_all.sql` 을 실행합니다.
- 파티션 테이블의 `pk_*` 는 (ID, 파티션 키) 복합키이므로 이력 테이블을 단독 ID 로 찾을 때는 파티션 키를 함께 쓰세요.
- EDB Postgres Advanced Server 에서는 `edb_redwood_date = off` 로 두고 쓰세요. 이 환경에서는 실행해 보지 않았습니다.
- 인명·법인명·병원명·주소·계좌·진단 내역은 무작위 조합으로 만든 가상 데이터입니다. 은행·카드사·재보험사 이름은 업무 화면을 알아보기 쉽게 하려고 넣었을 뿐 실제 거래와 관계없습니다.
- 사이트 글꼴은 [Hahmlet](https://github.com/hyper-type/hahmlet) 과 [IBM Plex Sans KR](https://github.com/IBM/plex) 에서 쓰는 글자만 추린 것입니다(SIL Open Font License 1.1, `crates/lifeins-web/static/licenses/`).
