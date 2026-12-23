-- ============================================================================
--  lifeins 업무 샘플 트랜잭션 : 20. 신계약 (고객 등록 → 청약 → 심사 → 계약 성립)
--
--  * 파일 전체를 한 번에 실행한다(psql -f, DBeaver "스크립트 실행", pgAdmin 실행 버튼).
--  * 마지막이 ROLLBACK 이라 데이터는 바뀌지 않는다. 실제로 저장하려면 COMMIT 으로 바꾼다.
--  * 처리 중인 키는 임시 테이블 tx 한 행에 모아 두고 다음 단계에서 이어 쓴다(트랜잭션이 끝나면 사라진다).
-- ============================================================================
BEGIN;

-- 0) 입력값: 40세 남성이 종신보험 1억 원에 암진단특약을 붙여 20년납 월납으로 가입
CREATE TEMP TABLE tx ON COMMIT DROP AS
SELECT DATE '2026-09-15' AS biz_date,                                                         -- 업무 기준일(실제 업무: current_date)
       '홍길동'::text AS customer_name, DATE '1986-03-15' AS birth_date, 'M'::text AS gender, 'N'::text AS smoker_yn, 'A01'::text AS job_code,
       '010-0000-0000'::text AS mobile_no, 'demo@example.com'::text AS email, '서울특별시 중구 세종대로 110'::text AS address,
       v.product_id, v.product_version_id, 100000000::numeric AS main_sum_assured, 999::smallint AS insurance_term, 20::smallint AS payment_term,
       '01'::text AS payment_frequency,
       a.agent_id, a.org_id, a.channel_type,
       nextval(pg_get_serial_sequence('customer.customer', 'customer_id')) AS customer_id,
       nextval(pg_get_serial_sequence('underwriting.application', 'application_id')) AS application_id,
       nextval(pg_get_serial_sequence('policy.policy', 'policy_id')) AS policy_id
FROM (SELECT product_id, product_version_id FROM product.product_version
    WHERE product_id = 1 AND effective_from <= DATE '2026-09-15'
      AND COALESCE(effective_to, DATE '9999-12-31') >= DATE '2026-09-15' ORDER BY version_no DESC LIMIT 1) v
CROSS JOIN (SELECT agent_id, org_id, channel_type FROM sales.agent WHERE agent_status = '01' AND channel_type = '01' ORDER BY agent_id LIMIT 1) a;

-- 1) 고객 등록: 기본정보, 연락처, 주소, 동의
INSERT INTO customer.customer (customer_id, customer_no, customer_type, customer_name, resident_no_hash, resident_no_masked, birth_date, gender,
        nationality_code, job_code, job_risk_grade, marital_status, smoker_yn, customer_status, acquisition_channel, marketing_consent_yn)
SELECT t.customer_id, 'CU' || lpad(t.customer_id::text, 10, '0'), '01', t.customer_name, encode(sha256(('DEMO-' || t.customer_id)::bytea), 'hex'),
       to_char(t.birth_date, 'YYMMDD') || '-1******',
       t.birth_date, t.gender, 'KR', t.job_code, j.attr1::smallint, '02', t.smoker_yn, '01', t.channel_type, 'Y'
FROM tx t JOIN common.code j ON j.code_group_id = 'JOB_CODE' AND j.code = t.job_code;

INSERT INTO customer.customer_contact (customer_id, contact_type, contact_value, is_primary, verified_yn, verified_at)
SELECT t.customer_id, v.ctype, v.val, v.is_main, 'Y', now() FROM tx t
CROSS JOIN LATERAL (VALUES ('01', t.mobile_no, true), ('04', t.email, false)) v(ctype, val, is_main);

INSERT INTO customer.customer_address (customer_id, address_type, zip_code, region_code, address_line1, is_primary, valid_from)
SELECT t.customer_id, '01', '04524', r.region_code, t.address, true, t.biz_date
FROM tx t CROSS JOIN LATERAL (SELECT region_code FROM common.region WHERE sido_name = '서울특별시' ORDER BY (sigungu_name = '중구') DESC, region_code
    LIMIT 1) r;

INSERT INTO customer.customer_consent (customer_id, consent_type, consent_yn, consent_at, channel_code, expires_at)
SELECT t.customer_id, c.code, 'Y', now(), '02', CASE WHEN c.code = '02' THEN (t.biz_date + interval '2 years')::date END
FROM tx t JOIN common.code c ON c.code_group_id = 'CONSENT_TYPE';

-- 2) 청약 등록: 주계약 + 암진단특약. 보험료 = 가입금액(천원) × 요율(보험나이·성별·흡연·기간별)
INSERT INTO underwriting.application (application_id, application_no, product_id, product_version_id, policyholder_customer_id, insured_customer_id,
        agent_id, org_id, channel_type, application_date, receipt_date,
        insurance_term, payment_term, payment_frequency, payment_method, main_sum_assured, total_premium, first_premium_paid_yn, is_electronic_yn,
        application_status)
SELECT t.application_id, 'A' || to_char(t.biz_date, 'YYYYMM') || lpad(t.application_id::text, 9, '0'), t.product_id, t.product_version_id,
       t.customer_id, t.customer_id, t.agent_id, t.org_id, t.channel_type, t.biz_date, t.biz_date,
       t.insurance_term, t.payment_term, t.payment_frequency, '01', t.main_sum_assured, 0, 'N', 'Y', '01'
FROM tx t;

INSERT INTO underwriting.application_coverage (application_id, coverage_id, sum_assured, premium, insurance_term, payment_term)
SELECT t.application_id, pc.coverage_id, s.sa, round(s.sa / 1000.0 * r.rate_per_1000, -1), t.insurance_term, t.payment_term
FROM tx t
JOIN product.product_coverage pc ON pc.product_version_id = t.product_version_id
JOIN product.coverage c ON c.coverage_id = pc.coverage_id AND (c.coverage_type = '01' OR c.coverage_name LIKE '%암진단%')
CROSS JOIN LATERAL (SELECT CASE WHEN c.coverage_type = '01' THEN t.main_sum_assured ELSE pc.default_sum_assured END AS sa) s
JOIN product.premium_rate r ON r.product_version_id = t.product_version_id AND r.coverage_id = pc.coverage_id AND r.gender = t.gender
  AND r.smoker_class = CASE t.smoker_yn WHEN 'Y' THEN 'S' ELSE 'N' END
     AND r.entry_age = extract(year FROM age(t.biz_date, t.birth_date)) AND r.insurance_term = t.insurance_term AND r.payment_term = t.payment_term;

UPDATE underwriting.application a SET total_premium = s.premium
FROM tx t, LATERAL (SELECT sum(premium) AS premium FROM underwriting.application_coverage ac WHERE ac.application_id = t.application_id) s
WHERE a.application_id = t.application_id;

INSERT INTO underwriting.health_disclosure (application_id, insured_customer_id, question_code, answer_yn, disclosed_at)
SELECT t.application_id, t.customer_id, q.code, 'N', now() FROM tx t JOIN common.code q ON q.code_group_id = 'DISCLOSURE_QUESTION';

-- 3) 인수심사: 고지사항이 없고 직업위험등급 3 이하, 주계약 3억 원 이하면 자동승인, 아니면 심사자 배정
INSERT INTO underwriting.underwriting_decision (application_id, decision_seq, decision_type, decision_code, decided_at, comments)
SELECT t.application_id, 1, '01', '01', now(), '자동심사 통과'
FROM tx t JOIN customer.customer c ON c.customer_id = t.customer_id
WHERE t.main_sum_assured <= 300000000 AND c.job_risk_grade <= 3
  AND NOT EXISTS (SELECT 1 FROM underwriting.health_disclosure d WHERE d.application_id = t.application_id AND d.answer_yn = 'Y');

UPDATE underwriting.application a
   SET application_status = CASE WHEN d.decision_code = '01' THEN '03' ELSE '02' END,
       decision_date = CASE WHEN d.decision_code = '01' THEN t.biz_date END, first_premium_paid_yn = 'Y', first_premium_paid_at = now(),
       updated_at = now()
  FROM tx t LEFT JOIN underwriting.underwriting_decision d ON d.application_id = t.application_id
 WHERE a.application_id = t.application_id;

-- 4) 계약 성립: 승낙(03)된 청약만 계약으로 전환
INSERT INTO policy.policy (policy_id, policy_no, application_id, product_id, product_version_id, policyholder_customer_id, insured_customer_id,
        agent_id, org_id, channel_type, ifrs17_group_id, contract_date, issue_date, effective_date,
        maturity_date, payment_end_date, insurance_term, payment_term, payment_frequency, payment_method, premium_amount, annualized_premium,
        main_sum_assured, policy_status, status_changed_date, paid_installments, accumulated_premium, cash_value)
SELECT t.policy_id, 'P' || to_char(t.biz_date, 'YYYY') || lpad(t.policy_id::text, 10, '0'), a.application_id, a.product_id, a.product_version_id,
       a.policyholder_customer_id, a.insured_customer_id, a.agent_id, a.org_id, a.channel_type, g.group_id,
       t.biz_date, t.biz_date, t.biz_date, CASE WHEN a.insurance_term <> 999 THEN (t.biz_date + make_interval(years => a.insurance_term))::date END,
       (t.biz_date + make_interval(years => a.payment_term))::date,
       a.insurance_term, a.payment_term, a.payment_frequency, a.payment_method, a.total_premium, a.total_premium * 12, a.main_sum_assured, '01',
       t.biz_date, 1, a.total_premium, 0
FROM tx t
JOIN underwriting.application a ON a.application_id = t.application_id AND a.application_status = '03'
LEFT JOIN accounting.ifrs17_contract_group g ON g.product_id = a.product_id AND g.cohort_year = extract(year FROM t.biz_date)
  AND g.profitability_bucket = '01';

INSERT INTO policy.policy_coverage (policy_id, coverage_id, sum_assured, premium, insurance_term, payment_term, coverage_start_date,
        coverage_end_date, coverage_status, exclusion_yn)
SELECT p.policy_id, ac.coverage_id, ac.sum_assured, ac.premium, ac.insurance_term, ac.payment_term, p.effective_date, p.maturity_date, '01', 'N'
FROM tx t JOIN policy.policy p ON p.policy_id = t.policy_id JOIN underwriting.application_coverage ac ON ac.application_id = p.application_id;

INSERT INTO policy.policy_party (policy_id, customer_id, party_role, beneficiary_share_rate, beneficiary_order, relation_to_insured, valid_from)
-- 사망수익자는 법정상속인
SELECT p.policy_id, p.policyholder_customer_id, r.role, CASE WHEN r.role = '04' THEN 100 END, CASE WHEN r.role = '04' THEN 1 END,
       CASE WHEN r.role = '04' THEN '06' ELSE '01' END, p.contract_date
FROM tx t JOIN policy.policy p ON p.policy_id = t.policy_id CROSS JOIN (VALUES ('01'), ('02'), ('04')) r(role);

INSERT INTO policy.policy_status_history (policy_id, changed_at, old_status, new_status, reason_detail, changed_by)
SELECT p.policy_id, now(), NULL, '01', '신계약 성립(초회보험료 납입)', current_user FROM tx t JOIN policy.policy p ON p.policy_id = t.policy_id;

-- 5) 수납: 자동이체 계좌, 초회보험료, 수납 전표
INSERT INTO billing.payment_account (policy_id, customer_id, payment_method, bank_code, bank_name, account_no_masked, holder_name, transfer_day,
        is_active, valid_from)
SELECT p.policy_id, p.policyholder_customer_id, '01', '004', common.fn_code_name('BANK_CODE', '004'), '000-00-****000', t.customer_name, 25, true,
       t.biz_date FROM tx t JOIN policy.policy p ON p.policy_id = t.policy_id;

INSERT INTO billing.premium_payment (policy_id, installment_no, due_date, premium_amount, paid_amount, payment_status, paid_at, payment_method,
        bank_code, receipt_no)
SELECT p.policy_id, 1, p.effective_date, p.premium_amount, p.premium_amount, '01', t.biz_date::timestamp + interval '11 hours', '01', '004',
       'R' || to_char(t.biz_date, 'YYYYMMDD') || lpad(p.policy_id::text, 10, '0') || '001'
FROM tx t JOIN policy.policy p ON p.policy_id = t.policy_id;

INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type,
        policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT t.biz_date, 'DEMO-N' || p.policy_id, v.line_no, v.acct, v.dr, v.cr, 'BILLING', 'DAILY_COLLECTION', p.policy_id, p.org_id, '초회보험료 수납',
       'Y', now()
FROM tx t JOIN policy.policy p ON p.policy_id = t.policy_id
CROSS JOIN LATERAL (VALUES (1, '1110', p.premium_amount, 0), (2, '2100', 0, p.premium_amount)) v(line_no, acct, dr, cr);

-- 트리거가 감사로그(audit.audit_log)를 남긴다
UPDATE customer.customer c SET first_contract_date = LEAST(c.first_contract_date, t.biz_date), updated_at = now() FROM tx t
WHERE c.customer_id = t.customer_id;

-- 6) 결과 확인
SELECT v.policy_no AS 증권번호, v.product_name AS 상품, v.policy_status_name AS 상태, v.policyholder_name AS 계약자, v.contract_date AS 계약일,
       v.premium_amount AS 월보험료, v.main_sum_assured AS 주계약금액, v.agent_name AS 모집인
FROM tx t JOIN policy.v_policy_overview v ON v.policy_id = t.policy_id;

SELECT c.coverage_name AS 담보, pc.sum_assured AS 가입금액, pc.premium AS 보험료, pc.coverage_start_date AS 보장개시
FROM tx t JOIN policy.policy_coverage pc ON pc.policy_id = t.policy_id JOIN product.coverage c ON c.coverage_id = pc.coverage_id
ORDER BY c.coverage_type, pc.policy_coverage_id;

SELECT '계약보험료 = 담보보험료 합계' AS 점검,
       p.premium_amount = (SELECT sum(pc.premium) FROM policy.policy_coverage pc WHERE pc.policy_id = p.policy_id) AS 결과
FROM tx t JOIN policy.policy p ON p.policy_id = t.policy_id
UNION ALL SELECT '감사로그 기록',
       EXISTS (SELECT 1 FROM audit.audit_log l, tx t WHERE l.customer_id = t.customer_id AND l.logged_at >= now() - interval '1 minute');

ROLLBACK;   -- 저장하려면 COMMIT;
