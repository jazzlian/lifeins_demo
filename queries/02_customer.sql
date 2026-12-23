-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 02. 고객
--  WITH input 이 입력값이다. 데모에서는 조건에 맞는 표본을 자동으로 고르므로, 실제 업무에서는 값을 직접 지정한다.
--    예) WITH input AS (SELECT customer_id FROM customer.customer WHERE customer_no = 'CU0000123456')
-- ============================================================================

-- [02-01] 고객 검색 (이름 + 생년월일)
-- 용도: 상담 첫 화면에서 본인 확인
WITH input AS (
    SELECT customer_name, birth_date FROM customer.customer
    WHERE customer_type = '01' AND customer_status = '01' AND vip_grade = '04' ORDER BY customer_id LIMIT 1
)
SELECT c.customer_no AS 고객번호, c.customer_name AS 고객명, c.resident_no_masked AS 주민번호,
       regexp_replace(t.contact_value, '-\d{4}-', '-****-') AS 휴대폰,
       common.fn_code_name('VIP_GRADE', c.vip_grade) AS 등급, common.fn_code_name('CUSTOMER_STATUS', c.customer_status) AS 상태
FROM input i
JOIN customer.customer c ON c.customer_name = i.customer_name AND c.birth_date = i.birth_date
LEFT JOIN customer.customer_contact t ON t.customer_id = c.customer_id AND t.contact_type = '01' AND t.is_primary;

-- [02-02] 고객 종합 정보 (고객 360)
-- 용도: 기본정보, 연락처, 보유계약, 진행 중 청구를 한 줄로
WITH input AS (
    SELECT policyholder_customer_id AS customer_id FROM policy.policy
    WHERE policy_status = '01' AND channel_type = '01' GROUP BY 1 HAVING count(*) >= 3 ORDER BY 1 LIMIT 1
)
SELECT c.customer_no AS 고객번호, c.customer_name AS 고객명, extract(year FROM age(DATE '2026-09-15', c.birth_date))::int AS 나이,
       common.fn_code_name('GENDER', c.gender) AS 성별, common.fn_code_name('JOB_CODE', c.job_code) AS 직업,
       ad.address_line1 || COALESCE(' ' || ad.address_line2, '') AS 주소,
       ph.contact_value AS 휴대폰, em.contact_value AS 이메일,
       pol.cnt AS 유지계약수, pol.ape AS 연환산보험료, pol.cash_value AS 해약환급금합계, cl.cnt AS 진행중청구
FROM input i
JOIN customer.customer c ON c.customer_id = i.customer_id
LEFT JOIN customer.customer_address ad ON ad.customer_id = c.customer_id AND ad.is_primary AND ad.valid_to IS NULL
LEFT JOIN customer.customer_contact ph ON ph.customer_id = c.customer_id AND ph.contact_type = '01'
LEFT JOIN customer.customer_contact em ON em.customer_id = c.customer_id AND em.contact_type = '04'
CROSS JOIN LATERAL (SELECT count(*) AS cnt, sum(p.annualized_premium) AS ape, sum(p.cash_value) AS cash_value
                    FROM policy.policy p WHERE p.policyholder_customer_id = c.customer_id AND p.policy_status IN ('01','02')) pol
CROSS JOIN LATERAL (SELECT count(*) AS cnt FROM claim.claim k
    WHERE k.insured_customer_id = c.customer_id AND k.claim_status IN ('01','02','03','04')) cl;

-- [02-03] 고객의 전체 계약 (계약자이거나 피보험자인 계약)
-- 용도: 보유계약 안내
WITH input AS (
    SELECT policyholder_customer_id AS customer_id FROM policy.policy
    WHERE policy_status = '01' AND channel_type = '01' GROUP BY 1 HAVING count(*) >= 3 ORDER BY 1 LIMIT 1
)
SELECT p.policy_no AS 증권번호, pr.product_name AS 상품, p.contract_date AS 계약일, p.maturity_date AS 만기일,
       CASE WHEN p.policyholder_customer_id = i.customer_id AND p.insured_customer_id = i.customer_id THEN '계약자·피보험자'
            WHEN p.policyholder_customer_id = i.customer_id THEN '계약자' ELSE '피보험자' END AS 역할,
       common.fn_code_name('POLICY_STATUS', p.policy_status) AS 상태, common.fn_code_name('PAYMENT_FREQUENCY', p.payment_frequency) AS 납입주기,
       p.premium_amount AS 회당보험료, p.main_sum_assured AS 주계약가입금액
FROM input i
JOIN policy.policy p ON i.customer_id IN (p.policyholder_customer_id, p.insured_customer_id)
JOIN product.product pr ON pr.product_id = p.product_id
ORDER BY p.policy_status, p.contract_date DESC;

-- [02-04] 피보험자 보장 분석 (급부유형별 가입금액 합계)
-- 용도: 보장 공백 확인, 추가 가입 제안. 없는 급부도 0으로 표시
WITH input AS (
    SELECT insured_customer_id AS customer_id FROM policy.policy
    WHERE policy_status = '01' AND channel_type = '01' GROUP BY 1 HAVING count(*) >= 3 ORDER BY 1 LIMIT 1
),
have AS (
    SELECT cv.benefit_type, count(*) AS 담보수, sum(pc.sum_assured) AS 가입금액, string_agg(DISTINCT p.policy_no, ', ') AS 증권번호
    FROM input i
    JOIN policy.policy p ON p.insured_customer_id = i.customer_id AND p.policy_status IN ('01','02')
    JOIN policy.policy_coverage pc ON pc.policy_id = p.policy_id AND pc.coverage_status = '01'
    JOIN product.coverage cv ON cv.coverage_id = pc.coverage_id
    GROUP BY cv.benefit_type
)
SELECT b.code_name AS 급부유형, COALESCE(h.담보수, 0) AS 담보수, COALESCE(h.가입금액, 0) AS 가입금액, h.증권번호,
       CASE WHEN h.benefit_type IS NULL THEN '미가입' END AS 비고
FROM common.code b
LEFT JOIN have h ON h.benefit_type = b.code
WHERE b.code_group_id = 'BENEFIT_TYPE'
ORDER BY b.sort_order;

-- [02-05] 가족과 가족의 보유계약
-- 용도: 세대 단위 보장 상담
WITH input AS (
    SELECT r.customer_id FROM customer.customer_relation r WHERE r.relation_type = '02'
    AND EXISTS (SELECT 1 FROM policy.policy p WHERE p.policyholder_customer_id = r.customer_id AND p.policy_status = '01') ORDER BY 1 LIMIT 1
),
family AS (
    SELECT i.customer_id, '본인' AS rel, 0 AS ord FROM input i
    UNION ALL
    SELECT r.related_customer_id, common.fn_code_name('RELATION_TYPE', r.relation_type), r.relation_type::int
    FROM input i JOIN customer.customer_relation r ON r.customer_id = i.customer_id
)
SELECT f.rel AS 관계, c.customer_name AS 고객명, extract(year FROM age(DATE '2026-09-15', c.birth_date))::int AS 나이,
       count(p.policy_id) AS 피보험_유지계약, COALESCE(sum(p.annualized_premium), 0) AS 연환산보험료, string_agg(pr.product_name, ', ') AS 상품
FROM family f
JOIN customer.customer c ON c.customer_id = f.customer_id
LEFT JOIN policy.policy p ON p.insured_customer_id = f.customer_id AND p.policy_status IN ('01','02')
LEFT JOIN product.product pr ON pr.product_id = p.product_id
GROUP BY f.ord, f.rel, c.customer_id, c.customer_name, c.birth_date
ORDER BY f.ord, c.birth_date;

-- [02-06] 고객 활동 타임라인 (계약 · 청구 · 상담 · 민원 · 정보변경)
-- 용도: 최근 1년간 고객과 있었던 일을 시간순으로
WITH input AS (
    SELECT customer_id FROM claim.claim k JOIN policy.policy p USING (policy_id)
    JOIN customer.customer c ON c.customer_id = p.policyholder_customer_id
    WHERE k.receipt_date BETWEEN DATE '2026-03-01' AND DATE '2026-08-31' ORDER BY k.claim_id LIMIT 1
)
SELECT t.일시, t.구분, t.내용
FROM input i
CROSS JOIN LATERAL (
    SELECT p.contract_date::timestamptz AS 일시, '계약' AS 구분, pr.product_name || ' 가입 (' || p.policy_no || ')' AS 내용
    FROM policy.policy p JOIN product.product pr USING (product_id) WHERE p.policyholder_customer_id = i.customer_id
    UNION ALL
    SELECT k.receipt_date::timestamptz, '청구',
           common.fn_code_name('CLAIM_TYPE', k.claim_type) || ' ' || to_char(k.claimed_amount, 'FM999,999,999,999') || '원 / '
           || common.fn_code_name('CLAIM_STATUS', k.claim_status)
    FROM claim.claim k WHERE k.claimant_customer_id = i.customer_id
    UNION ALL
    SELECT h.contact_at, '상담', common.fn_code_name('CONTACT_CHANNEL', h.channel_code) || ' - ' || h.contact_summary
    FROM service.contact_history h WHERE h.customer_id = i.customer_id AND h.contact_at >= TIMESTAMPTZ '2025-09-15'
    UNION ALL
    SELECT m.received_at, '민원',
           common.fn_code_name('COMPLAINT_TYPE', m.complaint_type) || ' / ' || common.fn_code_name('COMPLAINT_STATUS', m.complaint_status)
    FROM service.complaint m WHERE m.customer_id = i.customer_id
    UNION ALL
    SELECT g.changed_at, '정보변경',
           common.fn_code_name('CUST_CHANGE_TYPE', g.change_type) || ': ' || COALESCE(g.old_value, '-') || ' → ' || COALESCE(g.new_value, '-')
    FROM customer.customer_change_history g WHERE g.customer_id = i.customer_id AND g.changed_at >= TIMESTAMPTZ '2025-09-15'
) t
ORDER BY t.일시 DESC
LIMIT 50;

-- [02-07] 마케팅 대상 추출 (유효한 동의가 있는 고객만)
-- 용도: 캠페인 대상 선정. 동의 철회·만료·사망·미인증 번호를 제외한다
SELECT c.customer_no AS 고객번호, c.customer_name AS 고객명, extract(year FROM age(DATE '2026-09-15', c.birth_date))::int AS 나이,
       r.sido_name AS 시도, t.contact_value AS 휴대폰, s.consent_at::date AS 동의일, s.expires_at AS 동의만료일
FROM customer.customer c
JOIN customer.customer_consent s ON s.customer_id = c.customer_id AND s.consent_type = '02' AND s.consent_yn = 'Y'
     AND s.withdrawn_at IS NULL AND s.expires_at > DATE '2026-09-15'
JOIN customer.customer_contact t ON t.customer_id = c.customer_id AND t.contact_type = '01' AND t.verified_yn = 'Y'
JOIN customer.customer_address ad ON ad.customer_id = c.customer_id AND ad.is_primary
JOIN common.region r ON r.region_code = ad.region_code
WHERE c.customer_status = '01'
  AND c.birth_date BETWEEN DATE '2026-09-15' - interval '50 years' AND DATE '2026-09-15' - interval '40 years'   -- 입력: 40대
  AND r.sido_name = '서울특별시'                                                                                    -- 입력: 지역
  AND NOT EXISTS (SELECT 1 FROM policy.policy p JOIN product.product pr USING (product_id)
                  WHERE p.insured_customer_id = c.customer_id AND p.policy_status IN ('01','02') AND pr.product_category = '04')   -- 암보험 미가입
ORDER BY c.customer_id
LIMIT 50;

-- [02-08] 마케팅 동의 만료 예정 고객 (3개월 이내)
-- 용도: 재동의 안내 대상
SELECT to_char(s.expires_at, 'YYYY-MM') AS 만료월, count(*) AS 고객수, count(*) FILTER (WHERE c.vip_grade IN ('03','04')) AS 골드이상
FROM customer.customer_consent s
JOIN customer.customer c ON c.customer_id = s.customer_id AND c.customer_status = '01'
WHERE s.consent_type = '02' AND s.consent_yn = 'Y' AND s.withdrawn_at IS NULL
  AND s.expires_at BETWEEN DATE '2026-09-15' AND DATE '2026-12-15'
GROUP BY 1 ORDER BY 1;

-- [02-09] 고객정보 변경이력
-- 용도: 누가 언제 무엇을 바꿨는지 확인
WITH input AS (
    SELECT customer_id FROM customer.customer_change_history WHERE changed_at >= TIMESTAMPTZ '2026-01-01' GROUP BY 1 HAVING count(*) >= 3
    ORDER BY 1 LIMIT 1
)
SELECT h.changed_at AS 변경일시, common.fn_code_name('CUST_CHANGE_TYPE', h.change_type) AS 변경유형, h.old_value AS 변경전, h.new_value AS 변경후,
       common.fn_code_name('CUST_CHANGE_CHANNEL', h.change_channel) AS 채널, COALESCE(u.user_name, h.changed_by) AS 처리자
FROM input i
JOIN customer.customer_change_history h ON h.customer_id = i.customer_id
LEFT JOIN common.app_user u ON u.user_id = h.changed_by
ORDER BY h.changed_at DESC;

-- [02-10] 중복 등록 의심 고객
-- 용도: 고객 통합(MDM) 후보. 이름·성별·출생연도·시도가 같은 묶음을 찾고, 생년월일까지 같으면 '강한 의심'
SELECT c.customer_name AS 고객명, c.gender AS 성별, extract(year FROM c.birth_date)::int AS 출생연도, r.sido_name AS 시도, count(*) AS 건수,
       CASE WHEN count(DISTINCT c.birth_date) < count(*) THEN '강한 의심(생년월일 일치)' ELSE '확인 필요' END AS 판정,
       string_agg(c.customer_no, ', ' ORDER BY c.customer_id) AS 고객번호목록
FROM customer.customer c
JOIN customer.customer_address ad ON ad.customer_id = c.customer_id AND ad.is_primary
JOIN common.region r ON r.region_code = ad.region_code
WHERE c.customer_type = '01'
GROUP BY c.customer_name, c.gender, extract(year FROM c.birth_date), r.sido_name
HAVING count(*) > 1
ORDER BY 판정, count(*) DESC, c.customer_name
LIMIT 20;

-- [02-11] 연령대별 고객과 1인당 보유 현황
-- 용도: 고객 포트폴리오 분석
SELECT (extract(year FROM age(DATE '2026-09-15', c.birth_date))::int / 10) * 10 AS 연령대,
       count(DISTINCT c.customer_id) AS 고객수, count(p.policy_id) AS 유지계약,
       round(count(p.policy_id)::numeric / count(DISTINCT c.customer_id), 2) AS "1인당계약",
       round(sum(p.annualized_premium) / NULLIF(count(DISTINCT p.policyholder_customer_id), 0)) AS 계약자1인당_연환산보험료
FROM customer.customer c
LEFT JOIN policy.policy p ON p.policyholder_customer_id = c.customer_id AND p.policy_status IN ('01','02')
WHERE c.customer_type = '01' AND c.customer_status IN ('01','02')
GROUP BY 1 ORDER BY 1;

-- [02-12] 법인고객 단체보험 현황
-- 용도: 법인 영업 관리
SELECT c.customer_name AS 법인명, cc.business_reg_no AS 사업자번호, cc.industry_code AS 업종, cc.employee_count AS 종업원수,
       count(*) AS 유지계약, sum(p.annualized_premium) AS 연환산보험료, min(p.maturity_date) AS 최근만기일
FROM policy.policy p
JOIN customer.corporate_customer cc ON cc.customer_id = p.policyholder_customer_id
JOIN customer.customer c ON c.customer_id = cc.customer_id
WHERE p.policy_status = '01' AND p.channel_type = '06'
GROUP BY c.customer_id, c.customer_name, cc.business_reg_no, cc.industry_code, cc.employee_count
ORDER BY 연환산보험료 DESC
LIMIT 20;

-- [02-13] 유지계약이 없어진 고객 (이탈 고객)
-- 용도: 재유치 대상. 과거 계약은 있으나 현재 유지계약이 없는 고객
SELECT to_char(max_end, 'YYYY-MM') AS 최종종료월, count(*) AS 고객수, count(*) FILTER (WHERE last_reason = '01') AS 임의해지,
       count(*) FILTER (WHERE last_reason IS NULL) AS 실효
FROM (SELECT p.policyholder_customer_id, max(COALESCE(p.termination_date, p.lapse_date)) AS max_end,
             (array_agg(p.termination_reason_code ORDER BY COALESCE(p.termination_date, p.lapse_date) DESC))[1] AS last_reason
        FROM policy.policy p
       GROUP BY p.policyholder_customer_id
      HAVING bool_and(p.policy_status IN ('03','04','05','06','07'))) x
WHERE max_end >= DATE '2025-09-01'
GROUP BY 1 ORDER BY 1;
