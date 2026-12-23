-- ============================================================================
--  lifeins 업무 샘플 트랜잭션 : 22. 수납 (청구 생성 → 출금 결과 반영 → 최고 → 실효 → 부활)
--
--  BEGIN ~ ROLLBACK 한 묶음이 업무 하나다. 저장하려면 ROLLBACK 을 COMMIT 으로 바꾼다.
--  범위를 지점 하나로 좁혀 두었다. 전체로 돌리려면 tx 의 지점 조건(org_id)을 빼면 된다.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- A. 다음 회차 청구 생성 : 납입기일이 9/16~9/30 인 월납 계약. 두 번 실행해도 중복 생성되지 않는다
-- ----------------------------------------------------------------------------
BEGIN;
CREATE TEMP TABLE tx ON COMMIT DROP AS
SELECT DATE '2026-09-16' AS from_date, DATE '2026-09-30' AS to_date,
       (SELECT org_id FROM policy.policy WHERE policy_status = '01' AND payment_frequency = '01' GROUP BY org_id ORDER BY count(*) DESC, org_id
           LIMIT 1) AS org_id;

INSERT INTO billing.premium_payment (policy_id, installment_no, due_date, premium_amount, paid_amount, payment_status, payment_method, bank_code)
SELECT p.policy_id, n.no, n.due, p.premium_amount, 0, '02', p.payment_method, pa.bank_code
FROM tx t
JOIN policy.policy p ON p.org_id = t.org_id AND p.policy_status = '01' AND p.payment_frequency = '01'
-- n회차 납입기일 = 보장개시일 + (n-1)개월
CROSS JOIN LATERAL (
    SELECT g.no, (p.effective_date + make_interval(months => g.no - 1))::date AS due
    FROM (SELECT age(t.from_date, p.effective_date) AS a) x
    CROSS JOIN LATERAL (SELECT (extract(year FROM x.a) * 12 + extract(month FROM x.a))::int + 1 AS k) y
    CROSS JOIN LATERAL generate_series(y.k, y.k + 1) g(no)
) n
LEFT JOIN billing.payment_account pa ON pa.policy_id = p.policy_id AND pa.is_active
WHERE n.due BETWEEN t.from_date AND t.to_date AND n.due < p.payment_end_date
  AND NOT EXISTS (SELECT 1 FROM billing.premium_payment x
      WHERE x.policy_id = p.policy_id AND x.installment_no = n.no AND x.due_date BETWEEN DATE '2026-09-01' AND DATE '2026-10-31');

SELECT pp.due_date AS 납입기일, count(*) AS 청구건수, sum(pp.premium_amount) AS 청구액
FROM tx t JOIN policy.policy p ON p.org_id = t.org_id
JOIN billing.premium_payment pp ON pp.policy_id = p.policy_id AND pp.due_date BETWEEN DATE '2026-09-16' AND DATE '2026-09-30'
GROUP BY pp.due_date ORDER BY pp.due_date;
ROLLBACK;

-- ----------------------------------------------------------------------------
-- B. 자동이체 출금 결과 반영 : 은행 회신 파일을 임시 테이블에 올렸다고 보고, 성공 건은 수납 처리하고 계약 누계와 수납 전표까지 갱신
-- ----------------------------------------------------------------------------
BEGIN;
-- 실제 업무: \copy bank_result FROM 'result.csv' CSV HEADER
CREATE TEMP TABLE bank_result ON COMMIT DROP AS
-- 0000 성공, E51 잔액부족
SELECT pp.payment_id, pp.due_date, pp.policy_id, CASE WHEN pp.payment_id % 5 = 0 THEN 'E51' ELSE '0000' END AS result_code
FROM billing.premium_payment pp JOIN policy.policy p ON p.policy_id = pp.policy_id AND p.policy_status = '01'
WHERE pp.payment_status = '02' AND pp.payment_method = '01' AND pp.due_date BETWEEN DATE '2026-09-01' AND DATE '2026-09-15';

WITH paid AS (
    UPDATE billing.premium_payment pp
    SET payment_status = '01', paid_amount = pp.premium_amount, paid_at = TIMESTAMPTZ '2026-09-15 16:00:00+09',
        arrears_days = DATE '2026-09-15' - pp.due_date, receipt_no = 'R20260915' || lpad(pp.payment_id::text, 13, '0')
      FROM bank_result b WHERE b.payment_id = pp.payment_id AND b.due_date = pp.due_date AND b.result_code = '0000' AND pp.payment_status = '02'
    RETURNING pp.policy_id, pp.paid_amount
), acc AS (
    UPDATE policy.policy p
    SET paid_installments = p.paid_installments + s.cnt, accumulated_premium = p.accumulated_premium + s.amt, updated_at = now()
      FROM (SELECT policy_id, count(*) AS cnt, sum(paid_amount) AS amt FROM paid GROUP BY policy_id) s WHERE p.policy_id = s.policy_id
    RETURNING p.org_id, s.amt, s.cnt
)
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type,
        cost_center_org_id, description, posted_yn, posted_at)
SELECT DATE '2026-09-15', 'DEMO-B' || g.org_id, v.line_no, v.acct, v.dr, v.cr, 'BILLING', 'DAILY_COLLECTION', g.org_id,
       '재출금 수납 ' || g.cnt || '건', 'Y', now()
FROM (SELECT org_id, sum(amt) AS amt, sum(cnt) AS cnt FROM acc GROUP BY org_id) g
CROSS JOIN LATERAL (VALUES (1, '1110', g.amt, 0), (2, '2100', 0, g.amt)) v(line_no, acct, dr, cr);

UPDATE billing.premium_payment pp SET retry_count = pp.retry_count + 1, arrears_days = DATE '2026-09-15' - pp.due_date FROM bank_result b
WHERE b.payment_id = pp.payment_id AND b.due_date = pp.due_date AND b.result_code <> '0000';

SELECT b.result_code AS 결과코드, common.fn_code_name('PAYMENT_STATUS', pp.payment_status) AS 처리상태, count(*) AS 건수,
       sum(pp.paid_amount) AS 수납액, max(pp.retry_count) AS 최대재시도
FROM bank_result b JOIN billing.premium_payment pp ON pp.payment_id = b.payment_id AND pp.due_date = b.due_date
GROUP BY b.result_code, pp.payment_status ORDER BY 1;
SELECT '전표 합계 = 수납액' AS 점검,
       (SELECT sum(j.debit_amount) FROM accounting.journal_entry j WHERE j.entry_date = DATE '2026-09-15' AND j.journal_no LIKE 'DEMO-B%')
     = (SELECT sum(pp.paid_amount) FROM bank_result b
         JOIN billing.premium_payment pp ON pp.payment_id = b.payment_id AND pp.due_date = b.due_date) AS 결과;
ROLLBACK;

-- ----------------------------------------------------------------------------
-- C. 납입최고 발송 : 14일 넘게 미납이고 아직 최고를 보내지 않은 유지 계약
-- ----------------------------------------------------------------------------
BEGIN;
INSERT INTO billing.lapse_notice (policy_id, notice_type, notice_date, delivery_channel, delivered_yn, unpaid_installments, unpaid_amount)
SELECT u.policy_id, '02', DATE '2026-09-15', '04', 'Y', u.cnt, u.amt
FROM (SELECT pp.policy_id, count(*) AS cnt, sum(pp.premium_amount) AS amt, min(pp.due_date) AS first_due
        FROM billing.premium_payment pp JOIN policy.policy p ON p.policy_id = pp.policy_id AND p.policy_status = '01'
       WHERE pp.payment_status = '02' AND pp.due_date BETWEEN DATE '2026-07-01' AND DATE '2026-09-01' GROUP BY pp.policy_id) u
WHERE NOT EXISTS (SELECT 1 FROM billing.lapse_notice n WHERE n.policy_id = u.policy_id AND n.notice_type = '02' AND n.notice_date >= u.first_due);

SELECT n.notice_date AS 발송일, common.fn_code_name('DELIVERY_CHANNEL', n.delivery_channel) AS 채널, count(*) AS 발송건수,
       sum(n.unpaid_amount) AS 미납액 FROM billing.lapse_notice n WHERE n.notice_type = '02' AND n.notice_date = DATE '2026-09-15' GROUP BY 1, 2;
ROLLBACK;

-- ----------------------------------------------------------------------------
-- D. 실효 처리 : 2026-09-30 기준으로 월납 보험료가 2회 연속 미납된 계약(첫 미납 납입기일 + 2개월 경과)
-- ----------------------------------------------------------------------------
BEGIN;
CREATE TEMP TABLE target ON COMMIT DROP AS
SELECT p.policy_id, u.cnt, u.amt
FROM (SELECT pp.policy_id, count(*) AS cnt, sum(pp.premium_amount) AS amt, min(pp.due_date) AS first_due FROM billing.premium_payment pp
    WHERE pp.payment_status = '02' AND pp.due_date BETWEEN DATE '2026-06-01' AND DATE '2026-09-30' GROUP BY pp.policy_id) u
JOIN policy.policy p ON p.policy_id = u.policy_id AND p.policy_status = '01' AND p.payment_frequency = '01'
WHERE u.cnt >= 2 AND u.first_due + interval '2 months' <= DATE '2026-09-30';

-- 트리거가 상태이력을 남긴다
UPDATE policy.policy p SET policy_status = '03', lapse_date = DATE '2026-09-30' FROM target t WHERE p.policy_id = t.policy_id;
UPDATE reinsurance.cession ce SET cession_status = '02' FROM target t WHERE ce.policy_id = t.policy_id AND ce.cession_status = '01';
INSERT INTO billing.lapse_notice (policy_id, notice_type, notice_date, delivery_channel, delivered_yn, unpaid_installments,
        unpaid_amount) SELECT t.policy_id, '04', DATE '2026-10-01', '01', 'Y', t.cnt, t.amt FROM target t;
INSERT INTO common.batch_job_log (job_name, business_date, started_at, ended_at, job_status, processed_count) SELECT 'BAT_LAPSE_PROCESS',
       DATE '2026-09-30', now(), clock_timestamp(), '01', count(*) FROM target;

SELECT p.policy_no AS 증권번호, common.fn_code_name('POLICY_STATUS', p.policy_status) AS 상태, p.lapse_date AS 실효일, t.cnt AS 미납회차,
       t.amt AS 미납액, (SELECT count(*) FROM policy.policy_status_history h WHERE h.policy_id = p.policy_id AND h.new_status = '03') AS 실효이력
FROM target t JOIN policy.policy p ON p.policy_id = t.policy_id ORDER BY t.amt DESC LIMIT 10;
ROLLBACK;

-- ----------------------------------------------------------------------------
-- E. 부활 : 실효 계약의 밀린 보험료와 연체이자를 받고 계약을 되살린다
-- ----------------------------------------------------------------------------
BEGIN;
CREATE TEMP TABLE tx ON COMMIT DROP AS
-- 연체이율(연 %)
SELECT DATE '2026-09-15' AS biz_date, p.policy_id, p.lapse_date, p.premium_amount, p.payment_method, p.effective_date, 5.0::numeric AS overdue_rate,
       (extract(year FROM age(DATE '2026-09-15', p.effective_date)) * 12 + extract(month FROM age(DATE '2026-09-15',
                       p.effective_date)))::int + 1 AS due_installments
FROM policy.policy p WHERE p.policy_status = '03' AND p.payment_frequency = '01' AND p.lapse_date BETWEEN DATE '2026-05-01' AND DATE '2026-06-30'
  AND p.payment_end_date > DATE '2026-09-15' ORDER BY p.policy_id LIMIT 1;

-- 실효 뒤 청구되지 않은 회차를 만들고, 기존 미납분과 함께 모두 수납 처리
INSERT INTO billing.premium_payment (policy_id, installment_no, due_date, premium_amount, paid_amount, payment_status, payment_method)
SELECT t.policy_id, g.no, (t.effective_date + make_interval(months => g.no - 1))::date, t.premium_amount, 0, '02', t.payment_method
FROM tx t CROSS JOIN LATERAL generate_series(1, t.due_installments) g(no)
WHERE (t.effective_date + make_interval(months => g.no - 1))::date >= t.lapse_date
  AND NOT EXISTS (SELECT 1 FROM billing.premium_payment x
      WHERE x.policy_id = t.policy_id AND x.installment_no = g.no AND x.due_date >= DATE '2026-01-01');
CREATE TEMP TABLE arrears ON COMMIT DROP AS
SELECT pp.payment_id, pp.due_date, pp.premium_amount, round(pp.premium_amount * t.overdue_rate / 100 * (t.biz_date - pp.due_date) / 365) AS interest
FROM tx t JOIN billing.premium_payment pp ON pp.policy_id = t.policy_id AND pp.payment_status = '02'
  AND pp.due_date BETWEEN DATE '2026-01-01' AND DATE '2026-09-15';
UPDATE billing.premium_payment pp
SET payment_status = '01', paid_amount = pp.premium_amount, paid_at = TIMESTAMPTZ '2026-09-15 11:00:00+09',
    arrears_days = DATE '2026-09-15' - pp.due_date FROM arrears a WHERE pp.payment_id = a.payment_id AND pp.due_date = a.due_date;

INSERT INTO policy.reinstatement (policy_id, lapse_date, reinstatement_date, overdue_premium, overdue_interest, uw_required_yn, reinstatement_status)
SELECT t.policy_id, t.lapse_date, t.biz_date, s.prem, s.intr, CASE WHEN t.biz_date - t.lapse_date > 90 THEN 'Y' ELSE 'N' END, '02' FROM tx t
CROSS JOIN (SELECT sum(premium_amount) AS prem, sum(interest) AS intr FROM arrears) s;
UPDATE policy.policy p SET policy_status = '01', reinstatement_count = p.reinstatement_count + 1, paid_installments = p.paid_installments + s.cnt,
    accumulated_premium = p.accumulated_premium + s.prem
  FROM tx t CROSS JOIN (SELECT count(*) AS cnt, sum(premium_amount) AS prem FROM arrears) s WHERE p.policy_id = t.policy_id;
UPDATE reinsurance.cession ce SET cession_status = '01' FROM tx t WHERE ce.policy_id = t.policy_id;
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type,
        policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT t.biz_date, 'DEMO-E' || t.policy_id, v.line_no, v.acct, v.dr, v.cr, 'BILLING', 'DAILY_COLLECTION', t.policy_id, p.org_id,
       '부활 연체보험료 수납', 'Y', now()
FROM tx t JOIN policy.policy p ON p.policy_id = t.policy_id
CROSS JOIN (SELECT sum(premium_amount) AS prem, sum(interest) AS intr FROM arrears) s
CROSS JOIN LATERAL (VALUES (1, '1110', s.prem + s.intr, 0), (2, '2100', 0, s.prem), (3, '4210', 0, s.intr)) v(line_no, acct, dr, cr)
WHERE v.dr + v.cr > 0;
INSERT INTO policy.policy_change (policy_id, change_type, requested_at, effective_date, change_status, request_channel, before_value, after_value,
        handled_by, completed_at)
SELECT t.policy_id, '07', now(), t.biz_date, '02', '04', jsonb_build_object('policy_status', '03', 'lapse_date', t.lapse_date),
       jsonb_build_object('policy_status', '01', 'overdue_premium', (SELECT sum(premium_amount) FROM arrears)), current_user, now() FROM tx t;

SELECT p.policy_no AS 증권번호, common.fn_code_name('POLICY_STATUS', p.policy_status) AS 상태, r.lapse_date AS 실효일, r.reinstatement_date AS 부활일,
       (SELECT count(*) FROM arrears) AS 납입회차, r.overdue_premium AS 연체보험료, r.overdue_interest AS 연체이자, r.uw_required_yn AS 재심사필요
FROM tx t JOIN policy.policy p ON p.policy_id = t.policy_id
JOIN policy.reinstatement r ON r.policy_id = t.policy_id AND r.reinstatement_date = t.biz_date;
ROLLBACK;
