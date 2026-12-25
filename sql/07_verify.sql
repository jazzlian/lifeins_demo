-- ============================================================================
--  lifeins : 생명보험사 업무 테스트용 데모 데이터베이스
--  07. 검증 리포트 (행수 / 용량 / 파티션 / 정합성 / 샘플 업무 쿼리)
-- ============================================================================
\set ON_ERROR_STOP on
SET client_min_messages = warning;
SET timezone TO 'Asia/Seoul';
\pset footer off

\echo ''
\echo '=== 1. 데이터베이스 전체 용량 ==='
SELECT current_database() AS database, pg_size_pretty(pg_database_size(current_database())) AS total_size;

\echo ''
\echo '=== 2. 스키마별 용량 ==='
SELECT n.nspname AS schema_name,
       count(*) FILTER (WHERE c.relkind IN ('r','p') AND NOT EXISTS (SELECT 1 FROM pg_inherits i WHERE i.inhrelid = c.oid)) AS tables,
       count(*) FILTER (WHERE c.relkind = 'r' AND EXISTS (SELECT 1 FROM pg_inherits i WHERE i.inhrelid = c.oid)) AS partitions,
       pg_size_pretty(sum(pg_total_relation_size(c.oid)) FILTER (WHERE c.relkind IN ('r','m'))) AS total_size
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind IN ('r','p','m')
  AND n.nspname IN ('common','customer','product','sales','underwriting','policy','billing','claim','commission','reinsurance','accounting','service','audit','digital')
GROUP BY n.nspname ORDER BY sum(pg_total_relation_size(c.oid)) FILTER (WHERE c.relkind IN ('r','m')) DESC NULLS LAST;

\echo ''
\echo '=== 3. 테이블별 행수(통계 추정) / 용량 (파티션 합산) ==='
WITH leaf AS (
    -- 최상위 테이블 → 리프 파티션 매핑 (2단계 파티션 포함)
    SELECT c.oid AS root_oid, c.oid AS leaf_oid FROM pg_class c WHERE c.relkind = 'r' AND NOT EXISTS (SELECT 1 FROM pg_inherits i WHERE i.inhrelid = c.oid)
    UNION ALL
    SELECT p.oid, l.oid FROM pg_class p JOIN pg_inherits i1 ON i1.inhparent = p.oid JOIN pg_class l ON l.oid = i1.inhrelid WHERE p.relkind = 'p' AND l.relkind = 'r'
    UNION ALL
    SELECT p.oid, l2.oid FROM pg_class p JOIN pg_inherits i1 ON i1.inhparent = p.oid JOIN pg_inherits i2 ON i2.inhparent = i1.inhrelid JOIN pg_class l2 ON l2.oid = i2.inhrelid WHERE p.relkind = 'p' AND l2.relkind = 'r'
)
SELECT n.nspname || '.' || c.relname AS table_name,
       CASE WHEN c.relkind = 'p' THEN 'partitioned' ELSE 'table' END AS kind,
       to_char(sum(GREATEST(l.reltuples, 0)), 'FM999,999,999,999') AS est_rows,
       pg_size_pretty(sum(pg_relation_size(l.oid))) AS heap_size,
       pg_size_pretty(sum(pg_total_relation_size(l.oid)) - sum(pg_relation_size(l.oid))) AS index_toast_size,
       pg_size_pretty(sum(pg_total_relation_size(l.oid))) AS total_size
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
JOIN leaf ON leaf.root_oid = c.oid
JOIN pg_class l ON l.oid = leaf.leaf_oid
WHERE c.relkind IN ('r','p')
  AND n.nspname IN ('common','customer','product','sales','underwriting','policy','billing','claim','commission','reinsurance','accounting','service','audit','digital')
  AND NOT EXISTS (SELECT 1 FROM pg_inherits i WHERE i.inhrelid = c.oid)
GROUP BY n.nspname, c.relname, c.relkind
ORDER BY sum(pg_total_relation_size(l.oid)) DESC;

\echo ''
\echo '=== 4. 파티션 테이블 현황 ==='
SELECT n.nspname || '.' || p.relname AS partitioned_table,
       pg_get_partkeydef(p.oid) AS partition_key,
       count(*) FILTER (WHERE c.relkind = 'r') AS leaf_partitions,
       count(*) FILTER (WHERE c.relkind = 'p') AS sub_partitioned,
       min(c.relname) FILTER (WHERE c.relname ~ '_y[0-9]{4}m[0-9]{2}$') AS first_partition,
       max(c.relname) FILTER (WHERE c.relname ~ '_y[0-9]{4}m[0-9]{2}$') AS last_partition
FROM pg_class p
JOIN pg_namespace n ON n.oid = p.relnamespace
JOIN pg_inherits i ON i.inhparent = p.oid
JOIN pg_class c ON c.oid = i.inhrelid
WHERE p.relkind = 'p' AND NOT EXISTS (SELECT 1 FROM pg_inherits x WHERE x.inhrelid = p.oid)
GROUP BY 1, 2 ORDER BY 1;

\echo ''
\echo '=== 5. 핵심 테이블 정확한 행수 ==='
SELECT 'customer.customer' AS table_name, count(*) AS rows FROM customer.customer
UNION ALL SELECT 'underwriting.application', count(*) FROM underwriting.application
UNION ALL SELECT 'policy.policy', count(*) FROM policy.policy
UNION ALL SELECT 'policy.policy_coverage', count(*) FROM policy.policy_coverage
UNION ALL SELECT 'billing.premium_payment', count(*) FROM billing.premium_payment
UNION ALL SELECT 'claim.claim', count(*) FROM claim.claim
UNION ALL SELECT 'commission.commission_ledger', count(*) FROM commission.commission_ledger
UNION ALL SELECT 'accounting.reserve_snapshot', count(*) FROM accounting.reserve_snapshot
UNION ALL SELECT 'service.contact_history', count(*) FROM service.contact_history
UNION ALL SELECT 'audit.audit_log', count(*) FROM audit.audit_log
UNION ALL SELECT 'digital.online_account', count(*) FROM digital.online_account
UNION ALL SELECT 'digital.premium_quote', count(*) FROM digital.premium_quote
UNION ALL SELECT 'digital.application_draft', count(*) FROM digital.application_draft;

\echo ''
\echo '=== 6. 업무 분포 ==='
SELECT common.fn_code_name('POLICY_STATUS', policy_status) AS policy_status, count(*) AS policies,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS pct,
       round(sum(annualized_premium) / 1e8, 1) AS "annualized_premium(억원)"
FROM policy.policy GROUP BY policy_status ORDER BY policy_status;

SELECT common.fn_code_name('PRODUCT_CATEGORY', pr.product_category) AS category, count(*) AS policies,
       round(avg(p.premium_amount)) AS avg_premium_per_installment
FROM policy.policy p JOIN product.product pr ON pr.product_id = p.product_id
GROUP BY pr.product_category ORDER BY count(*) DESC;

-- 온라인 채널이 신계약에서 차지하는 비중
SELECT extract(year FROM contract_date)::int AS contract_year, count(*) AS policies, count(*) FILTER (WHERE channel_type = '05') AS online,
       round(100.0 * count(*) FILTER (WHERE channel_type = '05') / count(*), 1) AS online_pct
FROM policy.policy GROUP BY 1 ORDER BY 1;

SELECT common.fn_code_name('CLAIM_TYPE', claim_type) AS claim_type, count(*) AS claims,
       count(*) FILTER (WHERE claim_status = '05') AS paid, count(*) FILTER (WHERE claim_status = '06') AS declined,
       round(avg(paid_amount) FILTER (WHERE claim_status IN ('05','07'))) AS avg_paid
FROM claim.claim GROUP BY claim_type ORDER BY count(*) DESC;

\echo ''
\echo '=== 7. 논리 참조 정합성 (파티션 테이블은 FK 없이 논리 참조) — 모두 0 이어야 함 ==='
SELECT 'premium_payment→policy' AS check_name, count(*) AS orphans FROM billing.premium_payment pp WHERE NOT EXISTS (SELECT 1 FROM policy.policy p WHERE p.policy_id = pp.policy_id)
UNION ALL SELECT 'policy_status_history→policy', count(*) FROM policy.policy_status_history h WHERE NOT EXISTS (SELECT 1 FROM policy.policy p WHERE p.policy_id = h.policy_id)
UNION ALL SELECT 'claim_payment→claim', count(*) FROM claim.claim_payment cp WHERE NOT EXISTS (SELECT 1 FROM claim.claim c WHERE c.claim_id = cp.claim_id)
UNION ALL SELECT 'commission_ledger→agent', count(*) FROM commission.commission_ledger l WHERE NOT EXISTS (SELECT 1 FROM sales.agent a WHERE a.agent_id = l.agent_id)
UNION ALL SELECT 'reserve_snapshot→policy', count(*) FROM accounting.reserve_snapshot r WHERE NOT EXISTS (SELECT 1 FROM policy.policy p WHERE p.policy_id = r.policy_id)
UNION ALL SELECT 'contact_history→customer', count(*) FROM service.contact_history h WHERE NOT EXISTS (SELECT 1 FROM customer.customer c WHERE c.customer_id = h.customer_id)
UNION ALL SELECT 'journal_entry→gl_account', count(*) FROM accounting.journal_entry j WHERE NOT EXISTS (SELECT 1 FROM accounting.gl_account g WHERE g.account_code = j.account_code)
UNION ALL SELECT 'journal 차대변 불일치(전표)', count(*) FROM (SELECT journal_no, entry_date FROM accounting.journal_entry GROUP BY 1, 2 HAVING sum(debit_amount) <> sum(credit_amount)) x
UNION ALL SELECT 'login_history→online_account', count(*) FROM digital.login_history h WHERE NOT EXISTS (SELECT 1 FROM digital.online_account a WHERE a.account_id = h.account_id)
UNION ALL SELECT 'default 파티션 유입(premium_payment)', count(*) FROM billing.premium_payment_default;

\echo ''
\echo '=== 8. 샘플 업무 쿼리 (파티션 프루닝) ==='
\timing on
-- 최근 3개월 월별 수납 실적 (due_date 조건으로 3개 파티션만 스캔)
SELECT to_char(due_date, 'YYYY-MM') AS due_month, count(*) AS installments,
       count(*) FILTER (WHERE payment_status = '01') AS paid, count(*) FILTER (WHERE payment_status = '02') AS unpaid,
       round(sum(paid_amount) / 1e8, 1) AS "collected(억원)"
FROM billing.premium_payment
WHERE due_date >= date_trunc('month', DATE '2026-09-15') - interval '2 months' AND due_date < DATE '2026-10-01'
GROUP BY 1 ORDER BY 1;

-- 지점별 2026년 신계약 실적 TOP 10
SELECT o.org_name, count(*) AS new_policies, round(sum(p.annualized_premium) / 1e8, 1) AS "ape(억원)"
FROM policy.policy p JOIN sales.organization o ON o.org_id = p.org_id
WHERE p.contract_date >= DATE '2026-01-01'
GROUP BY o.org_name ORDER BY sum(p.annualized_premium) DESC LIMIT 10;

-- 상담이력: 특정 고객의 최근 상담 (RANGE + HASH 서브파티션 프루닝)
EXPLAIN (COSTS OFF)
SELECT contact_at, channel_code, contact_category, contact_summary
FROM service.contact_history
WHERE customer_id = 100001 AND contact_at >= TIMESTAMPTZ '2026-07-01'
ORDER BY contact_at DESC LIMIT 5;
\timing off

\echo ''
\echo '=== 검증 완료 ==='
