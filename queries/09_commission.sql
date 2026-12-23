-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 09. 수수료
--  commission_rate.rate 는 월환산보험료 대비 '연간' 지급률(%)이고, 원장(commission_ledger)에는 그 1/12 이 매월 쌓인다.
--  commission_ledger 는 정산월(settlement_month) 월별 파티션이므로 정산월 조건을 넣는다.
-- ============================================================================

-- [09-01] 모집인 월 수수료 명세 (유형별 요약)
-- 용도: 모집인 수수료 명세서 첫 장
-- 실제 업무: SELECT agent_id FROM sales.agent WHERE agent_code = 'AG000123'
WITH input AS (SELECT agent_id FROM commission.commission_ledger WHERE settlement_month = DATE '2026-08-01'
    GROUP BY agent_id ORDER BY count(*) DESC, agent_id LIMIT 1)
SELECT a.agent_code AS 모집인코드, a.agent_name AS 모집인, COALESCE(common.fn_code_name('COMMISSION_TYPE', l.commission_type), '합계') AS 수수료유형,
       count(DISTINCT l.policy_id) AS 계약수,
       sum(l.commission_amount) AS 수수료, sum(l.clawback_amount) AS 환수액, sum(l.tax_amount) AS 원천세, sum(l.net_amount) AS 실지급액
FROM input i
JOIN sales.agent a ON a.agent_id = i.agent_id
JOIN commission.commission_ledger l ON l.agent_id = a.agent_id AND l.settlement_month = DATE '2026-08-01'
GROUP BY a.agent_code, a.agent_name, ROLLUP (l.commission_type)
ORDER BY l.commission_type NULLS LAST;

-- [09-02] 모집인 월 수수료 상세 (계약별)
-- 용도: 명세서 둘째 장. 계약별로 어떤 요율이 적용됐는지
WITH input AS (SELECT agent_id FROM commission.commission_ledger WHERE settlement_month = DATE '2026-08-01'
    GROUP BY agent_id ORDER BY count(*) DESC, agent_id LIMIT 1)
SELECT p.policy_no AS 증권번호, pr.product_name AS 상품, p.contract_date AS 계약일, common.fn_code_name('COMMISSION_TYPE', l.commission_type) AS 유형,
       l.base_premium AS 월환산보험료, l.rate AS "월지급률(%)",
       l.commission_amount AS 수수료, l.clawback_amount AS 환수액, l.net_amount AS 실지급액
FROM input i
JOIN commission.commission_ledger l ON l.agent_id = i.agent_id AND l.settlement_month = DATE '2026-08-01'
JOIN policy.policy p ON p.policy_id = l.policy_id
JOIN product.product pr ON pr.product_id = p.product_id
ORDER BY l.commission_type, l.net_amount DESC
LIMIT 50;

-- [09-03] 계약 한 건의 수수료 지급 경과와 남은 초년도 수수료
-- 용도: 모집인 문의 응대. 이미 지급한 회차와 앞으로 지급할 금액
WITH input AS (SELECT policy_id FROM policy.policy
    WHERE policy_status = '01' AND contract_date BETWEEN DATE '2026-02-01' AND DATE '2026-03-31' AND payment_frequency = '01'
      AND product_id = 1 ORDER BY policy_id LIMIT 1)
SELECT p.policy_no AS 증권번호, p.contract_date AS 계약일, r.rate AS "초년도지급률(연,%)",
       round(p.annualized_premium / 12 * r.rate / 100, -1) AS 초년도총액, x.cnt AS 지급회차, x.amt AS 지급누계,
       round(p.annualized_premium / 12 * r.rate / 100, -1) - x.amt AS 잔여예정액, 12 - x.cnt AS 잔여회차
FROM input i
JOIN policy.policy p USING (policy_id)
JOIN commission.commission_rate r ON r.product_id = p.product_id AND r.channel_type = p.channel_type AND r.commission_type = '01'
  AND r.policy_year = 1
CROSS JOIN LATERAL (SELECT count(*) AS cnt, COALESCE(sum(l.commission_amount), 0) AS amt FROM commission.commission_ledger l
                     WHERE l.policy_id = p.policy_id AND l.commission_type = '01'
                       AND l.settlement_month BETWEEN DATE '2026-02-01' AND DATE '2026-09-01') x;

-- [09-04] 월별 수수료 지급 총괄
-- 용도: 수수료 마감 보고
SELECT to_char(l.settlement_month, 'YYYY-MM') AS 정산월, count(DISTINCT l.agent_id) AS 모집인수,
       round(sum(l.commission_amount) FILTER (WHERE l.commission_type = '01') / 1e6) AS "초년도(백만)",
       round(sum(l.commission_amount) FILTER (WHERE l.commission_type = '02') / 1e6) AS "계속(백만)",
       round(sum(l.commission_amount) FILTER (WHERE l.commission_type = '03') / 1e6) AS "유지율보너스(백만)",
       round(sum(l.clawback_amount) / 1e6) AS "환수(백만)", round(sum(l.tax_amount) / 1e6) AS "원천세(백만)",
       round(sum(l.net_amount) / 1e6) AS "실지급(백만)"
FROM commission.commission_ledger l
WHERE l.settlement_month >= DATE '2025-09-01' AND l.settlement_month <= DATE '2026-09-01'
GROUP BY l.settlement_month ORDER BY l.settlement_month;

-- [09-05] 수수료 환수 내역
-- 용도: 조기 실효·해지에 따른 환수 확인
SELECT to_char(l.settlement_month, 'YYYY-MM') AS 정산월, a.agent_name AS 모집인, common.fn_code_name('CHANNEL_TYPE', a.channel_type) AS 채널,
       p.policy_no AS 증권번호, common.fn_code_name('POLICY_STATUS', p.policy_status) AS 계약상태,
       p.contract_date AS 계약일, COALESCE(p.termination_date, p.lapse_date) AS 종료일, l.base_premium AS 월환산보험료, l.clawback_amount AS 환수액
FROM commission.commission_ledger l
JOIN policy.policy p ON p.policy_id = l.policy_id
JOIN sales.agent a ON a.agent_id = l.agent_id
WHERE l.commission_type = '04' AND l.settlement_month = DATE '2026-08-01'
ORDER BY l.clawback_amount DESC
LIMIT 30;

-- [09-06] 유지 기간별 환수율
-- 용도: 환수 규정 효과 점검. 유지 개월이 짧을수록 지급액 대비 환수 비율이 높아야 한다
WITH c AS (
    SELECT p.policy_id, (extract(year FROM age(COALESCE(p.lapse_date, p.termination_date),
                    p.contract_date)) * 12 + extract(month FROM age(COALESCE(p.lapse_date, p.termination_date),
                    p.contract_date)))::int AS months_in_force
    FROM policy.policy p
    WHERE p.contract_date BETWEEN DATE '2025-01-01' AND DATE '2025-07-31' AND p.policy_status IN ('03','04') AND p.payment_frequency <> '05'
      AND p.reinstatement_count = 0
)
SELECT c.months_in_force AS 유지개월, count(DISTINCT c.policy_id) AS 계약수,
       sum(l.commission_amount) FILTER (WHERE l.commission_type = '01') AS 지급한초년도수수료, sum(l.clawback_amount) AS 환수액,
       round(100 * sum(l.clawback_amount) / NULLIF(sum(l.commission_amount) FILTER (WHERE l.commission_type = '01'), 0), 1) AS "환수율(%)"
FROM c JOIN commission.commission_ledger l ON l.policy_id = c.policy_id AND l.settlement_month BETWEEN DATE '2025-01-01' AND DATE '2026-09-01'
WHERE c.months_in_force <= 13
GROUP BY c.months_in_force ORDER BY c.months_in_force;

-- [09-07] 초년도 모집수수료 한도(1,200%) 점검
-- 용도: 감독규정 준수 확인. 계약 후 12개월 동안의 수수료가 월환산보험료의 12배를 넘지 않아야 한다
SELECT common.fn_code_name('CHANNEL_TYPE', x.channel_type) AS 채널, count(*) AS 점검계약, round(avg(x.ratio), 1) AS "평균(%)",
       round(max(x.ratio), 1) AS "최대(%)", count(*) FILTER (WHERE x.ratio > 1200) AS 한도초과건수
FROM (SELECT p.policy_id, p.channel_type, 100 * sum(l.commission_amount) / NULLIF(p.annualized_premium / 12, 0) AS ratio
        FROM policy.policy p
        JOIN commission.commission_ledger l ON l.policy_id = p.policy_id AND l.settlement_month >= DATE '2025-01-01'
          AND l.settlement_month <= (p.contract_date + interval '12 months')::date
       WHERE p.contract_date BETWEEN DATE '2025-01-01' AND DATE '2025-08-31' AND p.policy_status <> '07'
       GROUP BY p.policy_id, p.channel_type, p.annualized_premium) x
GROUP BY x.channel_type ORDER BY x.channel_type;

-- [09-08] 지점별 수수료와 생산성
-- 용도: 지점 손익 관리
SELECT o.org_name AS 지점, common.fn_code_name('CHANNEL_TYPE', o.channel_type) AS 채널, m.agents AS 활동모집인, m.new_cnt AS 신계약,
       round(m.new_ap / 1e6, 1) AS "신계약연환산(백만)", round(m.net / 1e6, 1) AS "수수료(백만)",
       round(m.net / NULLIF(m.agents, 0) / 1e4) AS "인당수수료(만원)", round(100 * m.net / NULLIF(m.new_ap, 0), 1) AS "신계약대비(%)"
FROM (SELECT org_id, count(*) AS agents, sum(new_policy_count) AS new_cnt, sum(new_annualized_premium) AS new_ap, sum(net_commission) AS net
        FROM commission.mv_agent_performance_monthly WHERE perf_month = DATE '2026-08-01' GROUP BY org_id) m
JOIN sales.organization o ON o.org_id = m.org_id
ORDER BY m.net DESC
LIMIT 30;

-- [09-09] 상품 · 채널별 수수료율표
-- 용도: 적용 요율 확인 (연간 지급률 %)
SELECT pr.product_name AS 상품, common.fn_code_name('COMMISSION_TYPE', r.commission_type) AS 유형, r.policy_year AS 계약연차,
       max(r.rate) FILTER (WHERE r.channel_type = '01') AS "전속FC", max(r.rate) FILTER (WHERE r.channel_type = '02') AS "GA",
       max(r.rate) FILTER (WHERE r.channel_type = '03') AS 방카슈랑스,
       max(r.rate) FILTER (WHERE r.channel_type = '04') AS "TM", max(r.rate) FILTER (WHERE r.channel_type = '05') AS 온라인
FROM commission.commission_rate r JOIN product.product pr ON pr.product_id = r.product_id
WHERE r.commission_type IN ('01','02','03') AND pr.product_id <= 5 AND COALESCE(r.effective_to, DATE '9999-12-31') >= DATE '2026-09-15'
GROUP BY pr.product_id, pr.product_name, r.commission_type, r.policy_year
ORDER BY pr.product_id, r.commission_type, r.policy_year;

-- [09-10] 지급 대기 수수료 (당월 확정분)
-- 용도: 다음 지급일(25일) 지급 파일 규모 확인
SELECT common.fn_code_name('COMMISSION_PAYMENT_STATUS', l.payment_status) AS 상태, common.fn_code_name('CHANNEL_TYPE', a.channel_type) AS 채널,
       count(DISTINCT l.agent_id) AS 모집인수, sum(l.net_amount) AS 지급예정액,
       count(DISTINCT l.agent_id) FILTER (WHERE a.agent_status <> '01') AS 해촉휴직모집인
FROM commission.commission_ledger l JOIN sales.agent a ON a.agent_id = l.agent_id
WHERE l.settlement_month = DATE '2026-09-01' AND l.payment_status IN ('01','02','04')
GROUP BY l.payment_status, a.channel_type ORDER BY l.payment_status, a.channel_type;

-- [09-11] 채널별 보험료 대비 수수료율
-- 용도: 채널 효율 비교
SELECT common.fn_code_name('CHANNEL_TYPE', x.channel_type) AS 채널, round(x.prem / 1e8, 1) AS "수입보험료(억)",
       round(c.comm / 1e8, 1) AS "수수료(억)", round(100 * c.comm / x.prem, 1) AS "수수료율(%)"
FROM (SELECT p.channel_type, sum(pp.paid_amount) AS prem FROM billing.premium_payment pp JOIN policy.policy p ON p.policy_id = pp.policy_id
       WHERE pp.due_date >= DATE '2026-01-01' AND pp.due_date < DATE '2026-09-01' AND pp.payment_status IN ('01','03') GROUP BY p.channel_type) x
JOIN (SELECT p.channel_type, sum(l.commission_amount - l.clawback_amount) AS comm FROM commission.commission_ledger l
    JOIN policy.policy p ON p.policy_id = l.policy_id
       WHERE l.settlement_month >= DATE '2026-01-01' AND l.settlement_month < DATE '2026-09-01' GROUP BY p.channel_type) c USING (channel_type)
ORDER BY x.channel_type;

-- [09-12] 원장 산식 검증
-- 용도: 수수료 = 월환산보험료 × 지급률, 실지급 = 수수료 - 원천세 - 환수 가 맞는지. 결과가 없어야 정상
SELECT l.ledger_id, l.settlement_month, l.base_premium, l.rate, l.commission_amount, l.tax_amount, l.clawback_amount, l.net_amount
FROM commission.commission_ledger l
WHERE l.settlement_month >= DATE '2026-07-01' AND l.settlement_month <= DATE '2026-09-01'
  AND (l.net_amount <> l.commission_amount - l.tax_amount - l.clawback_amount
       OR (l.commission_type <> '04' AND abs(l.commission_amount - l.base_premium * l.rate / 100) > 10));
