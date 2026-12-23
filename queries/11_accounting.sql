-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 11. 회계 · 책임준비금(IFRS17)
--  계정유형: 01 자산, 02 부채, 03 자본, 04 수익, 05 비용.  journal_entry 는 전표일(entry_date) 월별 파티션이다.
-- ============================================================================

-- [11-01] 전표 조회
-- 용도: 전표번호로 분개 확인
WITH input AS (SELECT journal_no FROM accounting.journal_entry
    WHERE entry_date = DATE '2026-08-25' AND source_system = 'COMMISSION' ORDER BY journal_no LIMIT 1)
SELECT j.entry_date AS 전표일, j.journal_no AS 전표번호, j.line_no AS 행, j.account_code AS 계정, a.account_name AS 계정명, j.debit_amount AS 차변,
       j.credit_amount AS 대변, j.description AS 적요, o.org_name AS 부서
FROM input i
JOIN accounting.journal_entry j ON j.journal_no = i.journal_no AND j.entry_date = DATE '2026-08-25'
JOIN accounting.gl_account a ON a.account_code = j.account_code
LEFT JOIN sales.organization o ON o.org_id = j.cost_center_org_id
ORDER BY j.line_no;

-- [11-02] 업무 원장에서 전표 추적 (보험금 지급 → 전표)
-- 용도: 감사 대응. 지급 한 건이 어떤 전표로 반영됐는지
WITH input AS (SELECT payment_id, paid_at FROM claim.claim_payment
    WHERE paid_at >= TIMESTAMPTZ '2026-08-01' AND paid_at < TIMESTAMPTZ '2026-09-01' AND payment_status = '01' ORDER BY amount DESC,
        payment_id LIMIT 1)
SELECT i.payment_id AS 지급번호, j.journal_no AS 전표번호, j.entry_date AS 전표일, a.account_name AS 계정, j.debit_amount AS 차변,
       j.credit_amount AS 대변, j.description AS 적요
FROM input i
JOIN accounting.journal_entry j ON j.source_ref_type = 'CLAIM_PAYMENT' AND j.source_ref_id = i.payment_id AND j.entry_date = i.paid_at::date
JOIN accounting.gl_account a ON a.account_code = j.account_code
ORDER BY j.line_no;

-- [11-03] 일계표
-- 용도: 하루의 계정별 차변·대변 합계
SELECT j.account_code AS 계정, a.account_name AS 계정명, sum(j.debit_amount) AS 차변, sum(j.credit_amount) AS 대변, count(*) AS 분개수
FROM accounting.journal_entry j JOIN accounting.gl_account a ON a.account_code = j.account_code
WHERE j.entry_date = DATE '2026-09-14'
GROUP BY ROLLUP ((j.account_code, a.account_name))
ORDER BY j.account_code NULLS LAST;

-- [11-04] 합계잔액시산표
-- 용도: 월 마감. 차변·대변 합계가 일치해야 한다. 잔액은 2024-01-01 이후 발생액 기준(기초잔액 없음)
SELECT COALESCE(t.account_code, '합계') AS 계정, a.account_name AS 계정명, common.fn_code_name('ACCOUNT_TYPE', a.account_type) AS 구분,
       COALESCE(sum(t.m_dr), 0) AS 당월차변, COALESCE(sum(t.m_cr), 0) AS 당월대변, sum(t.dr) AS 누계차변, sum(t.cr) AS 누계대변,
       GREATEST(0, sum(t.dr - t.cr)) AS 차변잔액, GREATEST(0, sum(t.cr - t.dr)) AS 대변잔액
FROM (SELECT j.account_code, sum(j.debit_amount) AS dr, sum(j.credit_amount) AS cr,
           sum(j.debit_amount) FILTER (WHERE j.entry_date >= DATE '2026-08-01') AS m_dr,
           sum(j.credit_amount) FILTER (WHERE j.entry_date >= DATE '2026-08-01') AS m_cr
        FROM accounting.journal_entry j WHERE j.entry_date >= DATE '2024-01-01' AND j.entry_date <= DATE '2026-08-31' GROUP BY j.account_code) t
JOIN accounting.gl_account a ON a.account_code = t.account_code
GROUP BY GROUPING SETS ((t.account_code, a.account_name, a.account_type), ())
ORDER BY t.account_code NULLS LAST;

-- [11-05] 손익계산서 (전년 동기 비교)
-- 용도: 1~8월 누계 손익. 수익은 대변-차변, 비용은 차변-대변으로 계산하고 계정과목표의 상위 계정으로 묶는다
WITH pl AS (
    SELECT a.account_type, CASE WHEN a.parent_account_code IN ('4000','5000') THEN a.account_code ELSE a.parent_account_code END AS grp,
           CASE WHEN j.entry_date >= DATE '2026-01-01' THEN 'cur' ELSE 'prev' END AS term, sum(j.credit_amount - j.debit_amount) AS net
    FROM accounting.journal_entry j JOIN accounting.gl_account a ON a.account_code = j.account_code AND a.account_type IN ('04','05')
    WHERE (j.entry_date BETWEEN DATE '2025-01-01' AND DATE '2025-08-31') OR (j.entry_date BETWEEN DATE '2026-01-01' AND DATE '2026-08-31')
    GROUP BY 1, 2, 3
)
SELECT CASE WHEN GROUPING(pl.account_type) = 1 THEN '당기손익'
      WHEN GROUPING(g.account_name) = 1 THEN common.fn_code_name('ACCOUNT_TYPE', pl.account_type) || ' 합계' ELSE '  ' || g.account_name END AS 구분,
       round(CASE WHEN pl.account_type = '05' THEN -1 ELSE 1 END * COALESCE(sum(pl.net) FILTER (WHERE pl.term = 'cur'), 0) / 1e6) AS "2026년(백만)",
       round(CASE WHEN pl.account_type = '05' THEN -1 ELSE 1 END * COALESCE(sum(pl.net) FILTER (WHERE pl.term = 'prev'), 0) / 1e6) AS "2025년(백만)"
FROM pl JOIN accounting.gl_account g ON g.account_code = pl.grp
GROUP BY GROUPING SETS ((pl.account_type, g.account_code, g.account_name), (pl.account_type), ())
ORDER BY pl.account_type NULLS LAST, g.account_code NULLS LAST;

-- [11-06] 계정별 원장
-- 용도: 재보험미수금(1410) 계정의 증감과 잔액
SELECT j.entry_date AS 전표일, j.journal_no AS 전표번호, j.description AS 적요, j.debit_amount AS 차변, j.credit_amount AS 대변,
       sum(j.debit_amount - j.credit_amount) OVER (ORDER BY j.entry_date, j.journal_no, j.line_no) AS 잔액
FROM accounting.journal_entry j
WHERE j.account_code = '1410' AND j.entry_date >= DATE '2025-01-01' AND j.entry_date <= DATE '2026-08-31'
ORDER BY j.entry_date, j.journal_no, j.line_no
LIMIT 100;

-- [11-07] IFRS17 계약그룹별 보험계약부채
-- 용도: 결산 공시. BEL + RA + CSM
SELECT g.portfolio_code AS 포트폴리오, g.cohort_year AS 연간코호트, common.fn_code_name('PROFITABILITY_BUCKET', g.profitability_bucket) AS 수익성,
       g.measurement_model AS 측정모형, count(*) AS 계약수,
       round(sum(s.best_estimate_liability) / 1e6) AS "BEL(백만)", round(sum(s.risk_adjustment) / 1e6) AS "RA(백만)",
       round(sum(s.contractual_service_margin) / 1e6) AS "CSM(백만)",
       round(sum(s.best_estimate_liability + s.risk_adjustment + s.contractual_service_margin) / 1e6) AS "합계(백만)"
FROM accounting.reserve_snapshot s JOIN accounting.ifrs17_contract_group g ON g.group_id = s.ifrs17_group_id
WHERE s.snapshot_date = DATE '2026-08-31'
GROUP BY g.portfolio_code, g.cohort_year, g.profitability_bucket, g.measurement_model
ORDER BY g.portfolio_code, g.cohort_year, g.profitability_bucket
LIMIT 60;

-- [11-08] 책임준비금 전월 대비 증감 (상품군별)
-- 용도: 준비금 변동 요인 점검. 신규 = 전월에 없던 계약, 소멸 = 당월에 없는 계약
WITH cur AS (SELECT * FROM accounting.reserve_snapshot WHERE snapshot_date = DATE '2026-08-31'),
    prv AS (SELECT * FROM accounting.reserve_snapshot WHERE snapshot_date = DATE '2026-07-31')
SELECT common.fn_code_name('PRODUCT_CATEGORY', pr.product_category) AS 상품군, round(sum(prv.premium_reserve) / 1e6) AS "전월(백만)",
       round(sum(cur.premium_reserve) FILTER (WHERE prv.policy_id IS NULL) / 1e6) AS "신규(백만)",
       round(-sum(prv.premium_reserve) FILTER (WHERE cur.policy_id IS NULL) / 1e6) AS "소멸(백만)",
       round(sum(cur.premium_reserve - prv.premium_reserve) / 1e6) AS "유지계약증감(백만)", round(sum(cur.premium_reserve) / 1e6) AS "당월(백만)"
FROM cur FULL JOIN prv ON prv.policy_id = cur.policy_id
JOIN product.product pr ON pr.product_id = COALESCE(cur.product_id, prv.product_id)
GROUP BY pr.product_category ORDER BY pr.product_category;

-- [11-09] CSM 잔액 추이 (연간 코호트별)
-- 용도: 미래 이익의 적립·상각 추이
SELECT g.cohort_year AS 연간코호트, round(sum(s.contractual_service_margin) FILTER (WHERE s.snapshot_date = DATE '2026-03-31') / 1e6) AS "2026-03",
       round(sum(s.contractual_service_margin) FILTER (WHERE s.snapshot_date = DATE '2026-05-31') / 1e6) AS "2026-05",
       round(sum(s.contractual_service_margin) FILTER (WHERE s.snapshot_date = DATE '2026-07-31') / 1e6) AS "2026-07",
       round(sum(s.contractual_service_margin) FILTER (WHERE s.snapshot_date = DATE '2026-08-31') / 1e6) AS "2026-08"
FROM accounting.reserve_snapshot s JOIN accounting.ifrs17_contract_group g ON g.group_id = s.ifrs17_group_id
WHERE s.snapshot_date >= DATE '2026-03-01' AND s.snapshot_date <= DATE '2026-08-31'
GROUP BY g.cohort_year ORDER BY g.cohort_year;

-- [11-10] 월말 준비금 보고서 (뷰 이용)
-- 용도: 상품별 준비금·해약환급금·부채 구성
SELECT v.product_name AS 상품, v.measurement_model AS 측정모형, v.policy_count AS 계약수, round(v.premium_reserve / 1e6) AS "보험료적립금(백만)",
       round(v.surrender_value / 1e6) AS "해약환급금(백만)", round(v.bel / 1e6) AS "BEL(백만)", round(v.ra / 1e6) AS "RA(백만)",
       round(v.csm / 1e6) AS "CSM(백만)"
FROM accounting.v_reserve_by_product_month v
WHERE v.snapshot_date = DATE '2026-08-31'
ORDER BY v.premium_reserve DESC;

-- [11-11] 지점별 비용 집계
-- 용도: 비용센터 관리회계
SELECT o.org_name AS 지점, round(sum(j.debit_amount - j.credit_amount) FILTER (WHERE j.account_code = '5210') / 1e6, 1) AS "모집수수료(백만)",
       round(sum(j.debit_amount - j.credit_amount) FILTER (WHERE j.account_code = '5110') / 1e6, 1) AS "발생보험금(백만)",
       round(sum(j.debit_amount - j.credit_amount) FILTER (WHERE j.account_code = '5510') / 1e6, 1) AS "해약환급금(백만)",
       round(sum(j.debit_amount - j.credit_amount) / 1e6, 1) AS "합계(백만)"
FROM accounting.journal_entry j
JOIN sales.organization o ON o.org_id = j.cost_center_org_id
WHERE j.entry_date >= DATE '2026-08-01' AND j.entry_date <= DATE '2026-08-31' AND j.account_code IN ('5210','5110','5510')
GROUP BY o.org_id, o.org_name ORDER BY sum(j.debit_amount - j.credit_amount) DESC
LIMIT 20;

-- [11-12] 전표 차대 불일치 점검
-- 용도: 마감 전 필수 점검. 결과가 없어야 정상
SELECT j.journal_no AS 전표번호, j.entry_date AS 전표일, sum(j.debit_amount) AS 차변, sum(j.credit_amount) AS 대변
FROM accounting.journal_entry j
WHERE j.entry_date >= DATE '2026-08-01' AND j.entry_date <= DATE '2026-09-15'
GROUP BY j.journal_no, j.entry_date HAVING sum(j.debit_amount) <> sum(j.credit_amount);
