-- ============================================================================
--  lifeins : 생명보험사 업무 테스트용 데모 데이터베이스
--  02. 파티션 관리 함수 및 월별 파티션 생성
--  (자동 생성: lifeins gen ddl — 수정은 crates/lifeins-model 에서)
--  대상: PostgreSQL 16 이상
-- ============================================================================
\set ON_ERROR_STOP on
SET client_min_messages = warning;
SET timezone TO 'Asia/Seoul';



-- ---- 파티션 관리 함수 ----------------------------------------------------------
-- 월별 RANGE 파티션을 [p_from, p_to) 구간에 생성. 이미 존재하면 건너뜀(멱등).
-- p_sub_key 지정 시 각 월 파티션을 HASH 서브파티션(p_sub_modulus개)으로 생성.
CREATE OR REPLACE FUNCTION common.fn_create_monthly_partitions(
    p_schema      text,
    p_table       text,
    p_from        date,
    p_to          date,
    p_sub_key     text    DEFAULT NULL,
    p_sub_modulus integer DEFAULT 4)
RETURNS integer
LANGUAGE plpgsql AS $$
DECLARE
    v_start date := date_trunc('month', p_from)::date;
    v_end   date;
    v_name  text;
    v_cnt   integer := 0;
BEGIN
    WHILE v_start < p_to LOOP
        v_end  := (v_start + interval '1 month')::date;
        v_name := format('%s_y%sm%s', p_table, to_char(v_start, 'YYYY'), to_char(v_start, 'MM'));
        IF to_regclass(format('%I.%I', p_schema, v_name)) IS NULL THEN
            IF p_sub_key IS NULL THEN
                EXECUTE format('CREATE TABLE %I.%I PARTITION OF %I.%I FOR VALUES FROM (%L) TO (%L)',
                               p_schema, v_name, p_schema, p_table, v_start, v_end);
            ELSE
                EXECUTE format('CREATE TABLE %I.%I PARTITION OF %I.%I FOR VALUES FROM (%L) TO (%L) PARTITION BY HASH (%I)',
                               p_schema, v_name, p_schema, p_table, v_start, v_end, p_sub_key);
                FOR i IN 0 .. p_sub_modulus - 1 LOOP
                    EXECUTE format('CREATE TABLE %I.%I PARTITION OF %I.%I FOR VALUES WITH (MODULUS %s, REMAINDER %s)',
                                   p_schema, v_name || '_h' || i, p_schema, v_name, p_sub_modulus, i);
                END LOOP;
            END IF;
            v_cnt := v_cnt + 1;
        END IF;
        v_start := v_end;
    END LOOP;
    RETURN v_cnt;
END $$;
COMMENT ON FUNCTION common.fn_create_monthly_partitions(text, text, date, date, text, integer)
    IS '월별 RANGE 파티션 생성(멱등). p_sub_key 지정 시 HASH 서브파티션 생성';

-- DEFAULT 파티션 생성(없을 때만)
CREATE OR REPLACE FUNCTION common.fn_create_default_partition(p_schema text, p_table text)
RETURNS boolean
LANGUAGE plpgsql AS $$
BEGIN
    IF to_regclass(format('%I.%I', p_schema, p_table || '_default')) IS NULL THEN
        EXECUTE format('CREATE TABLE %I.%I PARTITION OF %I.%I DEFAULT',
                       p_schema, p_table || '_default', p_schema, p_table);
        RETURN true;
    END IF;
    RETURN false;
END $$;

-- 파티션 관리 대상 등록부(향후 파티션 자동 생성/보존기간 관리에 사용)
CREATE TABLE IF NOT EXISTS common.partition_registry (
    schema_name     varchar(63) NOT NULL,
    table_name      varchar(63) NOT NULL,
    partition_key   varchar(63) NOT NULL,
    sub_hash_key    varchar(63),
    sub_hash_modulus integer,
    retention_months integer,
    CONSTRAINT pk_partition_registry PRIMARY KEY (schema_name, table_name)
);
COMMENT ON TABLE common.partition_registry IS '파티션관리등록부 - 월별 파티션 자동 생성/보존기간 관리 대상 테이블';

-- 등록된 모든 파티션 테이블에 대해 (이번 달 ~ p_months_ahead개월 후) 파티션을 미리 생성 (배치용)
CREATE OR REPLACE FUNCTION common.fn_ensure_future_partitions(p_months_ahead integer DEFAULT 3)
RETURNS TABLE (schema_name text, table_name text, created integer)
LANGUAGE plpgsql AS $$
DECLARE
    r record;
BEGIN
    FOR r IN SELECT * FROM common.partition_registry LOOP
        schema_name := r.schema_name;
        table_name  := r.table_name;
        created := common.fn_create_monthly_partitions(
                        r.schema_name, r.table_name,
                        date_trunc('month', current_date)::date,
                        (date_trunc('month', current_date) + make_interval(months => p_months_ahead + 1))::date,
                        r.sub_hash_key, COALESCE(r.sub_hash_modulus, 4));
        RETURN NEXT;
    END LOOP;
END $$;

-- 보존기간이 지난 월별 파티션을 DETACH (아카이브 후 DROP 은 운영자가 수행). 대상 목록 반환
CREATE OR REPLACE FUNCTION common.fn_detach_expired_partitions(p_schema text, p_table text, p_keep_months integer)
RETURNS SETOF text
LANGUAGE plpgsql AS $$
DECLARE
    r record;
    v_cutoff date := (date_trunc('month', current_date) - make_interval(months => p_keep_months))::date;
    v_month date;
BEGIN
    FOR r IN
        SELECT c.relname
          FROM pg_inherits i
          JOIN pg_class c  ON c.oid = i.inhrelid
          JOIN pg_class p  ON p.oid = i.inhparent
          JOIN pg_namespace n ON n.oid = p.relnamespace
         WHERE n.nspname = p_schema AND p.relname = p_table
           AND c.relname ~ ('^' || p_table || '_y[0-9]{4}m[0-9]{2}$')
    LOOP
        v_month := to_date(substring(r.relname from '_y([0-9]{4})m') || substring(r.relname from 'm([0-9]{2})$'), 'YYYYMM');
        IF v_month < v_cutoff THEN
            EXECUTE format('ALTER TABLE %I.%I DETACH PARTITION %I.%I', p_schema, p_table, p_schema, r.relname);
            RETURN NEXT format('%I.%I', p_schema, r.relname);
        END IF;
    END LOOP;
END $$;


-- ---- 파티션 생성 -------------------------------------------------------------
-- customer.customer_change_history (고객정보변경이력) : RANGE(changed_at) 2019-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('customer', 'customer_change_history', DATE '2019-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('customer', 'customer_change_history');
INSERT INTO common.partition_registry VALUES ('customer', 'customer_change_history', 'changed_at', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- policy.policy_status_history (계약상태이력) : RANGE(changed_at) 2019-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('policy', 'policy_status_history', DATE '2019-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('policy', 'policy_status_history');
INSERT INTO common.partition_registry VALUES ('policy', 'policy_status_history', 'changed_at', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- policy.policy_change (계약변경(보전)) : RANGE(requested_at) 2019-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('policy', 'policy_change', DATE '2019-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('policy', 'policy_change');
INSERT INTO common.partition_registry VALUES ('policy', 'policy_change', 'requested_at', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- policy.policy_loan_transaction (약관대출거래이력) : RANGE(txn_at) 2019-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('policy', 'policy_loan_transaction', DATE '2019-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('policy', 'policy_loan_transaction');
INSERT INTO common.partition_registry VALUES ('policy', 'policy_loan_transaction', 'txn_at', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- billing.premium_payment (보험료수납이력) : RANGE(due_date) 2024-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('billing', 'premium_payment', DATE '2024-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('billing', 'premium_payment');
INSERT INTO common.partition_registry VALUES ('billing', 'premium_payment', 'due_date', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- claim.claim_payment (보험금지급이력) : RANGE(paid_at) 2019-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('claim', 'claim_payment', DATE '2019-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('claim', 'claim_payment');
INSERT INTO common.partition_registry VALUES ('claim', 'claim_payment', 'paid_at', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- commission.commission_ledger (수수료원장) : RANGE(settlement_month) 2024-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('commission', 'commission_ledger', DATE '2024-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('commission', 'commission_ledger');
INSERT INTO common.partition_registry VALUES ('commission', 'commission_ledger', 'settlement_month', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- reinsurance.cession_premium (출재보험료정산) : RANGE(settlement_month) 2024-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('reinsurance', 'cession_premium', DATE '2024-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('reinsurance', 'cession_premium');
INSERT INTO common.partition_registry VALUES ('reinsurance', 'cession_premium', 'settlement_month', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- accounting.journal_entry (회계분개) : RANGE(entry_date) 2024-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('accounting', 'journal_entry', DATE '2024-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('accounting', 'journal_entry');
INSERT INTO common.partition_registry VALUES ('accounting', 'journal_entry', 'entry_date', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- accounting.reserve_snapshot (책임준비금스냅샷) : RANGE(snapshot_date) 2025-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('accounting', 'reserve_snapshot', DATE '2025-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('accounting', 'reserve_snapshot');
INSERT INTO common.partition_registry VALUES ('accounting', 'reserve_snapshot', 'snapshot_date', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- service.contact_history (고객상담이력) : RANGE(contact_at) 2024-01-01 ~ 2027-01-01, HASH(customer_id) x4
SELECT common.fn_create_monthly_partitions('service', 'contact_history', DATE '2024-01-01', DATE '2027-01-01', 'customer_id', 4);
SELECT common.fn_create_default_partition('service', 'contact_history');
INSERT INTO common.partition_registry VALUES ('service', 'contact_history', 'contact_at', 'customer_id', 4, NULL) ON CONFLICT DO NOTHING;

-- audit.audit_log (감사로그) : RANGE(logged_at) 2024-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('audit', 'audit_log', DATE '2024-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('audit', 'audit_log');
INSERT INTO common.partition_registry VALUES ('audit', 'audit_log', 'logged_at', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- audit.personal_data_access_log (개인정보접근기록) : RANGE(accessed_at) 2024-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('audit', 'personal_data_access_log', DATE '2024-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('audit', 'personal_data_access_log');
INSERT INTO common.partition_registry VALUES ('audit', 'personal_data_access_log', 'accessed_at', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- digital.login_history (로그인이력) : RANGE(logged_in_at) 2024-01-01 ~ 2027-01-01
SELECT common.fn_create_monthly_partitions('digital', 'login_history', DATE '2024-01-01', DATE '2027-01-01', NULL, 4);
SELECT common.fn_create_default_partition('digital', 'login_history');
INSERT INTO common.partition_registry VALUES ('digital', 'login_history', 'logged_in_at', NULL, NULL, NULL) ON CONFLICT DO NOTHING;

-- 파티션 현황 확인
SELECT n.nspname AS schema_name, p.relname AS table_name, count(*) AS partitions
  FROM pg_inherits i
  JOIN pg_class p ON p.oid = i.inhparent
  JOIN pg_namespace n ON n.oid = p.relnamespace
 WHERE p.relkind = 'p'
 GROUP BY 1, 2 ORDER BY 1, 2;
