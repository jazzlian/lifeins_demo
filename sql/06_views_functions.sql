-- ============================================================================
--  lifeins : 생명보험사 업무 테스트용 데모 데이터베이스
--  06. 업무 뷰 / 구체화 뷰 / 함수 / 트리거 (데이터 적재 후 실행)
--  대상: PostgreSQL 16 이상
-- ============================================================================
\set ON_ERROR_STOP on
SET client_min_messages = warning;
SET timezone TO 'Asia/Seoul';

-- ---------------------------------------------------------------------------
-- 공통코드 명칭 조회 함수 (조회 쿼리에서 코드 → 한글명)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION common.fn_code_name(p_group text, p_code text)
RETURNS text LANGUAGE sql STABLE PARALLEL SAFE AS
$$ SELECT code_name FROM common.code WHERE code_group_id = p_group AND code = p_code $$;
COMMENT ON FUNCTION common.fn_code_name(text, text) IS '공통코드 한글명 조회';

-- ---------------------------------------------------------------------------
-- 영업일 · 업무 파라미터
--   업무 날짜는 서버 날짜(current_date)가 아니라 영업중인 날(common.business_day)을 쓴다.
--   감사로그처럼 실제 시각이 필요한 곳에만 now() 를 쓴다.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION common.fn_business_date()
RETURNS date LANGUAGE sql STABLE AS
$$ SELECT COALESCE((SELECT business_date FROM common.business_day WHERE day_status = '01'), current_date) $$;
COMMENT ON FUNCTION common.fn_business_date() IS '현재 영업일. 영업중인 날이 없으면 서버 날짜';

CREATE OR REPLACE FUNCTION common.fn_business_now()
RETURNS timestamptz LANGUAGE sql STABLE AS
$$ SELECT (common.fn_business_date() + localtime)::timestamptz $$;
COMMENT ON FUNCTION common.fn_business_now() IS '업무 시각 = 현재 영업일 + 지금 시각';

CREATE OR REPLACE FUNCTION common.fn_param(p_code text, p_date date DEFAULT common.fn_business_date())
RETURNS numeric LANGUAGE plpgsql STABLE AS $$
DECLARE v numeric;
BEGIN
    SELECT param_value INTO v FROM common.business_parameter
     WHERE param_code = p_code AND effective_from <= p_date AND (effective_to IS NULL OR effective_to >= p_date) ORDER BY effective_from DESC LIMIT 1;
    IF v IS NULL THEN RAISE EXCEPTION '업무 파라미터가 없습니다: %', p_code; END IF;
    RETURN v;
END $$;
COMMENT ON FUNCTION common.fn_param(text, date) IS '업무 파라미터 값 조회(적용일 기준). 없으면 오류';

-- 변경을 일으킨 사용자. 애플리케이션이 SET LOCAL lifeins.user_id 로 알려 주고, 없으면 DB 접속 계정을 쓴다
CREATE OR REPLACE FUNCTION common.fn_actor()
RETURNS text LANGUAGE sql STABLE AS
$$ SELECT COALESCE(NULLIF(current_setting('lifeins.user_id', true), ''), current_user::text) $$;

-- ---------------------------------------------------------------------------
-- 영업조직 계층 뷰 (재귀 CTE)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW sales.v_org_hierarchy AS
WITH RECURSIVE h AS (
    SELECT org_id, org_code, org_name, org_level, parent_org_id, channel_type, 1 AS depth, org_name::text AS org_path, ARRAY[org_id] AS id_path
      FROM sales.organization WHERE parent_org_id IS NULL
    UNION ALL
    SELECT o.org_id, o.org_code, o.org_name, o.org_level, o.parent_org_id, o.channel_type, h.depth + 1, h.org_path || ' > ' || o.org_name, h.id_path || o.org_id
      FROM sales.organization o JOIN h ON o.parent_org_id = h.org_id
)
SELECT h.*, id_path[2] AS division_org_id, id_path[3] AS region_org_id FROM h;
COMMENT ON VIEW sales.v_org_hierarchy IS '영업조직 계층(본사>사업본부>지역단>지점) 경로 뷰';

-- ---------------------------------------------------------------------------
-- 계약 종합 조회 뷰
-- ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW policy.v_policy_overview AS
SELECT p.policy_id, p.policy_no, p.contract_date, p.effective_date, p.maturity_date,
       p.policy_status, common.fn_code_name('POLICY_STATUS', p.policy_status) AS policy_status_name,
       pr.product_code, pr.product_name, common.fn_code_name('PRODUCT_CATEGORY', pr.product_category) AS product_category_name,
       ph.customer_no AS policyholder_no, ph.customer_name AS policyholder_name,
       ins.customer_no AS insured_no, ins.customer_name AS insured_name, ins.birth_date AS insured_birth_date, ins.gender AS insured_gender,
       p.payment_frequency, common.fn_code_name('PAYMENT_FREQUENCY', p.payment_frequency) AS payment_frequency_name,
       p.premium_amount, p.annualized_premium, p.main_sum_assured, p.paid_installments, p.accumulated_premium, p.cash_value,
       a.agent_code, a.agent_name, o.org_name AS branch_name, common.fn_code_name('CHANNEL_TYPE', p.channel_type) AS channel_name
FROM policy.policy p
JOIN product.product pr ON pr.product_id = p.product_id
JOIN customer.customer ph ON ph.customer_id = p.policyholder_customer_id
JOIN customer.customer ins ON ins.customer_id = p.insured_customer_id
JOIN sales.agent a ON a.agent_id = p.agent_id
JOIN sales.organization o ON o.org_id = p.org_id;
COMMENT ON VIEW policy.v_policy_overview IS '계약 + 상품 + 계약자/피보험자 + 모집인/조직 종합 조회';

-- ---------------------------------------------------------------------------
-- 미납 현황 뷰 (파티션 프루닝 데모: due_date 조건 포함 권장)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW billing.v_policy_arrears AS
SELECT pp.policy_id, p.policy_no, p.policyholder_customer_id, p.policy_status,
       count(*) AS unpaid_installments, sum(pp.premium_amount) AS unpaid_amount,
       min(pp.due_date) AS oldest_due_date, max(pp.arrears_days) AS max_arrears_days
FROM billing.premium_payment pp
JOIN policy.policy p ON p.policy_id = pp.policy_id
WHERE pp.payment_status = '02'
GROUP BY pp.policy_id, p.policy_no, p.policyholder_customer_id, p.policy_status;
COMMENT ON VIEW billing.v_policy_arrears IS '계약별 미납 회차/금액 현황';

-- ---------------------------------------------------------------------------
-- 보험금 청구 종합 뷰
-- ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW claim.v_claim_summary AS
SELECT c.claim_id, c.claim_no, c.receipt_date, c.accident_date,
       c.claim_type, common.fn_code_name('CLAIM_TYPE', c.claim_type) AS claim_type_name,
       c.claim_status, common.fn_code_name('CLAIM_STATUS', c.claim_status) AS claim_status_name,
       c.diagnosis_code, c.hospital_name, c.claimed_amount, c.approved_amount, c.paid_amount, c.decision_date,
       c.decision_date - c.receipt_date AS processing_days,
       p.policy_no, pr.product_name, ins.customer_name AS insured_name, clm.customer_name AS claimant_name,
       u.user_name AS adjuster_name, c.fraud_suspicion_yn
FROM claim.claim c
JOIN policy.policy p ON p.policy_id = c.policy_id
JOIN product.product pr ON pr.product_id = p.product_id
JOIN customer.customer ins ON ins.customer_id = c.insured_customer_id
JOIN customer.customer clm ON clm.customer_id = c.claimant_customer_id
LEFT JOIN common.app_user u ON u.user_id = c.adjuster_user_id;
COMMENT ON VIEW claim.v_claim_summary IS '보험금 청구 + 계약 + 피보험자/청구인 + 담당자 종합 조회';

-- ---------------------------------------------------------------------------
-- 상품·월별 책임준비금 집계 뷰
-- ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW accounting.v_reserve_by_product_month AS
SELECT rs.snapshot_date, pr.product_code, pr.product_name, g.measurement_model,
       count(*) AS policy_count,
       sum(rs.premium_reserve) AS premium_reserve, sum(rs.surrender_value) AS surrender_value,
       sum(rs.best_estimate_liability) AS bel, sum(rs.risk_adjustment) AS ra, sum(rs.contractual_service_margin) AS csm
FROM accounting.reserve_snapshot rs
JOIN product.product pr ON pr.product_id = rs.product_id
LEFT JOIN accounting.ifrs17_contract_group g ON g.group_id = rs.ifrs17_group_id
GROUP BY rs.snapshot_date, pr.product_code, pr.product_name, g.measurement_model;
COMMENT ON VIEW accounting.v_reserve_by_product_month IS '월말 상품별 책임준비금/IFRS17 부채 구성 집계';

-- ---------------------------------------------------------------------------
-- 모집인 월별 실적 구체화 뷰 (REFRESH MATERIALIZED VIEW CONCURRENTLY 가능)
-- ---------------------------------------------------------------------------
DROP MATERIALIZED VIEW IF EXISTS commission.mv_agent_performance_monthly;
CREATE MATERIALIZED VIEW commission.mv_agent_performance_monthly AS
WITH nb AS (
    SELECT agent_id, date_trunc('month', contract_date)::date AS perf_month,
           count(*) AS new_policy_count, sum(annualized_premium) AS new_annualized_premium
    FROM policy.policy
    GROUP BY 1, 2
),
cm AS (
    SELECT agent_id, settlement_month AS perf_month,
           sum(commission_amount) AS commission_amount, sum(clawback_amount) AS clawback_amount, sum(net_amount) AS net_commission
    FROM commission.commission_ledger
    GROUP BY 1, 2
)
SELECT a.agent_id, a.agent_code, a.agent_name, a.org_id, a.channel_type,
       COALESCE(nb.perf_month, cm.perf_month) AS perf_month,
       COALESCE(nb.new_policy_count, 0) AS new_policy_count,
       COALESCE(nb.new_annualized_premium, 0) AS new_annualized_premium,
       COALESCE(cm.commission_amount, 0) AS commission_amount,
       COALESCE(cm.clawback_amount, 0) AS clawback_amount,
       COALESCE(cm.net_commission, 0) AS net_commission
FROM sales.agent a
JOIN (SELECT agent_id, perf_month FROM nb UNION SELECT agent_id, perf_month FROM cm) k ON k.agent_id = a.agent_id
LEFT JOIN nb ON nb.agent_id = k.agent_id AND nb.perf_month = k.perf_month
LEFT JOIN cm ON cm.agent_id = k.agent_id AND cm.perf_month = k.perf_month
WITH DATA;
CREATE UNIQUE INDEX ux_mv_agent_perf ON commission.mv_agent_performance_monthly (agent_id, perf_month);
CREATE INDEX ix_mv_agent_perf_month ON commission.mv_agent_performance_monthly (perf_month);
COMMENT ON MATERIALIZED VIEW commission.mv_agent_performance_monthly IS '모집인 월별 신계약 건수/연환산보험료/수수료 실적';

-- ---------------------------------------------------------------------------
-- 해약환급금 추정 함수 (준비금계수 기반 단순 산식)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION policy.fn_estimate_surrender_value(p_policy_id bigint, p_as_of date DEFAULT common.fn_business_date())
RETURNS numeric LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_policy      policy.policy%ROWTYPE;
    v_policy_year integer;
    v_rate        numeric;
BEGIN
    SELECT * INTO v_policy FROM policy.policy WHERE policy_id = p_policy_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION '계약을 찾을 수 없습니다: %', p_policy_id;
    END IF;
    IF v_policy.policy_status NOT IN ('01','02','03') THEN
        RETURN 0;   -- 끝난 계약에는 환급금이 남지 않는다
    END IF;
    v_policy_year := LEAST(40, GREATEST(1, extract(year FROM age(p_as_of, v_policy.effective_date))::int + 1));
    SELECT surrender_rate INTO v_rate
      FROM product.reserve_factor
     WHERE product_version_id = v_policy.product_version_id AND insurance_term = v_policy.insurance_term
       AND payment_term = v_policy.payment_term AND policy_year = v_policy_year;
    RETURN round(v_policy.accumulated_premium * COALESCE(v_rate, 0));
END $$;
COMMENT ON FUNCTION policy.fn_estimate_surrender_value(bigint, date) IS '계약의 해약환급금 추정(납입보험료 누계 × 해약환급률)';

-- ---------------------------------------------------------------------------
-- 계약 미납 요약 함수 (복합 반환)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION billing.fn_policy_unpaid_summary(p_policy_id bigint)
RETURNS TABLE (unpaid_installments bigint, unpaid_amount numeric, oldest_due_date date, next_due_date date)
LANGUAGE sql STABLE AS $$
    SELECT count(*) FILTER (WHERE payment_status = '02'),
           COALESCE(sum(premium_amount) FILTER (WHERE payment_status = '02'), 0),
           min(due_date) FILTER (WHERE payment_status = '02'),
           (SELECT (max(due_date) + make_interval(months => CASE p.payment_frequency WHEN '01' THEN 1 WHEN '02' THEN 3 WHEN '03' THEN 6 ELSE 12 END))::date
              FROM billing.premium_payment x JOIN policy.policy p ON p.policy_id = x.policy_id WHERE x.policy_id = p_policy_id GROUP BY p.payment_frequency)
      FROM billing.premium_payment
     WHERE policy_id = p_policy_id
$$;
COMMENT ON FUNCTION billing.fn_policy_unpaid_summary(bigint) IS '계약의 미납 회차/금액/최초 미납일/다음 납입기일';

-- ---------------------------------------------------------------------------
-- 계약 상태 변경 트리거: policy_status 변경 시 상태이력 자동 기록(사유는 SET LOCAL lifeins.reason 으로 전달)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION policy.trg_fn_policy_status_history()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.policy_status IS DISTINCT FROM OLD.policy_status THEN
        INSERT INTO policy.policy_status_history (policy_id, changed_at, old_status, new_status, reason_code, reason_detail, changed_by)
        VALUES (NEW.policy_id, common.fn_business_now(), OLD.policy_status, NEW.policy_status, NEW.termination_reason_code,
                COALESCE(NULLIF(current_setting('lifeins.reason', true), ''), '계약상태 변경'), left(common.fn_actor(), 30));
        NEW.status_changed_date := common.fn_business_date();
        NEW.updated_at := now();
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_policy_status_history ON policy.policy;
CREATE TRIGGER trg_policy_status_history
    BEFORE UPDATE OF policy_status ON policy.policy
    FOR EACH ROW EXECUTE FUNCTION policy.trg_fn_policy_status_history();
COMMENT ON TRIGGER trg_policy_status_history ON policy.policy IS '계약상태 변경 시 policy_status_history 자동 기록';

-- ---------------------------------------------------------------------------
-- 감사로그 기록 트리거 예시: 고객 정보 수정 시 변경이력 + 감사로그
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION customer.trg_fn_customer_audit()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO audit.audit_log (logged_at, user_id, action_type, target_schema, target_table, target_key, customer_id, app_name, before_data, after_data)
    VALUES (now(), left(common.fn_actor(), 30), TG_OP, TG_TABLE_SCHEMA, TG_TABLE_NAME, NEW.customer_id::text, NEW.customer_id, current_setting('application_name', true),
            to_jsonb(OLD) - 'resident_no_hash', to_jsonb(NEW) - 'resident_no_hash');
    IF NEW.customer_name IS DISTINCT FROM OLD.customer_name THEN
        INSERT INTO customer.customer_change_history (customer_id, changed_at, change_type, column_name, old_value, new_value, change_channel, changed_by)
        VALUES (NEW.customer_id, common.fn_business_now(), '01', 'customer_name', OLD.customer_name, NEW.customer_name, '04', left(common.fn_actor(), 30));
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_customer_audit ON customer.customer;
CREATE TRIGGER trg_customer_audit
    AFTER UPDATE ON customer.customer
    FOR EACH ROW EXECUTE FUNCTION customer.trg_fn_customer_audit();

-- ---------------------------------------------------------------------------
-- 온라인 청약 퍼널 뷰: 보험료 계산 → 청약서 작성 → 제출 → 계약 (월별)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE VIEW digital.v_funnel_monthly AS
WITH q AS (
    SELECT date_trunc('month', quoted_at)::date AS month, count(*) AS quotes FROM digital.premium_quote GROUP BY 1
),
d AS (
    SELECT date_trunc('month', started_at)::date AS month, count(*) AS drafts,
           count(*) FILTER (WHERE current_step >= 2) AS passed_applicant, count(*) FILTER (WHERE current_step >= 3) AS passed_disclosure,
           count(*) FILTER (WHERE draft_status = '02') AS submitted, count(*) FILTER (WHERE current_step = 6) AS contracted
      FROM digital.application_draft GROUP BY 1
)
SELECT COALESCE(q.month, d.month) AS month, COALESCE(q.quotes, 0) AS quotes, COALESCE(d.drafts, 0) AS drafts, COALESCE(d.passed_applicant, 0) AS passed_applicant,
       COALESCE(d.passed_disclosure, 0) AS passed_disclosure, COALESCE(d.submitted, 0) AS submitted, COALESCE(d.contracted, 0) AS contracted
  FROM q FULL JOIN d ON d.month = q.month;
COMMENT ON VIEW digital.v_funnel_monthly IS '온라인 청약 퍼널(월별 설계 · 작성 · 제출 · 계약 건수)';

\echo '06_views_functions 완료'
