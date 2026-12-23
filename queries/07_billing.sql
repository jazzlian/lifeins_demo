-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 07. 수납
--  billing.premium_payment 는 납입기일(due_date) 월별 파티션이므로 due_date 조건을 반드시 넣는다.
-- ============================================================================

-- [07-01] 계약의 최근 납입 내역
-- 용도: 납입 확인 응대
WITH input AS (SELECT policy_id FROM billing.premium_payment
    WHERE payment_status = '02' AND due_date >= DATE '2026-08-01' AND due_date < DATE '2026-09-01' ORDER BY policy_id LIMIT 1)
SELECT pp.installment_no AS 회차, pp.due_date AS 납입기일, pp.premium_amount AS 청구액, pp.paid_amount AS 수납액,
       common.fn_code_name('PAYMENT_STATUS', pp.payment_status) AS 상태,
       pp.paid_at AS 수납일시, common.fn_code_name('PAYMENT_METHOD', pp.payment_method) AS 납입방법, pp.retry_count AS 재시도,
       pp.arrears_days AS 연체일수
FROM input i JOIN billing.premium_payment pp USING (policy_id)
WHERE pp.due_date >= DATE '2025-09-01' AND pp.due_date < DATE '2026-10-01'
ORDER BY pp.due_date DESC;

-- [07-02] 이체일별 출금 예정 (앞으로 10일)
-- 용도: CMS 출금 파일 규모 확인. 아직 청구가 생성되지 않은 다음 회차를 계산한다
SELECT d.next_due AS 납입기일, pa.bank_name AS 은행, count(*) AS 건수, sum(p.premium_amount) AS 출금예정액
FROM policy.policy p
JOIN billing.payment_account pa ON pa.policy_id = p.policy_id AND pa.is_active AND pa.payment_method = '01'
CROSS JOIN LATERAL (SELECT (p.effective_date + make_interval(months => (extract(year FROM age(DATE '2026-09-15',
                            p.effective_date)) * 12 + extract(month FROM age(DATE '2026-09-15', p.effective_date)))::int + 1))::date AS next_due) d
WHERE p.policy_status = '01' AND p.payment_frequency = '01'
  AND d.next_due BETWEEN DATE '2026-09-16' AND DATE '2026-09-25' AND d.next_due < p.payment_end_date
GROUP BY d.next_due, pa.bank_name
ORDER BY d.next_due, 출금예정액 DESC
LIMIT 40;

-- [07-03] 실효 예정 계약 (월납, 미납 1회 이상)
-- 용도: 실효 예고 안내. 월납은 2회 연속 미납되면 실효되므로 다음 납입기일이 고비다
SELECT p.policy_no AS 증권번호, c.customer_name AS 계약자, t.contact_value AS 휴대폰, x.cnt AS 미납회차, x.amt AS 미납액, x.first_due AS 최초미납기일,
       (x.first_due + interval '1 month')::date AS "2회차기일", (x.first_due + interval '2 months')::date AS 실효예상일
FROM (SELECT pp.policy_id, count(*) AS cnt, sum(pp.premium_amount) AS amt, min(pp.due_date) AS first_due
        FROM billing.premium_payment pp
       WHERE pp.payment_status = '02' AND pp.due_date >= DATE '2026-07-01' AND pp.due_date < DATE '2026-10-01'
       GROUP BY pp.policy_id) x
JOIN policy.policy p ON p.policy_id = x.policy_id AND p.policy_status = '01' AND p.payment_frequency = '01'
JOIN customer.customer c ON c.customer_id = p.policyholder_customer_id
LEFT JOIN customer.customer_contact t ON t.customer_id = c.customer_id AND t.is_primary
WHERE x.first_due <= DATE '2026-08-31'
ORDER BY x.cnt DESC, x.first_due
LIMIT 50;

-- [07-04] 재출금 대상
-- 용도: 최근 납입기일의 미납분 재출금 파일
SELECT pp.due_date AS 납입기일, p.policy_no AS 증권번호, pa.bank_name AS 은행, pa.account_no_masked AS 계좌, pp.premium_amount AS 금액,
       pp.retry_count AS 재시도횟수
FROM billing.premium_payment pp
JOIN policy.policy p ON p.policy_id = pp.policy_id AND p.policy_status = '01'
JOIN billing.payment_account pa ON pa.policy_id = pp.policy_id AND pa.is_active
WHERE pp.payment_status = '02' AND pp.payment_method = '01' AND pp.due_date >= DATE '2026-09-01' AND pp.due_date <= DATE '2026-09-15'
  AND pp.retry_count < 3
ORDER BY pp.due_date, p.policy_no
LIMIT 50;

-- [07-05] 월별 수납률
-- 용도: 수납 실적 보고 (금액 기준)
SELECT to_char(pp.due_date, 'YYYY-MM') AS 청구월, count(*) AS 청구건수, round(sum(pp.premium_amount) / 1e8, 1) AS "청구액(억)",
       round(sum(pp.paid_amount) / 1e8, 1) AS "수납액(억)",
       round(100 * sum(pp.paid_amount) / sum(pp.premium_amount), 2) AS "수납률(%)", count(*) FILTER (WHERE pp.payment_status = '02') AS 미납건수,
       round(100.0 * count(*) FILTER (WHERE pp.arrears_days = 0 AND pp.payment_status = '01') / count(*), 1) AS "기일내수납(%)"
FROM billing.premium_payment pp
WHERE pp.due_date >= DATE '2025-09-01' AND pp.due_date < DATE '2026-10-01' AND pp.payment_status <> '06'
GROUP BY 1 ORDER BY 1;

-- [07-06] 납입방법별 연체율
-- 용도: 납입방법 전환 유도 근거
SELECT common.fn_code_name('PAYMENT_METHOD', pp.payment_method) AS 납입방법, count(*) AS 청구건수,
       round(100.0 * count(*) FILTER (WHERE pp.arrears_days > 0) / count(*), 1) AS "연체발생률(%)",
       round(avg(pp.arrears_days) FILTER (WHERE pp.arrears_days > 0), 1) AS 평균연체일,
       round(100.0 * count(*) FILTER (WHERE pp.payment_status = '02') / count(*), 2) AS "미납률(%)"
FROM billing.premium_payment pp
WHERE pp.due_date >= DATE '2026-06-01' AND pp.due_date < DATE '2026-09-01' AND pp.payment_status <> '06'
GROUP BY pp.payment_method ORDER BY pp.payment_method;

-- [07-07] 은행별 자동이체 실적
-- 용도: 제휴 은행별 출금 성공률
SELECT pa.bank_name AS 은행, count(*) AS 청구건수,
       round(100.0 * count(*) FILTER (WHERE pp.payment_status = '01' AND pp.retry_count = 0) / count(*), 1) AS "1회출금성공(%)",
       count(*) FILTER (WHERE pp.payment_status = '02') AS 미납
FROM billing.premium_payment pp
JOIN billing.payment_account pa ON pa.policy_id = pp.policy_id AND pa.is_active
WHERE pp.payment_method = '01' AND pp.due_date >= DATE '2026-08-01' AND pp.due_date < DATE '2026-09-01'
GROUP BY pa.bank_name ORDER BY 청구건수 DESC;

-- [07-08] 보험료 환급 내역
-- 용도: 과납·청약철회 환급 처리 확인
SELECT common.fn_code_name('REFUND_TYPE', r.refund_type) AS 환급유형, to_char(r.paid_at, 'YYYY-MM') AS 지급월, count(*) AS 건수,
       sum(r.refund_amount) AS 환급액, round(avg(r.paid_at::date - r.requested_at::date), 1) AS 평균처리일
FROM billing.premium_refund r
WHERE r.paid_at >= TIMESTAMPTZ '2026-06-01'
GROUP BY r.refund_type, 2 ORDER BY 2, 1;

-- [07-09] 납입 안내 · 최고 발송 이력과 도달률
-- 용도: 실효 전 안내 의무 이행 확인
SELECT common.fn_code_name('NOTICE_TYPE', n.notice_type) AS 통지유형, common.fn_code_name('DELIVERY_CHANNEL', n.delivery_channel) AS 발송채널,
       count(*) AS 발송,
       round(100.0 * count(*) FILTER (WHERE n.delivered_yn = 'Y') / count(*), 1) AS "도달률(%)"
FROM billing.lapse_notice n
WHERE n.notice_date >= DATE '2026-07-01'
GROUP BY n.notice_type, n.delivery_channel ORDER BY n.notice_type, n.delivery_channel;

-- [07-10] 실효 예고 없이 실효된 계약 점검
-- 용도: 절차 누락 확인. 결과가 없어야 정상
SELECT p.policy_no AS 증권번호, p.lapse_date AS 실효일
FROM policy.policy p
WHERE p.lapse_date >= DATE '2026-01-01' AND p.policy_status = '03'
  AND NOT EXISTS (SELECT 1 FROM billing.lapse_notice n
      WHERE n.policy_id = p.policy_id AND n.notice_type = '03' AND n.notice_date BETWEEN p.lapse_date - 30 AND p.lapse_date)
ORDER BY p.lapse_date;

-- [07-11] 연간 보험료 납입증명
-- 용도: 연말정산 증명서 발급. 고객이 계약자인 보장성 계약의 2025년 실제 납입액
WITH input AS (
    SELECT policyholder_customer_id AS customer_id FROM policy.policy p JOIN product.product pr USING (product_id)
    WHERE p.policy_status = '01' AND pr.product_type = '01' AND p.contract_date < DATE '2025-01-01' GROUP BY 1 HAVING count(*) >= 2 ORDER BY 1 LIMIT 1
)
SELECT c.customer_name AS 계약자, p.policy_no AS 증권번호, pr.product_name AS 상품, count(*) FILTER (WHERE pp.paid_amount > 0) AS 납입횟수,
       sum(pp.paid_amount) AS "2025년납입액"
FROM input i
JOIN customer.customer c ON c.customer_id = i.customer_id
JOIN policy.policy p ON p.policyholder_customer_id = i.customer_id
JOIN product.product pr ON pr.product_id = p.product_id AND pr.product_type = '01'
JOIN billing.premium_payment pp ON pp.policy_id = p.policy_id
WHERE pp.due_date >= DATE '2024-11-01' AND pp.due_date < DATE '2026-01-01'                                  -- 파티션 범위(지연 납입분 포함)
  AND pp.paid_at >= TIMESTAMPTZ '2025-01-01' AND pp.paid_at < TIMESTAMPTZ '2026-01-01' AND pp.payment_status IN ('01','03')
GROUP BY c.customer_name, p.policy_id, p.policy_no, pr.product_name
ORDER BY p.policy_no;

-- [07-12] 부분납 · 납입면제 건
-- 용도: 부족분 청구, 납입면제 사유 확인
SELECT pp.due_date AS 납입기일, p.policy_no AS 증권번호, common.fn_code_name('PAYMENT_STATUS', pp.payment_status) AS 상태,
       pp.premium_amount AS 청구액, pp.paid_amount AS 수납액, pp.premium_amount - pp.paid_amount AS 차액
FROM billing.premium_payment pp JOIN policy.policy p ON p.policy_id = pp.policy_id
WHERE pp.payment_status IN ('03','04') AND pp.due_date >= DATE '2026-06-01' AND pp.due_date < DATE '2026-09-01' AND p.policy_status = '01'
ORDER BY pp.due_date DESC, p.policy_no
LIMIT 30;
