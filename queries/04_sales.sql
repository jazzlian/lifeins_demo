-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 04. 영업조직 · 모집인
--  영업목표(sales_target)는 SF=1 규모 기준이므로 작은 SF 에서는 달성률이 낮게 나온다.
-- ============================================================================

-- [04-01] 지점 모집인 명부
-- 용도: 지점장 화면
WITH input AS (SELECT org_id FROM policy.policy WHERE channel_type = '01' AND contract_date >= DATE '2026-01-01'
    GROUP BY 1 ORDER BY count(*) DESC, org_id LIMIT 1)
SELECT o.org_name AS 지점, a.agent_code AS 모집인코드, a.agent_name AS 이름, common.fn_code_name('AGENT_GRADE', a.agent_grade) AS 등급,
       common.fn_code_name('AGENT_STATUS', a.agent_status) AS 상태, a.appointment_date AS 위촉일,
       extract(year FROM age(LEAST(COALESCE(a.termination_date, DATE '2026-09-15'), DATE '2026-09-15'), a.appointment_date))::int AS 근속연수,
       a.variable_license_yn AS 변액자격
FROM input i
JOIN sales.organization o ON o.org_id = i.org_id
JOIN sales.agent a ON a.org_id = i.org_id
ORDER BY a.agent_status, a.appointment_date;

-- [04-02] 모집인 월별 실적 (구체화 뷰)
-- 용도: 개인 실적표
WITH input AS (SELECT agent_id FROM commission.mv_agent_performance_monthly
    WHERE perf_month = DATE '2026-08-01' ORDER BY new_annualized_premium DESC, agent_id LIMIT 1)
SELECT m.perf_month AS 월, m.new_policy_count AS 신계약, m.new_annualized_premium AS 신계약연환산보험료, m.commission_amount AS 수수료,
       m.clawback_amount AS 환수, m.net_commission AS 실지급
FROM input i
JOIN commission.mv_agent_performance_monthly m ON m.agent_id = i.agent_id
WHERE m.perf_month >= DATE '2025-09-01'
ORDER BY m.perf_month;

-- [04-03] 지점별 영업목표 대비 달성률
-- 용도: 월 마감 실적 회의 자료
WITH actual AS (
    SELECT p.org_id, count(*) AS cnt, sum(p.annualized_premium) / 12 AS monthly_premium
    FROM policy.policy p
    WHERE p.contract_date >= DATE '2026-08-01' AND p.contract_date < DATE '2026-09-01' AND p.policy_status <> '07'      -- 입력: 대상월
    GROUP BY p.org_id
)
SELECT o.org_name AS 지점, tc.target_value::int AS 목표건수, COALESCE(a.cnt, 0) AS 실적건수,
       round(100 * COALESCE(a.cnt, 0) / tc.target_value, 1) AS "건수달성률(%)",
       tp.target_value::bigint AS 목표월납환산, round(COALESCE(a.monthly_premium, 0)) AS 실적월납환산,
       round(100 * COALESCE(a.monthly_premium, 0) / tp.target_value, 1) AS "보험료달성률(%)"
FROM sales.organization o
JOIN sales.sales_target tc ON tc.org_id = o.org_id AND tc.target_month = DATE '2026-08-01' AND tc.target_type = '01'
JOIN sales.sales_target tp ON tp.org_id = o.org_id AND tp.target_month = DATE '2026-08-01' AND tp.target_type = '02'
LEFT JOIN actual a ON a.org_id = o.org_id
ORDER BY "보험료달성률(%)" DESC
LIMIT 30;

-- [04-04] 본부 · 지역단 · 지점 실적 집계 (소계 포함)
-- 용도: 조직 단계별 실적표
SELECT COALESCE(split_part(h.org_path, ' > ', 2), '전체') AS 사업본부,
       COALESCE(split_part(h.org_path, ' > ', 3), CASE WHEN GROUPING(split_part(h.org_path, ' > ', 2)) = 0 THEN '본부계' END) AS 지역단,
       count(*) AS 신계약, round(sum(p.annualized_premium) / 1e8, 2) AS "연환산보험료(억)", count(DISTINCT p.agent_id) AS 가동모집인,
       round(count(*)::numeric / count(DISTINCT p.agent_id), 1) AS 인당건수
FROM policy.policy p
JOIN sales.v_org_hierarchy h ON h.org_id = p.org_id
WHERE p.contract_date >= DATE '2026-01-01' AND p.policy_status <> '07'
GROUP BY ROLLUP (split_part(h.org_path, ' > ', 2), split_part(h.org_path, ' > ', 3))
ORDER BY GROUPING(split_part(h.org_path, ' > ', 2)) DESC, 1, GROUPING(split_part(h.org_path, ' > ', 3)) DESC, "연환산보험료(억)" DESC;

-- [04-05] 모집인 실적 순위 (전사 순위와 지점 내 순위)
-- 용도: 시상 대상 선정
SELECT 전사순위, 지점순위, 모집인, 지점, 채널, 신계약, 연환산보험료
FROM (SELECT rank() OVER (ORDER BY sum(p.annualized_premium) DESC) AS 전사순위,
           rank() OVER (PARTITION BY p.org_id ORDER BY sum(p.annualized_premium) DESC) AS 지점순위,
             a.agent_name || ' (' || a.agent_code || ')' AS 모집인, o.org_name AS 지점, common.fn_code_name('CHANNEL_TYPE', a.channel_type) AS 채널,
             count(*) AS 신계약, sum(p.annualized_premium) AS 연환산보험료
        FROM policy.policy p
        JOIN sales.agent a ON a.agent_id = p.agent_id
        JOIN sales.organization o ON o.org_id = p.org_id
       WHERE p.contract_date >= DATE '2026-07-01' AND p.contract_date < DATE '2026-10-01' AND p.policy_status <> '07'    -- 입력: 분기
       GROUP BY p.org_id, a.agent_id, a.agent_name, a.agent_code, o.org_name, a.channel_type) x
ORDER BY 전사순위
LIMIT 20;

-- [04-06] 채널별 월 신계약 추이와 전년 동월 대비
-- 용도: 채널 전략 보고
WITH m AS (
    SELECT p.channel_type, date_trunc('month', p.contract_date)::date AS ym, count(*) AS cnt, sum(p.annualized_premium) AS ape
    FROM policy.policy p
    WHERE p.contract_date >= DATE '2024-09-01' AND p.contract_date < DATE '2026-09-01' AND p.policy_status <> '07'
    GROUP BY 1, 2
)
SELECT common.fn_code_name('CHANNEL_TYPE', c.channel_type) AS 채널, to_char(c.ym, 'YYYY-MM') AS 월, c.cnt AS 신계약,
       round(c.ape / 1e6) AS "연환산(백만)",
       round(100.0 * (c.ape / NULLIF(y.ape, 0) - 1), 1) AS "전년동월비(%)"
FROM m c
LEFT JOIN m y ON y.channel_type = c.channel_type AND y.ym = (c.ym - interval '1 year')::date
WHERE c.ym >= DATE '2026-03-01'
ORDER BY c.channel_type, c.ym;

-- [04-07] 3개월 무실적 모집인
-- 용도: 활동 지원·면담 대상
SELECT o.org_name AS 지점, a.agent_code AS 모집인코드, a.agent_name AS 이름, a.appointment_date AS 위촉일, last.last_date AS 마지막계약일,
       DATE '2026-09-15' - last.last_date AS 경과일
FROM sales.agent a
JOIN sales.organization o ON o.org_id = a.org_id
LEFT JOIN LATERAL (SELECT max(p.contract_date) AS last_date FROM policy.policy p WHERE p.agent_id = a.agent_id) last ON true
WHERE a.agent_status = '01' AND a.appointment_date < DATE '2026-06-15'
  AND (last.last_date IS NULL OR last.last_date < DATE '2026-06-15')
ORDER BY last.last_date NULLS FIRST
LIMIT 30;

-- [04-08] 모집인 소속 이동 이력
-- 용도: 조직 이동 확인. 특정 시점의 소속은 from_date/to_date 로 판단한다
WITH input AS (SELECT agent_id FROM sales.agent_assignment_history GROUP BY 1 HAVING count(*) > 1 ORDER BY 1 LIMIT 1)
SELECT a.agent_name AS 모집인, h.from_date AS 시작일, h.to_date AS 종료일, v.org_path AS 소속,
       common.fn_code_name('ASSIGNMENT_REASON', h.reason_code) AS 사유,
       CASE WHEN DATE '2024-01-01' BETWEEN h.from_date AND COALESCE(h.to_date, DATE '9999-12-31') THEN '2024-01-01 당시 소속' END AS 비고
FROM input i
JOIN sales.agent a ON a.agent_id = i.agent_id
JOIN sales.agent_assignment_history h ON h.agent_id = i.agent_id
JOIN sales.v_org_hierarchy v ON v.org_id = h.org_id
ORDER BY h.from_date;

-- [04-09] 고아계약 (모집인이 해촉된 유지계약)
-- 용도: 관리자 재배정 대상. 지점별 규모
SELECT o.org_name AS 지점, count(DISTINCT a.agent_id) AS 해촉모집인, count(*) AS 고아계약, sum(p.annualized_premium) AS 연환산보험료,
       count(*) FILTER (WHERE a.termination_date >= DATE '2026-06-15') AS 최근3개월_해촉분
FROM policy.policy p
JOIN sales.agent a ON a.agent_id = p.agent_id AND a.agent_status = '03'
JOIN sales.organization o ON o.org_id = a.org_id
WHERE p.policy_status IN ('01','02')
GROUP BY o.org_id, o.org_name
ORDER BY 고아계약 DESC
LIMIT 20;

-- [04-10] 도입 계보 (추천인 아래 모집인 조직)
-- 용도: 리크루팅 성과 확인 (재귀)
WITH RECURSIVE input AS (SELECT recruiter_agent_id AS agent_id FROM sales.agent WHERE recruiter_agent_id IS NOT NULL
    GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 1),
tree AS (
    SELECT a.agent_id, a.agent_name, a.appointment_date, a.agent_status, 0 AS lvl, ARRAY[a.agent_id] AS path FROM input i
    JOIN sales.agent a USING (agent_id)
    UNION ALL
    SELECT c.agent_id, c.agent_name, c.appointment_date, c.agent_status, t.lvl + 1, t.path || c.agent_id FROM tree t
    JOIN sales.agent c ON c.recruiter_agent_id = t.agent_id WHERE t.lvl < 5
)
SELECT repeat('  ', lvl) || agent_name AS 모집인, lvl AS 단계, appointment_date AS 위촉일, common.fn_code_name('AGENT_STATUS', agent_status) AS 상태
FROM tree ORDER BY path
LIMIT 40;
