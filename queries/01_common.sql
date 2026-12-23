-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 01. 공통 (코드 · 조직 · 사용자 · 배치)
--  실행: psql -d lifeins -a -f queries/01_common.sql   (DBeaver·pgAdmin 에서는 쿼리를 하나씩 실행)
--  기준일 2026-09-15 = 데모 데이터의 '오늘'
-- ============================================================================

-- [01-01] 코드그룹의 코드 목록
-- 용도: 화면 콤보박스 구성, 코드값의 의미 확인
SELECT c.code AS 코드, c.code_name AS 코드명, c.code_name_eng AS 영문명, c.attr1 AS 추가속성
FROM common.code c
WHERE c.code_group_id = 'POLICY_STATUS'          -- 입력: 코드그룹ID
  AND c.use_yn = 'Y'
ORDER BY c.sort_order;

-- [01-02] 키워드로 코드 찾기
-- 용도: 코드그룹 이름을 모를 때 한글명으로 검색
SELECT g.code_group_id AS 코드그룹, g.code_group_name AS 그룹명, c.code AS 코드, c.code_name AS 코드명
FROM common.code c
JOIN common.code_group g ON g.code_group_id = c.code_group_id
WHERE c.code_name LIKE '%실효%' OR g.code_group_name LIKE '%실효%'     -- 입력: 키워드
ORDER BY g.code_group_id, c.sort_order;

-- [01-03] 사업본부 아래 조직 전체 (계층)
-- 용도: 조직도 조회, 하위 조직 범위 확인
SELECT h.org_code AS 조직코드, repeat('  ', h.depth - 2) || h.org_name AS 조직명,
       common.fn_code_name('ORG_LEVEL', h.org_level) AS 레벨, h.org_path AS 전체경로
FROM sales.v_org_hierarchy h
WHERE h.division_org_id = (SELECT org_id FROM sales.organization WHERE org_code = 'DV005')   -- 입력: 사업본부 코드
ORDER BY h.id_path;

-- [01-04] 지점별 상위조직과 재적 모집인 수
-- 용도: 지점 현황표
SELECT split_part(h.org_path, ' > ', 2) AS 사업본부, split_part(h.org_path, ' > ', 3) AS 지역단, h.org_name AS 지점,
       count(a.agent_id) FILTER (WHERE a.agent_status = '01') AS 활동,
       count(a.agent_id) FILTER (WHERE a.agent_status = '02') AS 휴직,
       count(a.agent_id) FILTER (WHERE a.agent_status = '03') AS 해촉
FROM sales.v_org_hierarchy h
LEFT JOIN sales.agent a ON a.org_id = h.org_id
WHERE h.org_level = '04'
GROUP BY h.id_path, h.org_path, h.org_name
ORDER BY h.id_path
LIMIT 30;

-- [01-05] 장기 미접속 사용자
-- 용도: 계정 정비(3주 이상 로그인하지 않은 재직자)
SELECT u.user_id AS "사용자ID", u.user_name AS 이름, u.dept_name AS 부서, common.fn_code_name('USER_ROLE', u.role_code) AS 역할,
       u.last_login_at::date AS 최종로그인, DATE '2026-09-15' - u.last_login_at::date AS 미접속일수
FROM common.app_user u
WHERE u.user_status = '01'
  AND u.last_login_at < TIMESTAMPTZ '2026-09-15' - interval '21 days'
ORDER BY u.last_login_at
LIMIT 30;

-- [01-06] 특정 영업일의 배치 실행 현황
-- 용도: 아침 배치 점검
SELECT b.job_name AS 배치, common.fn_code_name('JOB_STATUS', b.job_status) AS 상태,
       to_char(b.started_at, 'HH24:MI') AS 시작, to_char(b.ended_at, 'HH24:MI') AS 종료, b.ended_at - b.started_at AS 소요,
       b.processed_count AS 처리건수, b.error_message AS 오류
FROM common.batch_job_log b
WHERE b.business_date = DATE '2026-09-14'        -- 입력: 영업일
ORDER BY b.started_at;

-- [01-07] 최근 90일 배치별 실패율과 소요시간
-- 용도: 배치 안정성 보고
SELECT b.job_name AS 배치, count(*) AS 실행, count(*) FILTER (WHERE b.job_status = '02') AS 실패,
       round(100.0 * count(*) FILTER (WHERE b.job_status = '02') / count(*), 1) AS "실패율(%)",
       round(avg(extract(epoch FROM b.ended_at - b.started_at) / 60)::numeric, 1) AS 평균분,
       round((percentile_cont(0.95) WITHIN GROUP (ORDER BY extract(epoch FROM b.ended_at - b.started_at) / 60))::numeric, 1) AS p95분
FROM common.batch_job_log b
WHERE b.business_date > DATE '2026-09-15' - 90 AND b.business_date <= DATE '2026-09-15'
GROUP BY b.job_name
ORDER BY 실패 DESC, b.job_name;

-- [01-08] 배치 실패 이력
-- 용도: 재처리 여부 확인
SELECT b.business_date AS 영업일, b.job_name AS 배치, b.started_at AS 시작일시, b.error_message AS 오류
FROM common.batch_job_log b
WHERE b.job_status = '02' AND b.business_date >= DATE '2026-01-01'
ORDER BY b.business_date DESC
LIMIT 20;
