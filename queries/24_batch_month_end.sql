-- ============================================================================
--  lifeins 업무 샘플 트랜잭션 : 24. 월마감 배치 (2026-09-30 기준)
--
--  준비금 스냅샷 → 수수료 지급 → 재보험 정산 확정 → 파티션 준비 → 배치 로그. 순서대로 실행한다.
--  시간을 줄이려고 준비금은 상품 하나, 수수료는 지점 하나로 좁혔다. 전체로 돌리려면 tx 의 product_id, org_id 조건을 뺀다.
--  마지막이 ROLLBACK 이라 데이터는 바뀌지 않는다. 저장하려면 COMMIT 으로 바꾼다.
-- ============================================================================
BEGIN;
CREATE TEMP TABLE tx ON COMMIT DROP AS
SELECT DATE '2026-09-30' AS close_date, DATE '2026-08-31' AS prev_close, DATE '2026-09-01' AS settle_month, 3 AS product_id,
       (SELECT org_id FROM commission.commission_ledger WHERE settlement_month = DATE '2026-09-01' GROUP BY org_id ORDER BY count(*) DESC, org_id
           LIMIT 1) AS org_id;

-- 1) 책임준비금 월말 스냅샷: 납입누계 × 준비금률. 같은 날짜로 다시 돌려도 중복되지 않게 먼저 지운다
DELETE FROM accounting.reserve_snapshot s USING tx t WHERE s.snapshot_date = DATE '2026-09-30' AND s.product_id = t.product_id;
INSERT INTO accounting.reserve_snapshot (snapshot_date, policy_id, product_id, ifrs17_group_id, policy_year, premium_reserve,
        unearned_premium_reserve, claim_reserve, surrender_value, best_estimate_liability, risk_adjustment, contractual_service_margin)
SELECT t.close_date, p.policy_id, p.product_id, p.ifrs17_group_id, y.py, r.reserve, 0, 0,
       round(p.accumulated_premium * COALESCE(f.surrender_rate, 0.5)), round(r.reserve * 0.97), round(r.reserve * 0.04),
       CASE WHEN g.measurement_model = 'PAA'
         OR g.profitability_bucket = '02' THEN 0
             ELSE GREATEST(0, round(p.accumulated_premium * 0.08 * (1 - y.py / GREATEST(p.payment_term, 1)::numeric))) END
FROM tx t
JOIN policy.policy p ON p.product_id = t.product_id AND p.policy_status IN ('01','02') AND p.effective_date <= t.close_date
CROSS JOIN LATERAL (SELECT LEAST(40, extract(year FROM age(t.close_date, p.effective_date))::int + 1) AS py) y
LEFT JOIN product.reserve_factor f ON f.product_version_id = p.product_version_id AND f.insurance_term = p.insurance_term
      AND f.payment_term = p.payment_term AND f.policy_year = y.py
LEFT JOIN accounting.ifrs17_contract_group g ON g.group_id = p.ifrs17_group_id
CROSS JOIN LATERAL (SELECT round(p.accumulated_premium * COALESCE(f.reserve_rate, 0.6)) AS reserve) r;

SELECT s.snapshot_date AS 마감일, count(*) AS 계약수, round(sum(s.premium_reserve) / 1e6) AS "준비금(백만)",
       round(sum(s.contractual_service_margin) / 1e6) AS "CSM(백만)"
FROM tx t JOIN accounting.reserve_snapshot s ON s.product_id = t.product_id AND s.snapshot_date IN (DATE '2026-08-31', DATE '2026-09-30')
GROUP BY s.snapshot_date ORDER BY 1;

-- 2) 수수료 지급: 확정(02) → 지급완료(03), 모집인별 지급 전표. 환수가 더 큰 모집인은 차·대변이 바뀐다
WITH paid AS (
    UPDATE commission.commission_ledger l SET payment_status = '03', paid_at = TIMESTAMPTZ '2026-09-25 10:00:00+09' FROM tx t
     WHERE l.settlement_month = DATE '2026-09-01' AND l.org_id = t.org_id AND l.payment_status = '02'
    RETURNING l.agent_id, l.org_id, l.commission_amount - l.clawback_amount AS gross, l.tax_amount AS tax, l.net_amount AS net
), a AS (SELECT agent_id, org_id, sum(gross) AS gross, sum(tax) AS tax, sum(net) AS net FROM paid GROUP BY agent_id, org_id)
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type,
        source_ref_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT DATE '2026-09-25', 'DEMO-M' || a.agent_id, v.line_no, v.acct, GREATEST(v.amt, 0), GREATEST(-v.amt, 0), 'COMMISSION', 'AGENT_MONTHLY',
       a.agent_id, a.org_id, '2026-09 모집수수료', 'Y', now()
FROM a CROSS JOIN LATERAL (VALUES (1, '5210', a.gross), (2, '2500', -a.tax), (3, '1110', -a.net)) v(line_no, acct, amt) WHERE v.amt <> 0;

SELECT g.account_code AS 계정, g.account_name AS 계정명, sum(j.debit_amount) AS 차변, sum(j.credit_amount) AS 대변
FROM accounting.journal_entry j JOIN accounting.gl_account g USING (account_code)
WHERE j.entry_date = DATE '2026-09-25' AND j.journal_no LIKE 'DEMO-M%' GROUP BY ROLLUP ((g.account_code, g.account_name))
ORDER BY g.account_code NULLS LAST;

-- 3) 재보험 3분기 정산 확정: 산출(01) → 확정(02)
UPDATE reinsurance.cession_premium SET settlement_status = '02' WHERE settlement_month = DATE '2026-07-01' AND settlement_status = '01';
SELECT t.treaty_code AS 특약, sum(cp.ceded_premium) AS 출재보험료, sum(cp.ri_commission) AS 출재수수료, sum(cp.recovered_claim) AS 회수보험금,
       sum(cp.ceded_premium - cp.ri_commission - cp.recovered_claim) AS 순정산액
FROM reinsurance.cession_premium cp JOIN reinsurance.treaty t ON t.treaty_id = cp.treaty_id
WHERE cp.settlement_month = DATE '2026-07-01' AND cp.settlement_status = '02' GROUP BY t.treaty_code ORDER BY t.treaty_code;

-- 4) 앞으로 3개월분 파티션 준비 (이미 있으면 0)
SELECT * FROM common.fn_ensure_future_partitions(3);

-- 5) 배치 로그
INSERT INTO common.batch_job_log (job_name, business_date, started_at, ended_at, job_status, processed_count)
SELECT 'BAT_RESERVE_CALC', t.close_date, now(), clock_timestamp(), '01',
       (SELECT count(*) FROM accounting.reserve_snapshot s WHERE s.snapshot_date = DATE '2026-09-30' AND s.product_id = t.product_id) FROM tx t;
SELECT job_name AS 배치, business_date AS 기준일, common.fn_code_name('JOB_STATUS', job_status) AS 결과, processed_count AS 처리건수,
       ended_at - started_at AS 소요 FROM common.batch_job_log WHERE business_date = DATE '2026-09-30';
ROLLBACK;   -- 저장하려면 COMMIT;

-- 6) 실적 구체화 뷰 갱신: 조회를 막지 않는 CONCURRENTLY. 원장이 바뀌지 않았으면 결과도 그대로다
REFRESH MATERIALIZED VIEW CONCURRENTLY commission.mv_agent_performance_monthly;
SELECT perf_month AS 실적월, count(*) AS 모집인수, sum(new_policy_count) AS 신계약, sum(net_commission) AS 순수수료
FROM commission.mv_agent_performance_monthly WHERE perf_month >= DATE '2026-06-01' GROUP BY perf_month ORDER BY perf_month;
