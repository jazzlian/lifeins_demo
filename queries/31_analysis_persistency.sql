-- ============================================================================
--  lifeins 분석 샘플 쿼리 : 31. 계약 유지율
--
--  N회차 유지율 = 계약 후 N개월이 지난 계약 중 그때까지 실효·해지되지 않은 비율(건수 기준).
--  감독 통계의 정의인 'N회차 보험료를 낸 계약 비율'과는 31-01 에서 나란히 비교한다(차이 0.3%p 안팎).
--  청약철회(07)는 처음부터 제외하고, 부활한 계약은 유지로 본다. 사망·만기로 끝난 계약도 이탈이 아니므로 유지로 센다.
--  단체(법인영업) 계약은 매년 갱신되는 상품이라 개인보험 유지율에서 제외한다.
-- ============================================================================

-- [31-01] 회차별 유지율 (전체)
-- 용도: 감독 통계 양식. 관찰이 끝난 계약만 분모에 들어간다. 납입기준 = N회차 보험료를 실제로 낸 계약 비율
WITH pol AS (
    SELECT p.policy_id, p.contract_date, p.payment_end_date, p.annualized_premium AS ap, p.paid_installments, p.policy_status,
           CASE p.payment_frequency WHEN '01' THEN 1 WHEN '02' THEN 3 WHEN '03' THEN 6 WHEN '04' THEN 12 END AS freq,
           CASE WHEN p.policy_status IN ('03','04') THEN COALESCE(p.lapse_date, p.termination_date) END AS exit_date
    FROM policy.policy p WHERE p.policy_status <> '07' AND p.channel_type <> '06'
),
x AS (
    SELECT t.n, pol.ap, s.stay,
           CASE WHEN pol.freq IS NULL OR pol.policy_status IN ('05','06') THEN s.stay                                        -- 일시납, 만기·사망
                WHEN pol.contract_date + make_interval(months => t.n - 1) >= pol.payment_end_date THEN s.stay                -- 납입기간이 끝난 계약
                ELSE pol.paid_installments >= ceil(t.n::numeric / pol.freq) END AS paid
    FROM (VALUES (13), (25), (37), (49), (61)) t(n)
    JOIN pol ON pol.contract_date + make_interval(months => t.n) <= DATE '2026-09-15'
    CROSS JOIN LATERAL (SELECT pol.exit_date IS NULL OR pol.exit_date >= pol.contract_date + make_interval(months => t.n) AS stay) s
)
SELECT n || '회차' AS 회차, count(*) AS 대상계약, count(*) FILTER (WHERE stay) AS 유지계약,
       round(100.0 * count(*) FILTER (WHERE stay) / count(*), 1) AS "건수유지율(%)",
       round(100 * sum(ap) FILTER (WHERE stay) / sum(ap), 1) AS "보험료유지율(%)",
       round(100.0 * count(*) FILTER (WHERE paid) / count(*), 1) AS "납입기준(%)"
FROM x GROUP BY n ORDER BY n;

-- [31-02] 채널별 유지율
-- 용도: 채널 품질 비교
WITH pol AS (
    SELECT p.channel_type, p.contract_date, CASE WHEN p.policy_status IN ('03','04') THEN COALESCE(p.lapse_date, p.termination_date) END AS exit_date
    FROM policy.policy p WHERE p.policy_status <> '07' AND p.channel_type <> '06'
),
x AS (SELECT pol.channel_type, t.n,
           100.0 * count(*) FILTER (WHERE pol.exit_date IS NULL
          OR pol.exit_date >= pol.contract_date + make_interval(months => t.n)) / count(*) AS rate
        FROM (VALUES (13), (25), (37), (49), (61)) t(n) JOIN pol ON pol.contract_date + make_interval(months => t.n) <= DATE '2026-09-15'
        GROUP BY 1, 2)
SELECT common.fn_code_name('CHANNEL_TYPE', channel_type) AS 채널, round(max(rate) FILTER (WHERE n = 13), 1) AS "13회차",
       round(max(rate) FILTER (WHERE n = 25), 1) AS "25회차", round(max(rate) FILTER (WHERE n = 37), 1) AS "37회차",
       round(max(rate) FILTER (WHERE n = 49), 1) AS "49회차", round(max(rate) FILTER (WHERE n = 61), 1) AS "61회차"
FROM x GROUP BY channel_type ORDER BY channel_type;

-- [31-03] 상품군별 유지율
-- 용도: 상품 특성에 따른 이탈 차이
WITH pol AS (
    SELECT pr.product_category, p.contract_date,
           CASE WHEN p.policy_status IN ('03','04') THEN COALESCE(p.lapse_date, p.termination_date) END AS exit_date
    FROM policy.policy p JOIN product.product pr ON pr.product_id = p.product_id WHERE p.policy_status <> '07' AND p.channel_type <> '06'
),
x AS (SELECT pol.product_category, t.n, count(*) AS cnt,
           100.0 * count(*) FILTER (WHERE pol.exit_date IS NULL
          OR pol.exit_date >= pol.contract_date + make_interval(months => t.n)) / count(*) AS rate
        FROM (VALUES (13), (25), (37), (61)) t(n) JOIN pol ON pol.contract_date + make_interval(months => t.n) <= DATE '2026-09-15' GROUP BY 1, 2)
SELECT common.fn_code_name('PRODUCT_CATEGORY', product_category) AS 상품군, max(cnt) AS 대상계약,
       round(max(rate) FILTER (WHERE n = 13), 1) AS "13회차", round(max(rate) FILTER (WHERE n = 25), 1) AS "25회차",
       round(max(rate) FILTER (WHERE n = 37), 1) AS "37회차", round(max(rate) FILTER (WHERE n = 61), 1) AS "61회차"
FROM x GROUP BY product_category ORDER BY product_category;

-- [31-04] 계약 분기별 코호트 표
-- 용도: 최근에 판 계약이 예전보다 더 빨리 이탈하는지. 빈칸은 아직 그 회차가 오지 않은 코호트
WITH pol AS (
    SELECT date_trunc('quarter', p.contract_date)::date AS cohort, p.contract_date,
           CASE WHEN p.policy_status IN ('03','04') THEN COALESCE(p.lapse_date, p.termination_date) END AS exit_date
    FROM policy.policy p WHERE p.policy_status <> '07' AND p.channel_type <> '06'
),
x AS (SELECT pol.cohort, t.n,
           100.0 * count(*) FILTER (WHERE pol.exit_date IS NULL
          OR pol.exit_date >= pol.contract_date + make_interval(months => t.n)) / count(*) AS rate
        FROM (VALUES (7), (13), (25), (37), (49), (61), (73), (85)) t(n)
        JOIN pol ON pol.cohort + interval '3 months' + make_interval(months => t.n) <= DATE '2026-09-15' GROUP BY 1, 2)
SELECT to_char(cohort, 'YYYY"년 "Q"분기"') AS 계약분기, round(max(rate) FILTER (WHERE n = 7), 1) AS "7회차",
       round(max(rate) FILTER (WHERE n = 13), 1) AS "13회차", round(max(rate) FILTER (WHERE n = 25), 1) AS "25회차",
       round(max(rate) FILTER (WHERE n = 37), 1) AS "37회차",
       round(max(rate) FILTER (WHERE n = 49), 1) AS "49회차", round(max(rate) FILTER (WHERE n = 61), 1) AS "61회차",
       round(max(rate) FILTER (WHERE n = 73), 1) AS "73회차", round(max(rate) FILTER (WHERE n = 85), 1) AS "85회차"
FROM x GROUP BY cohort ORDER BY cohort;

-- [31-05] 경과월별 이탈률 (생명표 방식)
-- 용도: 어느 시점에 이탈이 몰리는지. 그 달 초에 유지 중인 계약 대비 이탈 비율과 누적 잔존율
WITH pol AS (
    SELECT (extract(year FROM age(e.end_date, p.contract_date)) * 12 + extract(month FROM age(e.end_date, p.contract_date)))::int AS dur,
           p.policy_status IN ('03','04') AS exited
    FROM policy.policy p
    CROSS JOIN LATERAL (
        SELECT COALESCE(CASE WHEN p.reinstatement_count = 0 THEN p.lapse_date END, p.termination_date, DATE '2026-09-15') AS end_date) e
    WHERE p.policy_status <> '07' AND p.channel_type <> '06'
),
h AS (SELECT dur, sum(count(*)) OVER (ORDER BY dur DESC) AS at_risk, count(*) FILTER (WHERE exited) AS exits FROM pol GROUP BY dur)
SELECT dur AS 경과월, at_risk AS 유지계약, exits AS 이탈, round(100.0 * exits / at_risk, 2) AS "월이탈률(%)",
       round((100 * exp(sum(ln(GREATEST(1e-9, 1 - exits::float8 / at_risk::float8))) OVER (ORDER BY dur)))::numeric, 1) AS "누적잔존율(%)"
FROM h WHERE dur <= 84 ORDER BY dur;

-- [31-06] 모집인 13회차 유지율 순위
-- 용도: 불완전판매 의심 모집인 확인. 최근 1년 안에 13회차가 도래한 계약 20건 이상만
WITH pol AS (
    SELECT p.agent_id, p.contract_date, CASE WHEN p.policy_status IN ('03','04') THEN COALESCE(p.lapse_date, p.termination_date) END AS exit_date
    FROM policy.policy p WHERE p.policy_status <> '07' AND p.channel_type <> '06' AND p.contract_date BETWEEN DATE '2024-08-16' AND DATE '2025-08-15'
)
SELECT a.agent_code AS 모집인코드, a.agent_name AS 모집인, common.fn_code_name('CHANNEL_TYPE', a.channel_type) AS 채널, o.org_name AS 지점,
       count(*) AS 대상계약,
       round(100.0 * count(*) FILTER (WHERE pol.exit_date IS NULL OR pol.exit_date >= pol.contract_date + interval '13 months') / count(*),
               1) AS "13회차유지율(%)", rank() OVER (ORDER BY 1.0 * count(*) FILTER (WHERE pol.exit_date IS NULL
                 OR pol.exit_date >= pol.contract_date + interval '13 months') / count(*)) AS 하위순위
FROM pol JOIN sales.agent a ON a.agent_id = pol.agent_id JOIN sales.organization o ON o.org_id = a.org_id
GROUP BY a.agent_id, a.agent_code, a.agent_name, a.channel_type, o.org_name HAVING count(*) >= 20
ORDER BY 6, 5 DESC LIMIT 30;

-- [31-07] 지점별 13회차 유지율과 목표
-- 용도: 영업목표(유형 03) 대비 달성 여부. 2026년 8월에 13회차가 도래한 계약까지 최근 12개월 누계
WITH pol AS (
    SELECT p.org_id, p.contract_date, CASE WHEN p.policy_status IN ('03','04') THEN COALESCE(p.lapse_date, p.termination_date) END AS exit_date
    FROM policy.policy p
    WHERE p.policy_status <> '07' AND p.channel_type <> '06' AND p.contract_date BETWEEN DATE '2024-08-01' AND DATE '2025-07-31'
),
r AS (SELECT org_id, count(*) AS cnt,
           100.0 * count(*) FILTER (WHERE exit_date IS NULL OR exit_date >= contract_date + interval '13 months') / count(*) AS rate FROM pol
    GROUP BY org_id HAVING count(*) >= 30)
SELECT o.org_name AS 지점, r.cnt AS 대상계약, round(r.rate, 1) AS "유지율(%)", g.target_value AS "목표(%)", round(r.rate - g.target_value, 1) AS 차이,
       CASE WHEN r.rate >= g.target_value THEN '달성' ELSE '미달' END AS 결과
FROM r JOIN sales.organization o USING (org_id)
JOIN sales.sales_target g ON g.org_id = r.org_id AND g.target_type = '03' AND g.target_month = DATE '2026-08-01'
ORDER BY 5 LIMIT 30;

-- [31-08] 연체 경험과 이탈
-- 용도: 연체가 해지의 선행지표인지 확인. 2025년 하반기 연체 횟수별로 이후 이탈률을 비교
WITH base AS (
    SELECT p.policy_id, CASE WHEN p.policy_status IN ('03','04') THEN COALESCE(p.lapse_date, p.termination_date) END AS exit_date FROM policy.policy p
    WHERE p.policy_status <> '07' AND p.channel_type <> '06' AND p.payment_frequency = '01' AND p.contract_date < DATE '2025-07-01'
      AND COALESCE(CASE WHEN p.reinstatement_count = 0 THEN p.lapse_date END, p.termination_date, DATE '9999-12-31') >= DATE '2026-01-01'
      AND p.payment_end_date > DATE '2026-09-15'
),
ar AS (SELECT pp.policy_id, count(*) FILTER (WHERE pp.arrears_days > 0) AS late_cnt FROM billing.premium_payment pp
    WHERE pp.due_date >= DATE '2025-07-01' AND pp.due_date < DATE '2026-01-01' GROUP BY 1)
SELECT CASE WHEN ar.late_cnt = 0 THEN '연체 없음' WHEN ar.late_cnt <= 2 THEN '1~2회' ELSE '3회 이상' END AS "하반기연체", count(*) AS 계약수,
       count(*) FILTER (WHERE b.exit_date < DATE '2026-09-01') AS "2026년이탈",
       round(100.0 * count(*) FILTER (WHERE b.exit_date < DATE '2026-09-01') / count(*), 2) AS "이탈률(%)"
FROM base b JOIN ar USING (policy_id) GROUP BY 1 ORDER BY min(ar.late_cnt);

-- [31-09] 해지 위험 계약 (선제 관리 대상)
-- 용도: 해지방어 콜 우선순위. 미납, 최근 상담, 약관대출 비율, 경과기간에 점수를 준다(가중치는 회사 기준으로 조정)
WITH s AS (
    SELECT p.policy_id, p.policy_no, p.policyholder_customer_id AS cid, p.premium_amount, p.annualized_premium, p.contract_date,
           CASE WHEN EXISTS (SELECT 1 FROM billing.premium_payment pp
               WHERE pp.policy_id = p.policy_id AND pp.payment_status = '02' AND pp.due_date >= DATE '2026-07-01'
                 AND pp.due_date < DATE '2026-10-01') THEN 40 ELSE 0 END AS s_unpaid,
           CASE WHEN EXISTS (SELECT 1 FROM service.contact_history h
               WHERE h.customer_id = p.policyholder_customer_id AND h.contact_category = '05' AND h.contact_at >= TIMESTAMPTZ '2026-07-01') THEN 30
                 ELSE 0 END AS s_inquiry,
           COALESCE((SELECT CASE WHEN sum(l.outstanding_balance) > p.cash_value * 0.7 THEN 20 ELSE 10 END FROM policy.policy_loan l
                   WHERE l.policy_id = p.policy_id AND l.loan_status IN ('01','03')), 0) AS s_loan,
           CASE WHEN p.contract_date > DATE '2024-09-15' THEN 10 ELSE 0 END AS s_early
    FROM policy.policy p WHERE p.policy_status = '01' AND p.channel_type <> '06' AND p.annualized_premium >= 3000000
)
SELECT s.policy_no AS 증권번호, c.customer_name AS 계약자, t.contact_value AS 휴대폰, s.annualized_premium AS 연환산보험료,
       s.s_unpaid + s.s_inquiry + s.s_loan + s.s_early AS 위험점수,
       concat_ws(', ', CASE WHEN s.s_unpaid > 0 THEN '미납' END, CASE WHEN s.s_inquiry > 0 THEN '해지·환급금 문의' END,
        CASE WHEN s.s_loan > 0 THEN '약관대출' END, CASE WHEN s.s_early > 0 THEN '2년 이내' END) AS 사유
FROM s JOIN customer.customer c ON c.customer_id = s.cid LEFT JOIN customer.customer_contact t ON t.customer_id = c.customer_id AND t.is_primary
WHERE s.s_unpaid + s.s_inquiry + s.s_loan + s.s_early >= 50 ORDER BY 5 DESC, 4 DESC LIMIT 50;

-- [31-10] 실효 후 부활 전환율
-- 용도: 부활 안내 효과. 실효 시점 분기별로 부활·해지·실효 유지 비율
SELECT to_char(date_trunc('quarter', p.lapse_date), 'YYYY"년 "Q"분기"') AS 실효분기, count(*) AS 실효계약,
       count(*) FILTER (WHERE p.reinstatement_count > 0) AS 부활, count(*) FILTER (WHERE p.policy_status = '04') AS 실효후해지,
       count(*) FILTER (WHERE p.policy_status = '03') AS 실효유지,
       round(100.0 * count(*) FILTER (WHERE p.reinstatement_count > 0) / count(*), 1) AS "부활률(%)"
FROM policy.policy p WHERE p.lapse_date >= DATE '2024-01-01' GROUP BY date_trunc('quarter', p.lapse_date)
ORDER BY date_trunc('quarter', p.lapse_date);

-- [31-11] 해지 사유와 해지 시점
-- 용도: 사유별 해지 건수와 평균 유지기간, 환급률
SELECT common.fn_code_name('SURRENDER_REASON', s.reason_code) AS 해지사유, count(*) AS 해지건수,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS "비중(%)", round(avg((s.surrender_date - p.contract_date) / 365.25), 1) AS 평균유지연수,
       round(100 * sum(s.paid_amount + s.loan_offset_amount) / NULLIF(sum(p.accumulated_premium), 0), 1) AS "납입대비환급(%)"
FROM policy.surrender s JOIN policy.policy p ON p.policy_id = s.policy_id
WHERE s.surrender_type IN ('01','02') AND s.surrender_date >= DATE '2025-01-01' GROUP BY s.reason_code ORDER BY 해지건수 DESC;

-- [31-12] 25회차 유지율이 1%p 오르면 늘어나는 보험료
-- 용도: 유지율 개선의 금액 효과. 최근 1년 판매분(연환산보험료) 기준
WITH s AS (SELECT sum(p.annualized_premium) AS ap, count(*) AS cnt FROM policy.policy p
    WHERE p.contract_date BETWEEN DATE '2025-09-01' AND DATE '2026-08-31' AND p.policy_status <> '07' AND p.channel_type <> '06'
      AND p.payment_frequency <> '05'),
r AS (SELECT 100.0 * count(*) FILTER (WHERE x.exit_date IS NULL OR x.exit_date >= x.contract_date + interval '25 months') / count(*) AS rate
    FROM (SELECT p.contract_date, CASE WHEN p.policy_status IN ('03','04') THEN COALESCE(p.lapse_date, p.termination_date) END AS exit_date
        FROM policy.policy p WHERE p.policy_status <> '07' AND p.channel_type <> '06'
          AND p.contract_date BETWEEN DATE '2023-08-16' AND DATE '2024-08-15') x)
SELECT s.cnt AS 최근1년신계약, round(s.ap / 1e8, 1) AS "연환산보험료(억)", round(r.rate, 1) AS "현재25회차(%)", u.up AS "개선폭(%p)",
       round(s.cnt * u.up / 100) AS 추가유지계약, round(s.ap * u.up / 100 / 1e8, 2) AS "추가연보험료(억)"
FROM s CROSS JOIN r CROSS JOIN (VALUES (1), (3), (5)) u(up) ORDER BY u.up;
