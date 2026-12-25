-- ============================================================================
--  lifeins 업무 샘플 쿼리 : 14. 디지털채널 (온라인 청약 · 회원 · 결제 · 문의)
--  기준일(오늘) = 2026-09-15. 운영 데이터에 쓸 때는 current_date 로 바꾼다.
-- ============================================================================

-- [14-01] 월별 온라인 청약 퍼널
-- 용도: 보험료 계산에서 계약까지 단계별 건수와 최종 전환율
SELECT to_char(month, 'YYYY-MM') AS 월, quotes AS 보험료계산, drafts AS 청약서작성, submitted AS 제출, contracted AS 계약,
       round(100.0 * contracted / NULLIF(quotes, 0), 1) AS "계산→계약(%)"
FROM digital.v_funnel_monthly ORDER BY month;

-- [14-02] 청약서 단계별 이탈률
-- 용도: 어느 화면에서 그만두는지
SELECT s.code AS 단계, s.code_name AS 화면, count(*) FILTER (WHERE d.current_step >= s.code::int) AS 도달,
       count(*) FILTER (WHERE d.current_step = s.code::int AND d.draft_status = '03') AS 이탈,
       round(100.0 * count(*) FILTER (WHERE d.current_step = s.code::int AND d.draft_status = '03') / NULLIF(count(*) FILTER (WHERE d.current_step >= s.code::int), 0), 1) AS "이탈률(%)"
FROM common.code s CROSS JOIN digital.application_draft d
WHERE s.code_group_id = 'DRAFT_STEP' AND d.started_at >= TIMESTAMPTZ '2026-03-15' GROUP BY s.code, s.code_name ORDER BY s.code;

-- [14-03] 상품별 설계 → 청약 전환율
-- 용도: 계산만 하고 떠나는 비율이 높은 상품 찾기
SELECT v.display_name AS 상품, count(*) AS 설계, count(*) FILTER (WHERE q.quote_status = '03') AS 청약전환,
       round(100.0 * count(*) FILTER (WHERE q.quote_status = '03') / count(*), 1) AS "전환율(%)", round(avg(q.total_premium) FILTER (WHERE q.payment_frequency = '01')) AS 평균월보험료
FROM digital.premium_quote q JOIN digital.product_display v ON v.product_id = q.product_id GROUP BY v.display_name ORDER BY 4 DESC;

-- [14-04] 접속채널별 계약과 평균 보험료
-- 용도: PC웹 · 모바일웹 · 앱 비교(최근 12개월)
SELECT common.fn_code_name('ACCESS_CHANNEL', d.access_channel) AS 접속채널, count(*) AS 제출, count(p.policy_id) AS 계약, round(avg(p.annualized_premium / 12)) AS 월환산보험료
FROM digital.application_draft d LEFT JOIN policy.policy p ON p.application_id = d.application_id WHERE d.draft_status = '02' GROUP BY d.access_channel ORDER BY 1;

-- [14-05] 연도별 신계약의 온라인 비중
-- 용도: 채널 전환 추이. 건수와 연환산보험료 기준
SELECT extract(year FROM contract_date)::int AS 연도, count(*) AS 신계약, round(100.0 * count(*) FILTER (WHERE channel_type = '05') / count(*), 1) AS "온라인 건수(%)",
       round(100.0 * sum(annualized_premium) FILTER (WHERE channel_type = '05') / sum(annualized_premium), 1) AS "온라인 보험료(%)"
FROM policy.policy WHERE policy_status <> '07' GROUP BY 1 ORDER BY 1;

-- [14-06] 월별 회원 가입
-- 용도: 가입 채널별 신규 회원과 누적 회원
SELECT to_char(m, 'YYYY-MM') AS 월, sum(n) AS 신규회원, sum(n) FILTER (WHERE join_channel = '03') AS 앱가입, sum(sum(n)) OVER (ORDER BY m) AS 누적회원
FROM (SELECT date_trunc('month', joined_at) AS m, join_channel, count(*) AS n FROM digital.online_account GROUP BY 1, 2) x GROUP BY m ORDER BY m DESC LIMIT 24;

-- [14-07] 로그인 실패가 잦은 계정
-- 용도: 계정 탈취 시도 점검(최근 90일)
SELECT a.login_id AS 로그인ID, count(*) AS 시도, count(*) FILTER (WHERE h.result_code <> '00') AS 실패, count(DISTINCT h.client_ip) AS 접속IP수, max(h.logged_in_at) AS 마지막시도
FROM digital.login_history h JOIN digital.online_account a USING (account_id) WHERE h.logged_in_at >= TIMESTAMPTZ '2026-06-15'
GROUP BY a.login_id HAVING count(*) FILTER (WHERE h.result_code <> '00') >= 1 ORDER BY 3 DESC, 5 DESC LIMIT 20;

-- [14-08] 유지 계약이 있는데 오래 접속하지 않은 회원
-- 용도: 재방문 안내 대상(1년 이상 미접속)
SELECT a.login_id AS 로그인ID, c.customer_name AS 고객, a.last_login_at::date AS 최종접속, count(p.policy_id) AS 유지계약, sum(p.annualized_premium / 12)::bigint AS 월보험료
FROM digital.online_account a JOIN customer.customer c USING (customer_id) JOIN policy.policy p ON p.policyholder_customer_id = c.customer_id AND p.policy_status = '01'
WHERE a.account_status = '01' AND a.last_login_at < TIMESTAMPTZ '2025-09-15' GROUP BY 1, 2, 3 ORDER BY 5 DESC LIMIT 20;

-- [14-09] 온라인결제 실패율과 사유
-- 용도: 결제수단별 품질
SELECT common.fn_code_name('PAYMENT_TXN_METHOD', payment_method) AS 결제수단, count(*) AS 요청, count(*) FILTER (WHERE txn_status = '02') AS 실패,
       round(100.0 * count(*) FILTER (WHERE txn_status = '02') / count(*), 2) AS "실패율(%)", mode() WITHIN GROUP (ORDER BY result_message) FILTER (WHERE txn_status = '02') AS 주요사유
FROM billing.payment_transaction WHERE requested_at >= TIMESTAMPTZ '2025-09-16' GROUP BY payment_method ORDER BY 1;

-- [14-10] 1:1문의 유형별 건수와 답변 시간
-- 용도: 상담 인력 배치, FAQ 보강 대상
SELECT common.fn_code_name('CONTACT_CATEGORY', inquiry_category) AS 유형, count(*) AS 문의, count(*) FILTER (WHERE inquiry_status = '01') AS 답변대기,
       round(avg(extract(epoch FROM answered_at - inquired_at) / 3600)::numeric, 1) AS 평균답변시간
FROM digital.inquiry WHERE inquired_at >= TIMESTAMPTZ '2025-09-16' GROUP BY inquiry_category ORDER BY 2 DESC;

-- [14-11] 알림 확인율
-- 용도: 유형별로 회원이 얼마나 읽는지
SELECT common.fn_code_name('NOTIFICATION_TYPE', notification_type) AS 유형, count(*) AS 발송, round(100.0 * count(read_at) / count(*), 1) AS "확인율(%)",
       round(avg(extract(epoch FROM read_at - sent_at) / 3600)::numeric, 1) AS 평균확인시간
FROM digital.notification GROUP BY notification_type ORDER BY 1;

-- [14-12] 채널별 자동심사 비율과 심사 기간
-- 용도: 온라인 자동심사 효과(최근 12개월 결정분)
SELECT CASE WHEN a.channel_type = '05' THEN '온라인' ELSE '대면·TM 등' END AS 구분, count(*) AS 결정, round(100.0 * count(*) FILTER (WHERE d.decision_type = '01') / count(*), 1) AS "자동심사(%)",
       round(avg(a.decision_date - a.application_date), 1) AS 평균소요일, round(100.0 * count(*) FILTER (WHERE a.application_status = '05') / count(*), 1) AS "거절(%)"
FROM underwriting.application a JOIN underwriting.underwriting_decision d ON d.application_id = a.application_id AND d.decision_seq = 1
WHERE a.decision_date > DATE '2025-09-15' GROUP BY 1 ORDER BY 1;
