-- ============================================================================
--  lifeins 분석 샘플 쿼리 : 30. 손익
--
--  회계 기준(30-01~04)은 accounting.journal_entry 를, 상품·채널·계약 단위(30-05~)는 업무 원장을 직접 집계한다.
--  손해율 = 지급보험금 ÷ 수입보험료, 사업비율 = 모집수수료 ÷ 수입보험료. 데이터 기준일은 2026-09-15.
-- ============================================================================

-- [30-01] 연도별 손익 요약 (회계 기준, 억원)
-- 용도: 경영진 보고 첫 장. 재보험손익 = 재보험수익 - 재보험비용
SELECT extract(year FROM j.entry_date)::int AS 연도,
       round(sum(j.credit_amount - j.debit_amount) FILTER (WHERE j.account_code LIKE '41%') / 1e8, 1) AS 보험수익,
       round(sum(j.debit_amount - j.credit_amount) FILTER (WHERE j.account_code = '5110') / 1e8, 1) AS 발생보험금,
       round(sum(j.debit_amount - j.credit_amount) FILTER (WHERE j.account_code LIKE '55%') / 1e8, 1) AS 환급금,
       round(sum(j.debit_amount - j.credit_amount) FILTER (WHERE j.account_code = '5210') / 1e8, 1) AS 모집수수료,
       round(sum(j.credit_amount - j.debit_amount) FILTER (WHERE j.account_code LIKE '43%' OR j.account_code LIKE '53%') / 1e8, 1) AS 재보험손익,
       round(sum(j.credit_amount - j.debit_amount) FILTER (WHERE j.account_code LIKE '42%') / 1e8, 1) AS 투자수익,
       round(sum(j.credit_amount - j.debit_amount) / 1e8, 1) AS 당기손익,
       round(100 * sum(j.credit_amount - j.debit_amount) / NULLIF(sum(j.credit_amount - j.debit_amount) FILTER (WHERE j.account_code LIKE '41%'), 0),
               1) AS "수익대비(%)"
FROM accounting.journal_entry j
WHERE j.entry_date >= DATE '2024-01-01' AND j.entry_date <= DATE '2026-08-31' AND (j.account_code LIKE '4%' OR j.account_code LIKE '5%')
GROUP BY 1 ORDER BY 1;

-- [30-02] 월별 손익 추이 (회계 기준, 억원)
-- 용도: 추세와 이상월 확인. 분기말에는 재보험 전표가 몰린다
SELECT to_char(j.entry_date, 'YYYY-MM') AS 월,
       round(sum(j.credit_amount - j.debit_amount) FILTER (WHERE j.account_code LIKE '41%') / 1e8, 1) AS 보험수익,
       round(sum(j.debit_amount - j.credit_amount) FILTER (WHERE j.account_code LIKE '5%') / 1e8, 1) AS 비용합계,
       round(sum(j.credit_amount - j.debit_amount) / 1e8, 1) AS 손익,
       round(sum(sum(j.credit_amount - j.debit_amount))
             OVER (PARTITION BY left(to_char(j.entry_date, 'YYYY-MM'), 4) ORDER BY to_char(j.entry_date, 'YYYY-MM')) / 1e8, 1) AS 연누계손익
FROM accounting.journal_entry j
WHERE j.entry_date >= DATE '2025-01-01' AND j.entry_date <= DATE '2026-08-31' AND (j.account_code LIKE '4%' OR j.account_code LIKE '5%')
GROUP BY to_char(j.entry_date, 'YYYY-MM') ORDER BY 1;

-- [30-03] 보험수익의 구성
-- 용도: IFRS17 수익을 예상보험금·비용 해제, CSM 상각, RA 해제로 나눠 이익의 질을 본다
SELECT to_char(date_trunc('quarter', j.entry_date), 'YYYY"년 "Q"분기"') AS 분기,
       round(sum(j.credit_amount) FILTER (WHERE j.account_code = '4110') / 1e8, 1) AS "예상보험금·비용(억)",
       round(sum(j.credit_amount) FILTER (WHERE j.account_code = '4120') / 1e8, 1) AS "CSM상각(억)",
       round(sum(j.credit_amount) FILTER (WHERE j.account_code = '4130') / 1e8, 1) AS "RA해제(억)",
       round(100 * sum(j.credit_amount) FILTER (WHERE j.account_code = '4120') / sum(j.credit_amount), 1) AS "CSM비중(%)"
FROM accounting.journal_entry j
WHERE j.account_code IN ('4110','4120','4130') AND j.entry_date >= DATE '2024-01-01' AND j.entry_date <= DATE '2026-06-30'
GROUP BY date_trunc('quarter', j.entry_date) ORDER BY date_trunc('quarter', j.entry_date);

-- [30-04] 예실차 (예상 대비 실제)
-- 용도: 예상 보험금·환급금·사업비(4110)와 실제 발생액의 차이. 양수면 예상보다 덜 썼다는 뜻
SELECT to_char(date_trunc('quarter', j.entry_date), 'YYYY"년 "Q"분기"') AS 분기,
       round(sum(j.credit_amount) FILTER (WHERE j.account_code = '4110') / 1e8, 1) AS "예상(억)",
       round(sum(j.debit_amount - j.credit_amount) FILTER (WHERE j.account_code IN ('5110','5510','5210')) / 1e8, 1) AS "실제(억)",
       round(sum(CASE WHEN j.account_code = '4110' THEN j.credit_amount ELSE j.credit_amount - j.debit_amount END) / 1e8, 1) AS "예실차(억)"
FROM accounting.journal_entry j
WHERE j.account_code IN ('4110','5110','5510','5210') AND j.entry_date >= DATE '2024-01-01' AND j.entry_date <= DATE '2026-06-30'
GROUP BY date_trunc('quarter', j.entry_date) ORDER BY date_trunc('quarter', j.entry_date);

-- [30-05] 상품군별 손해율 · 사업비율 · 환급률 (최근 1년)
-- 용도: 어느 상품군이 돈을 벌고 있는지. 실손·단체는 손해율이 높고 저축성은 환급률이 높다
WITH prem AS (SELECT p.product_id, sum(pp.paid_amount) AS amt FROM billing.premium_payment pp JOIN policy.policy p ON p.policy_id = pp.policy_id
    WHERE pp.due_date >= DATE '2025-09-01' AND pp.due_date < DATE '2026-09-01' AND pp.payment_status IN ('01','03') GROUP BY 1),
clm AS (SELECT p.product_id, sum(cp.net_amount) AS amt FROM claim.claim_payment cp JOIN policy.policy p ON p.policy_id = cp.policy_id
    WHERE cp.paid_at >= TIMESTAMPTZ '2025-09-01' AND cp.paid_at < TIMESTAMPTZ '2026-09-01' AND cp.payment_status = '01' GROUP BY 1),
sur AS (SELECT p.product_id, sum(s.paid_amount + s.loan_offset_amount) AS amt FROM policy.surrender s
    JOIN policy.policy p ON p.policy_id = s.policy_id
    WHERE s.surrender_type <> '03' AND s.paid_at >= TIMESTAMPTZ '2025-09-01' AND s.paid_at < TIMESTAMPTZ '2026-09-01' GROUP BY 1),
com AS (SELECT p.product_id, sum(l.commission_amount - l.clawback_amount) AS amt FROM commission.commission_ledger l
    JOIN policy.policy p ON p.policy_id = l.policy_id WHERE l.settlement_month >= DATE '2025-09-01' AND l.settlement_month < DATE '2026-09-01'
    GROUP BY 1)
SELECT common.fn_code_name('PRODUCT_CATEGORY', pr.product_category) AS 상품군, round(sum(prem.amt) / 1e8, 1) AS "보험료(억)",
       round(sum(clm.amt) / 1e8, 1) AS "보험금(억)", round(sum(sur.amt) / 1e8, 1) AS "환급금(억)", round(sum(com.amt) / 1e8, 1) AS "수수료(억)",
       round(100 * COALESCE(sum(clm.amt), 0) / sum(prem.amt), 1) AS "손해율(%)",
       round(100 * COALESCE(sum(com.amt), 0) / sum(prem.amt), 1) AS "사업비율(%)",
       round(100 * COALESCE(sum(sur.amt), 0) / sum(prem.amt), 1) AS "환급률(%)"
FROM product.product pr
JOIN prem USING (product_id) LEFT JOIN clm USING (product_id) LEFT JOIN sur USING (product_id) LEFT JOIN com USING (product_id)
GROUP BY pr.product_category ORDER BY pr.product_category;

-- [30-06] 상품별 손익 (준비금 증감 포함, 2026년 4~8월)
-- 용도: 보험료 - 보험금 - 환급금 - 수수료 - 준비금증가 = 손익(재보험·투자손익 제외). 준비금 스냅샷이 있는 기간만 계산할 수 있다
WITH prem AS (SELECT p.product_id, sum(pp.paid_amount) AS amt FROM billing.premium_payment pp JOIN policy.policy p ON p.policy_id = pp.policy_id
    WHERE pp.due_date >= DATE '2026-04-01' AND pp.due_date < DATE '2026-09-01' AND pp.payment_status IN ('01','03') GROUP BY 1),
clm AS (SELECT p.product_id, sum(cp.net_amount) AS amt FROM claim.claim_payment cp JOIN policy.policy p ON p.policy_id = cp.policy_id
    WHERE cp.paid_at >= TIMESTAMPTZ '2026-04-01' AND cp.paid_at < TIMESTAMPTZ '2026-09-01' AND cp.payment_status = '01' GROUP BY 1),
sur AS (SELECT p.product_id, sum(s.paid_amount + s.loan_offset_amount) AS amt FROM policy.surrender s
    JOIN policy.policy p ON p.policy_id = s.policy_id
    WHERE s.surrender_type <> '03' AND s.paid_at >= TIMESTAMPTZ '2026-04-01' AND s.paid_at < TIMESTAMPTZ '2026-09-01' GROUP BY 1),
com AS (SELECT p.product_id, sum(l.commission_amount - l.clawback_amount) AS amt FROM commission.commission_ledger l
    JOIN policy.policy p ON p.policy_id = l.policy_id WHERE l.settlement_month >= DATE '2026-04-01' AND l.settlement_month < DATE '2026-09-01'
    GROUP BY 1),
rsv AS (SELECT s.product_id, sum(CASE WHEN s.snapshot_date = DATE '2026-08-31' THEN s.premium_reserve ELSE -s.premium_reserve END) AS amt
    FROM accounting.reserve_snapshot s WHERE s.snapshot_date IN (DATE '2026-03-31', DATE '2026-08-31') GROUP BY 1)
SELECT pr.product_name AS 상품, round(prem.amt / 1e6) AS "보험료(백만)", round(COALESCE(clm.amt, 0) / 1e6) AS "보험금(백만)",
       round(COALESCE(sur.amt, 0) / 1e6) AS "환급금(백만)", round(COALESCE(com.amt, 0) / 1e6) AS "수수료(백만)",
       round(COALESCE(rsv.amt, 0) / 1e6) AS "준비금증가(백만)",
       round((prem.amt - COALESCE(clm.amt, 0) - COALESCE(sur.amt, 0) - COALESCE(com.amt, 0) - COALESCE(rsv.amt, 0)) / 1e6) AS "손익(백만)"
FROM product.product pr JOIN prem USING (product_id) LEFT JOIN clm USING (product_id) LEFT JOIN sur USING (product_id)
LEFT JOIN com USING (product_id) LEFT JOIN rsv USING (product_id)
ORDER BY 7 DESC;

-- [30-07] 담보별 손해율 상위
-- 용도: 요율 인상·인수기준 강화 검토. 담보 단위 수입보험료는 유지 중인 계약의 연환산 보험료로 근사한다
WITH c AS (SELECT cc.coverage_id, count(*) AS cnt, sum(cc.approved_amount) AS paid FROM claim.claim_coverage cc
    JOIN claim.claim cl ON cl.claim_id = cc.claim_id
    WHERE cl.decision_date >= DATE '2025-09-01' AND cl.decision_date < DATE '2026-09-01' AND cc.approved_amount > 0 GROUP BY 1),
p AS (SELECT pc.coverage_id, count(*) AS cnt,
           sum(pc.premium * CASE pl.payment_frequency WHEN '01' THEN 12 WHEN '02' THEN 4 WHEN '03' THEN 2 WHEN '04' THEN 1 ELSE 0 END) AS prem
    FROM policy.policy_coverage pc JOIN policy.policy pl ON pl.policy_id = pc.policy_id WHERE pl.policy_status = '01' AND pc.coverage_status = '01'
    GROUP BY 1)
SELECT cv.coverage_name AS 담보, common.fn_code_name('BENEFIT_TYPE', cv.benefit_type) AS 급부, p.cnt AS 유효담보,
       round(p.prem / 1e6) AS "연보험료(백만)", c.cnt AS 지급건수, round(c.paid / 1e6) AS "지급액(백만)",
       round(100 * c.paid / NULLIF(p.prem, 0), 1) AS "손해율(%)", round(1000.0 * c.cnt / p.cnt, 1) AS "천건당지급"
FROM c JOIN p USING (coverage_id) JOIN product.coverage cv USING (coverage_id)
WHERE p.cnt >= 100 ORDER BY 7 DESC NULLS LAST LIMIT 20;

-- [30-08] 채널별 수익성 (계약 후 누적)
-- 용도: 2024년 이후 계약의 누적 보험료에서 보험금·환급금·수수료를 뺀 공헌이익(준비금 적립 전)
WITH pol AS (SELECT policy_id, channel_type FROM policy.policy WHERE contract_date >= DATE '2024-01-01' AND policy_status <> '07'),
prem AS (SELECT o.channel_type, sum(pp.paid_amount) AS amt FROM pol o
    JOIN billing.premium_payment pp ON pp.policy_id = o.policy_id AND pp.due_date >= DATE '2024-01-01' AND pp.due_date < DATE '2026-10-01'
      AND pp.payment_status IN ('01','03') GROUP BY 1),
clm AS (SELECT o.channel_type, sum(cp.net_amount) AS amt FROM pol o
    JOIN claim.claim_payment cp ON cp.policy_id = o.policy_id AND cp.paid_at >= TIMESTAMPTZ '2024-01-01' AND cp.payment_status = '01' GROUP BY 1),
sur AS (SELECT o.channel_type, sum(s.paid_amount + s.loan_offset_amount) AS amt FROM pol o JOIN policy.surrender s ON s.policy_id = o.policy_id
    GROUP BY 1),
com AS (SELECT o.channel_type, sum(l.commission_amount - l.clawback_amount) AS amt FROM pol o
    JOIN commission.commission_ledger l ON l.policy_id = o.policy_id AND l.settlement_month >= DATE '2024-01-01' GROUP BY 1)
SELECT common.fn_code_name('CHANNEL_TYPE', prem.channel_type) AS 채널,
       (SELECT count(*) FROM pol o WHERE o.channel_type = prem.channel_type) AS 계약수, round(prem.amt / 1e8, 1) AS "보험료(억)",
       round(COALESCE(clm.amt, 0) / 1e8, 1) AS "보험금(억)", round(COALESCE(sur.amt, 0) / 1e8, 1) AS "환급금(억)",
       round(COALESCE(com.amt, 0) / 1e8, 1) AS "수수료(억)",
       round((prem.amt - COALESCE(clm.amt, 0) - COALESCE(sur.amt, 0) - COALESCE(com.amt, 0)) / 1e8, 1) AS "공헌이익(억)",
       round(100 * (prem.amt - COALESCE(clm.amt, 0) - COALESCE(sur.amt, 0) - COALESCE(com.amt, 0)) / prem.amt, 1) AS "이익률(%)"
FROM prem LEFT JOIN clm USING (channel_type) LEFT JOIN sur USING (channel_type) LEFT JOIN com USING (channel_type) ORDER BY prem.channel_type;

-- [30-09] 연령대 · 성별 손해율 (건강·암 상품)
-- 용도: 위험률 차이 확인. 가입 당시 나이 기준
WITH pol AS (
    SELECT p.policy_id, i.gender, (extract(year FROM age(p.contract_date, i.birth_date))::int / 10) * 10 AS age_band
    FROM policy.policy p JOIN product.product pr ON pr.product_id = p.product_id AND pr.product_category IN ('03','04')
    JOIN customer.customer i ON i.customer_id = p.insured_customer_id WHERE p.policy_status <> '07'
),
prem AS (SELECT o.age_band, o.gender, sum(pp.paid_amount) AS amt FROM pol o
    JOIN billing.premium_payment pp ON pp.policy_id = o.policy_id AND pp.due_date >= DATE '2024-01-01' AND pp.due_date < DATE '2026-09-01'
      AND pp.payment_status IN ('01','03') GROUP BY 1, 2),
clm AS (SELECT o.age_band, o.gender, sum(cp.net_amount) AS amt FROM pol o
    JOIN claim.claim_payment cp ON cp.policy_id = o.policy_id AND cp.paid_at >= TIMESTAMPTZ '2024-01-01' AND cp.paid_at < TIMESTAMPTZ '2026-09-01'
      AND cp.payment_status = '01' GROUP BY 1, 2)
SELECT prem.age_band || '대' AS 가입연령, round(sum(prem.amt) / 1e6) AS "보험료(백만)",
       round(100 * sum(clm.amt) FILTER (WHERE prem.gender = 'M') / NULLIF(sum(prem.amt) FILTER (WHERE prem.gender = 'M'), 0), 1) AS "남성손해율(%)",
       round(100 * sum(clm.amt) FILTER (WHERE prem.gender = 'F') / NULLIF(sum(prem.amt) FILTER (WHERE prem.gender = 'F'), 0), 1) AS "여성손해율(%)",
       round(100 * sum(clm.amt) / sum(prem.amt), 1) AS "전체손해율(%)"
FROM prem LEFT JOIN clm USING (age_band, gender) GROUP BY prem.age_band ORDER BY prem.age_band;

-- [30-10] 신계약비 회수 기간 (2024년 1분기 계약, 보장성 월납)
-- 용도: 초년도에 먼저 지급한 수수료를 보험료 속 사업비 재원(예정사업비율)으로 언제 회수하는지. 누적차이가 양수로 바뀌는 달이 회수 시점
WITH pol AS (
    SELECT p.policy_id, p.contract_date, v.expense_loading_rate AS loading
    FROM policy.policy p JOIN product.product pr ON pr.product_id = p.product_id AND pr.product_type = '01'
    JOIN product.product_version v ON v.product_version_id = p.product_version_id
    WHERE p.contract_date BETWEEN DATE '2024-01-01' AND DATE '2024-03-31' AND p.policy_status <> '07' AND p.payment_frequency = '01'
),
cf AS (
    SELECT (extract(year FROM age(pp.due_date, o.contract_date)) * 12 + extract(month FROM age(pp.due_date, o.contract_date)))::int + 1 AS m,
           pp.paid_amount AS prem, pp.paid_amount * o.loading AS source, 0::numeric AS comm
    FROM pol o JOIN billing.premium_payment pp ON pp.policy_id = o.policy_id AND pp.due_date >= DATE '2024-01-01' AND pp.due_date < DATE '2026-09-01'
      AND pp.payment_status IN ('01','03')
    UNION ALL
    SELECT (extract(year FROM l.settlement_month) - extract(year FROM o.contract_date))::int * 12
           + (extract(month FROM l.settlement_month) - extract(month FROM o.contract_date))::int, 0, 0, l.commission_amount - l.clawback_amount
    FROM pol o JOIN commission.commission_ledger l ON l.policy_id = o.policy_id AND l.settlement_month >= DATE '2024-01-01'
)
SELECT m AS 경과월, round(sum(prem) / 1e6, 1) AS "보험료(백만)", round(sum(source) / 1e6, 1) AS "사업비재원(백만)",
       round(sum(comm) / 1e6, 1) AS "수수료(백만)", round(sum(sum(source) - sum(comm)) OVER (ORDER BY m) / 1e6, 1) AS "누적차이(백만)"
FROM cf WHERE m BETWEEN 1 AND 29 GROUP BY m ORDER BY m;

-- [30-11] 계약연도별 누적 손해율
-- 용도: 오래된 계약일수록 손해율이 어떻게 움직이는지 (2024년 이후 발생분)
WITH pol AS (SELECT policy_id, extract(year FROM contract_date)::int AS cy FROM policy.policy WHERE policy_status <> '07'),
prem AS (SELECT o.cy, sum(pp.paid_amount) AS amt FROM pol o
    JOIN billing.premium_payment pp ON pp.policy_id = o.policy_id AND pp.due_date >= DATE '2024-01-01' AND pp.due_date < DATE '2026-09-01'
      AND pp.payment_status IN ('01','03') GROUP BY 1),
clm AS (SELECT o.cy, count(*) AS cnt, sum(cp.net_amount) AS amt FROM pol o
    JOIN claim.claim_payment cp ON cp.policy_id = o.policy_id AND cp.paid_at >= TIMESTAMPTZ '2024-01-01' AND cp.paid_at < TIMESTAMPTZ '2026-09-01'
      AND cp.payment_status = '01' GROUP BY 1)
SELECT prem.cy AS 계약연도, round(prem.amt / 1e8, 1) AS "보험료(억)", clm.cnt AS 지급건수, round(clm.amt / 1e8, 1) AS "보험금(억)",
       round(100 * clm.amt / prem.amt, 1) AS "손해율(%)" FROM prem LEFT JOIN clm USING (cy) ORDER BY prem.cy;

-- [30-12] 지점별 공헌이익 상·하위 5곳 (2026년 1~8월)
-- 용도: 지점 성과 평가. 공헌이익 = 보험료 - 보험금 - 수수료 - 환급금(준비금 적립 전)
WITH prem AS (SELECT p.org_id, sum(pp.paid_amount) AS amt FROM billing.premium_payment pp JOIN policy.policy p ON p.policy_id = pp.policy_id
    WHERE pp.due_date >= DATE '2026-01-01' AND pp.due_date < DATE '2026-09-01' AND pp.payment_status IN ('01','03') GROUP BY 1),
cost AS (SELECT j.cost_center_org_id AS org_id, sum(j.debit_amount - j.credit_amount) AS amt FROM accounting.journal_entry j
    WHERE j.entry_date >= DATE '2026-01-01' AND j.entry_date <= DATE '2026-08-31' AND j.account_code IN ('5110','5210','5510') GROUP BY 1),
r AS (SELECT o.org_name, prem.amt AS prem, COALESCE(cost.amt, 0) AS cost, prem.amt - COALESCE(cost.amt, 0) AS profit,
           row_number() OVER (ORDER BY prem.amt - COALESCE(cost.amt, 0) DESC) AS top,
           row_number() OVER (ORDER BY prem.amt - COALESCE(cost.amt, 0)) AS bottom
        FROM prem LEFT JOIN cost USING (org_id) JOIN sales.organization o USING (org_id))
SELECT CASE WHEN top <= 5 THEN '상위' ELSE '하위' END AS 구분, org_name AS 지점, round(prem / 1e6) AS "보험료(백만)",
       round(cost / 1e6) AS "보험금·수수료·환급금(백만)", round(profit / 1e6) AS "공헌이익(백만)", round(100 * profit / prem, 1) AS "이익률(%)"
FROM r WHERE top <= 5 OR bottom <= 5 ORDER BY profit DESC;
