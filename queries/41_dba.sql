-- ============================================================================
--  lifeins 운영 샘플 쿼리 : 41. DBA (용량, 파티션, 인덱스, 통계, 세션)
--  조회만 한다. 변경 명령은 '생성' 까지만 하므로 결과를 확인한 뒤 직접 실행한다.
-- ============================================================================

-- [41-01] 스키마별 용량
-- 용도: 어느 업무가 공간을 많이 쓰는지
SELECT n.nspname AS 스키마, count(*) FILTER (WHERE c.relkind IN ('r','p') AND NOT c.relispartition) AS 테이블,
       count(*) FILTER (WHERE c.relispartition AND c.relkind = 'r') AS 파티션,
       pg_size_pretty(sum(pg_table_size(c.oid)) FILTER (WHERE c.relkind IN ('r','m'))) AS 데이터,
       pg_size_pretty(sum(pg_indexes_size(c.oid)) FILTER (WHERE c.relkind IN ('r','m'))) AS 인덱스,
       pg_size_pretty(sum(pg_total_relation_size(c.oid)) FILTER (WHERE c.relkind IN ('r','m'))) AS 합계
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname NOT IN ('pg_catalog','information_schema','pg_toast') AND c.relkind IN ('r','p','m') GROUP BY n.nspname
ORDER BY sum(pg_total_relation_size(c.oid)) FILTER (WHERE c.relkind IN ('r','m')) DESC NULLS LAST;

-- [41-02] 큰 테이블 상위 20 (파티션 합산)
-- 용도: 증설·보관 정책 대상
SELECT root.oid::regclass AS 테이블, count(*) AS 파티션수, sum(GREATEST(leaf.reltuples, 0))::bigint AS 추정행수,
       pg_size_pretty(sum(pg_table_size(leaf.oid))) AS 데이터, pg_size_pretty(sum(pg_indexes_size(leaf.oid))) AS 인덱스
FROM pg_class leaf CROSS JOIN LATERAL (SELECT COALESCE(pg_partition_root(leaf.oid), leaf.oid) AS oid) root
JOIN pg_namespace n ON n.oid = leaf.relnamespace
WHERE leaf.relkind = 'r' AND n.nspname NOT IN ('pg_catalog','information_schema','pg_toast') GROUP BY root.oid
ORDER BY sum(pg_total_relation_size(leaf.oid)) DESC LIMIT 20;

-- [41-03] 월별 파티션 크기
-- 용도: 수납 테이블의 월별 증가 추이
SELECT c.relname AS 파티션, pg_get_expr(c.relpartbound, c.oid) AS 범위,
       (SELECT sum(GREATEST(l.reltuples, 0))::bigint FROM pg_partition_tree(c.oid) t JOIN pg_class l ON l.oid = t.relid WHERE t.isleaf) AS 추정행수,
       (SELECT pg_size_pretty(sum(pg_total_relation_size(t.relid))) FROM pg_partition_tree(c.oid) t WHERE t.isleaf) AS 크기
FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid WHERE i.inhparent = 'billing.premium_payment'::regclass ORDER BY c.relname DESC LIMIT 24;

-- [41-04] 앞으로 쓸 파티션이 준비돼 있는지
-- 용도: 마지막 월 파티션이 오늘로부터 3개월 안쪽이면 common.fn_ensure_future_partitions(3) 을 실행한다
SELECT x.tbl AS 테이블, x.last_end AS 마지막파티션끝,
       CASE WHEN x.last_end < (date_trunc('month', current_date) + interval '3 months')::date THEN '생성 필요' ELSE '충분' END AS 판정
FROM (SELECT i.inhparent::regclass AS tbl, max(substring(pg_get_expr(c.relpartbound, c.oid) FROM 'TO \(''(\d{4}-\d{2}-\d{2})'))::date AS last_end
      FROM common.partition_registry r
      JOIN pg_inherits i ON i.inhparent = (quote_ident(r.schema_name) || '.' || quote_ident(r.table_name))::regclass
      JOIN pg_class c ON c.oid = i.inhrelid
      GROUP BY i.inhparent) x
ORDER BY x.last_end, x.tbl;

-- [41-05] DEFAULT 파티션에 들어간 행
-- 용도: 0 이어야 정상. 행이 있으면 그 달의 파티션을 새로 만들 수 없으므로 먼저 옮겨야 한다
SELECT c.oid::regclass AS 기본파티션, s.n_live_tup AS 추정행수, pg_size_pretty(pg_table_size(c.oid)) AS 크기 FROM pg_class c
JOIN pg_stat_user_tables s ON s.relid = c.oid WHERE c.relname LIKE '%\_default' ORDER BY s.n_live_tup DESC, 1;

-- [41-06] 보관기간이 지난 파티션과 분리 명령
-- 용도: 보관개월을 넘긴 월 파티션 목록. common.partition_registry.retention_months 가 비어 있으면 input 의 기본값(24개월)을 쓴다
--       DEFAULT 파티션이 있는 테이블에는 CONCURRENTLY 를 쓸 수 없다. 실행하는 동안 잠금이 걸리므로 업무 시간을 피해 한 줄씩 실행한다
WITH input AS (SELECT 24 AS default_months)
SELECT x.tbl AS 테이블, x.keep AS 보관개월, x.part AS 대상파티션,
       format('ALTER TABLE %s DETACH PARTITION %I.%I;', x.tbl, x.schema_name, x.part) AS 분리명령
FROM (SELECT i.inhparent::regclass AS tbl, r.schema_name, c.relname AS part, COALESCE(r.retention_months, n.default_months) AS keep,
             substring(pg_get_expr(c.relpartbound, c.oid) FROM 'TO \(''(\d{4}-\d{2}-\d{2})')::date AS part_end
      FROM input n
      CROSS JOIN common.partition_registry r
      JOIN pg_inherits i ON i.inhparent = (quote_ident(r.schema_name) || '.' || quote_ident(r.table_name))::regclass
      JOIN pg_class c ON c.oid = i.inhrelid) x
WHERE x.part_end <= (date_trunc('month', current_date) - make_interval(months => x.keep))::date
ORDER BY x.tbl, x.part
LIMIT 50;

-- [41-07] 쓰이지 않는 인덱스
-- 용도: 통계 초기화 이후 한 번도 스캔되지 않은 인덱스(PK·UNIQUE 제외, 파티션은 상위 인덱스로 합산). 운영에서는 충분한 기간을 두고 판단한다
SELECT COALESCE(pg_partition_root(s.indexrelid), s.indexrelid)::regclass AS 인덱스, COALESCE(pg_partition_root(s.relid), s.relid)::regclass AS 테이블,
       sum(s.idx_scan) AS 스캔횟수, pg_size_pretty(sum(pg_relation_size(s.indexrelid))) AS 크기
FROM pg_stat_user_indexes s JOIN pg_index x ON x.indexrelid = s.indexrelid WHERE NOT x.indisunique GROUP BY 1, 2 HAVING sum(s.idx_scan) = 0
ORDER BY sum(pg_relation_size(s.indexrelid)) DESC LIMIT 20;

-- [41-08] 외래키에 인덱스가 없는 컬럼
-- 용도: 부모 삭제·조인 성능 점검
SELECT con.conrelid::regclass AS 테이블, con.conname AS 외래키, string_agg(a.attname, ', ' ORDER BY k.ord) AS 컬럼,
       con.confrelid::regclass AS 참조테이블, pg_size_pretty(pg_table_size(con.conrelid)) AS 크기
FROM pg_constraint con CROSS JOIN LATERAL unnest(con.conkey) WITH ORDINALITY k(attnum, ord)
JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = k.attnum
WHERE con.contype = 'f' AND con.conparentid = 0
  AND NOT EXISTS (SELECT 1 FROM pg_index x WHERE x.indrelid = con.conrelid AND (x.indkey::int2[])[0:cardinality(con.conkey) - 1] @> con.conkey)
GROUP BY con.oid, con.conrelid, con.conname, con.confrelid ORDER BY pg_table_size(con.conrelid) DESC LIMIT 30;

-- [41-09] 통계 · VACUUM 상태
-- 용도: 오래 분석되지 않았거나 죽은 행이 많은 테이블
SELECT s.relid::regclass AS 테이블, s.n_live_tup AS 행수, s.n_dead_tup AS 죽은행,
       round(100.0 * s.n_dead_tup / NULLIF(s.n_live_tup + s.n_dead_tup, 0), 1) AS "죽은행(%)", s.n_mod_since_analyze AS 분석후변경,
       GREATEST(s.last_vacuum, s.last_autovacuum)::timestamp(0) AS 최근vacuum,
       GREATEST(s.last_analyze, s.last_autoanalyze)::timestamp(0) AS 최근analyze
FROM pg_stat_user_tables s WHERE s.n_live_tup > 10000 ORDER BY 4 DESC NULLS LAST, s.n_mod_since_analyze DESC LIMIT 20;

-- [41-10] 캐시 적중률
-- 용도: shared_buffers 적정성. OLTP 업무는 99% 안팎이 일반적이다
SELECT datname AS 데이터베이스, round(100.0 * blks_hit / NULLIF(blks_hit + blks_read, 0), 2) AS "적중률(%)",
       pg_size_pretty(pg_database_size(datname)) AS 크기, numbackends AS 세션, deadlocks AS 교착, temp_files AS 임시파일,
       pg_size_pretty(temp_bytes) AS 임시용량 FROM pg_stat_database WHERE datname = current_database();

-- [41-11] 파티션 프루닝 확인
-- 용도: 실행 계획에 한 달치 파티션만 나와야 한다. due_date 조건을 빼면 모든 파티션을 읽는다
EXPLAIN (COSTS OFF) SELECT count(*), sum(paid_amount) FROM billing.premium_payment
WHERE due_date >= DATE '2026-08-01' AND due_date < DATE '2026-09-01';

-- [41-12] 오래 걸리는 쿼리와 잠금 대기
-- 용도: 장애 대응. 5초 넘게 실행 중인 세션과 그 세션을 막고 있는 세션
SELECT a.pid AS 세션, a.usename AS 사용자, a.application_name AS 프로그램, a.state AS 상태, date_trunc('second', now() - a.query_start) AS 경과,
       a.wait_event_type AS 대기유형, pg_blocking_pids(a.pid) AS 막는세션, left(a.query, 80) AS 쿼리
FROM pg_stat_activity a WHERE a.datname = current_database() AND a.pid <> pg_backend_pid() AND a.state <> 'idle'
  AND now() - a.query_start > interval '5 seconds' ORDER BY a.query_start;

-- [41-13] 시퀀스 잔여량
-- 용도: int4 키가 한도(21억)에 가까워지는지
SELECT s.schemaname || '.' || s.sequencename AS 시퀀스, s.data_type AS 자료형, s.last_value AS 현재값,
       round(100.0 * s.last_value / s.max_value, 4) AS "사용률(%)" FROM pg_sequences s WHERE s.schemaname NOT IN ('gen') ORDER BY 4 DESC NULLS LAST
LIMIT 15;
