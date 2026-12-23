-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 12. 고객서비스 · 민원
--  service.contact_history 는 상담일시(contact_at) 월별 파티션 × 고객 해시 서브파티션이다.
-- ============================================================================

-- [12-01] 고객 상담 이력
-- 용도: 전화 수신 시 최근 상담 내용을 띄우는 화면
WITH input AS (SELECT customer_id FROM service.contact_history WHERE contact_at >= TIMESTAMPTZ '2026-08-01' GROUP BY 1
    HAVING count(*) >= 3 ORDER BY 1 LIMIT 1)
SELECT h.contact_at AS 상담일시, common.fn_code_name('CONTACT_CHANNEL', h.channel_code) AS 채널,
       common.fn_code_name('CONTACT_CATEGORY', h.contact_category) AS 유형, h.contact_summary AS 상담내용, u.user_name AS 상담원,
       h.satisfaction_score AS 만족도, h.follow_up_required_yn AS 후속조치
FROM input i
JOIN service.contact_history h ON h.customer_id = i.customer_id
LEFT JOIN common.app_user u ON u.user_id = h.handled_by
WHERE h.contact_at >= TIMESTAMPTZ '2026-03-01'
ORDER BY h.contact_at DESC;

-- [12-02] 상담 유형 × 채널 건수 (최근 1개월)
-- 용도: 채널별 문의 구성
SELECT common.fn_code_name('CONTACT_CATEGORY', h.contact_category) AS 상담유형, count(*) AS 전체,
       count(*) FILTER (WHERE h.channel_code = '01') AS 인바운드, count(*) FILTER (WHERE h.channel_code = '02') AS 아웃바운드,
       count(*) FILTER (WHERE h.channel_code IN ('03','04')) AS 챗봇채팅,
       count(*) FILTER (WHERE h.channel_code = '05') AS 방문, count(*) FILTER (WHERE h.channel_code = '06') AS 모바일앱,
       round(avg(h.handle_duration_sec) / 60.0, 1) AS 평균처리분, round(avg(h.satisfaction_score), 2) AS 만족도
FROM service.contact_history h
WHERE h.contact_at >= TIMESTAMPTZ '2026-08-15' AND h.contact_at < TIMESTAMPTZ '2026-09-16'
GROUP BY h.contact_category ORDER BY 전체 DESC;

-- [12-03] 후속조치 대기 상담
-- 용도: 콜백 대상. 경과일이 오래된 건부터
SELECT h.contact_at AS 상담일시, DATE '2026-09-15' - h.contact_at::date AS 경과일, c.customer_name AS 고객, t.contact_value AS 휴대폰,
       common.fn_code_name('CONTACT_CATEGORY', h.contact_category) AS 유형, h.contact_summary AS 내용, u.user_name AS 담당
FROM service.contact_history h
JOIN customer.customer c ON c.customer_id = h.customer_id
LEFT JOIN customer.customer_contact t ON t.customer_id = c.customer_id AND t.is_primary
LEFT JOIN common.app_user u ON u.user_id = h.handled_by
WHERE h.follow_up_required_yn = 'Y' AND h.contact_at >= TIMESTAMPTZ '2026-09-01'
  -- 이후 아웃바운드 콜이 없음
  AND NOT EXISTS (SELECT 1 FROM service.contact_history n
      WHERE n.customer_id = h.customer_id AND n.contact_at > h.contact_at AND n.contact_at >= TIMESTAMPTZ '2026-09-01' AND n.channel_code = '02')
ORDER BY h.contact_at
LIMIT 50;

-- [12-04] 상담원 실적
-- 용도: 상담원별 처리량·평균 처리시간·만족도 (최근 1개월, 20건 이상)
SELECT u.user_name AS 상담원, count(*) AS 처리건수, round(avg(h.handle_duration_sec) / 60.0, 1) AS 평균처리분,
       round(avg(h.satisfaction_score), 2) AS 만족도,
       round(100.0 * count(*) FILTER (WHERE h.satisfaction_score <= 2) / NULLIF(count(h.satisfaction_score), 0), 1) AS "불만족(%)",
       round(100.0 * count(*) FILTER (WHERE h.follow_up_required_yn = 'Y') / count(*), 1) AS "후속필요(%)"
FROM service.contact_history h JOIN common.app_user u ON u.user_id = h.handled_by
WHERE h.contact_at >= TIMESTAMPTZ '2026-08-15' AND h.contact_at < TIMESTAMPTZ '2026-09-16'
GROUP BY u.user_id, u.user_name HAVING count(*) >= 20
ORDER BY 만족도 DESC NULLS LAST, 처리건수 DESC
LIMIT 30;

-- [12-05] 요일 · 시간대별 상담량
-- 용도: 상담 인력 배치
SELECT (ARRAY['월','화','수','목','금','토','일'])[extract(isodow FROM h.contact_at)::int] AS 요일, count(*) AS 전체,
       count(*) FILTER (WHERE extract(hour FROM h.contact_at) = 9) AS "09시", count(*) FILTER (WHERE extract(hour FROM h.contact_at) = 10) AS "10시",
       count(*) FILTER (WHERE extract(hour FROM h.contact_at) = 11) AS "11시",
       count(*) FILTER (WHERE extract(hour FROM h.contact_at) BETWEEN 12 AND 13) AS "12~13시",
       count(*) FILTER (WHERE extract(hour FROM h.contact_at) BETWEEN 14 AND 15) AS "14~15시",
       count(*) FILTER (WHERE extract(hour FROM h.contact_at) >= 16) AS "16시이후"
FROM service.contact_history h
WHERE h.contact_at >= TIMESTAMPTZ '2026-07-01' AND h.contact_at < TIMESTAMPTZ '2026-09-01'
GROUP BY extract(isodow FROM h.contact_at) ORDER BY extract(isodow FROM h.contact_at);

-- [12-06] 민원 현황 (유형 × 처리상태)
-- 용도: 민원 관리 총괄표
SELECT common.fn_code_name('COMPLAINT_TYPE', m.complaint_type) AS 민원유형, count(*) AS 전체,
       count(*) FILTER (WHERE m.complaint_status IN ('01','02')) AS 처리중, count(*) FILTER (WHERE m.complaint_status = '03') AS 완료,
       count(*) FILTER (WHERE m.complaint_status = '04') AS 이관,
       count(*) FILTER (WHERE m.receipt_channel = '02') AS 금감원접수, count(*) FILTER (WHERE m.severity = '03') AS 긴급,
       round(avg(m.completed_at::date - m.received_at::date), 1) AS 평균처리일
FROM service.complaint m
WHERE m.received_at >= TIMESTAMPTZ '2026-01-01'
GROUP BY m.complaint_type ORDER BY 전체 DESC;

-- [12-07] 처리기한 임박 민원
-- 용도: 담당자 독려. 남은 일수가 적은 순(음수면 기한 초과)
SELECT m.complaint_no AS 민원번호, common.fn_code_name('COMPLAINT_TYPE', m.complaint_type) AS 유형,
       common.fn_code_name('COMPLAINT_CHANNEL', m.receipt_channel) AS 접수경로, common.fn_code_name('SEVERITY', m.severity) AS 중요도,
       m.received_at::date AS 접수일, m.due_date AS 처리기한, m.due_date - DATE '2026-09-15' AS 남은일수,
       c.customer_name AS 고객, u.user_name AS 담당자
FROM service.complaint m
JOIN customer.customer c ON c.customer_id = m.customer_id
LEFT JOIN common.app_user u ON u.user_id = m.handler_user_id
WHERE m.complaint_status IN ('01','02')
ORDER BY m.due_date, m.severity DESC
LIMIT 30;

-- [12-08] 월별 민원 추이와 환산건수
-- 용도: 감독당국 비교 지표. 보유계약 10만 건당 민원 건수
WITH m AS (SELECT date_trunc('month', received_at)::date AS ym, count(*) AS cnt, count(*) FILTER (WHERE receipt_channel = '02') AS fss
    FROM service.complaint WHERE received_at >= TIMESTAMPTZ '2025-09-01' AND received_at < TIMESTAMPTZ '2026-09-01' GROUP BY 1)
SELECT to_char(m.ym, 'YYYY-MM') AS 월, m.cnt AS 민원, m.fss AS 금감원접수, p.inforce AS 월말보유계약,
       round(100000.0 * m.cnt / p.inforce, 1) AS "10만건당"
FROM m
CROSS JOIN LATERAL (SELECT count(*) AS inforce FROM policy.policy p
    WHERE p.contract_date < m.ym + interval '1 month' AND p.policy_status <> '07'
      AND COALESCE(CASE WHEN p.reinstatement_count = 0 THEN p.lapse_date END, p.termination_date, DATE '9999-12-31') >= m.ym + interval '1 month') p
ORDER BY m.ym;

-- [12-09] 반복 민원 고객
-- 용도: 집중 관리 대상 (최근 2년 2건 이상)
SELECT c.customer_no AS 고객번호, c.customer_name AS 고객, count(*) AS 민원건수, max(m.received_at)::date AS 최근접수,
       string_agg(DISTINCT common.fn_code_name('COMPLAINT_TYPE', m.complaint_type), ', ') AS 민원유형
FROM service.complaint m JOIN customer.customer c ON c.customer_id = m.customer_id
WHERE m.received_at >= TIMESTAMPTZ '2024-09-15'
GROUP BY c.customer_id, c.customer_no, c.customer_name HAVING count(*) >= 2
ORDER BY 민원건수 DESC, 최근접수 DESC
LIMIT 30;

-- [12-10] 해지·환급금 문의 후 실제 해지율
-- 용도: 해지방어 콜 효과 측정. 문의한 계약자의 90일 이내 해지 비율을 전체 계약자와 비교
WITH inq AS (SELECT DISTINCT h.customer_id FROM service.contact_history h
    WHERE h.contact_category = '05' AND h.contact_at >= TIMESTAMPTZ '2026-04-01' AND h.contact_at < TIMESTAMPTZ '2026-06-01'),
base AS (SELECT p.policy_id, p.policyholder_customer_id AS cid, p.policy_status, p.termination_date FROM policy.policy p
    WHERE p.contract_date < DATE '2026-04-01'
      AND COALESCE(CASE WHEN p.reinstatement_count = 0 THEN p.lapse_date END, p.termination_date, DATE '9999-12-31') >= DATE '2026-06-01')
SELECT CASE WHEN i.customer_id IS NOT NULL THEN '해지·환급금 문의 고객' ELSE '그 외 고객' END AS 구분, count(*) AS 보유계약,
       count(*) FILTER (WHERE b.policy_status = '04' AND b.termination_date < DATE '2026-08-30') AS 해지,
       round(100.0 * count(*) FILTER (WHERE b.policy_status = '04' AND b.termination_date < DATE '2026-08-30') / count(*), 2) AS "90일내해지율(%)"
FROM base b LEFT JOIN inq i ON i.customer_id = b.cid
GROUP BY 1 ORDER BY 1 DESC;

-- [12-11] 민원이 발생한 부지급 청구
-- 용도: 부지급 결정과 민원 연결 확인, 재심사 검토 대상
SELECT m.complaint_no AS 민원번호, m.received_at::date AS 접수일, cl.claim_no AS 청구번호,
       common.fn_code_name('CLAIM_TYPE', cl.claim_type) AS 청구유형, cl.claimed_amount AS 청구액,
       common.fn_code_name('REJECTION_REASON', r.reason) AS 부지급사유,
       common.fn_code_name('COMPLAINT_STATUS', m.complaint_status) AS 민원상태, m.resolution_summary AS 처리결과
FROM service.complaint m
JOIN claim.claim cl ON cl.claim_id = m.claim_id AND cl.claim_status = '06'
LEFT JOIN LATERAL (SELECT min(cc.rejection_reason_code) AS reason FROM claim.claim_coverage cc WHERE cc.claim_id = cl.claim_id) r ON true
WHERE m.received_at >= TIMESTAMPTZ '2026-06-01'
ORDER BY cl.claimed_amount DESC
LIMIT 30;
