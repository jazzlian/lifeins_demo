-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 08. 보험금 지급
-- ============================================================================

-- [08-01] 심사자 작업함 (진행 중 청구)
-- 용도: 담당자별 처리할 청구. 접수가 오래된 건부터
WITH input AS (SELECT adjuster_user_id AS user_id FROM claim.claim WHERE claim_status IN ('01','02','03') AND adjuster_user_id IS NOT NULL
    GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 1)
SELECT v.claim_no AS 청구번호, v.receipt_date AS 접수일, DATE '2026-09-15' - v.receipt_date AS 경과일, v.claim_type_name AS 청구유형,
       v.claim_status_name AS 상태,
       v.insured_name AS 피보험자, v.product_name AS 상품, v.claimed_amount AS 청구액, v.fraud_suspicion_yn AS 사기의심
FROM claim.v_claim_summary v
JOIN common.app_user u ON u.user_name = v.adjuster_name
JOIN input i ON i.user_id = u.user_id
WHERE v.claim_status IN ('01','02','03')
ORDER BY v.receipt_date
LIMIT 30;

-- [08-02] 청구 상세 (담보별 청구 · 사정 · 승인)
-- 용도: 청구 한 건의 담보별 심사 결과
WITH input AS (SELECT claim_id FROM claim.claim_coverage GROUP BY 1 HAVING count(*) > 1 ORDER BY 1 DESC LIMIT 1)
SELECT c.claim_no AS 청구번호, c.accident_date AS 사고일, c.diagnosis_code AS 진단코드, c.hospital_name AS 병원, cv.coverage_name AS 담보,
       pc.sum_assured AS 가입금액,
       cc.claimed_amount AS 청구액, cc.approved_amount AS 승인액, common.fn_code_name('CLAIM_COVERAGE_RESULT', cc.assessment_result) AS 사정결과,
       common.fn_code_name('REJECTION_REASON', cc.rejection_reason_code) AS 부지급사유
FROM input i
JOIN claim.claim c USING (claim_id)
JOIN claim.claim_coverage cc USING (claim_id)
JOIN policy.policy_coverage pc ON pc.policy_coverage_id = cc.policy_coverage_id
JOIN product.coverage cv ON cv.coverage_id = cc.coverage_id;

-- [08-03] 청구 진행 경과 (접수 → 서류 → 심사 → 조사 → 지급)
-- 용도: 고객 문의 응대
WITH input AS (SELECT claim_id FROM claim.claim_investigation JOIN claim.claim_payment USING (claim_id) ORDER BY claim_id DESC LIMIT 1)
SELECT t.일시, t.단계, t.내용
FROM input i
CROSS JOIN LATERAL (
    SELECT c.receipt_date::timestamptz AS 일시, 1 AS ord, '접수' AS 단계,
           common.fn_code_name('RECEIPT_CHANNEL', c.receipt_channel) || ' / 청구액 ' || to_char(c.claimed_amount, 'FM999,999,999,999') AS 내용
    FROM claim.claim c WHERE c.claim_id = i.claim_id
    UNION ALL
    SELECT max(d.received_at), 2, '서류',
           count(*) || '종 접수: ' || string_agg(common.fn_code_name('DOCUMENT_TYPE', d.document_type), ', ' ORDER BY d.document_type)
    FROM claim.claim_document d WHERE d.claim_id = i.claim_id
    UNION ALL
    SELECT s.assessed_at, 3, s.assessment_seq || '차 심사',
           concat_ws(' / ', common.fn_code_name('CLAIM_ASSESSMENT_TYPE', s.assessment_type),
                            common.fn_code_name('CLAIM_ASSESSMENT_RESULT', s.assessment_result), s.comments)
    FROM claim.claim_assessment s WHERE s.claim_id = i.claim_id
    UNION ALL
    SELECT v.start_date::timestamptz, 4, '조사', common.fn_code_name('INVESTIGATION_TYPE', v.investigation_type) || ' / ' || v.result_summary
    FROM claim.claim_investigation v WHERE v.claim_id = i.claim_id
    UNION ALL
    SELECT p.paid_at, 5, '지급',
           common.fn_code_name('CLAIM_PAYMENT_TYPE', p.payment_type) || ' ' || to_char(p.net_amount, 'FM999,999,999,999') || '원 ('
           || common.fn_code_name('CLAIM_PAYMENT_STATUS', p.payment_status) || ')'
    FROM claim.claim_payment p WHERE p.claim_id = i.claim_id
) t
ORDER BY t.일시, t.ord;

-- [08-04] 처리 지연 청구 (영업일 기준)
-- 용도: 지급 기한 관리. 기준일수는 회사 기준에 맞게 바꾼다(예시: 일반 3영업일, 조사 10영업일)
SELECT c.claim_no AS 청구번호, common.fn_code_name('CLAIM_TYPE', c.claim_type) AS 유형, common.fn_code_name('CLAIM_STATUS', c.claim_status) AS 상태,
       c.receipt_date AS 접수일, b.bizdays AS 경과영업일,
       c.claimed_amount AS 청구액, u.user_name AS 담당자
FROM claim.claim c
LEFT JOIN common.app_user u ON u.user_id = c.adjuster_user_id
CROSS JOIN LATERAL (SELECT count(*) AS bizdays FROM generate_series(c.receipt_date + 1, DATE '2026-09-15', interval '1 day') g
    WHERE extract(isodow FROM g) < 6) b
WHERE c.claim_status IN ('01','02','03')
  AND b.bizdays > CASE WHEN c.claim_status = '03' THEN 10 ELSE 3 END
ORDER BY b.bizdays DESC, c.claimed_amount DESC
LIMIT 30;

-- [08-05] 서류 미비 청구
-- 용도: 추가 서류 요청 대상
SELECT c.claim_no AS 청구번호, c.receipt_date AS 접수일, common.fn_code_name('CLAIM_STATUS', c.claim_status) AS 상태, count(*) AS 접수서류,
       count(*) FILTER (WHERE d.verified_yn = 'N') AS 미검증서류,
       string_agg(common.fn_code_name('DOCUMENT_TYPE', d.document_type), ', ') FILTER (WHERE d.verified_yn = 'N') AS 미검증목록
FROM claim.claim c JOIN claim.claim_document d ON d.claim_id = c.claim_id
WHERE c.claim_status IN ('01','02','03')
GROUP BY c.claim_id, c.claim_no, c.receipt_date, c.claim_status
HAVING count(*) FILTER (WHERE d.verified_yn = 'N') > 0
ORDER BY c.receipt_date
LIMIT 30;

-- [08-06] 청구유형별 지급률과 처리일수
-- 용도: 지급 심사 현황 보고
SELECT common.fn_code_name('CLAIM_TYPE', c.claim_type) AS 청구유형, count(*) AS 결정건수,
       round(100.0 * count(*) FILTER (WHERE c.claim_status = '05') / count(*), 1) AS "전액지급(%)",
       round(100.0 * count(*) FILTER (WHERE c.claim_status = '07') / count(*), 1) AS "일부지급(%)",
       round(100.0 * count(*) FILTER (WHERE c.claim_status = '06') / count(*), 1) AS "부지급(%)",
       round(avg(c.decision_date - c.receipt_date), 1) AS 평균처리일, round(avg(c.paid_amount) FILTER (WHERE c.paid_amount > 0)) AS 평균지급액
FROM claim.claim c
WHERE c.claim_status IN ('05','06','07') AND c.receipt_date >= DATE '2025-09-15'
GROUP BY c.claim_type ORDER BY 결정건수 DESC;

-- [08-07] 부지급 사유 분석
-- 용도: 민원 예방, 약관 안내 개선
SELECT common.fn_code_name('REJECTION_REASON', cc.rejection_reason_code) AS 부지급사유, count(*) AS 건수,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS "비중(%)", sum(cc.claimed_amount) AS 청구액,
       count(m.complaint_id) AS 민원발생, round(100.0 * count(m.complaint_id) / count(*), 1) AS "민원전환율(%)"
FROM claim.claim_coverage cc
JOIN claim.claim c ON c.claim_id = cc.claim_id AND c.claim_status = '06'
LEFT JOIN service.complaint m ON m.claim_id = c.claim_id
WHERE c.receipt_date >= DATE '2025-01-01'
GROUP BY cc.rejection_reason_code ORDER BY 건수 DESC;

-- [08-08] 지급 실패 · 반환 건 (재지급 대상)
-- 용도: 계좌 확인 후 재지급
SELECT p.paid_at::date AS 지급일, c.claim_no AS 청구번호, cu.customer_name AS 수령인, p.net_amount AS 금액,
       common.fn_code_name('BANK_CODE', p.bank_code) AS 은행, common.fn_code_name('CLAIM_PAYMENT_STATUS', p.payment_status) AS 상태
FROM claim.claim_payment p
JOIN claim.claim c ON c.claim_id = p.claim_id
JOIN customer.customer cu ON cu.customer_id = p.payee_customer_id
WHERE p.payment_status IN ('02','03') AND p.paid_at >= TIMESTAMPTZ '2025-09-15'
ORDER BY p.paid_at DESC
LIMIT 30;

-- [08-09] 단기간 다수 청구 피보험자
-- 용도: 이상 청구 탐지 (최근 1년간 3건 이상)
SELECT cu.customer_no AS 고객번호, cu.customer_name AS 피보험자, count(*) AS 청구건수, count(DISTINCT c.policy_id) AS 관련계약,
       count(DISTINCT c.hospital_name) AS 병원수, sum(c.claimed_amount) AS 청구액합계,
       bool_or(c.fraud_suspicion_yn = 'Y') AS 사기의심이력, string_agg(DISTINCT c.diagnosis_code, ', ') AS 진단코드
FROM claim.claim c JOIN customer.customer cu ON cu.customer_id = c.insured_customer_id
WHERE c.receipt_date >= DATE '2025-09-15' AND c.claim_type NOT IN ('01','06')
GROUP BY cu.customer_id, cu.customer_no, cu.customer_name
HAVING count(*) >= 3
ORDER BY 청구건수 DESC, 청구액합계 DESC
LIMIT 30;

-- [08-10] 가입 1년 이내 고액 청구
-- 용도: 조기 사고 심사(고지의무 확인 대상)
SELECT c.claim_no AS 청구번호, p.policy_no AS 증권번호, p.contract_date AS 계약일, c.accident_date AS 사고일,
       c.accident_date - p.contract_date AS 경과일, common.fn_code_name('CLAIM_TYPE', c.claim_type) AS 유형, c.diagnosis_code AS 진단,
       c.claimed_amount AS 청구액,
       common.fn_code_name('CLAIM_STATUS', c.claim_status) AS 상태,
       (SELECT count(*) FROM underwriting.health_disclosure d WHERE d.application_id = p.application_id AND d.answer_yn = 'Y') AS 고지사항수
FROM claim.claim c JOIN policy.policy p ON p.policy_id = c.policy_id
WHERE c.accident_date - p.contract_date < 365 AND c.claimed_amount >= 30000000 AND c.receipt_date >= DATE '2025-09-15'
ORDER BY c.claimed_amount DESC, 경과일
LIMIT 30;

-- [08-11] 조사 진행 및 결과 현황
-- 용도: 조사 업무 관리
SELECT common.fn_code_name('INVESTIGATION_TYPE', v.investigation_type) AS 조사유형, count(*) AS 전체,
       count(*) FILTER (WHERE v.end_date IS NULL) AS 진행중, round(avg(v.end_date - v.start_date), 1) AS 평균조사일,
       round(100.0 * count(*) FILTER (WHERE v.result_code IN ('02','03','04')) / NULLIF(count(*) FILTER (WHERE v.end_date IS NOT NULL), 0),
               1) AS "문제발견율(%)",
       sum(c.claimed_amount) FILTER (WHERE v.result_code = '03') AS 사기의심청구액
FROM claim.claim_investigation v JOIN claim.claim c ON c.claim_id = v.claim_id
WHERE v.start_date >= DATE '2025-01-01'
GROUP BY v.investigation_type ORDER BY v.investigation_type;

-- [08-12] 진단코드 상위 순위
-- 용도: 질병 통계
SELECT c.diagnosis_code AS "진단코드(KCD)", count(*) AS 청구건수, count(DISTINCT c.insured_customer_id) AS 환자수,
       round(avg(extract(year FROM age(c.accident_date, i.birth_date)))::numeric, 1) AS 평균나이,
       round(100.0 * count(*) FILTER (WHERE i.gender = 'F') / count(*), 1) AS "여성(%)", sum(c.paid_amount) AS 지급액
FROM claim.claim c JOIN customer.customer i ON i.customer_id = c.insured_customer_id
WHERE c.receipt_date >= DATE '2025-09-15' AND c.diagnosis_code IS NOT NULL
GROUP BY c.diagnosis_code ORDER BY 청구건수 DESC
LIMIT 20;

-- [08-13] 심사자별 처리량
-- 용도: 심사 인력 운영
SELECT u.user_name AS 심사자, count(*) AS 결정건수, round(avg(c.decision_date - c.receipt_date), 1) AS 평균처리일,
       round(100.0 * count(*) FILTER (WHERE c.claim_status = '06') / count(*), 1) AS "부지급률(%)", sum(c.paid_amount) AS 지급액
FROM claim.claim c JOIN common.app_user u ON u.user_id = c.adjuster_user_id
WHERE c.decision_date >= DATE '2026-06-01' AND c.claim_status IN ('05','06','07')
GROUP BY u.user_id, u.user_name ORDER BY 결정건수 DESC
LIMIT 20;
