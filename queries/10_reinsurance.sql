-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 10. 재보험
--  가입금액이 넘긴 보유한도 중 가장 높은 특약에 출재한다(사망: 3억 초과 QS → 5억 초과 Surplus → 10억 초과 임의재보험).
-- ============================================================================

-- [10-01] 재보험 특약 현황
-- 용도: 유효 특약과 조건 확인
SELECT t.treaty_code AS 특약코드, t.treaty_name AS 특약명, r.reinsurer_name AS 재보험사, r.credit_rating AS 신용등급,
       common.fn_code_name('TREATY_TYPE', t.treaty_type) AS 유형, common.fn_code_name('BENEFIT_TYPE', t.covered_benefit_type) AS 대상급부,
       t.retention_amount AS 보유한도, t.cession_rate AS 출재율, t.treaty_limit AS 특약한도, t.effective_from AS 시작일, t.effective_to AS 종료일,
       count(ce.cession_id) FILTER (WHERE ce.cession_status = '01') AS 유효출재건
FROM reinsurance.treaty t
JOIN reinsurance.reinsurer r ON r.reinsurer_id = t.reinsurer_id
LEFT JOIN reinsurance.cession ce ON ce.treaty_id = t.treaty_id
GROUP BY t.treaty_id, r.reinsurer_id
ORDER BY t.covered_benefit_type, t.retention_amount;

-- [10-02] 계약의 출재 내역
-- 용도: 고액 계약의 보유·출재 구조 확인
-- 실제 업무: SELECT policy_id FROM policy.policy WHERE policy_no = '...'
WITH input AS (SELECT policy_id FROM reinsurance.cession WHERE cession_status = '01' ORDER BY ceded_sum_assured DESC, cession_id LIMIT 1)
SELECT p.policy_no AS 증권번호, c.coverage_name AS 담보, pc.sum_assured AS 가입금액, t.treaty_code AS 특약, r.reinsurer_name AS 재보험사,
       ce.ceded_sum_assured AS 출재금액, pc.sum_assured - ce.ceded_sum_assured AS 보유금액,
       round(ce.cession_rate * 100, 2) AS "출재비율(%)", ce.cession_date AS 출재일, common.fn_code_name('CESSION_STATUS', ce.cession_status) AS 상태
FROM input i
JOIN policy.policy p USING (policy_id)
JOIN reinsurance.cession ce USING (policy_id)
JOIN policy.policy_coverage pc ON pc.policy_coverage_id = ce.policy_coverage_id
JOIN product.coverage c ON c.coverage_id = pc.coverage_id
JOIN reinsurance.treaty t ON t.treaty_id = ce.treaty_id
JOIN reinsurance.reinsurer r ON r.reinsurer_id = t.reinsurer_id;

-- [10-03] 분기 정산서 (재보험사 · 특약별)
-- 용도: 재보험사에 보내는 분기 정산 금액. 순정산액 = 출재보험료 - 출재수수료 - 회수보험금 (양수면 지급, 음수면 수취)
SELECT r.reinsurer_name AS 재보험사, t.treaty_code AS 특약, count(*) AS 건수, sum(cp.ceded_premium) AS 출재보험료,
       sum(cp.ri_commission) AS 출재수수료, sum(cp.recovered_claim) AS 회수보험금,
       sum(cp.ceded_premium - cp.ri_commission - cp.recovered_claim) AS 순정산액,
       common.fn_code_name('SETTLEMENT_STATUS', max(cp.settlement_status)) AS 상태
FROM reinsurance.cession_premium cp
JOIN reinsurance.treaty t ON t.treaty_id = cp.treaty_id
JOIN reinsurance.reinsurer r ON r.reinsurer_id = t.reinsurer_id
WHERE cp.settlement_month = DATE '2026-04-01'                                             -- 분기 첫 달로 저장한다(2026년 2분기)
GROUP BY r.reinsurer_name, t.treaty_code ORDER BY r.reinsurer_name, t.treaty_code;

-- [10-04] 출재 누락 점검
-- 용도: 보유한도를 넘는데 출재되지 않은 유지 담보. 결과가 없어야 정상
SELECT p.policy_no AS 증권번호, c.coverage_name AS 담보, pc.sum_assured AS 가입금액, t.treaty_code AS 대상특약, t.retention_amount AS 보유한도
FROM policy.policy p
JOIN policy.policy_coverage pc ON pc.policy_id = p.policy_id
JOIN product.coverage c ON c.coverage_id = pc.coverage_id
JOIN reinsurance.treaty t ON t.covered_benefit_type = c.benefit_type AND t.treaty_type <> '03'
     AND p.contract_date BETWEEN t.effective_from AND COALESCE(t.effective_to, DATE '9999-12-31') AND pc.sum_assured > t.retention_amount
     AND (t.treaty_code = 'TR-GROUP-QS') = (p.channel_type = '06')                         -- 단체계약은 단체 특약으로만 출재
WHERE p.policy_status IN ('01','02') AND (c.benefit_type <> '08' OR c.coverage_type = '01')
  AND NOT EXISTS (SELECT 1 FROM reinsurance.cession ce WHERE ce.policy_coverage_id = pc.policy_coverage_id)
LIMIT 50;

-- [10-05] 재보험금 회수 대상 (미정산 분기)
-- 용도: 이번 분기 지급한 보험금 중 재보험사에 청구할 금액
SELECT cl.claim_no AS 청구번호, p.policy_no AS 증권번호, c.coverage_name AS 담보, cp.paid_at::date AS 지급일, cc.approved_amount AS 지급보험금,
       round(ce.cession_rate * 100, 1) AS "출재율(%)", round(cc.approved_amount * ce.cession_rate) AS 회수예정액, r.reinsurer_name AS 재보험사
FROM claim.claim_payment cp
JOIN claim.claim cl ON cl.claim_id = cp.claim_id
JOIN claim.claim_coverage cc ON cc.claim_id = cl.claim_id AND cc.approved_amount > 0
JOIN reinsurance.cession ce ON ce.policy_coverage_id = cc.policy_coverage_id
JOIN reinsurance.treaty t ON t.treaty_id = ce.treaty_id
JOIN reinsurance.reinsurer r ON r.reinsurer_id = t.reinsurer_id
JOIN policy.policy p ON p.policy_id = cl.policy_id
JOIN product.coverage c ON c.coverage_id = cc.coverage_id
WHERE cp.paid_at >= TIMESTAMPTZ '2026-07-01' AND cp.paid_at < TIMESTAMPTZ '2026-10-01' AND cp.payment_seq = 1 AND cp.payment_status = '01'
ORDER BY 회수예정액 DESC
LIMIT 30;

-- [10-06] 재보험사별 신용 집중도
-- 용도: 거래상대방 위험 관리. 유효 출재보험금과 등급
SELECT r.reinsurer_name AS 재보험사, r.country_code AS 국가, r.credit_rating AS 신용등급, count(*) AS 유효출재건,
       round(sum(ce.ceded_sum_assured) / 1e8) AS "출재보험금(억)",
       round(100.0 * sum(ce.ceded_sum_assured) / sum(sum(ce.ceded_sum_assured)) OVER (), 1) AS "집중도(%)"
FROM reinsurance.cession ce
JOIN reinsurance.treaty t ON t.treaty_id = ce.treaty_id
JOIN reinsurance.reinsurer r ON r.reinsurer_id = t.reinsurer_id
WHERE ce.cession_status = '01'
GROUP BY r.reinsurer_id ORDER BY sum(ce.ceded_sum_assured) DESC;

-- [10-07] 순보유금액이 큰 피보험자
-- 용도: 1인당 보유한도 관리. 여러 계약을 합쳐 사망보장의 순보유액을 계산
SELECT cu.customer_no AS 고객번호, cu.customer_name AS 피보험자, count(DISTINCT p.policy_id) AS 계약수, sum(pc.sum_assured) AS 사망보장합계,
       sum(COALESCE(ce.ceded_sum_assured, 0)) AS 출재금액, sum(pc.sum_assured - COALESCE(ce.ceded_sum_assured, 0)) AS 순보유금액
FROM policy.policy p
JOIN policy.policy_coverage pc ON pc.policy_id = p.policy_id AND pc.coverage_status = '01'
JOIN product.coverage c ON c.coverage_id = pc.coverage_id AND c.benefit_type = '01'
JOIN customer.customer cu ON cu.customer_id = p.insured_customer_id
LEFT JOIN reinsurance.cession ce ON ce.policy_coverage_id = pc.policy_coverage_id AND ce.cession_status = '01'
WHERE p.policy_status IN ('01','02') AND p.channel_type <> '06'
GROUP BY cu.customer_id, cu.customer_no, cu.customer_name
ORDER BY 순보유금액 DESC
LIMIT 20;

-- [10-08] 출재 상태 점검
-- 용도: 끝난 계약인데 출재가 유효하거나, 유지 계약인데 출재가 종료된 건. 결과가 없어야 정상
SELECT p.policy_no AS 증권번호, common.fn_code_name('POLICY_STATUS', p.policy_status) AS 계약상태,
       common.fn_code_name('CESSION_STATUS', ce.cession_status) AS 출재상태, count(*) AS 건수
FROM reinsurance.cession ce JOIN policy.policy p ON p.policy_id = ce.policy_id
WHERE (ce.cession_status = '01') <> (p.policy_status IN ('01','02'))
GROUP BY p.policy_no, p.policy_status, ce.cession_status;

-- [10-09] 분기별 출재 규모 추이
-- 용도: 출재보험료·회수보험금 추이와 출재 손해율
SELECT to_char(cp.settlement_month, 'YYYY"년 "Q"분기"') AS 분기, count(DISTINCT cp.policy_id) AS 계약수,
       round(sum(cp.ceded_premium) / 1e6) AS "출재보험료(백만)", round(sum(cp.ri_commission) / 1e6) AS "출재수수료(백만)",
       round(sum(cp.recovered_claim) / 1e6) AS "회수보험금(백만)",
       round(100 * sum(cp.recovered_claim) / NULLIF(sum(cp.ceded_premium), 0), 1) AS "출재손해율(%)",
       common.fn_code_name('SETTLEMENT_STATUS', max(cp.settlement_status)) AS 정산상태
FROM reinsurance.cession_premium cp
WHERE cp.settlement_month >= DATE '2024-01-01' AND cp.settlement_month < DATE '2026-10-01'
GROUP BY cp.settlement_month ORDER BY cp.settlement_month;

-- [10-10] 대형사고(XoL) 특약 적용 여부 확인
-- 용도: 같은 날 사고로 지급한 사망보험금 합계가 XoL 보유한도를 넘는지
SELECT cl.accident_date AS 사고일, count(*) AS 사망건수, sum(cl.paid_amount) AS 사망보험금합계, t.retention_amount AS 보유한도,
       GREATEST(0, sum(cl.paid_amount) - t.retention_amount) AS "XoL회수액"
FROM claim.claim cl
CROSS JOIN (SELECT retention_amount FROM reinsurance.treaty WHERE treaty_type = '03' LIMIT 1) t
WHERE cl.claim_type = '01' AND cl.accident_date >= DATE '2024-01-01' AND cl.paid_amount > 0
GROUP BY cl.accident_date, t.retention_amount
ORDER BY 사망보험금합계 DESC
LIMIT 10;
