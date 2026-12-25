-- ============================================================================
--  lifeins 정합성 점검 : 40. 업무 원장 사이의 대사
--  모든 항목의 건수(또는 차이)가 0 이어야 정상이다. 월마감 전이나 데이터를 고친 뒤에 실행한다.
--  기본 구축 검증은 sql/07_verify.sql, 이 파일은 업무 규칙 점검이다.
-- ============================================================================

-- [40-01] 계약 · 수납
-- 용도: 계약보험료와 담보보험료, 납입누계와 실제 수납, 실효 요건
SELECT 1 AS 번호, '계약보험료 ≠ 담보보험료 합계' AS 점검항목, count(*) AS 건수 FROM policy.policy p
JOIN (SELECT policy_id, sum(premium) AS prem FROM policy.policy_coverage GROUP BY 1) c USING (policy_id) WHERE p.premium_amount <> c.prem
UNION ALL SELECT 2, '납입누계 ≠ 실제 수납(2024년 이후 계약)', count(*) FROM policy.policy p
JOIN (SELECT policy_id, sum(paid_amount) AS amt FROM billing.premium_payment WHERE due_date >= DATE '2024-01-01' AND payment_status IN ('01','03')
    GROUP BY 1) pp USING (policy_id) WHERE p.contract_date >= DATE '2024-01-01' AND p.policy_status <> '07' AND p.accumulated_premium <> pp.amt
UNION ALL SELECT 3, '유지 계약인데 62일 넘게 미납', count(*) FROM policy.policy p
WHERE p.policy_status = '01' AND p.payment_frequency = '01'
  AND EXISTS (SELECT 1 FROM billing.premium_payment pp
      WHERE pp.policy_id = p.policy_id AND pp.payment_status = '02' AND pp.due_date >= DATE '2024-01-01' AND pp.due_date < DATE '2026-09-15' - 62)
UNION ALL SELECT 4, '일시납 계약 실효', count(*) FROM policy.policy WHERE payment_frequency = '05' AND lapse_date IS NOT NULL
UNION ALL SELECT 5, '상태이력의 마지막 상태 ≠ 계약 상태', count(*) FROM policy.policy p
JOIN (SELECT DISTINCT ON (policy_id) policy_id, new_status
    FROM policy.policy_status_history ORDER BY policy_id, changed_at DESC, history_id DESC) h USING (policy_id) WHERE p.policy_status <> h.new_status
UNION ALL SELECT 6, '사망수익자 지분 합계 ≠ 100%', count(*)
FROM (SELECT policy_id FROM policy.policy_party WHERE party_role = '04' AND valid_to IS NULL GROUP BY policy_id
    HAVING sum(beneficiary_share_rate) <> 100) x
UNION ALL SELECT 7, '약관대출 잔액 ≠ 마지막 거래 잔액', count(*) FROM policy.policy_loan l
JOIN (SELECT DISTINCT ON (loan_id) loan_id, balance_after
    FROM policy.policy_loan_transaction ORDER BY loan_id, txn_at DESC, txn_id DESC) t USING (loan_id)
WHERE l.loan_status IN ('01','03') AND l.outstanding_balance <> t.balance_after
ORDER BY 1;

-- [40-02] 보험금
-- 용도: 청구와 담보 합계, 지급액, 처리 순서
SELECT 1 AS 번호, '청구액 ≠ 담보별 청구 합계' AS 점검항목, count(*) AS 건수 FROM claim.claim c
JOIN (SELECT claim_id, sum(claimed_amount) AS amt FROM claim.claim_coverage GROUP BY 1) x USING (claim_id) WHERE c.claimed_amount <> x.amt
UNION ALL SELECT 2, '지급완료인데 지급 이력 없음(2024년 이후)', count(*) FROM claim.claim c
WHERE c.claim_status IN ('05','07') AND c.paid_amount > 0 AND c.decision_date >= DATE '2024-01-01'
  AND NOT EXISTS (SELECT 1 FROM claim.claim_payment p WHERE p.claim_id = c.claim_id AND p.paid_at >= TIMESTAMPTZ '2024-01-01')
UNION ALL SELECT 3, '결정일보다 앞선 지급', count(*) FROM claim.claim_payment p JOIN claim.claim c USING (claim_id)
WHERE p.paid_at::date < c.decision_date
UNION ALL SELECT 4, '접수일보다 앞선 결정', count(*) FROM claim.claim WHERE decision_date < receipt_date
UNION ALL SELECT 5, '접수일보다 늦은 사고일', count(*) FROM claim.claim WHERE accident_date > receipt_date
UNION ALL SELECT 6, '면책기간 안의 사고에 지급', count(*) FROM claim.claim c JOIN claim.claim_coverage cc USING (claim_id)
JOIN product.coverage cv ON cv.coverage_id = cc.coverage_id JOIN policy.policy p ON p.policy_id = c.policy_id
WHERE cc.approved_amount > 0 AND cv.waiting_period_days > 0 AND c.claim_type NOT IN ('01','06')
  AND c.accident_date < p.effective_date + cv.waiting_period_days
UNION ALL SELECT 7, '성별과 맞지 않는 암 진단', count(*) FROM claim.claim c JOIN customer.customer i ON i.customer_id = c.insured_customer_id
WHERE (i.gender = 'F' AND c.diagnosis_code LIKE 'C61%')
  OR (i.gender = 'M' AND (c.diagnosis_code LIKE 'C53%' OR c.diagnosis_code LIKE 'C54%' OR c.diagnosis_code LIKE 'C56%'))
ORDER BY 1;

-- [40-03] 수수료 · 재보험
-- 용도: 한도, 산식, 출재 누락
SELECT 1 AS 번호, '실지급 ≠ 수수료 - 원천세 - 환수' AS 점검항목, count(*) AS 건수 FROM commission.commission_ledger
WHERE settlement_month >= DATE '2024-01-01' AND net_amount <> commission_amount - tax_amount - clawback_amount
UNION ALL SELECT 2, '초년도 수수료 1,200% 초과', count(*)
FROM (SELECT l.policy_id FROM commission.commission_ledger l JOIN policy.policy p ON p.policy_id = l.policy_id
    WHERE l.settlement_month >= DATE '2024-01-01' AND l.settlement_month <= (p.contract_date + interval '12 months')::date
      AND p.contract_date >= DATE '2024-01-01' GROUP BY l.policy_id, p.annualized_premium HAVING sum(l.commission_amount) > p.annualized_premium) x
UNION ALL SELECT 3, '청약철회 계약에 지급된 수수료', count(*) FROM commission.commission_ledger l JOIN policy.policy p ON p.policy_id = l.policy_id
WHERE l.settlement_month >= DATE '2024-01-01' AND p.policy_status = '07'
UNION ALL SELECT 4, '출재금액 > 가입금액', count(*) FROM reinsurance.cession ce JOIN policy.policy_coverage pc USING (policy_coverage_id)
WHERE ce.ceded_sum_assured > pc.sum_assured
UNION ALL SELECT 5, '한 담보가 여러 특약에 중복 출재', count(*)
FROM (SELECT policy_coverage_id FROM reinsurance.cession GROUP BY 1 HAVING count(*) > 1) x
UNION ALL SELECT 6, '종료 계약인데 출재 유효', count(*) FROM reinsurance.cession ce JOIN policy.policy p USING (policy_id)
WHERE ce.cession_status = '01' AND p.policy_status NOT IN ('01','02')
ORDER BY 1;

-- [40-04] 회계 대사 (업무 원장 합계 - 전표 합계, 2024년 이후)
-- 용도: 보조원장과 총계정원장이 맞는지. 차이 0 이 정상
WITH gl AS (
    SELECT CASE WHEN account_code = '2100' AND source_ref_type = 'DAILY_COLLECTION' THEN '1 수납보험료' WHEN account_code = '5110' THEN '2 지급보험금'
                WHEN account_code = '5210' THEN '3 모집수수료' WHEN account_code = '5510' THEN '4 해약환급금'
                WHEN account_code = '5310' THEN '5 출재보험료' WHEN account_code = '4300' THEN '6 재보험 회수' END AS item,
                abs(sum(debit_amount - credit_amount)) AS amt
    FROM accounting.journal_entry WHERE entry_date >= DATE '2024-01-01' GROUP BY 1
),
led AS (
    SELECT '1 수납보험료' AS item, sum(paid_amount) AS amt FROM billing.premium_payment
    WHERE paid_at >= TIMESTAMPTZ '2024-01-01' AND payment_status IN ('01','03','06')
    UNION ALL SELECT '2 지급보험금', sum(net_amount) FROM claim.claim_payment
    WHERE paid_at >= TIMESTAMPTZ '2024-01-01' AND payment_status = '01' AND payment_type <> '03'
    UNION ALL SELECT '3 모집수수료', sum(commission_amount - clawback_amount) FROM commission.commission_ledger
    WHERE settlement_month >= DATE '2024-01-01' AND payment_status = '03'
    UNION ALL SELECT '4 해약환급금', sum(paid_amount + loan_offset_amount) FROM policy.surrender
    WHERE paid_at >= TIMESTAMPTZ '2024-01-01' AND surrender_type <> '03'
    UNION ALL SELECT '5 출재보험료', sum(ceded_premium) FROM reinsurance.cession_premium
    WHERE settlement_month >= DATE '2024-01-01' AND settlement_status = '03'
    UNION ALL SELECT '6 재보험 회수', sum(recovered_claim) FROM reinsurance.cession_premium
    WHERE settlement_month >= DATE '2024-01-01' AND settlement_status = '03'
)
SELECT led.item AS 항목, led.amt AS 업무원장, gl.amt AS 전표, led.amt - gl.amt AS 차이 FROM led LEFT JOIN gl USING (item)
UNION ALL SELECT '7 전표 차변 - 대변', NULL, NULL, sum(debit_amount - credit_amount) FROM accounting.journal_entry
WHERE entry_date >= DATE '2024-01-01'
ORDER BY 1;

-- [40-05] 참조 무결성 (FK 가 없는 파티션 테이블의 논리적 참조)
-- 용도: 부모 없는 자식 행. 파티션 테이블은 성능 때문에 FK 를 두지 않으므로 주기적으로 점검한다
SELECT 1 AS 번호, '수납 → 계약' AS 점검항목, count(*) AS 건수 FROM billing.premium_payment x
WHERE x.due_date >= DATE '2026-01-01' AND NOT EXISTS (SELECT 1 FROM policy.policy p WHERE p.policy_id = x.policy_id)
UNION ALL SELECT 2, '보험금지급 → 청구', count(*) FROM claim.claim_payment x
WHERE x.paid_at >= TIMESTAMPTZ '2019-01-01' AND NOT EXISTS (SELECT 1 FROM claim.claim c WHERE c.claim_id = x.claim_id)
UNION ALL SELECT 3, '수수료 → 모집인', count(*) FROM commission.commission_ledger x
WHERE x.settlement_month >= DATE '2026-01-01' AND NOT EXISTS (SELECT 1 FROM sales.agent a WHERE a.agent_id = x.agent_id)
UNION ALL SELECT 4, '출재보험료 → 출재', count(*) FROM reinsurance.cession_premium x
WHERE x.settlement_month >= DATE '2024-01-01' AND NOT EXISTS (SELECT 1 FROM reinsurance.cession c WHERE c.cession_id = x.cession_id)
UNION ALL SELECT 5, '전표 → 계정과목', count(*) FROM accounting.journal_entry x
WHERE x.entry_date >= DATE '2026-01-01' AND NOT EXISTS (SELECT 1 FROM accounting.gl_account a WHERE a.account_code = x.account_code)
UNION ALL SELECT 6, '상담 → 고객', count(*) FROM service.contact_history x
WHERE x.contact_at >= TIMESTAMPTZ '2026-01-01' AND NOT EXISTS (SELECT 1 FROM customer.customer c WHERE c.customer_id = x.customer_id)
ORDER BY 1;

-- [40-06] 기준일(2026-09-15) 이후 날짜로 기록된 업무 데이터
-- 용도: 미래 일자 오류 점검. 트랜잭션 예제를 COMMIT 한 뒤에는 0 이 아닐 수 있다
SELECT 1 AS 번호, '계약' AS 구분, count(*) AS 건수 FROM policy.policy WHERE contract_date > DATE '2026-09-15'
UNION ALL SELECT 2, '수납', count(*) FROM billing.premium_payment WHERE due_date > DATE '2026-09-15'
UNION ALL SELECT 3, '보험금 접수', count(*) FROM claim.claim WHERE receipt_date > DATE '2026-09-15'
UNION ALL SELECT 4, '보험금 지급', count(*) FROM claim.claim_payment WHERE paid_at >= TIMESTAMPTZ '2026-09-16'
UNION ALL SELECT 5, '전표', count(*) FROM accounting.journal_entry WHERE entry_date > DATE '2026-09-15'
UNION ALL SELECT 6, '민원', count(*) FROM service.complaint WHERE received_at >= TIMESTAMPTZ '2026-09-16'
ORDER BY 1;

-- [40-07] 가입자격 · 디지털채널
-- 용도: 가입할 수 없는 사람의 청약, 가족이 아닌 피보험자, 설계·청약·결제 금액 불일치
SELECT 1 AS 번호, '상품 가입나이를 벗어난 청약' AS 점검항목, count(*) AS 건수 FROM underwriting.application a
JOIN customer.customer i ON i.customer_id = a.insured_customer_id JOIN product.product p ON p.product_id = a.product_id
WHERE extract(year FROM age(a.application_date, i.birth_date)) NOT BETWEEN p.min_entry_age AND p.max_entry_age
UNION ALL SELECT 2, '미성년자가 계약자인 청약', count(*) FROM underwriting.application a JOIN customer.customer c ON c.customer_id = a.policyholder_customer_id
WHERE c.customer_type = '01' AND a.application_date < (c.birth_date + interval '19 years')::date
UNION ALL SELECT 3, '가족으로 등록되지 않은 피보험자', count(*) FROM policy.policy p
WHERE p.policyholder_customer_id <> p.insured_customer_id AND p.channel_type <> '06'
  AND NOT EXISTS (SELECT 1 FROM customer.customer_relation r WHERE r.customer_id = p.policyholder_customer_id AND r.related_customer_id = p.insured_customer_id)
UNION ALL SELECT 4, '한 사람이 실손의료비보험을 둘 이상 유지', count(*)
FROM (SELECT p.insured_customer_id FROM policy.policy p JOIN product.product pr USING (product_id) WHERE pr.product_category = '09' AND p.policy_status = '01'
    GROUP BY 1 HAVING count(*) > 1) x
UNION ALL SELECT 5, '온라인 계약인데 회원이 아닌 계약자', count(*) FROM policy.policy p
WHERE p.channel_type = '05' AND NOT EXISTS (SELECT 1 FROM digital.online_account o WHERE o.customer_id = p.policyholder_customer_id)
UNION ALL SELECT 6, '설계 합계보험료 ≠ 담보보험료 합계', count(*) FROM digital.premium_quote q
JOIN (SELECT quote_id, sum(premium) AS prem FROM digital.premium_quote_coverage GROUP BY 1) c USING (quote_id) WHERE q.total_premium <> c.prem
UNION ALL SELECT 7, '온라인 계약의 초회 결제액 ≠ 회당보험료(2024년 이후)', count(*) FROM policy.policy p
LEFT JOIN (SELECT policy_id, sum(amount) AS amt FROM billing.payment_transaction WHERE payment_purpose = '01' AND txn_status = '01' GROUP BY 1) t USING (policy_id)
JOIN billing.premium_payment pp ON pp.policy_id = p.policy_id AND pp.installment_no = 1 AND pp.due_date >= DATE '2024-01-01'
WHERE p.channel_type = '05' AND p.contract_date >= DATE '2024-01-01' AND COALESCE(t.amt, 0) <> pp.premium_amount
UNION ALL SELECT 8, '청약 수익자 지분 합계 ≠ 100%', count(*)
FROM (SELECT application_id FROM underwriting.application_party WHERE party_role IN ('04','05') GROUP BY application_id, party_role
    HAVING sum(beneficiary_share_rate) <> 100) x
ORDER BY 1;
