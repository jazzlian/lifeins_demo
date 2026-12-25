//! policy — 보험계약/보전: 보험계약 마스터, 계약관계자, 계약담보, 상태이력, 계약변경(보전), 약관대출, 해지, 부활

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("policy", "policy", "보험계약")
            .desc("성립된 보험계약 마스터(계약일·책임개시·만기·납입조건·상태)")
            .kind(Kind::Master)
            .rows(814_000)
            .cols([
                col("policy_id", "bigint", "계약ID").pk().identity(),
                col("policy_no", "varchar(20)", "증권번호").nn().unique(),
                col("application_id", "bigint", "청약ID").nn().unique().fk("underwriting.application.application_id"),
                col("product_id", "integer", "상품ID").nn().fk("product.product.product_id"),
                col("product_version_id", "integer", "상품버전ID").nn().fk("product.product_version.product_version_id"),
                col("policyholder_customer_id", "bigint", "계약자고객ID").nn().fk("customer.customer.customer_id"),
                col("insured_customer_id", "bigint", "피보험자고객ID").nn().fk("customer.customer.customer_id"),
                col("agent_id", "integer", "모집인ID").nn().fk("sales.agent.agent_id"),
                col("org_id", "integer", "모집조직ID").nn().fk("sales.organization.org_id"),
                col("channel_type", "varchar(2)", "채널유형").nn(),
                col("ifrs17_group_id", "integer", "IFRS17계약그룹ID").fk("accounting.ifrs17_contract_group.group_id"),
                col("contract_date", "date", "계약일").nn(),
                col("issue_date", "date", "증권발행일"),
                col("effective_date", "date", "책임개시일").nn(),
                col("maturity_date", "date", "만기일").desc("종신은 NULL"),
                col("payment_end_date", "date", "납입완료예정일"),
                col("insurance_term", "smallint", "보험기간(년)").nn(),
                col("payment_term", "smallint", "납입기간(년)").nn(),
                col("payment_frequency", "varchar(2)", "납입주기").nn(),
                col("payment_method", "varchar(2)", "납입방법").nn(),
                col("premium_amount", "numeric(15,0)", "회당보험료").nn(),
                col("annualized_premium", "numeric(15,0)", "연환산보험료").nn(),
                col("main_sum_assured", "numeric(15,0)", "주계약가입금액").nn(),
                col("policy_status", "varchar(2)", "계약상태").nn().desc("01 정상(유지), 02 납입완료, 03 실효, 04 해지, 05 만기, 06 소멸(사망), 07 청약철회/취소"),
                col("status_changed_date", "date", "상태변경일"),
                col("lapse_date", "date", "실효일"),
                col("termination_date", "date", "종료일").desc("해지/만기/소멸일"),
                col("termination_reason_code", "varchar(2)", "종료사유").desc("01 임의해지, 02 실효후해지, 03 만기, 04 사망, 05 청약철회, 06 고지의무위반"),
                col("paid_installments", "integer", "납입회차").nn().default("0"),
                col("accumulated_premium", "numeric(18,0)", "납입보험료누계").nn().default("0"),
                col("cash_value", "numeric(15,0)", "해약환급금(최근산출)"),
                col("reinstatement_count", "smallint", "부활횟수").nn().default("0"),
                col("currency_code", "char(3)", "통화코드").nn().default("'KRW'"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
                col("updated_at", "timestamptz", "수정일시").nn().default("now()"),
            ])
            .index(index(["policyholder_customer_id"]))
            .index(index(["insured_customer_id"]))
            .index(index(["agent_id"]))
            .index(index(["org_id", "contract_date"]))
            .index(index(["product_id", "contract_date"]))
            .index(index(["policy_status", "status_changed_date"]))
            .index(index(["contract_date"]))
            .index(index(["maturity_date"]).filter("maturity_date IS NOT NULL"))
            .check("payment_frequency IN ('01','02','03','04','05')")
            .check("policy_status IN ('01','02','03','04','05','06','07')"),
        table("policy", "policy_party", "계약관계자")
            .desc("계약자/주피보험자/종피보험자/수익자/지정대리청구인 등 계약 관계자")
            .kind(Kind::Master)
            .rows(2_640_000)
            .cols([
                col("policy_party_id", "bigint", "계약관계자ID").pk().identity(),
                col("policy_id", "bigint", "계약ID").nn().fk("policy.policy.policy_id"),
                col("customer_id", "bigint", "고객ID").nn().fk("customer.customer.customer_id"),
                col("party_role", "varchar(2)", "관계자역할").nn().desc("01 계약자, 02 주피보험자, 03 종피보험자, 04 사망수익자, 05 만기/생존수익자, 06 지정대리청구인, 07 친권자/법정대리인"),
                col("beneficiary_share_rate", "numeric(5,2)", "수익자지분율(%)"),
                col("beneficiary_order", "smallint", "수익자순위"),
                col("relation_to_insured", "varchar(2)", "피보험자와의관계").desc("01 본인, 02 배우자, 03 자녀, 04 부모, 05 형제자매, 06 법정상속인, 07 기타"),
                col("valid_from", "date", "유효시작일").nn(),
                col("valid_to", "date", "유효종료일"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["policy_id"]))
            .index(index(["customer_id"])),
        table("policy", "policy_coverage", "계약담보")
            .desc("계약에 부가된 주계약/특약 담보별 가입금액·보험료·상태")
            .kind(Kind::Master)
            .rows(2_620_000)
            .cols([
                col("policy_coverage_id", "bigint", "계약담보ID").pk().identity(),
                col("policy_id", "bigint", "계약ID").nn().fk("policy.policy.policy_id"),
                col("coverage_id", "integer", "담보ID").nn().fk("product.coverage.coverage_id"),
                col("sum_assured", "numeric(15,0)", "가입금액").nn(),
                col("premium", "numeric(12,0)", "담보보험료").nn(),
                col("insurance_term", "smallint", "보험기간(년)").nn(),
                col("payment_term", "smallint", "납입기간(년)").nn(),
                col("coverage_start_date", "date", "보장개시일").nn(),
                col("coverage_end_date", "date", "보장종료일"),
                col("coverage_status", "varchar(2)", "담보상태").nn().desc("01 유효, 02 해지, 03 소멸, 04 만기"),
                col("loading_rate", "numeric(5,2)", "할증률(%)"),
                col("exclusion_yn", "char(1)", "부담보여부").nn().default("'N'"),
                col("exclusion_end_date", "date", "부담보종료일"),
                col("renewal_count", "smallint", "갱신횟수").nn().default("0"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["policy_id"]))
            .index(index(["coverage_id"])),
        table("policy", "policy_status_history", "계약상태이력")
            .desc("계약 상태 전이(성립→실효→부활→해지 등) 이력 (월별 RANGE 파티션)")
            .kind(Kind::History)
            .rows(1_160_000)
            .partition(monthly("changed_at", WIN_FULL))
            .cols([
                col("history_id", "bigint", "이력ID").pk().seq(),
                col("policy_id", "bigint", "계약ID").nn().reference("policy.policy.policy_id"),
                col("changed_at", "timestamptz", "변경일시").nn(),
                col("old_status", "varchar(2)", "변경전상태"),
                col("new_status", "varchar(2)", "변경후상태").nn(),
                col("reason_code", "varchar(2)", "사유코드"),
                col("reason_detail", "varchar(200)", "사유상세"),
                col("changed_by", "varchar(30)", "변경자").desc("사용자ID 또는 배치명"),
            ])
            .index(index(["policy_id", "changed_at"])),
        table("policy", "policy_change", "계약변경(보전)")
            .desc("계약자/수익자/납입방법/감액/특약해지/부활 등 보전 처리 내역, 변경 전후 값 JSONB (월별 RANGE 파티션)")
            .kind(Kind::History)
            .rows(618_000)
            .partition(monthly("requested_at", WIN_FULL))
            .cols([
                col("change_id", "bigint", "변경ID").pk().seq(),
                col("policy_id", "bigint", "계약ID").nn().reference("policy.policy.policy_id"),
                col("change_type", "varchar(2)", "변경유형").nn().desc("01 계약자변경, 02 수익자변경, 03 납입방법변경, 04 자동이체계좌변경, 05 보험료감액, 06 특약해지, 07 부활, 08 주소/연락처변경, 09 납입주기변경, 10 연금개시신청, 11 증권재발행, 12 담보추가"),
                col("requested_at", "timestamptz", "신청일시").nn(),
                col("effective_date", "date", "변경효력일"),
                col("change_status", "varchar(2)", "처리상태").nn().desc("01 접수, 02 처리완료, 03 반려, 04 취소"),
                col("request_channel", "varchar(2)", "신청채널").desc("01 콜센터, 02 모바일앱, 03 홈페이지, 04 지점, 05 설계사"),
                col("before_value", "jsonb", "변경전값"),
                col("after_value", "jsonb", "변경후값"),
                col("handled_by", "varchar(30)", "처리자"),
                col("completed_at", "timestamptz", "처리완료일시"),
            ])
            .index(index(["policy_id", "requested_at"]))
            .index(index(["after_value"]).using("gin")),
        table("policy", "policy_loan", "약관대출")
            .desc("해약환급금 범위 내 약관대출 원장")
            .kind(Kind::Transaction)
            .rows(18_200)
            .cols([
                col("loan_id", "bigint", "대출ID").pk().identity(),
                col("loan_no", "varchar(20)", "대출번호").nn().unique(),
                col("policy_id", "bigint", "계약ID").nn().fk("policy.policy.policy_id"),
                col("loan_date", "date", "대출실행일").nn(),
                col("loan_amount", "numeric(15,0)", "대출원금").nn(),
                col("interest_rate", "numeric(6,4)", "대출이율(%)").nn(),
                col("outstanding_balance", "numeric(15,0)", "대출잔액").nn(),
                col("accrued_interest", "numeric(15,0)", "미수이자").nn().default("0"),
                col("loan_status", "varchar(2)", "대출상태").nn().desc("01 정상, 02 완제, 03 연체, 04 상계처리"),
                col("repaid_date", "date", "완제일"),
                col("last_interest_date", "date", "최종이자납입일"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["policy_id"])),
        table("policy", "policy_loan_transaction", "약관대출거래이력")
            .desc("대출실행/원금상환/이자납입/상계 거래 (월별 RANGE 파티션)")
            .kind(Kind::History)
            .rows(120_000)
            .partition(monthly("txn_at", WIN_FULL))
            .cols([
                col("txn_id", "bigint", "거래ID").pk().seq(),
                col("loan_id", "bigint", "대출ID").nn().reference("policy.policy_loan.loan_id"),
                col("policy_id", "bigint", "계약ID").nn().reference("policy.policy.policy_id"),
                col("txn_at", "timestamptz", "거래일시").nn(),
                col("txn_type", "varchar(2)", "거래유형").nn().desc("01 대출실행, 02 원금상환, 03 이자납입, 04 이자원가산입, 05 상계"),
                col("amount", "numeric(15,0)", "거래금액").nn(),
                col("balance_after", "numeric(15,0)", "거래후잔액").nn(),
                col("channel_code", "varchar(2)", "거래채널"),
            ])
            .index(index(["loan_id", "txn_at"])),
        table("policy", "surrender", "해지(해약)")
            .desc("임의해지/실효후해지/청약철회 등 계약 해지 및 해약환급금 지급")
            .kind(Kind::Transaction)
            .rows(213_000)
            .cols([
                col("surrender_id", "bigint", "해지ID").pk().identity(),
                col("policy_id", "bigint", "계약ID").nn().fk("policy.policy.policy_id"),
                col("surrender_date", "date", "해지일").nn(),
                col("surrender_type", "varchar(2)", "해지유형").nn().desc("01 임의해지, 02 실효후해지, 03 청약철회, 04 품질보증해지, 05 고지의무위반해지"),
                col("reserve_amount", "numeric(15,0)", "해지시준비금").nn(),
                col("surrender_charge", "numeric(15,0)", "해약공제액").nn().default("0"),
                col("loan_offset_amount", "numeric(15,0)", "대출상계액").nn().default("0"),
                col("unpaid_premium_offset", "numeric(15,0)", "미납보험료상계액").nn().default("0"),
                col("paid_amount", "numeric(15,0)", "실지급액").nn(),
                col("paid_at", "timestamptz", "지급일시"),
                col("bank_code", "varchar(3)", "은행코드"),
                col("account_no_masked", "varchar(30)", "계좌번호마스킹"),
                col("reason_code", "varchar(2)", "해지사유").desc("01 경제적사유, 02 타상품가입, 03 보장불필요, 04 불만, 05 기타"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["policy_id"]))
            .index(index(["surrender_date"])),
        table("policy", "reinstatement", "부활")
            .desc("실효 계약의 부활(연체보험료·이자 납입, 재심사)")
            .kind(Kind::Transaction)
            .rows(8_080)
            .cols([
                col("reinstatement_id", "bigint", "부활ID").pk().identity(),
                col("policy_id", "bigint", "계약ID").nn().fk("policy.policy.policy_id"),
                col("lapse_date", "date", "실효일").nn(),
                col("reinstatement_date", "date", "부활일").nn(),
                col("overdue_premium", "numeric(15,0)", "연체보험료").nn(),
                col("overdue_interest", "numeric(15,0)", "연체이자").nn().default("0"),
                col("uw_required_yn", "char(1)", "재심사필요여부").nn().default("'N'"),
                col("reinstatement_status", "varchar(2)", "부활상태").nn().desc("01 신청, 02 승인, 03 거절"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
            ])
            .index(index(["policy_id"])),
        table("policy", "certificate_issue", "증명서발급이력")
            .desc("보험증권·납입증명서·가입확인서 발급 내역")
            .kind(Kind::Transaction)
            .rows(124_000)
            .cols([
                col("certificate_id", "bigint", "발급ID").pk().identity(),
                col("certificate_no", "varchar(20)", "발급번호").nn().unique(),
                col("policy_id", "bigint", "계약ID").nn().fk("policy.policy.policy_id"),
                col("customer_id", "bigint", "신청고객ID").nn().fk("customer.customer.customer_id"),
                col("certificate_type", "varchar(2)", "증명서유형").nn().desc("01 보험증권, 02 보험료납입증명서, 03 보험가입확인서, 04 해약환급금확인서"),
                col("target_year", "smallint", "대상연도").desc("납입증명서의 납입연도"),
                col("issue_channel", "varchar(2)", "발급채널").nn().desc("01 콜센터, 02 모바일앱, 03 홈페이지, 04 지점, 05 설계사"),
                col("issued_at", "timestamptz", "발급일시").nn(),
            ])
            .index(index(["policy_id"]))
            .index(index(["customer_id"])),
    ]
}
