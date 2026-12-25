-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 03. 상품 · 요율
-- ============================================================================

-- [03-01] 판매 중인 상품과 현재 적용 버전
-- 용도: 상품 목록
SELECT p.product_code AS 상품코드, p.product_name AS 상품명, common.fn_code_name('PRODUCT_CATEGORY', p.product_category) AS 상품군,
       common.fn_code_name('PRODUCT_TYPE', p.product_type) AS 유형, v.version_no AS 버전, v.version_name AS 버전명, v.effective_from AS 적용시작일,
       v.assumed_interest_rate AS 예정이율, p.min_entry_age || '~' || p.max_entry_age || '세' AS 가입연령
FROM product.product p
JOIN product.product_version v ON v.product_id = p.product_id
     AND DATE '2026-09-15' BETWEEN v.effective_from AND COALESCE(v.effective_to, DATE '9999-12-31')
WHERE p.product_status = '01'
ORDER BY p.product_category, p.product_code;

-- [03-02] 상품의 담보 구성
-- 용도: 가입설계 화면에서 선택할 수 있는 주계약·특약과 한도
SELECT CASE WHEN pc.is_mandatory THEN '주계약' ELSE '특약' END AS 구분, c.coverage_code AS 담보코드, c.coverage_name AS 담보명,
       common.fn_code_name('BENEFIT_TYPE', c.benefit_type) AS 급부, common.fn_code_name('BENEFIT_BASIS', c.benefit_basis) AS 기준,
       pc.min_sum_assured AS 최소, pc.default_sum_assured AS 기본, pc.max_sum_assured AS 최대, c.waiting_period_days AS 면책일수
FROM product.product p
JOIN product.product_version v ON v.product_id = p.product_id AND v.version_status = '01'
JOIN product.product_coverage pc ON pc.product_version_id = v.product_version_id
JOIN product.coverage c ON c.coverage_id = pc.coverage_id
WHERE p.product_code = 'HL002'                    -- 입력: 상품코드
ORDER BY pc.sort_order;

-- [03-03] 보험료 산출 (가입설계)
-- 용도: 성별·나이·흡연·기간·가입금액을 넣어 담보별 월보험료와 합계를 계산
WITH input AS (
    SELECT 'WL001' AS product_code, 'M' AS gender, 40 AS age, 'N' AS smoker, 999 AS insurance_term, 20 AS payment_term
),
pick(coverage_code, sum_assured) AS (             -- 입력: 선택 담보와 가입금액
    VALUES ('MAIN_WL', 100000000), ('R_CANCER', 30000000), ('R_HOSP_DIS', 30000), ('R_SURG_1_5', 3000000)
)
SELECT COALESCE(c.coverage_name, '합계') AS 담보, CASE WHEN GROUPING(c.coverage_name) = 0 THEN max(k.sum_assured) END AS 가입금액,
       CASE WHEN GROUPING(c.coverage_name) = 0 THEN max(r.rate_per_1000) END AS 천원당요율,
       sum(round(k.sum_assured / 1000.0 * r.rate_per_1000, -1)) AS 월보험료
FROM input i
JOIN product.product p ON p.product_code = i.product_code
JOIN product.product_version v ON v.product_id = p.product_id AND v.version_status = '01'
CROSS JOIN pick k
JOIN product.coverage c ON c.coverage_code = k.coverage_code
JOIN product.premium_rate r ON r.product_version_id = v.product_version_id AND r.coverage_id = c.coverage_id
     AND r.gender = i.gender AND r.entry_age = i.age AND r.insurance_term = i.insurance_term AND r.payment_term = i.payment_term
     AND r.smoker_class = CASE WHEN c.benefit_type IN ('01','02') THEN i.smoker ELSE 'A' END      -- 흡연 구분은 사망·진단 담보에만 적용
GROUP BY ROLLUP (c.coverage_name)
ORDER BY GROUPING(c.coverage_name), 월보험료 DESC;

-- [03-04] 연령·성별·흡연별 보험료 비교표
-- 용도: 안내장의 보험료 예시표 (암진단 3천만원, 20년납 종신)
SELECT r.entry_age AS 나이,
       round(30000 * max(r.rate_per_1000) FILTER (WHERE r.gender = 'M' AND r.smoker_class = 'N'), -1) AS 남_비흡연,
       round(30000 * max(r.rate_per_1000) FILTER (WHERE r.gender = 'M' AND r.smoker_class = 'S'), -1) AS 남_흡연,
       round(30000 * max(r.rate_per_1000) FILTER (WHERE r.gender = 'F' AND r.smoker_class = 'N'), -1) AS 여_비흡연,
       round(30000 * max(r.rate_per_1000) FILTER (WHERE r.gender = 'F' AND r.smoker_class = 'S'), -1) AS 여_흡연
FROM product.premium_rate r
JOIN product.product_version v ON v.product_version_id = r.product_version_id AND v.version_status = '01'
JOIN product.product p ON p.product_id = v.product_id AND p.product_code = 'CA001'
JOIN product.coverage c ON c.coverage_id = r.coverage_id AND c.coverage_code = 'MAIN_CA'
WHERE r.insurance_term = 999 AND r.payment_term = 20 AND r.entry_age % 5 = 0
GROUP BY r.entry_age ORDER BY r.entry_age;

-- [03-05] 상품 개정 전후 요율 변동
-- 용도: 요율 개정 영향 확인
WITH ver AS (
    SELECT p.product_code, v.product_version_id, v.version_name, v.version_no, row_number() OVER (ORDER BY v.version_no DESC) AS rn
    FROM product.product p JOIN product.product_version v ON v.product_id = p.product_id
    WHERE p.product_code = 'CA001'                -- 입력: 상품코드
)
SELECT c.coverage_name AS 담보, round(avg(o.rate_per_1000), 4) AS 개정전평균, round(avg(n.rate_per_1000), 4) AS 개정후평균,
       round(100 * (avg(n.rate_per_1000) / avg(o.rate_per_1000) - 1), 2) AS "변동률(%)"
FROM ver vn
JOIN ver vo ON vo.rn = 2
JOIN product.premium_rate n ON n.product_version_id = vn.product_version_id
JOIN product.premium_rate o ON o.product_version_id = vo.product_version_id AND o.coverage_id = n.coverage_id AND o.gender = n.gender
  AND o.entry_age = n.entry_age
     AND o.insurance_term = n.insurance_term AND o.payment_term = n.payment_term AND o.smoker_class = n.smoker_class
JOIN product.coverage c ON c.coverage_id = n.coverage_id
WHERE vn.rn = 1
GROUP BY c.coverage_name ORDER BY 1;

-- [03-06] 경과연도별 해약환급률
-- 용도: 해약환급금 예시표. 저해지환급형(WL002)은 초기 환급률이 낮다
SELECT f.policy_year AS 경과연도,
       max(f.surrender_rate) FILTER (WHERE p.product_code = 'WL001') AS 종신_표준형,
       max(f.surrender_rate) FILTER (WHERE p.product_code = 'WL002') AS 종신_저해지형,
       max(f.surrender_rate) FILTER (WHERE p.product_code = 'SV001') AS 저축보험
FROM product.reserve_factor f
JOIN product.product_version v ON v.product_version_id = f.product_version_id AND v.version_status = '01'
JOIN product.product p ON p.product_id = v.product_id
WHERE p.product_code IN ('WL001','WL002','SV001') AND f.payment_term = CASE p.product_code WHEN 'SV001' THEN 10 ELSE 20 END
  AND f.insurance_term IN (10, 999) AND f.policy_year IN (1,2,3,5,7,10,15,20,30)
GROUP BY f.policy_year ORDER BY f.policy_year;

-- [03-07] 연령별 위험률
-- 용도: 사망률·암발생률·입원율·수술률 조회
SELECT t.age AS 연령,
       max(t.rate_value) FILTER (WHERE t.risk_type = '01' AND t.gender = 'M') AS 사망률_남,
       max(t.rate_value) FILTER (WHERE t.risk_type = '01' AND t.gender = 'F') AS 사망률_여,
       max(t.rate_value) FILTER (WHERE t.risk_type = '02' AND t.gender = 'M') AS 암발생률_남,
       max(t.rate_value) FILTER (WHERE t.risk_type = '02' AND t.gender = 'F') AS 암발생률_여,
       max(t.rate_value) FILTER (WHERE t.risk_type = '03' AND t.gender = 'M') AS 입원율,
       max(t.rate_value) FILTER (WHERE t.risk_type = '04' AND t.gender = 'M') AS 수술률
FROM product.risk_rate_table t
WHERE t.age % 10 = 0 AND t.age <= 90
GROUP BY t.age ORDER BY t.age;

-- [03-08] 인수심사 규칙 목록 (JSON 조건 펼치기)
-- 용도: 심사 기준 확인
SELECT r.priority AS 우선순위, r.rule_code AS 규칙코드, r.rule_name AS 규칙명, common.fn_code_name('UW_RULE_TYPE', r.rule_type) AS 유형,
       concat_ws(' ', COALESCE(r.condition_json->>'field', '고지 ' || (r.condition_json->>'question')), r.condition_json->>'op',
               COALESCE(r.condition_json->>'value', r.condition_json->>'answer')) AS 조건,
       common.fn_code_name('UW_ACTION', r.action_code) AS 조치
FROM product.underwriting_rule r
WHERE r.use_yn = 'Y' AND DATE '2026-09-15' BETWEEN r.effective_from AND COALESCE(r.effective_to, DATE '9999-12-31')
ORDER BY r.priority;

-- [03-09] 상품별 판매·보유 현황
-- 용도: 상품 포트폴리오 보고
SELECT pr.product_code AS 상품코드, pr.product_name AS 상품명,
       count(*) FILTER (WHERE p.contract_date >= DATE '2026-01-01') AS 올해신계약,
       count(*) FILTER (WHERE p.contract_date BETWEEN DATE '2025-01-01' AND DATE '2025-09-15') AS 전년동기,
       count(*) FILTER (WHERE p.policy_status IN ('01','02')) AS 보유계약,
       round(sum(p.annualized_premium) FILTER (WHERE p.policy_status IN ('01','02')) / 1e8, 1) AS "보유연환산(억)",
       round(sum(p.main_sum_assured) FILTER (WHERE p.policy_status IN ('01','02')) / 1e8) AS "보유가입금액(억)"
FROM policy.policy p
JOIN product.product pr ON pr.product_id = p.product_id
GROUP BY pr.product_id, pr.product_code, pr.product_name
ORDER BY 올해신계약 DESC;

-- [03-10] 특약 부가율
-- 용도: 상품별로 고객이 어떤 특약을 많이 고르는지
SELECT c.coverage_name AS 특약, count(*) AS 부가건수, round(100.0 * count(*) / t.total, 1) AS "부가율(%)", round(avg(pc.sum_assured)) AS 평균가입금액,
       round(avg(pc.premium)) AS 평균보험료
FROM policy.policy p
JOIN product.product pr ON pr.product_id = p.product_id AND pr.product_code = 'HL001'      -- 입력: 상품코드
JOIN policy.policy_coverage pc ON pc.policy_id = p.policy_id
JOIN product.coverage c ON c.coverage_id = pc.coverage_id AND c.coverage_type = '02'
CROSS JOIN (SELECT count(*) AS total FROM policy.policy p2 JOIN product.product x ON x.product_id = p2.product_id AND x.product_code = 'HL001') t
GROUP BY c.coverage_name, t.total
ORDER BY 부가건수 DESC;
