-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 06. 보험계약 · 보전
-- ============================================================================

-- [06-01] 증권번호로 계약 종합 조회
-- 용도: 계약 상세 첫 화면. 뷰가 코드명·상품·관계자·모집인을 모두 붙여 준다
-- 실제 업무: SELECT 'P20260000012345' AS policy_no
WITH input AS (SELECT policy_no FROM policy.policy WHERE policy_status = '01' AND product_id = 7 ORDER BY policy_id DESC LIMIT 1)
SELECT v.policy_no AS 증권번호, v.product_name AS 상품, v.policy_status_name AS 상태, v.contract_date AS 계약일, v.maturity_date AS 만기일,
       v.policyholder_name AS 계약자, v.insured_name AS 피보험자, v.payment_frequency_name AS 납입주기, v.premium_amount AS 회당보험료,
       v.paid_installments AS 납입회차, v.accumulated_premium AS 납입누계, v.cash_value AS 해약환급금, v.agent_name AS 모집인, v.branch_name AS 지점
FROM policy.v_policy_overview v JOIN input i ON i.policy_no = v.policy_no;

-- [06-02] 계약의 담보 목록
-- 용도: 보장내역 안내. 부담보·할증 표시
WITH input AS (SELECT policy_id FROM policy.policy WHERE policy_status = '01' AND product_id = 7 ORDER BY policy_id DESC LIMIT 1)
SELECT common.fn_code_name('COVERAGE_TYPE', c.coverage_type) AS 구분, c.coverage_name AS 담보, pc.sum_assured AS 가입금액, pc.premium AS 보험료,
       pc.coverage_start_date AS 보장개시, pc.coverage_end_date AS 보장종료, common.fn_code_name('COVERAGE_STATUS', pc.coverage_status) AS 상태,
       pc.loading_rate AS "할증률(%)", CASE WHEN pc.exclusion_yn = 'Y' THEN '부담보 ~' || pc.exclusion_end_date END AS 부담보
FROM input i
JOIN policy.policy_coverage pc USING (policy_id)
JOIN product.coverage c ON c.coverage_id = pc.coverage_id
ORDER BY c.coverage_type, pc.policy_coverage_id;

-- [06-03] 계약 관계자 (계약자 · 피보험자 · 수익자)
-- 용도: 수익자 확인, 지정대리청구인 확인
WITH input AS (SELECT policy_id FROM policy.policy WHERE policy_status = '01' AND product_id = 7 ORDER BY policy_id DESC LIMIT 1)
SELECT common.fn_code_name('PARTY_ROLE', t.party_role) AS 역할, c.customer_name AS 성명, c.birth_date AS 생년월일,
       common.fn_code_name('RELATION_TO_INSURED', t.relation_to_insured) AS 피보험자와의관계, t.beneficiary_share_rate AS "지분율(%)",
       t.valid_from AS 시작일, t.valid_to AS 종료일
FROM input i
JOIN policy.policy_party t USING (policy_id)
JOIN customer.customer c ON c.customer_id = t.customer_id
ORDER BY t.party_role;

-- [06-04] 계약 상태 이력
-- 용도: 성립부터 현재까지의 상태 변화(실효·부활 포함)
WITH input AS (SELECT policy_id FROM policy.policy WHERE reinstatement_count > 0 ORDER BY policy_id LIMIT 1)
SELECT h.changed_at AS 변경일시, common.fn_code_name('POLICY_STATUS', h.old_status) AS 이전상태,
       common.fn_code_name('POLICY_STATUS', h.new_status) AS 이후상태, h.reason_detail AS 사유, h.changed_by AS 처리자,
       lead(h.changed_at) OVER (ORDER BY h.changed_at)::date - h.changed_at::date AS 상태유지일수
FROM input i JOIN policy.policy_status_history h USING (policy_id)
ORDER BY h.changed_at;

-- [06-05] 보전 처리 이력과 변경 전후 비교 (JSONB)
-- 용도: 무엇이 어떻게 바뀌었는지 항목별로 펼쳐 보기
WITH input AS (SELECT policy_id FROM policy.policy_change WHERE requested_at >= TIMESTAMPTZ '2026-01-01' GROUP BY 1
    HAVING count(*) >= 2 ORDER BY 1 LIMIT 1)
SELECT g.requested_at AS 신청일시, common.fn_code_name('POLICY_CHANGE_TYPE', g.change_type) AS 변경유형,
       common.fn_code_name('CHANGE_STATUS', g.change_status) AS 처리상태,
       common.fn_code_name('REQUEST_CHANNEL', g.request_channel) AS 채널, k.key AS 항목, g.before_value ->> k.key AS 변경전,
       g.after_value ->> k.key AS 변경후
FROM input i
JOIN policy.policy_change g USING (policy_id)
CROSS JOIN LATERAL jsonb_object_keys(g.before_value || g.after_value) AS k(key)
WHERE g.before_value -> k.key IS DISTINCT FROM g.after_value -> k.key
ORDER BY g.requested_at DESC, k.key;

-- [06-06] 해약환급금 조회와 예상 실수령액
-- 용도: 해지 문의 응대. 약관대출 원리금을 상계한 금액까지 계산
WITH input AS (SELECT policy_id FROM policy.policy_loan WHERE loan_status = '01' ORDER BY loan_amount DESC, loan_id LIMIT 1)
SELECT p.policy_no AS 증권번호, p.accumulated_premium AS 납입누계, e.surrender_value AS 해약환급금,
       round(100 * e.surrender_value / NULLIF(p.accumulated_premium, 0), 1) AS "환급률(%)",
       l.loan AS 약관대출잔액, l.interest AS 미수이자, GREATEST(0, e.surrender_value - l.loan - l.interest) AS 예상실수령액
FROM input i
JOIN policy.policy p USING (policy_id)
CROSS JOIN LATERAL (SELECT policy.fn_estimate_surrender_value(p.policy_id, DATE '2026-09-15') AS surrender_value) e
CROSS JOIN LATERAL (SELECT COALESCE(sum(x.outstanding_balance), 0) AS loan, COALESCE(sum(x.accrued_interest), 0) AS interest FROM policy.policy_loan x
    WHERE x.policy_id = p.policy_id AND x.loan_status IN ('01','03')) l;

-- [06-07] 약관대출 가능금액
-- 용도: 대출 상담. 해약환급금의 80% 한도에서 기존 대출을 뺀 금액
WITH input AS (
    SELECT policyholder_customer_id AS customer_id FROM policy.policy WHERE policy_status IN ('01','02') AND cash_value >= 5000000 GROUP BY 1
    HAVING count(*) >= 2 ORDER BY 1 LIMIT 1
)
SELECT p.policy_no AS 증권번호, pr.product_name AS 상품, p.cash_value AS 해약환급금, round(p.cash_value * 0.8, -4) AS 대출한도,
       COALESCE(sum(l.outstanding_balance), 0) AS 기대출,
       GREATEST(0, round(p.cash_value * 0.8, -4) - COALESCE(sum(l.outstanding_balance), 0)) AS 추가가능금액
FROM input i
JOIN policy.policy p ON p.policyholder_customer_id = i.customer_id AND p.policy_status IN ('01','02')
JOIN product.product pr ON pr.product_id = p.product_id
LEFT JOIN policy.policy_loan l ON l.policy_id = p.policy_id AND l.loan_status IN ('01','03')
GROUP BY p.policy_id, p.policy_no, pr.product_name, p.cash_value
ORDER BY 추가가능금액 DESC;

-- [06-08] 만기 도래 예정 계약 (3개월 이내)
-- 용도: 만기 안내장 발송, 재유치 상담
SELECT p.maturity_date AS 만기일, p.policy_no AS 증권번호, pr.product_name AS 상품, c.customer_name AS 계약자, t.contact_value AS 휴대폰,
       p.main_sum_assured AS 주계약금액, a.agent_name AS 모집인
FROM policy.policy p
JOIN product.product pr ON pr.product_id = p.product_id
JOIN customer.customer c ON c.customer_id = p.policyholder_customer_id
LEFT JOIN customer.customer_contact t ON t.customer_id = c.customer_id AND t.is_primary
JOIN sales.agent a ON a.agent_id = p.agent_id
WHERE p.policy_status IN ('01','02') AND p.maturity_date BETWEEN DATE '2026-09-16' AND DATE '2026-12-15'
ORDER BY p.maturity_date, p.policy_no
LIMIT 50;

-- [06-09] 부활 가능 계약 (실효 후 3년 이내)
-- 용도: 부활 안내 대상과 필요 금액
SELECT p.policy_no AS 증권번호, pr.product_name AS 상품, c.customer_name AS 계약자, p.lapse_date AS 실효일,
       (p.lapse_date + interval '3 years')::date AS 부활기한,
       DATE '2026-09-15' - p.lapse_date AS 실효경과일, u.unpaid AS 미납보험료, round(u.unpaid * 0.02) AS 예상연체이자
FROM policy.policy p
JOIN product.product pr ON pr.product_id = p.product_id
JOIN customer.customer c ON c.customer_id = p.policyholder_customer_id
CROSS JOIN LATERAL (SELECT COALESCE(sum(pp.premium_amount), 0) AS unpaid FROM billing.premium_payment pp
    WHERE pp.policy_id = p.policy_id AND pp.payment_status = '02' AND pp.due_date >= DATE '2026-01-01') u
WHERE p.policy_status = '03' AND p.lapse_date >= DATE '2026-06-01'          -- 최근 실효분부터
ORDER BY p.lapse_date DESC
LIMIT 50;

-- [06-10] 처리 중인 보전 신청
-- 용도: 보전 담당자 작업함
SELECT g.requested_at AS 신청일시, common.fn_code_name('POLICY_CHANGE_TYPE', g.change_type) AS 변경유형, p.policy_no AS 증권번호,
       c.customer_name AS 계약자,
       common.fn_code_name('REQUEST_CHANNEL', g.request_channel) AS 채널, g.after_value AS 신청내용
FROM policy.policy_change g
JOIN policy.policy p ON p.policy_id = g.policy_id
JOIN customer.customer c ON c.customer_id = p.policyholder_customer_id
WHERE g.change_status = '01' AND g.requested_at >= TIMESTAMPTZ '2026-08-01'
ORDER BY g.requested_at
LIMIT 50;

-- [06-11] 월별 보전 처리 현황
-- 용도: 보전 업무량과 처리 속도
SELECT common.fn_code_name('POLICY_CHANGE_TYPE', g.change_type) AS 변경유형, count(*) AS 신청, count(*) FILTER (WHERE g.change_status = '02') AS 완료,
       count(*) FILTER (WHERE g.change_status IN ('03','04')) AS 반려취소,
       round(100.0 * count(*) FILTER (WHERE g.request_channel IN ('02','03')) / count(*), 1) AS "비대면(%)",
       round(avg(extract(epoch FROM g.completed_at - g.requested_at) / 3600)::numeric, 1) AS 평균처리시간
FROM policy.policy_change g
WHERE g.requested_at >= TIMESTAMPTZ '2026-07-01' AND g.requested_at < TIMESTAMPTZ '2026-09-01'
GROUP BY g.change_type ORDER BY 신청 DESC;

-- [06-12] 상품군별 · 상태별 계약 현황
-- 용도: 보유계약 총괄표
SELECT common.fn_code_name('PRODUCT_CATEGORY', pr.product_category) AS 상품군, count(*) AS 전체,
       count(*) FILTER (WHERE p.policy_status = '01') AS 유지, count(*) FILTER (WHERE p.policy_status = '02') AS 납입완료,
       count(*) FILTER (WHERE p.policy_status = '03') AS 실효,
       count(*) FILTER (WHERE p.policy_status = '04') AS 해지, count(*) FILTER (WHERE p.policy_status = '05') AS 만기,
       count(*) FILTER (WHERE p.policy_status = '06') AS 사망,
       round(sum(p.annualized_premium) FILTER (WHERE p.policy_status = '01') / 1e8, 1) AS "유지연환산(억)"
FROM policy.policy p JOIN product.product pr ON pr.product_id = p.product_id
GROUP BY pr.product_category ORDER BY pr.product_category;

-- [06-13] 보유계약 증감 (월초 + 신계약 + 부활 - 실효 - 해지 - 만기 - 사망 = 월말)
-- 용도: 월별 보유계약 변동표. 상태이력을 근거로 계산하며, 청약철회 계약은 처음부터 제외한다
WITH ev AS (
    SELECT date_trunc('month', h.changed_at)::date AS ym,
           count(*) FILTER (WHERE h.old_status IS NULL) AS new_cnt, count(*) FILTER (WHERE h.old_status = '03' AND h.new_status = '01') AS reinst,
           count(*) FILTER (WHERE h.new_status = '03') AS lapse, count(*) FILTER (WHERE h.new_status = '04' AND h.old_status <> '03') AS surr,
           count(*) FILTER (WHERE h.new_status = '05') AS mat, count(*) FILTER (WHERE h.new_status = '06') AS death
    FROM policy.policy_status_history h
    JOIN policy.policy p ON p.policy_id = h.policy_id AND p.policy_status <> '07'
    GROUP BY 1
),
bal AS (SELECT ev.*, sum(new_cnt + reinst - lapse - surr - mat - death) OVER (ORDER BY ym) AS end_cnt FROM ev)
SELECT to_char(ym, 'YYYY-MM') AS 월, lag(end_cnt) OVER (ORDER BY ym) AS 월초, new_cnt AS 신계약, reinst AS 부활, lapse AS 실효, surr AS 해지,
       mat AS 만기, death AS 사망, end_cnt AS 월말
FROM bal ORDER BY ym DESC
LIMIT 12;

-- [06-14] 약관대출 연체 현황
-- 용도: 대출 사후관리
SELECT l.loan_no AS 대출번호, p.policy_no AS 증권번호, c.customer_name AS 계약자, l.loan_date AS 실행일, l.outstanding_balance AS 잔액,
       l.interest_rate AS "이율(%)", l.accrued_interest AS 미수이자,
       DATE '2026-09-15' - l.last_interest_date AS 이자연체일,
       round(100 * (l.outstanding_balance + l.accrued_interest) / NULLIF(p.cash_value, 0), 1) AS "환급금대비(%)"
FROM policy.policy_loan l
JOIN policy.policy p ON p.policy_id = l.policy_id
JOIN customer.customer c ON c.customer_id = p.policyholder_customer_id
WHERE l.loan_status = '03'
ORDER BY "환급금대비(%)" DESC NULLS LAST
LIMIT 30;
