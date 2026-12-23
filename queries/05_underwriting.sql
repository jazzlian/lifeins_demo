-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 05. 청약 · 인수심사
-- ============================================================================

-- [05-01] 심사 대기 목록
-- 용도: 심사자 작업함. 오래 기다린 건과 고액 건부터
SELECT a.application_no AS 청약번호, a.application_date AS 청약일, DATE '2026-09-15' - a.application_date AS 경과일,
       common.fn_code_name('APPLICATION_STATUS', a.application_status) AS 상태, pr.product_name AS 상품, c.customer_name AS 피보험자,
       a.main_sum_assured AS 주계약가입금액, a.total_premium AS 보험료, u.user_name AS 담당심사자,
       CASE WHEN a.main_sum_assured > 500000000 THEN '의무심사' WHEN a.main_sum_assured > 300000000 THEN '언더라이터심사' ELSE '일반' END AS 심사구분
FROM underwriting.application a
JOIN product.product pr ON pr.product_id = a.product_id
JOIN customer.customer c ON c.customer_id = a.insured_customer_id
LEFT JOIN common.app_user u ON u.user_id = a.underwriter_user_id
WHERE a.application_status IN ('01','02')
ORDER BY (a.main_sum_assured > 300000000) DESC, a.application_date
LIMIT 30;

-- [05-02] 청약 상세 (담보)
-- 용도: 청약서 화면
WITH input AS (SELECT application_id FROM underwriting.application WHERE application_status = '04' ORDER BY application_id DESC LIMIT 1)
SELECT a.application_no AS 청약번호, common.fn_code_name('COVERAGE_TYPE', c.coverage_type) AS 구분, c.coverage_name AS 담보,
       ac.sum_assured AS 가입금액, ac.premium AS 보험료,
       CASE WHEN ac.insurance_term = 999 THEN '종신' ELSE ac.insurance_term || '년' END AS 보험기간,
       CASE WHEN ac.payment_term = 0 THEN '일시납' ELSE ac.payment_term || '년납' END AS 납입기간
FROM input i
JOIN underwriting.application a USING (application_id)
JOIN underwriting.application_coverage ac USING (application_id)
JOIN product.coverage c ON c.coverage_id = ac.coverage_id
ORDER BY c.coverage_type, c.coverage_id;

-- [05-03] 청약의 고지사항과 건강진단 결과
-- 용도: 심사자가 위험 요인을 한 번에 확인
WITH input AS (SELECT application_id FROM underwriting.medical_exam WHERE result_code = '03' ORDER BY application_id DESC LIMIT 1)
SELECT '고지' AS 구분, common.fn_code_name('DISCLOSURE_QUESTION', d.question_code) AS 항목, d.answer_yn AS 결과, d.detail_text AS 상세
FROM input i JOIN underwriting.health_disclosure d USING (application_id)
UNION ALL
SELECT '건강진단', v.item, v.val, CASE WHEN v.item = '판정' THEN e.remarks END
FROM input i JOIN underwriting.medical_exam e USING (application_id)
CROSS JOIN LATERAL (VALUES ('진단기관', e.hospital_name), ('BMI', e.bmi::text), ('혈압', e.systolic_bp || '/' || e.diastolic_bp),
        ('공복혈당', e.fasting_glucose::text),
                           ('총콜레스테롤', e.total_cholesterol::text), ('판정', common.fn_code_name('EXAM_RESULT', e.result_code))) v(item, val)
ORDER BY 1, 2;

-- [05-04] 인수심사 규칙 적용 (규칙 엔진)
-- 용도: 청약 한 건의 사실값을 규칙 테이블(JSON 조건)과 비교해 걸린 규칙과 조치를 보여준다
WITH input AS (SELECT application_id FROM underwriting.application WHERE main_sum_assured > 500000000 ORDER BY application_id DESC LIMIT 1),
fact AS (
    SELECT jsonb_build_object(
               'entry_age', extract(year FROM age(a.application_date, c.birth_date))::int,
               'job_risk_grade', c.job_risk_grade, 'smoker_yn', c.smoker_yn, 'bmi',
               (SELECT e.bmi FROM underwriting.medical_exam e WHERE e.application_id = a.application_id LIMIT 1),
               'sum_assured:01',
               (SELECT sum(ac.sum_assured) FROM underwriting.application_coverage ac JOIN product.coverage cv USING (coverage_id)
                   WHERE ac.application_id = a.application_id AND cv.benefit_type = '01'),
               'sum_assured:02',
               (SELECT sum(ac.sum_assured) FROM underwriting.application_coverage ac JOIN product.coverage cv USING (coverage_id)
                   WHERE ac.application_id = a.application_id AND cv.benefit_type = '02'),
               'accumulated_sum_assured:01',
               (SELECT sum(pc.sum_assured) FROM policy.policy p JOIN policy.policy_coverage pc USING (policy_id)
                   JOIN product.coverage cv USING (coverage_id)
                                              WHERE p.insured_customer_id = a.insured_customer_id AND p.policy_status IN ('01','02')
                                                AND cv.benefit_type = '01'))
           || COALESCE((SELECT jsonb_object_agg(d.question_code, d.answer_yn) FROM underwriting.health_disclosure d
                   WHERE d.application_id = a.application_id), '{}') AS f
    FROM input i JOIN underwriting.application a USING (application_id) JOIN customer.customer c ON c.customer_id = a.insured_customer_id
),
chk AS (
    SELECT r.*, COALESCE(r.condition_json->>'op', '=') AS op, COALESCE(r.condition_json->>'value', r.condition_json->>'answer') AS std,
           fact.f ->> COALESCE(r.condition_json->>'question', (r.condition_json->>'field') || COALESCE(':' || (r.condition_json->>'benefit_type'), '')) AS val
    FROM product.underwriting_rule r CROSS JOIN fact
    WHERE r.use_yn = 'Y' AND r.action_code <> '01'
)
SELECT priority AS 우선순위, rule_name AS 규칙, val AS 실제값, op AS 비교, std AS 기준값, common.fn_code_name('UW_ACTION', action_code) AS 조치
FROM chk
WHERE val IS NOT NULL
  AND CASE op WHEN '>' THEN val::numeric > std::numeric WHEN '>=' THEN val::numeric >= std::numeric WHEN '<' THEN val::numeric < std::numeric
        WHEN '<=' THEN val::numeric <= std::numeric ELSE val = std END
ORDER BY priority;

-- [05-05] 피보험자 누적 사망보장
-- 용도: 10억 초과 의무심사 규칙(SA_ACCUM_1B) 확인
SELECT c.customer_no AS 고객번호, c.customer_name AS 피보험자, count(DISTINCT p.policy_id) AS 유지계약, sum(pc.sum_assured) AS 누적사망가입금액
FROM policy.policy p
JOIN policy.policy_coverage pc ON pc.policy_id = p.policy_id AND pc.coverage_status = '01'
JOIN product.coverage cv ON cv.coverage_id = pc.coverage_id AND cv.benefit_type = '01'
JOIN customer.customer c ON c.customer_id = p.insured_customer_id
WHERE p.policy_status IN ('01','02')
GROUP BY c.customer_id, c.customer_no, c.customer_name
HAVING sum(pc.sum_assured) > 1000000000
ORDER BY 누적사망가입금액 DESC
LIMIT 20;

-- [05-06] 심사자별 처리량과 소요일
-- 용도: 심사 인력 운영
SELECT u.user_name AS 심사자, count(*) AS 처리건수, round(avg(d.decided_at::date - a.application_date), 1) AS 평균소요일,
       count(*) FILTER (WHERE d.decision_code = '05') AS 거절, count(*) FILTER (WHERE d.decision_code IN ('02','03','04')) AS 조건부
FROM underwriting.underwriting_decision d
JOIN underwriting.application a ON a.application_id = d.application_id
JOIN common.app_user u ON u.user_id = d.underwriter_user_id
WHERE d.decided_at >= TIMESTAMPTZ '2026-07-01' AND d.decided_at < TIMESTAMPTZ '2026-10-01'
GROUP BY u.user_id, u.user_name
ORDER BY 처리건수 DESC
LIMIT 20;

-- [05-07] 상품군별 심사 결과 분포
-- 용도: 인수 정책 점검
SELECT common.fn_code_name('PRODUCT_CATEGORY', pr.product_category) AS 상품군, count(*) AS 심사건수,
       round(100.0 * count(*) FILTER (WHERE d.decision_type = '01') / count(*), 1) AS "자동심사율(%)",
       round(100.0 * count(*) FILTER (WHERE d.decision_code = '01') / count(*), 1) AS "표준체(%)",
       round(100.0 * count(*) FILTER (WHERE d.decision_code = '02') / count(*), 1) AS "할증(%)",
       round(100.0 * count(*) FILTER (WHERE d.decision_code = '03') / count(*), 1) AS "부담보(%)",
       round(100.0 * count(*) FILTER (WHERE d.decision_code = '05') / count(*), 1) AS "거절(%)"
FROM underwriting.underwriting_decision d
JOIN underwriting.application a ON a.application_id = d.application_id
JOIN product.product pr ON pr.product_id = a.product_id
WHERE d.decision_seq = 1 AND a.application_date >= DATE '2026-01-01'
GROUP BY pr.product_category ORDER BY pr.product_category;

-- [05-08] 조건부 승낙 내역 (할증 · 부담보)
-- 용도: 계약자 안내문 발송 대상
SELECT a.application_no AS 청약번호, p.policy_no AS 증권번호, common.fn_code_name('UW_DECISION_CODE', d.decision_code) AS 결정,
       d.loading_rate AS "할증률(%)",
       cv.coverage_name AS 부담보담보, d.exclusion_period_months AS 부담보개월, a.total_premium AS 청약보험료, p.premium_amount AS 계약보험료,
       d.comments AS 심사의견
FROM underwriting.underwriting_decision d
JOIN underwriting.application a ON a.application_id = d.application_id AND a.application_status = '04'
LEFT JOIN policy.policy p ON p.application_id = a.application_id
LEFT JOIN product.coverage cv ON cv.coverage_id = d.exclusion_coverage_id
WHERE d.decision_seq = 1 AND d.decision_code IN ('02','03') AND d.decided_at >= TIMESTAMPTZ '2026-08-01'
ORDER BY d.decided_at DESC
LIMIT 30;

-- [05-09] 청약에서 계약까지 월별 전환율
-- 용도: 신계약 퍼널
SELECT to_char(a.application_date, 'YYYY-MM') AS 청약월, count(*) AS 청약, count(*) FILTER (WHERE a.application_status IN ('01','02')) AS 심사중,
       count(*) FILTER (WHERE a.application_status = '05') AS 거절, count(*) FILTER (WHERE a.application_status IN ('06','07')) AS 철회취소,
       count(p.policy_id) AS 계약성립, count(p.policy_id) FILTER (WHERE p.policy_status = '07') AS 청약철회,
       round(100.0 * count(p.policy_id) / NULLIF(count(*) FILTER (WHERE a.application_status NOT IN ('01','02')), 0), 1) AS "전환율(%)"
FROM underwriting.application a
LEFT JOIN policy.policy p ON p.application_id = a.application_id
WHERE a.application_date >= DATE '2025-09-01'
GROUP BY 1 ORDER BY 1;

-- [05-10] 채널별 전자청약 비율과 철회율
-- 용도: 완전판매 관리
SELECT common.fn_code_name('CHANNEL_TYPE', a.channel_type) AS 채널, count(*) AS 청약,
       round(100.0 * count(*) FILTER (WHERE a.is_electronic_yn = 'Y') / count(*), 1) AS "전자청약(%)",
       round(avg(a.decision_date - a.application_date), 1) AS 평균심사일,
       round(100.0 * count(*) FILTER (WHERE a.application_status = '06') / count(*), 2) AS "청약철회(%)"
FROM underwriting.application a
WHERE a.application_date >= DATE '2025-09-15'
GROUP BY a.channel_type ORDER BY a.channel_type;
