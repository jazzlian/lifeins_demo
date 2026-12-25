-- ============================================================================
--  lifeins 업무 샘플 트랜잭션 : 23. 보험금 (접수 → 서류 → 심사 → 지급 → 전표 → 재보험 회수)
--
--  출재된 진단담보에서 진단보험금을 청구하는 상황을 처음부터 끝까지 처리한다.
--  마지막이 ROLLBACK 이라 데이터는 바뀌지 않는다. 저장하려면 COMMIT 으로 바꾼다.
-- ============================================================================
BEGIN;

-- 0) 대상: 유지 중이고 이 담보로 청구한 적이 없는 계약. 실제 업무에서는 증권번호와 담보를 지정한다
CREATE TEMP TABLE tx ON COMMIT DROP AS
SELECT DATE '2026-09-15' AS biz_date, DATE '2026-09-03' AS accident_date, p.policy_id, p.org_id, p.contract_date, p.insured_customer_id,
       p.policyholder_customer_id, pc.policy_coverage_id, pc.coverage_id, pc.sum_assured, c.waiting_period_days,
       CASE WHEN c.coverage_name LIKE '%암%' THEN 'C16.9' WHEN c.coverage_name LIKE '%뇌%' THEN 'I63.9' ELSE 'I21.9' END AS diagnosis_code,
       pa.bank_code, pa.account_no_masked,
       (SELECT user_id FROM common.app_user WHERE role_code = 'CLAIM_ADJUSTER' AND user_status = '01' ORDER BY user_id LIMIT 1) AS adjuster,
       nextval(pg_get_serial_sequence('claim.claim', 'claim_id')) AS claim_id
FROM reinsurance.cession ce
JOIN policy.policy_coverage pc ON pc.policy_coverage_id = ce.policy_coverage_id AND pc.coverage_status = '01'
JOIN policy.policy p ON p.policy_id = pc.policy_id AND p.policy_status = '01'
JOIN product.coverage c ON c.coverage_id = pc.coverage_id AND c.benefit_type = '02'
JOIN billing.payment_account pa ON pa.policy_id = p.policy_id AND pa.is_active
WHERE ce.cession_status = '01' AND p.contract_date < DATE '2025-01-01'
  AND NOT EXISTS (SELECT 1 FROM claim.claim_coverage cc WHERE cc.policy_coverage_id = pc.policy_coverage_id)
ORDER BY pc.sum_assured DESC, p.policy_id LIMIT 1;

-- 1) 접수: 청구, 청구담보, 서류
INSERT INTO claim.claim (claim_id, claim_no, policy_id, insured_customer_id, claimant_customer_id, claim_type, accident_date, accident_type,
        diagnosis_code, hospital_name, receipt_date, receipt_channel, claimed_amount, claim_status, adjuster_user_id, fraud_suspicion_yn)
SELECT t.claim_id, 'CL' || to_char(t.biz_date, 'YYYYMM') || lpad(t.claim_id::text, 9, '0'), t.policy_id, t.insured_customer_id,
       t.policyholder_customer_id, '02', t.accident_date, '01', t.diagnosis_code, '구름대학교병원', t.biz_date, '01', t.sum_assured, '01', t.adjuster,
       'N' FROM tx t;
INSERT INTO claim.claim_coverage (claim_id, policy_coverage_id, coverage_id, claimed_amount) SELECT t.claim_id, t.policy_coverage_id, t.coverage_id,
       t.sum_assured FROM tx t;
INSERT INTO claim.claim_document (claim_id, document_type, file_name, received_at, verified_yn, verified_by)
SELECT t.claim_id, d.code, d.code_name || '.pdf', now(), 'Y', t.adjuster FROM tx t
JOIN common.code d ON d.code_group_id = 'DOCUMENT_TYPE' AND d.code IN ('01','02','08','09');

-- 2) 지급 사유 점검: 하나라도 '아니오'면 심사 결과가 추가조사(04)로 넘어간다
CREATE TEMP TABLE chk ON COMMIT DROP AS
SELECT v.seq, v.item, v.ok
FROM tx t
JOIN policy.policy p ON p.policy_id = t.policy_id
JOIN policy.policy_coverage pc ON pc.policy_coverage_id = t.policy_coverage_id
CROSS JOIN LATERAL (SELECT COALESCE(CASE WHEN p.reinstatement_count = 0 THEN p.lapse_date END, p.termination_date, DATE '9999-12-31') AS end_date) e
CROSS JOIN LATERAL (VALUES
    (1, '사고일에 계약이 유효', t.accident_date >= p.contract_date AND t.accident_date < e.end_date),
    (2, '면책기간 경과', t.accident_date - p.contract_date > t.waiting_period_days),
    (3, '부담보 아님', NOT (pc.exclusion_yn = 'Y' AND COALESCE(pc.exclusion_end_date, DATE '9999-12-31') >= t.accident_date)),
    (4, '사고일까지 보험료 2회 이상 미납 없음',
        (SELECT count(*) FROM billing.premium_payment pp
            WHERE pp.policy_id = p.policy_id AND pp.payment_status = '02' AND pp.due_date BETWEEN DATE '2026-01-01' AND t.accident_date) < 2),
    (5, '계약 후 2년 경과 또는 고지사항 없음', t.accident_date >= p.contract_date + interval '2 years'
        OR NOT EXISTS (SELECT 1 FROM underwriting.health_disclosure d WHERE d.application_id = p.application_id AND d.answer_yn = 'Y')),
    (6, '최근 1년 청구 3건 미만',
        (SELECT count(*) FROM claim.claim c
            WHERE c.insured_customer_id = t.insured_customer_id AND c.claim_id <> t.claim_id AND c.receipt_date > t.biz_date - 365) < 3)
) v(seq, item, ok);
SELECT seq AS 순번, item AS 점검항목, CASE WHEN ok THEN '예' ELSE '아니오' END AS 결과 FROM chk ORDER BY seq;

-- 3) 심사와 지급 결정
INSERT INTO claim.claim_assessment (claim_id, assessment_seq, assessment_type, assessor_user_id, assessment_result, approved_amount,
        medical_advice_yn, assessed_at, comments)
SELECT t.claim_id, 1, '02', t.adjuster, CASE WHEN x.ok THEN '01' ELSE '04' END, CASE WHEN x.ok THEN t.sum_assured END, 'N',
       TIMESTAMPTZ '2026-09-15 14:00:00+09', CASE WHEN x.ok THEN '서류 확인 완료, 약관상 지급사유 해당' ELSE '점검 항목 미충족, 조사 의뢰' END
FROM tx t CROSS JOIN (SELECT bool_and(ok) AS ok FROM chk) x;
UPDATE claim.claim_coverage cc SET assessed_amount = a.approved_amount, approved_amount = a.approved_amount, assessment_result = '01' FROM tx t
JOIN claim.claim_assessment a ON a.claim_id = t.claim_id AND a.assessment_result = '01' WHERE cc.claim_id = t.claim_id;
UPDATE claim.claim c SET claim_status = CASE a.assessment_result WHEN '01' THEN '04' ELSE '03' END, approved_amount = a.approved_amount,
    decision_date = CASE a.assessment_result WHEN '01' THEN t.biz_date END, updated_at = now()
  FROM tx t JOIN claim.claim_assessment a ON a.claim_id = t.claim_id WHERE c.claim_id = t.claim_id;

-- 4) 지급과 전표 (지급결정된 건만)
INSERT INTO claim.claim_payment (claim_id, policy_id, paid_at, payment_seq, payment_type, amount, withholding_tax, net_amount, payee_customer_id,
        bank_code, account_no_masked, payment_status)
SELECT c.claim_id, c.policy_id, TIMESTAMPTZ '2026-09-15 17:00:00+09', 1, '01', c.approved_amount, 0, c.approved_amount, c.claimant_customer_id,
       t.bank_code, t.account_no_masked, '01' FROM tx t JOIN claim.claim c ON c.claim_id = t.claim_id AND c.claim_status = '04';
UPDATE claim.claim c SET claim_status = '05', paid_amount = p.amount, updated_at = now() FROM tx t
JOIN claim.claim_payment p ON p.claim_id = t.claim_id AND p.paid_at >= TIMESTAMPTZ '2026-09-15' WHERE c.claim_id = t.claim_id;
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type,
        source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT p.paid_at::date, 'DEMO-C' || p.payment_id, v.line_no, v.acct, v.dr, v.cr, 'CLAIM', 'CLAIM_PAYMENT', p.payment_id, p.policy_id, t.org_id,
       '보험금 지급 ' || c.claim_no, 'Y', now()
FROM tx t JOIN claim.claim c ON c.claim_id = t.claim_id
JOIN claim.claim_payment p ON p.claim_id = t.claim_id AND p.paid_at >= TIMESTAMPTZ '2026-09-15'
CROSS JOIN LATERAL (VALUES (1, '5110', p.net_amount, 0), (2, '1110', 0, p.net_amount)) v(line_no, acct, dr, cr);

-- 5) 재보험 회수: 이번 분기 정산 자료에 출재율만큼 회수보험금을 올린다
UPDATE reinsurance.cession_premium cp SET recovered_claim = cp.recovered_claim + round(cc.approved_amount * ce.cession_rate)
  FROM tx t JOIN claim.claim_coverage cc ON cc.claim_id = t.claim_id AND cc.approved_amount > 0
  JOIN reinsurance.cession ce ON ce.policy_coverage_id = cc.policy_coverage_id AND ce.cession_status = '01'
 WHERE cp.cession_id = ce.cession_id AND cp.settlement_month = DATE '2026-07-01' AND cp.settlement_status = '01';

-- 6) 결과 확인
SELECT v.claim_no AS 청구번호, v.product_name AS 상품, v.insured_name AS 피보험자, v.claim_type_name AS 유형, v.claim_status_name AS 상태,
       v.claimed_amount AS 청구액, v.paid_amount AS 지급액 FROM tx t JOIN claim.v_claim_summary v ON v.claim_id = t.claim_id;
SELECT r.reinsurer_name AS 재보험사, tr.treaty_code AS 특약, round(ce.cession_rate * 100, 1) AS "출재율(%)", cp.recovered_claim AS 회수예정액,
       cc.approved_amount - cp.recovered_claim AS 회사순부담
FROM tx t JOIN claim.claim_coverage cc ON cc.claim_id = t.claim_id JOIN reinsurance.cession ce ON ce.policy_coverage_id = cc.policy_coverage_id
JOIN reinsurance.cession_premium cp ON cp.cession_id = ce.cession_id AND cp.settlement_month = DATE '2026-07-01'
JOIN reinsurance.treaty tr ON tr.treaty_id = ce.treaty_id JOIN reinsurance.reinsurer r ON r.reinsurer_id = tr.reinsurer_id;
SELECT j.line_no AS 행, a.account_name AS 계정, j.debit_amount AS 차변, j.credit_amount AS 대변 FROM tx t
JOIN claim.claim_payment p ON p.claim_id = t.claim_id AND p.paid_at >= TIMESTAMPTZ '2026-09-15'
JOIN accounting.journal_entry j ON j.journal_no = 'DEMO-C' || p.payment_id AND j.entry_date = DATE '2026-09-15'
JOIN accounting.gl_account a USING (account_code) ORDER BY 1;

ROLLBACK;   -- 저장하려면 COMMIT;
