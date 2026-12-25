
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
