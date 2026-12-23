-- ============================================================================
--  lifeins 분석 샘플 쿼리 : 32. 재보험
--
--  원수(gross) = 회사가 받은 보험료·지급한 보험금, 출재(ceded) = 재보험사 몫, 순보유(net) = 원수 - 출재.
--  재보험 순비용 = 출재보험료 - 출재수수료 - 회수보험금. 산출만 되고 정산 전인 2026년 3분기는 추이에서 구분해 본다.
-- ============================================================================

-- [32-01] 특약별 수지 (2024년 이후)
-- 용도: 특약 갱신 협상 자료. 순비용이 크면 출재를 줄이거나 조건을 바꿀 여지가 있다
SELECT t.treaty_code AS 특약, r.reinsurer_name AS 재보험사, common.fn_code_name('TREATY_TYPE', t.treaty_type) AS 유형,
       round(sum(cp.ceded_premium) / 1e6) AS "출재보험료(백만)", round(sum(cp.ri_commission) / 1e6) AS "출재수수료(백만)",
       round(sum(cp.recovered_claim) / 1e6) AS "회수보험금(백만)",
       round(100 * sum(cp.recovered_claim) / NULLIF(sum(cp.ceded_premium), 0), 1) AS "출재손해율(%)",
       round(sum(cp.ceded_premium - cp.ri_commission - cp.recovered_claim) / 1e6) AS "순비용(백만)"
FROM reinsurance.cession_premium cp JOIN reinsurance.treaty t ON t.treaty_id = cp.treaty_id
JOIN reinsurance.reinsurer r ON r.reinsurer_id = t.reinsurer_id
WHERE cp.settlement_month >= DATE '2024-01-01' AND cp.settlement_month < DATE '2026-07-01'
GROUP BY t.treaty_id, r.reinsurer_id ORDER BY sum(cp.ceded_premium - cp.ri_commission - cp.recovered_claim) DESC;

-- [32-02] 분기별 재보험 수지
-- 용도: 추이와 누적 순비용. 회수가 많은 분기는 큰 사고가 있었다는 뜻
SELECT to_char(cp.settlement_month, 'YYYY"년 "Q"분기"') AS 분기, round(sum(cp.ceded_premium) / 1e6) AS "출재보험료(백만)",
       round(sum(cp.ri_commission) / 1e6) AS "출재수수료(백만)", round(sum(cp.recovered_claim) / 1e6) AS "회수보험금(백만)",
       round(sum(cp.ceded_premium - cp.ri_commission - cp.recovered_claim) / 1e6) AS "순비용(백만)",
       round(sum(sum(cp.ceded_premium - cp.ri_commission - cp.recovered_claim)) OVER (ORDER BY cp.settlement_month) / 1e6) AS "누적순비용(백만)",
       common.fn_code_name('SETTLEMENT_STATUS', max(cp.settlement_status)) AS 정산상태
FROM reinsurance.cession_premium cp WHERE cp.settlement_month >= DATE '2024-01-01' AND cp.settlement_month < DATE '2026-10-01'
GROUP BY cp.settlement_month ORDER BY cp.settlement_month;

-- [32-03] 원수 · 출재 · 순보유 손해율 (상품군별, 최근 1년)
-- 용도: 재보험이 손해율을 얼마나 낮췄는지
WITH g AS (
    SELECT p.product_id, sum(x.prem) AS prem, sum(x.claim) AS claim FROM policy.policy p
    JOIN (SELECT policy_id, sum(paid_amount) AS prem, 0::numeric AS claim FROM billing.premium_payment
        WHERE due_date >= DATE '2025-07-01' AND due_date < DATE '2026-07-01' AND payment_status IN ('01','03') GROUP BY 1
          UNION ALL SELECT policy_id, 0, sum(net_amount) FROM claim.claim_payment
          WHERE paid_at >= TIMESTAMPTZ '2025-07-01' AND paid_at < TIMESTAMPTZ '2026-07-01' AND payment_status = '01'
          GROUP BY 1) x ON x.policy_id = p.policy_id
    GROUP BY p.product_id
),
c AS (SELECT p.product_id, sum(cp.ceded_premium) AS prem, sum(cp.ri_commission) AS comm, sum(cp.recovered_claim) AS claim
    FROM reinsurance.cession_premium cp JOIN policy.policy p ON p.policy_id = cp.policy_id
    WHERE cp.settlement_month >= DATE '2025-07-01' AND cp.settlement_month < DATE '2026-07-01' GROUP BY 1)
SELECT common.fn_code_name('PRODUCT_CATEGORY', pr.product_category) AS 상품군, round(sum(g.prem) / 1e8, 1) AS "원수보험료(억)",
       round(100 * sum(c.prem) / sum(g.prem), 1) AS "출재율(%)", round(100 * sum(g.claim) / sum(g.prem), 1) AS "원수손해율(%)",
       round(100 * sum(c.claim) / NULLIF(sum(c.prem), 0), 1) AS "출재손해율(%)",
       round(100 * (sum(g.claim) - COALESCE(sum(c.claim), 0)) / (sum(g.prem) - COALESCE(sum(c.prem), 0)), 1) AS "순보유손해율(%)",
       round((COALESCE(sum(c.claim), 0) + COALESCE(sum(c.comm), 0) - COALESCE(sum(c.prem), 0)) / 1e6) AS "재보험손익(백만)"
FROM g JOIN product.product pr USING (product_id) LEFT JOIN c USING (product_id) GROUP BY pr.product_category ORDER BY pr.product_category;

-- [32-04] 가입금액 구간별 보유 · 출재 구조 (사망보장)
-- 용도: 고액 계약이 얼마나 넘어가 있는지
SELECT CASE WHEN pc.sum_assured <= 100000000 THEN '1) 1억 이하' WHEN pc.sum_assured <= 300000000 THEN '2) 1억 초과~3억'
      WHEN pc.sum_assured <= 500000000 THEN '3) 3억 초과~5억' WHEN pc.sum_assured <= 1000000000 THEN '4) 5억 초과~10억'
      ELSE '5) 10억 초과' END AS 가입금액구간,
       count(*) AS 담보수, round(sum(pc.sum_assured) / 1e8) AS "가입금액(억)", round(sum(COALESCE(ce.ceded_sum_assured, 0)) / 1e8) AS "출재(억)",
       round(sum(pc.sum_assured - COALESCE(ce.ceded_sum_assured, 0)) / 1e8) AS "순보유(억)",
       round(100 * sum(COALESCE(ce.ceded_sum_assured, 0)) / sum(pc.sum_assured), 1) AS "출재비율(%)",
       round(max(pc.sum_assured - COALESCE(ce.ceded_sum_assured, 0)) / 1e8, 1) AS "건별최대보유(억)"
FROM policy.policy_coverage pc JOIN policy.policy p ON p.policy_id = pc.policy_id AND p.policy_status IN ('01','02') AND p.channel_type <> '06'
JOIN product.coverage c ON c.coverage_id = pc.coverage_id AND c.benefit_type = '01'
LEFT JOIN reinsurance.cession ce ON ce.policy_coverage_id = pc.policy_coverage_id AND ce.cession_status = '01'
WHERE pc.coverage_status = '01' GROUP BY 1 ORDER BY 1;

-- [32-05] 보유한도 시뮬레이션 (사망보장)
-- 용도: 건별 보유한도를 바꾸면 출재 규모와 최대 손실이 어떻게 바뀌는지. 한도 초과분 전액을 출재한다고 가정하고, 위험은 가입금액에 비례한다고 본다
WITH base AS (
    SELECT pc.sum_assured,
           CASE p.payment_frequency WHEN '01' THEN 12 WHEN '02' THEN 4 WHEN '03' THEN 2 WHEN '04' THEN 1 ELSE 0.1 END * pc.premium AS annual_premium
    FROM policy.policy_coverage pc JOIN policy.policy p ON p.policy_id = pc.policy_id AND p.policy_status IN ('01','02') AND p.channel_type <> '06'
    JOIN product.coverage c ON c.coverage_id = pc.coverage_id AND c.benefit_type = '01' WHERE pc.coverage_status = '01'
)
SELECT to_char(r.retention / 1e8, 'FM990.0') || '억' AS 보유한도, count(*) FILTER (WHERE b.sum_assured > r.retention) AS 출재대상건,
       round(sum(GREATEST(0, b.sum_assured - r.retention)) / 1e8) AS "출재보험금(억)",
       round(sum(LEAST(b.sum_assured, r.retention)) / 1e8) AS "순보유(억)",
       round(sum(b.annual_premium * GREATEST(0, b.sum_assured - r.retention) / b.sum_assured) / 1e6) AS "예상출재보험료(백만/년)",
       round(100 * sum(b.annual_premium * GREATEST(0, b.sum_assured - r.retention) / b.sum_assured) / sum(b.annual_premium), 1) AS "출재율(%)",
       round(max(LEAST(b.sum_assured, r.retention)) / 1e8, 1) AS "건별최대손실(억)"
FROM base b CROSS JOIN (VALUES (100000000::numeric), (200000000), (300000000), (500000000), (1000000000)) r(retention) GROUP BY r.retention
ORDER BY r.retention;

-- [32-06] 고액 사고의 회수 효과
-- 용도: 지급액이 큰 청구에서 재보험이 줄여 준 금액
SELECT cl.claim_no AS 청구번호, common.fn_code_name('CLAIM_TYPE', cl.claim_type) AS 유형, cl.decision_date AS 결정일, cl.paid_amount AS 지급보험금,
       COALESCE(x.recover, 0) AS 재보험회수, cl.paid_amount - COALESCE(x.recover, 0) AS 순부담, x.treaties AS 특약
FROM claim.claim cl
LEFT JOIN LATERAL (SELECT sum(round(cc.approved_amount * ce.cession_rate)) AS recover, string_agg(DISTINCT t.treaty_code, ', ') AS treaties
                     FROM claim.claim_coverage cc
                     JOIN reinsurance.cession ce ON ce.policy_id = cl.policy_id AND ce.policy_coverage_id = cc.policy_coverage_id
                     JOIN reinsurance.treaty t ON t.treaty_id = ce.treaty_id WHERE cc.claim_id = cl.claim_id AND cc.approved_amount > 0) x ON true
WHERE cl.decision_date >= DATE '2024-01-01' AND cl.paid_amount >= 200000000 ORDER BY cl.paid_amount DESC, cl.claim_no LIMIT 30;

-- [32-07] 손해 변동성 (월별 원수 대 순보유)
-- 용도: 재보험의 본래 목적인 변동성 완화 효과. 변동계수 = 표준편차 ÷ 평균
WITH rec AS (SELECT cc.claim_id, sum(round(cc.approved_amount * ce.cession_rate)) AS recover FROM claim.claim_coverage cc
    JOIN reinsurance.cession ce ON ce.policy_coverage_id = cc.policy_coverage_id WHERE cc.approved_amount > 0 GROUP BY cc.claim_id),
m AS (
    SELECT date_trunc('month', cp.paid_at)::date AS ym, sum(cp.net_amount) AS gross,
           sum(cp.net_amount - CASE WHEN cp.payment_seq = 1 THEN COALESCE(rec.recover, 0) ELSE 0 END) AS net
    FROM claim.claim_payment cp LEFT JOIN rec ON rec.claim_id = cp.claim_id
    WHERE cp.paid_at >= TIMESTAMPTZ '2024-01-01' AND cp.paid_at < TIMESTAMPTZ '2026-09-01' AND cp.payment_status = '01' GROUP BY 1
)
SELECT v.kind AS 구분, count(*) AS 개월수, round(avg(v.amt) / 1e6) AS "월평균(백만)", round(stddev(v.amt) / 1e6) AS "표준편차(백만)",
       round(stddev(v.amt) / avg(v.amt), 3) AS 변동계수, round(max(v.amt) / 1e6) AS "최대월(백만)"
FROM m CROSS JOIN LATERAL (VALUES ('원수', m.gross), ('순보유', m.net)) v(kind, amt) GROUP BY v.kind ORDER BY v.kind DESC;

-- [32-08] 재보험사별 손익과 신용등급
-- 용도: 거래 재보험사 평가. 미수 = 정산 전 분기의 회수예정액
SELECT r.reinsurer_name AS 재보험사, r.credit_rating AS 등급, round(sum(cp.ceded_premium) / 1e6) AS "출재보험료(백만)",
       round(sum(cp.recovered_claim + cp.ri_commission) FILTER (WHERE cp.settlement_status = '03') / 1e6) AS "정산수취(백만)",
       round(sum(cp.recovered_claim + cp.ri_commission) FILTER (WHERE cp.settlement_status <> '03') / 1e6) AS "정산전(백만)",
       round(100 * sum(cp.recovered_claim + cp.ri_commission) / NULLIF(sum(cp.ceded_premium), 0), 1) AS "수취율(%)",
       round((SELECT sum(ce.ceded_sum_assured) FROM reinsurance.cession ce JOIN reinsurance.treaty t2 ON t2.treaty_id = ce.treaty_id
               WHERE t2.reinsurer_id = r.reinsurer_id AND ce.cession_status = '01') / 1e8) AS "유효출재(억)"
FROM reinsurance.cession_premium cp JOIN reinsurance.treaty t ON t.treaty_id = cp.treaty_id
JOIN reinsurance.reinsurer r ON r.reinsurer_id = t.reinsurer_id
WHERE cp.settlement_month >= DATE '2024-01-01' GROUP BY r.reinsurer_id ORDER BY sum(cp.ceded_premium) DESC;

-- [32-09] 신계약의 출재 비율 추이
-- 용도: 고액 계약 판매가 늘고 있는지. 분기별 신계약 사망보장 중 출재 비율
SELECT to_char(date_trunc('quarter', p.contract_date), 'YYYY"년 "Q"분기"') AS 계약분기, count(*) AS 사망담보,
       round(sum(pc.sum_assured) / 1e8) AS "가입금액(억)", count(ce.cession_id) AS 출재건,
       round(100.0 * count(ce.cession_id) / count(*), 1) AS "출재건비율(%)",
       round(100 * COALESCE(sum(ce.ceded_sum_assured), 0) / sum(pc.sum_assured), 1) AS "출재금액비율(%)"
FROM policy.policy p JOIN policy.policy_coverage pc ON pc.policy_id = p.policy_id
JOIN product.coverage c ON c.coverage_id = pc.coverage_id AND c.benefit_type = '01'
LEFT JOIN reinsurance.cession ce ON ce.policy_coverage_id = pc.policy_coverage_id
WHERE p.contract_date >= DATE '2024-01-01' AND p.policy_status <> '07' AND p.channel_type <> '06' GROUP BY date_trunc('quarter', p.contract_date)
ORDER BY date_trunc('quarter', p.contract_date);

-- [32-10] 회계 전표와 재보험 원장 대사
-- 용도: 분기 정산액이 재보험미수금·미지급금 전표와 맞는지. 차이는 0 이어야 한다
SELECT to_char(s.settlement_month, 'YYYY"년 "Q"분기"') AS 분기, s.ceded AS 출재보험료원장, j.ceded AS 출재보험료전표, s.recv AS "수수료·회수원장",
       j.recv AS "수수료·회수전표", (s.ceded - j.ceded) + (s.recv - j.recv) AS 차이
FROM (SELECT settlement_month, sum(ceded_premium) AS ceded, sum(ri_commission + recovered_claim) AS recv FROM reinsurance.cession_premium
    WHERE settlement_month >= DATE '2024-01-01' AND settlement_status = '03' GROUP BY 1) s
JOIN (SELECT date_trunc('quarter', entry_date)::date AS qm, sum(debit_amount) FILTER (WHERE account_code = '5310') AS ceded,
           sum(credit_amount) FILTER (WHERE account_code IN ('4300','4310')) AS recv
        FROM accounting.journal_entry
        WHERE entry_date >= DATE '2024-01-01' AND entry_date <= DATE '2026-06-30' AND account_code IN ('5310','4300','4310')
        GROUP BY 1) j ON j.qm = s.settlement_month ORDER BY s.settlement_month;
