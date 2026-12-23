-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 13. 감사 · 개인정보 접근기록
--  audit.audit_log(logged_at), audit.personal_data_access_log(accessed_at) 모두 월별 파티션이므로 기간 조건을 넣는다.
-- ============================================================================

-- [13-01] 특정 고객의 정보를 조회한 직원
-- 용도: 정보주체의 열람 요구, 유출 의심 신고 대응
WITH input AS (SELECT customer_id FROM audit.personal_data_access_log WHERE accessed_at >= TIMESTAMPTZ '2026-06-01'
    GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 1)
SELECT l.accessed_at AS 접근일시, u.user_name AS 직원, u.dept_name AS 부서, common.fn_code_name('USER_ROLE', u.role_code) AS 역할,
       common.fn_code_name('PDA_ACCESS_TYPE', l.access_type) AS 행위, common.fn_code_name('PDA_PURPOSE', l.purpose_code) AS 목적, l.menu_code AS 화면,
       l.client_ip AS "IP"
FROM input i
JOIN audit.personal_data_access_log l ON l.customer_id = i.customer_id
JOIN common.app_user u ON u.user_id = l.user_id
WHERE l.accessed_at >= TIMESTAMPTZ '2025-09-15'
ORDER BY l.accessed_at DESC;

-- [13-02] 대량 다운로드
-- 용도: 한 번에 300명 이상 내려받은 기록 점검
SELECT l.accessed_at AS 접근일시, u.user_name AS 직원, u.dept_name AS 부서, common.fn_code_name('PDA_PURPOSE', l.purpose_code) AS 목적,
       l.menu_code AS 화면, l.record_count AS 건수, l.client_ip AS "IP"
FROM audit.personal_data_access_log l JOIN common.app_user u ON u.user_id = l.user_id
WHERE l.access_type = '02' AND l.record_count >= 300 AND l.accessed_at >= TIMESTAMPTZ '2026-08-01'
ORDER BY l.record_count DESC, l.accessed_at DESC
LIMIT 50;

-- [13-03] 주말 접근 기록
-- 용도: 휴일 근무 승인 여부 확인 대상
SELECT u.user_name AS 직원, u.dept_name AS 부서, common.fn_code_name('USER_ROLE', u.role_code) AS 역할, count(*) AS 주말접근건수,
       count(*) FILTER (WHERE l.access_type IN ('02','03')) AS 다운로드출력, count(DISTINCT l.accessed_at::date) AS 접근일수,
       max(l.accessed_at) AS 최근접근
FROM audit.personal_data_access_log l JOIN common.app_user u ON u.user_id = l.user_id
WHERE l.accessed_at >= TIMESTAMPTZ '2026-07-01' AND extract(isodow FROM l.accessed_at) >= 6
GROUP BY u.user_id, u.user_name, u.dept_name, u.role_code
ORDER BY 다운로드출력 DESC, 주말접근건수 DESC
LIMIT 30;

-- [13-04] 업무와 맞지 않는 목적의 접근
-- 용도: 회계·계리 담당자가 마케팅 목적으로 고객정보를 조회한 기록 등 권한 재검토 대상
SELECT common.fn_code_name('USER_ROLE', u.role_code) AS 역할, common.fn_code_name('PDA_PURPOSE', l.purpose_code) AS 접근목적, count(*) AS 접근건수,
       count(DISTINCT l.user_id) AS 직원수, count(DISTINCT l.customer_id) AS 고객수
FROM audit.personal_data_access_log l JOIN common.app_user u ON u.user_id = l.user_id
WHERE l.accessed_at >= TIMESTAMPTZ '2026-06-01' AND u.role_code IN ('ACCOUNTANT','ACTUARY','ADMIN') AND l.purpose_code = '04'
GROUP BY u.role_code, l.purpose_code ORDER BY 접근건수 DESC;

-- [13-05] 퇴직 · 휴직 계정의 활동
-- 용도: 계정 회수 누락 점검
SELECT u.user_id AS 계정, u.user_name AS 직원, common.fn_code_name('USER_STATUS', u.user_status) AS 계정상태, count(*) AS 최근3개월활동,
       max(a.logged_at) AS 최근활동, string_agg(DISTINCT common.fn_code_name('AUDIT_ACTION', a.action_type), ', ') AS 행위
FROM audit.audit_log a JOIN common.app_user u ON u.user_id = a.user_id
WHERE a.logged_at >= TIMESTAMPTZ '2026-06-15' AND u.user_status <> '01'
GROUP BY u.user_id, u.user_name, u.user_status ORDER BY 최근3개월활동 DESC
LIMIT 30;

-- [13-06] 실패한 요청
-- 용도: 권한 오류·반복 실패 탐지 (result_code 00 = 정상)
SELECT u.user_name AS 직원, common.fn_code_name('USER_ROLE', u.role_code) AS 역할, a.result_code AS 결과코드,
       a.target_schema || '.' || a.target_table AS 대상, common.fn_code_name('AUDIT_ACTION', a.action_type) AS 행위, count(*) AS 실패건수,
       max(a.logged_at) AS 최근발생
FROM audit.audit_log a JOIN common.app_user u ON u.user_id = a.user_id
WHERE a.logged_at >= TIMESTAMPTZ '2026-06-15' AND a.result_code <> '00'
GROUP BY u.user_id, u.user_name, u.role_code, a.result_code, a.target_schema, a.target_table, a.action_type
ORDER BY 실패건수 DESC, 최근발생 DESC
LIMIT 30;

-- [13-07] 데이터 변경 전후 비교 (JSONB)
-- 용도: 누가 어떤 항목을 어떻게 바꿨는지
SELECT a.logged_at AS 변경일시, a.user_id AS 계정, a.target_schema || '.' || a.target_table AS 대상, a.target_key AS 키, k.key AS 항목,
       a.before_data ->> k.key AS 변경전, a.after_data ->> k.key AS 변경후
FROM audit.audit_log a
CROSS JOIN LATERAL jsonb_object_keys(a.before_data || a.after_data) AS k(key)
WHERE a.action_type = 'UPDATE' AND a.logged_at >= TIMESTAMPTZ '2026-09-10' AND a.before_data -> k.key IS DISTINCT FROM a.after_data -> k.key
ORDER BY a.logged_at DESC
LIMIT 30;

-- [13-08] 다운로드(EXPORT) 이력
-- 용도: 테이블별 반출 건수와 사용자
SELECT a.target_schema || '.' || a.target_table AS 대상, count(*) AS 반출건수, count(DISTINCT a.user_id) AS 사용자수,
       count(DISTINCT a.client_ip) AS "IP수", max(a.logged_at) AS 최근반출
FROM audit.audit_log a
WHERE a.action_type = 'EXPORT' AND a.logged_at >= TIMESTAMPTZ '2026-06-01'
GROUP BY a.target_schema, a.target_table ORDER BY 반출건수 DESC;

-- [13-09] 평소보다 접근이 급증한 직원
-- 용도: 이상행위 탐지. 직원별 하루 접근 건수가 자기 평균 + 3 × 표준편차를 넘는 날
WITH d AS (SELECT l.user_id, l.accessed_at::date AS dt, sum(l.record_count) AS cnt FROM audit.personal_data_access_log l
    WHERE l.accessed_at >= TIMESTAMPTZ '2026-06-01' GROUP BY 1, 2),
s AS (SELECT d.*, avg(cnt) OVER (PARTITION BY user_id) AS av, stddev(cnt) OVER (PARTITION BY user_id) AS sd,
           count(*) OVER (PARTITION BY user_id) AS days FROM d)
SELECT s.dt AS 일자, u.user_name AS 직원, u.dept_name AS 부서, s.cnt AS 접근고객수, round(s.av, 1) AS 평소평균,
       round((s.cnt - s.av) / NULLIF(s.sd, 0), 1) AS "표준편차배수"
FROM s JOIN common.app_user u ON u.user_id = s.user_id
WHERE s.days >= 10 AND s.cnt > s.av + 3 * s.sd AND s.cnt >= 50
ORDER BY 6 DESC, s.cnt DESC
LIMIT 30;

-- [13-10] 마케팅 동의를 철회한 고객의 마케팅 목적 조회
-- 용도: 목적 외 이용 점검
SELECT l.accessed_at AS 접근일시, u.user_name AS 직원, common.fn_code_name('USER_ROLE', u.role_code) AS 역할, c.customer_no AS 고객번호,
       k.withdrawn_at::date AS 동의철회일, common.fn_code_name('PDA_ACCESS_TYPE', l.access_type) AS 행위
FROM audit.personal_data_access_log l
JOIN customer.customer_consent k ON k.customer_id = l.customer_id AND k.consent_type = '02' AND k.withdrawn_at IS NOT NULL
  AND k.withdrawn_at < l.accessed_at
JOIN customer.customer c ON c.customer_id = l.customer_id
JOIN common.app_user u ON u.user_id = l.user_id
WHERE l.purpose_code = '04' AND l.accessed_at >= TIMESTAMPTZ '2026-01-01'
ORDER BY l.accessed_at DESC
LIMIT 30;

-- [13-11] 접속기록 보존기간 현황
-- 용도: 보존기간이 지난 월 파티션을 분리(DETACH)하기 전 확인
SELECT c.relname AS 파티션, pg_get_expr(c.relpartbound, c.oid) AS 범위, c.reltuples::bigint AS 추정행수,
       pg_size_pretty(pg_total_relation_size(c.oid)) AS 크기
FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
WHERE i.inhparent = 'audit.personal_data_access_log'::regclass
ORDER BY c.relname
LIMIT 40;
