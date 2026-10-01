-- ============================================================================
--  lifeins : 생명보험사 업무 테스트용 데모 데이터베이스
--  04. 대량 업무 데이터 생성 (스케일팩터 :sf, SF=1 ≈ 10GB)
--
--  psql -v sf=1 -v reserve_months=6 -f 04_generate_data.sql
--    sf             : 데이터 규모 배수 (0.01 ~ 10). 고객 58만 × sf, 계약 약 81만 × sf
--    reserve_months : 책임준비금 월말 스냅샷 개월 수 (기본 6)
--
--  생성 원칙
--    - 모든 난수는 setseed 로 재현 가능 (병렬 쿼리 비활성화)
--    - 행별 난수는 반드시 외부 컬럼을 참조하는 LATERAL 서브쿼리에서 산출 후 조인
--    - 대량 이력 테이블은 파티션 윈도우(2019-01~ / 2024-01~) 안에서만 생성
-- ============================================================================
\set ON_ERROR_STOP on
\if :{?sf}
\else
\set sf 1
\endif
\if :{?reserve_months}
\else
\set reserve_months 6
\endif
\timing on
SET client_min_messages = warning;
SET timezone TO 'Asia/Seoul';
SET max_parallel_workers_per_gather = 0;
SET work_mem = '256MB';
SET maintenance_work_mem = '512MB';
SET synchronous_commit = off;
SELECT setseed(0.7373);

-- 규모 파라미터 계산
SELECT (580000 * :sf)::bigint                        AS n_cust,
       (580000 * :sf * 0.12)::bigint                 AS n_child,
       (580000 * :sf * 0.86)::bigint                 AS n_adult,
       (970000 * :sf)::bigint                        AS n_app,
       (1200000 * :sf)::bigint                       AS n_cust_change,
       (1750000 * :sf)::bigint                       AS n_contact,
       (2400000 * :sf)::bigint                       AS n_audit,
       (1750000 * :sf)::bigint                       AS n_pda
\gset
\echo '규모: 고객' :n_cust ', 청약' :n_app
DROP TABLE IF EXISTS gen.param;
CREATE TABLE gen.param AS
SELECT :sf::numeric AS sf, :reserve_months::int AS reserve_months, :n_cust::bigint AS n_cust, :n_child::bigint AS n_child, :n_adult::bigint AS n_adult, :n_app::bigint AS n_app,
       :n_cust_change::bigint AS n_cust_change, :n_contact::bigint AS n_contact, :n_audit::bigint AS n_audit, :n_pda::bigint AS n_pda;

-- 자주 쓰는 풀(pool) 테이블 ---------------------------------------------------
CREATE TABLE gen.region_pool AS
SELECT row_number() OVER () AS idx, r.region_code, r.sido_name, r.sigungu_name, r.zip_prefix
FROM common.region r, generate_series(1, CASE r.region_group WHEN '01' THEN 5 WHEN '04' THEN 2 ELSE 1 END) g;
SELECT count(*) AS n_region_pool FROM gen.region_pool \gset

CREATE TABLE gen.job_pool AS
SELECT row_number() OVER () AS idx, code AS job_code, attr1::smallint AS risk_grade
FROM common.code c, generate_series(1, CASE c.code WHEN 'A01' THEN 22 WHEN 'B01' THEN 10 WHEN 'B02' THEN 10 WHEN 'F02' THEN 9 WHEN 'C01' THEN 8 WHEN 'J01' THEN 6 WHEN 'F03' THEN 6
                                                  WHEN 'L01' THEN 5 WHEN 'A02' THEN 4 WHEN 'A03' THEN 4 WHEN 'K01' THEN 4 WHEN 'I01' THEN 3 WHEN 'C02' THEN 3 WHEN 'D01' THEN 2 ELSE 1 END) g
WHERE c.code_group_id = 'JOB_CODE' AND c.code <> 'F01';
SELECT count(*) AS n_job_pool FROM gen.job_pool \gset

-- 모집인 풀: 2019년 이후 활동 가능한 모집인 (활동기간 lo~hi), 실적 편중을 위해 무작위 정렬
CREATE TABLE gen.agent_pool AS
SELECT row_number() OVER (ORDER BY random()) AS idx, a.agent_id, a.org_id, a.channel_type,
       GREATEST(a.appointment_date, DATE '2019-01-01') AS lo,
       LEAST(COALESCE(a.termination_date, gen.as_of()), gen.as_of()) AS hi
FROM sales.agent a
WHERE LEAST(COALESCE(a.termination_date, gen.as_of()), gen.as_of()) >= GREATEST(a.appointment_date, DATE '2019-01-01');
SELECT count(*) AS n_agent_pool FROM gen.agent_pool \gset

-- 채널별 상품 풀(각 100개): 채널 특성 반영
CREATE TABLE gen.product_pool AS
WITH w AS (
  SELECT ch, p.product_id,
         CASE ch
           WHEN '01' THEN CASE p.product_code WHEN 'WL001' THEN 12 WHEN 'WL002' THEN 8 WHEN 'WL003' THEN 2 WHEN 'TL001' THEN 4 WHEN 'TL002' THEN 3 WHEN 'CI001' THEN 6 WHEN 'HL001' THEN 7 WHEN 'HL002' THEN 6
                              WHEN 'CA001' THEN 7 WHEN 'CA002' THEN 4 WHEN 'AN001' THEN 5 WHEN 'AN002' THEN 1 WHEN 'AN003' THEN 3 WHEN 'SV001' THEN 3 WHEN 'SV002' THEN 2 WHEN 'VL001' THEN 4 WHEN 'VL002' THEN 2
                              WHEN 'CH001' THEN 5 WHEN 'CH002' THEN 4 WHEN 'MD001' THEN 4 WHEN 'DT001' THEN 2 WHEN 'LT001' THEN 2 WHEN 'SN001' THEN 2 WHEN 'SN002' THEN 1 WHEN 'PA001' THEN 1 ELSE 0 END
           WHEN '02' THEN CASE p.product_code WHEN 'WL001' THEN 10 WHEN 'WL002' THEN 12 WHEN 'TL001' THEN 5 WHEN 'TL002' THEN 4 WHEN 'CI001' THEN 5 WHEN 'HL001' THEN 8 WHEN 'HL002' THEN 8 WHEN 'CA001' THEN 8 WHEN 'CA002' THEN 6
                              WHEN 'AN001' THEN 3 WHEN 'AN003' THEN 3 WHEN 'SV001' THEN 2 WHEN 'VL001' THEN 4 WHEN 'VL002' THEN 2 WHEN 'CH001' THEN 5 WHEN 'CH002' THEN 5 WHEN 'MD001' THEN 4 WHEN 'DT001' THEN 2 WHEN 'LT001' THEN 2 WHEN 'SN001' THEN 2 ELSE 0 END
           WHEN '03' THEN CASE p.product_code WHEN 'BK001' THEN 40 WHEN 'BK002' THEN 30 WHEN 'SV001' THEN 10 WHEN 'AN001' THEN 10 WHEN 'AN002' THEN 5 WHEN 'VL002' THEN 5 ELSE 0 END
           WHEN '04' THEN CASE p.product_code WHEN 'CA001' THEN 25 WHEN 'CA002' THEN 15 WHEN 'HL001' THEN 15 WHEN 'DT001' THEN 15 WHEN 'SN001' THEN 12 WHEN 'SN002' THEN 8 WHEN 'TL001' THEN 5 WHEN 'LT001' THEN 5 ELSE 0 END
           WHEN '05' THEN CASE p.product_code WHEN 'DR001' THEN 40 WHEN 'DR002' THEN 35 WHEN 'MD001' THEN 20 WHEN 'SV001' THEN 5 ELSE 0 END
           WHEN '06' THEN CASE p.product_code WHEN 'GR001' THEN 60 WHEN 'GR002' THEN 40 ELSE 0 END
         END AS w
  FROM product.product p CROSS JOIN unnest(ARRAY['01','02','03','04','05','06']) ch
)
SELECT ch AS channel_type, product_id, row_number() OVER (PARTITION BY ch ORDER BY product_id, g) AS idx
FROM w, generate_series(1, w) g WHERE w > 0;
-- 각 채널 정확히 100개 검증
DO $$ DECLARE r record; BEGIN
  FOR r IN SELECT channel_type, count(*) c FROM gen.product_pool GROUP BY 1 LOOP
    IF r.c <> 100 THEN RAISE EXCEPTION 'product_pool channel % has % rows (expected 100)', r.channel_type, r.c; END IF;
  END LOOP; END $$;

CREATE TABLE gen.bank_pool AS SELECT row_number() OVER () idx, code AS bank_code, code_name AS bank_name FROM common.code WHERE code_group_id = 'BANK_CODE' AND attr1 = 'BANK';
CREATE TABLE gen.card_pool AS SELECT row_number() OVER () idx, code AS bank_code, code_name AS bank_name FROM common.code WHERE code_group_id = 'BANK_CODE' AND attr1 = 'CARD';
CREATE TABLE gen.user_pool AS SELECT row_number() OVER (PARTITION BY role_code ORDER BY user_id) idx, role_code, user_id FROM common.app_user;
CREATE TABLE gen.user_cnt AS SELECT role_code, count(*) cnt FROM gen.user_pool GROUP BY 1;
SELECT cnt AS n_uw FROM gen.user_cnt WHERE role_code = 'UNDERWRITER' \gset
SELECT cnt AS n_adj FROM gen.user_cnt WHERE role_code = 'CLAIM_ADJUSTER' \gset
SELECT cnt AS n_cs FROM gen.user_cnt WHERE role_code = 'CS_AGENT' \gset
SELECT cnt AS n_inv FROM gen.user_cnt WHERE role_code = 'INVESTIGATOR' \gset
SELECT cnt AS n_branch_staff FROM gen.user_cnt WHERE role_code = 'BRANCH_STAFF' \gset
SELECT count(*) AS n_users FROM common.app_user \gset
CREATE TABLE gen.user_all AS SELECT row_number() OVER (ORDER BY user_id) idx, user_id, role_code FROM common.app_user;
CREATE TABLE gen.diag_pool AS SELECT row_number() OVER (PARTITION BY claim_type ORDER BY code) idx, claim_type, code, name, accident_type FROM gen.diagnosis;
INSERT INTO gen.diag_pool SELECT row_number() OVER () , '11', c, n, '01' FROM (VALUES ('K02.1','치아우식(상아질)'),('K04.7','치근단농양'),('K08.1','치아상실'),('K05.3','만성치주염')) v(c,n);
CREATE TABLE gen.diag_cnt AS SELECT claim_type, count(*) cnt FROM gen.diag_pool GROUP BY 1;
CREATE TABLE gen.hosp_pool AS SELECT row_number() OVER () idx, name FROM gen.hospital;
SELECT count(*) AS n_hosp FROM gen.hosp_pool \gset
CREATE TABLE gen.apt_name (name text);
INSERT INTO gen.apt_name SELECT unnest(string_to_array('래미안,자이,푸르지오,힐스테이트,더샵,e편한세상,아이파크,롯데캐슬,SK뷰,센트럴파크,한신휴플러스,우성,현대,삼성,주공,대림,벽산,두산위브,코오롱하늘채,호반베르디움,중흥S클래스,한라비발디,금호어울림,반도유보라,쌍용예가', ','));
SELECT array_agg(name) AS apt_arr FROM gen.apt_name \gset
SELECT array_agg(name) AS road_arr FROM gen.road_name \gset

-- ============================================================================
-- 1. 고객 (어린이 12% | 성인 86% | 법인 2%  — ID 블록으로 구분)
-- ============================================================================
\echo '1. 고객 생성'
INSERT INTO customer.customer (customer_id, customer_no, customer_type, customer_name, resident_no_hash, resident_no_masked, birth_date, gender,
                               nationality_code, job_code, job_risk_grade, marital_status, smoker_yn, income_band, vip_grade, customer_status, death_date,
                               acquisition_channel, marketing_consent_yn, created_at, updated_at)
SELECT g, 'CU' || lpad(g::text, 10, '0'),
       x.ctype,
       CASE WHEN x.ctype = '02' THEN x.corp_name WHEN x.gender = 'F' THEN np.name_f ELSE np.name_m END,
       CASE WHEN x.ctype = '01' THEN encode(sha256(('RRN-' || g || '-' || x.birth)::bytea), 'hex') END,
       CASE WHEN x.ctype = '01' THEN to_char(x.birth, 'YYMMDD') || '-' || CASE WHEN x.birth >= DATE '2000-01-01' THEN CASE x.gender WHEN 'M' THEN '3' ELSE '4' END ELSE CASE x.gender WHEN 'M' THEN '1' ELSE '2' END END || '******' END,
       CASE WHEN x.ctype = '01' THEN x.birth END,
       CASE WHEN x.ctype = '01' THEN x.gender END,
       CASE WHEN x.r_nat < 0.985 THEN 'KR' ELSE (ARRAY['US','CN','JP','VN','PH'])[1 + floor(x.r_nat * 1000)::int % 5] END,
       CASE WHEN x.ctype = '02' THEN NULL WHEN x.is_child THEN 'F01' ELSE jp.job_code END,
       CASE WHEN x.ctype = '02' THEN NULL WHEN x.is_child THEN 1 ELSE jp.risk_grade END,
       CASE WHEN x.ctype = '02' OR x.is_child THEN NULL
            WHEN x.age < 30 THEN CASE WHEN x.r_mar < 0.82 THEN '01' ELSE '02' END
            WHEN x.age < 45 THEN CASE WHEN x.r_mar < 0.30 THEN '01' WHEN x.r_mar < 0.93 THEN '02' ELSE '03' END
            WHEN x.age < 65 THEN CASE WHEN x.r_mar < 0.08 THEN '01' WHEN x.r_mar < 0.86 THEN '02' WHEN x.r_mar < 0.95 THEN '03' ELSE '04' END
            ELSE CASE WHEN x.r_mar < 0.03 THEN '01' WHEN x.r_mar < 0.72 THEN '02' WHEN x.r_mar < 0.80 THEN '03' ELSE '04' END END,
       CASE WHEN x.ctype = '02' THEN NULL WHEN x.is_child THEN 'N' WHEN x.gender = 'M' THEN CASE WHEN x.r_smk < 0.36 THEN 'Y' ELSE 'N' END ELSE CASE WHEN x.r_smk < 0.06 THEN 'Y' ELSE 'N' END END,
       CASE WHEN x.ctype = '02' OR x.is_child THEN NULL WHEN x.r_inc < 0.25 THEN '01' WHEN x.r_inc < 0.55 THEN '02' WHEN x.r_inc < 0.82 THEN '03' WHEN x.r_inc < 0.95 THEN '04' ELSE '05' END,
       CASE WHEN x.r_vip < 0.88 THEN '01' WHEN x.r_vip < 0.96 THEN '02' WHEN x.r_vip < 0.99 THEN '03' ELSE '04' END,
       CASE WHEN x.ctype = '02' THEN CASE WHEN x.r_sts < 0.97 THEN '01' ELSE '04' END
            WHEN x.r_sts < 0.955 THEN '01' WHEN x.r_sts < 0.985 THEN '02' WHEN x.r_sts < 0.995 AND NOT x.is_child THEN '03' ELSE '04' END,
       CASE WHEN x.ctype = '01' AND NOT x.is_child AND x.r_sts >= 0.985 AND x.r_sts < 0.995 THEN gen.rdate(DATE '2019-06-01', gen.as_of() - 30) END,
       CASE WHEN x.r_ch < 0.50 THEN '01' WHEN x.r_ch < 0.78 THEN '02' WHEN x.r_ch < 0.86 THEN '03' WHEN x.r_ch < 0.93 THEN '04' WHEN x.r_ch < 0.97 THEN '05' ELSE '06' END,
       CASE WHEN x.r_mkt < 0.6 THEN 'Y' ELSE 'N' END,
       x.created, x.created + make_interval(days => floor(random() * 200)::int)
FROM generate_series(1, :n_cust) g
CROSS JOIN LATERAL (
    SELECT g AS k,
           CASE WHEN g > :n_child + :n_adult THEN '02' ELSE '01' END AS ctype,
           g <= :n_child AS is_child,
           CASE WHEN random() < 0.5 THEN 'M' ELSE 'F' END AS gender,
           CASE WHEN g <= :n_child THEN floor(random() * 19)::int ELSE 20 + floor(((random() + random()) / 2) * 60)::int END AS age,
           random() AS r_nat, random() AS r_mar, random() AS r_smk, random() AS r_inc, random() AS r_vip, random() AS r_sts, random() AS r_ch, random() AS r_mkt,
           1 + floor(random() * :n_job_pool)::int AS jidx,
           (SELECT w FROM gen.corp_word ORDER BY random() LIMIT 1) || (SELECT w FROM gen.corp_suffix ORDER BY random() LIMIT 1) AS corp_base,
           (gen.as_of() - make_interval(days => floor(random() * 4000)::int))::timestamptz AS created
) x0
CROSS JOIN LATERAL (
    SELECT x0.*,
           (gen.as_of() - make_interval(years => x0.age, days => floor(random() * 365)::int))::date AS birth,
           CASE WHEN x0.ctype = '02' THEN CASE WHEN random() < 0.5 THEN '(주)' || x0.corp_base ELSE x0.corp_base || '(주)' END END AS corp_name
) x
JOIN gen.name_pool np ON np.id = 1 + ((g * 7919) % 20000)
LEFT JOIN gen.job_pool jp ON jp.idx = x.jidx;
SELECT setval(pg_get_serial_sequence('customer.customer', 'customer_id'), :n_cust);

-- 법인고객 상세
INSERT INTO customer.corporate_customer (customer_id, business_reg_no, corp_reg_no, industry_code, representative_name, employee_count, established_date, annual_revenue)
SELECT c.customer_id,
       lpad((100 + (c.customer_id % 900))::text, 3, '0') || '-' || lpad((10 + c.customer_id % 89)::text, 2, '0') || '-' || lpad((c.customer_id % 100000)::text, 5, '0'),
       lpad((110111 + c.customer_id % 100)::text, 6, '0') || '-' || lpad((c.customer_id % 10000000)::text, 7, '0'),
       (ARRAY['C10','C26','F41','G47','J62','K64','M70','P85','Q86','H49'])[1 + c.customer_id % 10],
       CASE WHEN random() < 0.5 THEN np.name_m ELSE np.name_f END,
       (5 + floor(power(random(), 2) * 3000))::int,
       gen.rdate(DATE '1975-01-01', DATE '2022-12-31'),
       round((power(random(), 2) * 500000000000)::numeric, -6)
FROM customer.customer c
JOIN gen.name_pool np ON np.id = 1 + ((c.customer_id * 31) % 20000)
WHERE c.customer_type = '02';

-- 주소: 전 고객 대표주소(자택/법인 소재지) + 성인 30% 직장주소
\echo '   고객주소/연락처/동의/관계'
INSERT INTO customer.customer_address (customer_id, address_type, zip_code, region_code, address_line1, address_line2, is_primary, valid_from, valid_to)
SELECT c.customer_id, CASE WHEN c.customer_type = '02' THEN '02' ELSE '01' END,
       rp.zip_prefix || lpad(floor(x.r1 * 1000)::text, 3, '0'),
       rp.region_code,
       rp.sido_name || ' ' || rp.sigungu_name || ' ' || (:'road_arr'::text[])[1 + floor(x.r2 * cardinality(:'road_arr'::text[]))::int] || ' ' || (1 + floor(x.r3 * 400))::int,
       CASE WHEN c.customer_type = '02' THEN (1 + floor(x.r4 * 20))::int || '층'
            WHEN x.r4 < 0.6 THEN (:'apt_arr'::text[])[1 + floor(x.r5 * cardinality(:'apt_arr'::text[]))::int] || '아파트 ' || (101 + floor(x.r1 * 15))::int || '동 ' || (101 + floor(x.r2 * 25))::int * 10 + 1 + floor(x.r3 * 4)::int || '호'
            WHEN x.r4 < 0.8 THEN (1 + floor(x.r5 * 5))::int || '층 ' || (201 + floor(x.r5 * 10))::int || '호'
            ELSE NULL END,
       true, LEAST(c.created_at::date, gen.rdate(DATE '2015-01-01', DATE '2024-12-31')), NULL
FROM customer.customer c
CROSS JOIN LATERAL (SELECT c.customer_id AS k, random() r1, random() r2, random() r3, random() r4, random() r5, 1 + floor(random() * :n_region_pool)::int AS ridx) x
JOIN gen.region_pool rp ON rp.idx = x.ridx;

INSERT INTO customer.customer_address (customer_id, address_type, zip_code, region_code, address_line1, address_line2, is_primary, valid_from, valid_to)
SELECT c.customer_id, '02',
       rp.zip_prefix || lpad(floor(x.r1 * 1000)::text, 3, '0'), rp.region_code,
       rp.sido_name || ' ' || rp.sigungu_name || ' ' || (:'road_arr'::text[])[1 + floor(x.r2 * cardinality(:'road_arr'::text[]))::int] || ' ' || (1 + floor(x.r3 * 300))::int,
       (1 + floor(x.r4 * 25))::int || '층',
       false, gen.rdate(DATE '2019-01-01', gen.as_of()), NULL
FROM customer.customer c
CROSS JOIN LATERAL (SELECT c.customer_id AS k, random() r0, random() r1, random() r2, random() r3, random() r4, 1 + floor(random() * :n_region_pool)::int AS ridx) x
JOIN gen.region_pool rp ON rp.idx = x.ridx
WHERE c.customer_type = '01' AND c.customer_id > :n_child AND x.r0 < 0.30;

-- 연락처: 휴대폰(개인 전체) / 이메일 70% / 자택전화 15% / 법인: 직장전화+이메일
INSERT INTO customer.customer_contact (customer_id, contact_type, contact_value, is_primary, verified_yn, verified_at)
SELECT c.customer_id, t.ctype, t.val, t.is_primary, CASE WHEN t.r < 0.9 THEN 'Y' ELSE 'N' END, CASE WHEN t.r < 0.9 THEN c.created_at + interval '1 day' END
FROM customer.customer c
CROSS JOIN LATERAL (
    SELECT c.customer_id AS k, '01' AS ctype, gen.phone() AS val, true AS is_primary, random() AS r, 0.0 AS need WHERE c.customer_type = '01'
    UNION ALL
    SELECT c.customer_id, '04', 'user' || c.customer_id || '@' || (ARRAY['naver.com','gmail.com','daum.net','kakao.com','hanmail.net','nate.com'])[1 + c.customer_id % 6], false, random(), 0.30 WHERE c.customer_type = '01'
    UNION ALL
    SELECT c.customer_id, '02', '0' || (ARRAY['2','31','32','51','53','42','62','52','44','55','63','64'])[1 + c.customer_id % 12] || '-' || lpad(floor(random()*900+100)::text,3,'0') || '-' || lpad(floor(random()*10000)::text,4,'0'), false, random(), 0.85 WHERE c.customer_type = '01'
    UNION ALL
    SELECT c.customer_id, '03', '0' || (ARRAY['2','31','32','51','53','42','62'])[1 + c.customer_id % 7] || '-' || lpad(floor(random()*900+100)::text,3,'0') || '-' || lpad(floor(random()*10000)::text,4,'0'), true, random(), 0.0 WHERE c.customer_type = '02'
    UNION ALL
    SELECT c.customer_id, '04', 'contact' || c.customer_id || '@corp' || c.customer_id % 1000 || '.co.kr', false, random(), 0.0 WHERE c.customer_type = '02'
) t
WHERE t.r >= t.need;

-- 동의: 개인정보(필수, 전원) / 마케팅 / 민감정보 / 전자문서(30%) / 제3자(20%)
INSERT INTO customer.customer_consent (customer_id, consent_type, consent_yn, consent_at, channel_code, expires_at, withdrawn_at)
SELECT c.customer_id, t.ctype, t.yn, c.created_at + make_interval(mins => floor(random() * 30)::int),
       CASE WHEN c.created_at < TIMESTAMPTZ '2019-01-01' THEN '01' ELSE (ARRAY['01','02','02','04','04','05'])[1 + floor(random() * 6)::int] END,
       CASE WHEN t.ctype = '02' THEN (c.created_at + interval '5 years')::date END,
       CASE WHEN t.ctype = '02' AND t.yn = 'Y' AND random() < 0.08 THEN c.created_at + make_interval(days => 30 + floor(random() * 700)::int) END
FROM customer.customer c
CROSS JOIN LATERAL (
    SELECT c.customer_id AS k, '01' AS ctype, 'Y' AS yn, 0.0 AS need, random() AS r
    UNION ALL SELECT c.customer_id, '02', CASE WHEN c.marketing_consent_yn = 'Y' THEN 'Y' ELSE 'N' END, 0.0, random()
    UNION ALL SELECT c.customer_id, '04', CASE WHEN random() < 0.9 THEN 'Y' ELSE 'N' END, 0.0, random()
    UNION ALL SELECT c.customer_id, '05', 'Y', 0.70, random()
    UNION ALL SELECT c.customer_id, '03', CASE WHEN random() < 0.5 THEN 'Y' ELSE 'N' END, 0.80, random()
) t
WHERE t.r >= t.need AND c.customer_type = '01';

-- 고객관계: 성인 22% 배우자, 성인 12% 자녀(어린이 블록)
INSERT INTO customer.customer_relation (customer_id, related_customer_id, relation_type)
SELECT c.customer_id, x.spouse, '01'
FROM customer.customer c
CROSS JOIN LATERAL (SELECT c.customer_id AS k, random() r, :n_child + 1 + floor(random() * :n_adult)::bigint AS spouse) x
WHERE c.customer_id > :n_child AND c.customer_id <= :n_child + :n_adult AND x.r < 0.22 AND x.spouse <> c.customer_id;
INSERT INTO customer.customer_relation (customer_id, related_customer_id, relation_type)
SELECT c.customer_id, x.child, '02'
FROM customer.customer c
CROSS JOIN LATERAL (SELECT c.customer_id AS k, random() r, 1 + floor(random() * :n_child)::bigint AS child) x
WHERE c.customer_id > :n_child AND c.customer_id <= :n_child + :n_adult AND x.r < 0.12 AND :n_child > 0;
-- 역방향(자녀→부모)
INSERT INTO customer.customer_relation (customer_id, related_customer_id, relation_type)
SELECT related_customer_id, customer_id, CASE relation_type WHEN '01' THEN '01' ELSE '03' END FROM customer.customer_relation;
-- 이후 단계의 조회 성능을 위해 인덱스 선생성 (05 단계와 동일 이름 → 중복 생성 안 됨)
CREATE INDEX IF NOT EXISTS ix_customer_relation_customer_id ON customer.customer_relation (customer_id);
ANALYZE customer.customer_relation;

-- ============================================================================
-- 2. 청약 / 청약담보 / 고지 / 건강진단 / 인수심사
-- ============================================================================
\echo '2. 청약 생성'
CREATE TABLE gen.app_stage AS
WITH base AS (
    SELECT g,
           x.aidx, x.pidx, x.r_date, x.r_ph, x.r_ins, x.r_same, x.r_freq, x.r_method, x.r_status, x.r_elec, x.r_tidx, x.r_uw, x.r_days
    FROM generate_series(1, :n_app) g
    CROSS JOIN LATERAL (SELECT g AS k,
                               1 + floor(power(random(), 1.6) * :n_agent_pool)::int AS aidx,
                               1 + floor(random() * 100)::int AS pidx,
                               random() AS r_date, random() AS r_ph, random() AS r_ins, random() AS r_same, random() AS r_freq, random() AS r_method,
                               random() AS r_status, random() AS r_elec, 1 + floor(random() * 10)::int AS r_tidx, random() AS r_uw, 1 + floor(random() * 14)::int AS r_days) x
),
s1 AS (
    SELECT b.*, ap.agent_id, ap.org_id, ap.channel_type,
           (ap.lo + floor(b.r_date * (ap.hi - ap.lo + 1))::int)::date AS application_date,
           pp.product_id
    FROM base b
    JOIN gen.agent_pool ap ON ap.idx = b.aidx
    JOIN gen.product_pool pp ON pp.channel_type = ap.channel_type AND pp.idx = b.pidx
),
s2 AS (
    SELECT s1.*, pv.product_version_id, p.product_category, p.product_type, p.product_code, p.min_entry_age, p.max_entry_age,
           tp.insurance_term, tp.payment_term
    FROM s1
    JOIN product.product p ON p.product_id = s1.product_id
    JOIN product.product_version pv ON pv.product_id = s1.product_id
         AND s1.application_date >= pv.effective_from AND s1.application_date <= COALESCE(pv.effective_to, DATE '9999-12-31')
    JOIN gen.term_pool tp ON tp.product_category = p.product_category AND tp.idx = s1.r_tidx
)
SELECT row_number() OVER (ORDER BY application_date, g) AS application_id,
       s2.*,
       -- 계약자: 단체=법인, 그 외 성인
       CASE WHEN product_category = '11' THEN :n_child + :n_adult + 1 + floor(r_ph * (:n_cust - :n_child - :n_adult))::bigint
            ELSE :n_child + 1 + floor(r_ph * :n_adult)::bigint END AS policyholder_customer_id,
       -- 피보험자: 어린이/교육=어린이, 단체=성인(종업원), 그 외 72% 본인
       CASE WHEN product_category = '08' OR product_code = 'SV002' THEN 1 + floor(r_ins * :n_child)::bigint
            WHEN product_category = '11' THEN :n_child + 1 + floor(r_ins * :n_adult)::bigint
            WHEN r_same < 0.72 THEN :n_child + 1 + floor(r_ph * :n_adult)::bigint
            ELSE :n_child + 1 + floor(r_ins * :n_adult)::bigint END AS insured_customer_id,
       CASE WHEN payment_term = 0 THEN '05' WHEN product_category = '11' THEN '04'
            WHEN r_freq < 0.80 THEN '01' WHEN r_freq < 0.85 THEN '02' WHEN r_freq < 0.90 THEN '03' ELSE '04' END AS payment_frequency,
       CASE WHEN product_category = '11' THEN '04' WHEN payment_term = 0 THEN '04'
            WHEN r_method < 0.70 THEN '01' WHEN r_method < 0.85 THEN '02' WHEN r_method < 0.88 THEN '03' WHEN r_method < 0.95 THEN '04' ELSE '05' END AS payment_method,
       CASE WHEN application_date > gen.as_of() - 20 AND r_status < 0.5 THEN CASE WHEN r_status < 0.25 THEN '01' ELSE '02' END
            WHEN r_status < 0.82 THEN '03' WHEN r_status < 0.88 THEN '04' WHEN r_status < 0.92 THEN '05' WHEN r_status < 0.95 THEN '06'
            WHEN r_status < 0.97 THEN '07' ELSE '03' END AS application_status,
       CASE WHEN application_date >= DATE '2021-01-01' THEN (r_elec < 0.65) ELSE (r_elec < 0.35) END AS is_electronic
FROM s2;
CREATE INDEX ON gen.app_stage (application_id);
ANALYZE gen.app_stage;
SELECT count(*) AS n_app_real FROM gen.app_stage \gset

INSERT INTO underwriting.application (application_id, application_no, product_id, product_version_id, policyholder_customer_id, insured_customer_id, agent_id, org_id, channel_type,
        application_date, receipt_date, insurance_term, payment_term, payment_frequency, payment_method, main_sum_assured, total_premium, first_premium_paid_yn, first_premium_paid_at,
        is_electronic_yn, application_status, decision_date, underwriter_user_id, created_at, updated_at)
SELECT s.application_id, 'A' || to_char(s.application_date, 'YYYYMM') || lpad(s.application_id::text, 9, '0'),
       s.product_id, s.product_version_id, s.policyholder_customer_id, s.insured_customer_id, s.agent_id, s.org_id, s.channel_type,
       s.application_date, s.application_date + CASE WHEN s.is_electronic THEN 0 ELSE 1 + (s.r_days % 3) END,
       s.insurance_term, s.payment_term, s.payment_frequency, s.payment_method, 0, 0,
       CASE WHEN s.application_status IN ('03','04','06') THEN 'Y' ELSE 'N' END,
       CASE WHEN s.application_status IN ('03','04','06') THEN s.application_date::timestamp + interval '10 hours' + make_interval(mins => s.r_days * 31) END,
       CASE WHEN s.is_electronic THEN 'Y' ELSE 'N' END,
       s.application_status,
       CASE WHEN s.application_status IN ('01','02') THEN NULL ELSE s.application_date + s.r_days END,
       CASE WHEN s.r_uw < 0.30 OR s.application_status IN ('04','05') THEN up.user_id END,
       s.application_date::timestamp + interval '9 hours', s.application_date::timestamp + interval '9 hours' + make_interval(days => s.r_days)
FROM gen.app_stage s
LEFT JOIN gen.user_pool up ON up.role_code = 'UNDERWRITER' AND up.idx = 1 + (s.application_id % :n_uw);
SELECT setval(pg_get_serial_sequence('underwriting.application', 'application_id'), :n_app_real);

-- 피보험자 속성(요율 조회용)
CREATE TABLE gen.app_insured AS
SELECT s.application_id, s.product_version_id, s.product_category, s.insurance_term, s.payment_term, s.payment_frequency, s.application_status,
       c.gender, COALESCE(c.smoker_yn, 'N') AS smoker_yn,
       LEAST(GREATEST(COALESCE(extract(year FROM age(s.application_date, c.birth_date))::int, 40), s.min_entry_age), s.max_entry_age)::smallint AS rate_age
FROM gen.app_stage s
JOIN customer.customer c ON c.customer_id = s.insured_customer_id;
CREATE INDEX ON gen.app_insured (application_id);
ANALYZE gen.app_insured;

\echo '   청약담보'
INSERT INTO underwriting.application_coverage (application_id, coverage_id, sum_assured, premium, insurance_term, payment_term)
SELECT ai.application_id, pc.coverage_id,
       x.sa,
       GREATEST(100, round((x.sa / 1000.0 * COALESCE(pr.rate_per_1000, d.base_rate * 1.5)
                * CASE ai.payment_frequency WHEN '01' THEN 1 WHEN '02' THEN 3 * 0.99 WHEN '03' THEN 6 * 0.98 WHEN '04' THEN 12 * 0.97 ELSE 1 END)::numeric, -1)),
       ai.insurance_term, ai.payment_term
FROM gen.app_insured ai
JOIN product.product_coverage pc ON pc.product_version_id = ai.product_version_id
JOIN product.coverage c ON c.coverage_id = pc.coverage_id
JOIN gen.sa_default d ON d.benefit_type = c.benefit_type AND d.benefit_basis = c.benefit_basis
CROSS JOIN LATERAL (
    SELECT ai.application_id AS k, random() AS r_sel,
           LEAST(pc.max_sum_assured, GREATEST(pc.min_sum_assured,
                 CASE WHEN c.benefit_basis = '03' THEN round((pc.default_sum_assured * (ARRAY[0.5,1,1,1,1.5,2,3])[1 + floor(random()*7)::int])::numeric, -4)
                      WHEN c.benefit_type = '01' THEN round((pc.default_sum_assured * (ARRAY[0.3,0.5,0.5,1,1,1,2,3])[1 + floor(random()*8)::int])::numeric, -6)
                      WHEN pc.default_sum_assured >= 10000000 THEN round((pc.default_sum_assured * (ARRAY[0.5,1,1,1,1,2,3,5])[1 + floor(random()*8)::int])::numeric, -6)
                      ELSE round((pc.default_sum_assured * (ARRAY[0.5,1,1,1,2,3])[1 + floor(random()*6)::int])::numeric, -5) END)) AS sa
) x
LEFT JOIN product.premium_rate pr ON pr.product_version_id = ai.product_version_id AND pr.coverage_id = pc.coverage_id
     AND pr.gender = COALESCE(ai.gender, 'M') AND pr.entry_age = ai.rate_age AND pr.insurance_term = ai.insurance_term AND pr.payment_term = ai.payment_term
     AND pr.smoker_class = CASE WHEN c.benefit_type IN ('01','02') AND ai.product_category NOT IN ('08','11','09') THEN CASE WHEN ai.smoker_yn = 'Y' THEN 'S' ELSE 'N' END ELSE 'A' END
WHERE pc.is_mandatory OR x.r_sel < 0.40;

-- 청약 합계보험료/주계약 가입금액 반영
UPDATE underwriting.application a
   SET total_premium = agg.total_premium, main_sum_assured = agg.main_sa
  FROM (SELECT ac.application_id, sum(ac.premium) AS total_premium,
               max(CASE WHEN c.coverage_type = '01' THEN ac.sum_assured END) AS main_sa
          FROM underwriting.application_coverage ac
          JOIN product.coverage c ON c.coverage_id = ac.coverage_id
         GROUP BY ac.application_id) agg
 WHERE agg.application_id = a.application_id;

\echo '   고지/건강진단/인수심사'
INSERT INTO underwriting.health_disclosure (application_id, insured_customer_id, question_code, answer_yn, detail_text, disclosed_at)
SELECT s.application_id, s.insured_customer_id, q.qcode, q.ans,
       CASE WHEN q.ans = 'Y' THEN
            CASE q.qcode WHEN 'Q01' THEN (ARRAY['고혈압 약 복용 중','위염 진단 후 2주 약물치료','알레르기 비염 치료','당뇨 경계 소견으로 추적관찰'])[1 + floor(random()*4)::int]
                         WHEN 'Q02' THEN '건강검진 후 갑상선 결절 재검 권고'
                         WHEN 'Q03' THEN (ARRAY['2023년 충수염 수술(3일 입원)','2022년 무릎 관절경 수술','2024년 담낭절제술'])[1 + floor(random()*3)::int]
                         WHEN 'Q04' THEN (ARRAY['2021년 갑상선암 진단(수술 완료)','2020년 협심증 진단 후 스텐트 시술'])[1 + floor(random()*2)::int]
                         WHEN 'Q05' THEN (ARRAY['고지혈증약(스타틴) 복용','고혈압약 복용','갑상선호르몬제 복용'])[1 + floor(random()*3)::int]
                         WHEN 'Q06' THEN '1일 ' || (5 + floor(random()*15))::int || '개비, ' || (3 + floor(random()*20))::int || '년'
                         WHEN 'Q07' THEN '주 ' || (1 + floor(random()*4))::int || '회, 소주 1병 이내'
                         WHEN 'Q08' THEN (ARRAY['스쿠버다이빙(취미)','오토바이 배달 업무','암벽등반 동호회'])[1 + floor(random()*3)::int]
                         WHEN 'Q09' THEN '청각장애 4급'
                         ELSE '2026년 하반기 미국 1년 연수 예정' END END,
       s.application_date::timestamp + interval '10 hours'
FROM gen.app_stage s
JOIN gen.app_insured ai ON ai.application_id = s.application_id
CROSS JOIN LATERAL (
    SELECT s.application_id AS k, 'Q06' AS qcode, CASE WHEN ai.smoker_yn = 'Y' THEN 'Y' ELSE 'N' END AS ans, 0.0 AS need, random() AS r
    UNION ALL SELECT s.application_id, 'Q01', CASE WHEN random() < 0.08 THEN 'Y' ELSE 'N' END, 0.80, random()
    UNION ALL SELECT s.application_id, 'Q02', CASE WHEN random() < 0.05 THEN 'Y' ELSE 'N' END, 0.80, random()
    UNION ALL SELECT s.application_id, 'Q03', CASE WHEN random() < 0.06 THEN 'Y' ELSE 'N' END, 0.80, random()
    UNION ALL SELECT s.application_id, 'Q04', CASE WHEN random() < 0.03 THEN 'Y' ELSE 'N' END, 0.80, random()
    UNION ALL SELECT s.application_id, 'Q05', CASE WHEN random() < 0.10 THEN 'Y' ELSE 'N' END, 0.80, random()
    UNION ALL SELECT s.application_id, 'Q07', CASE WHEN random() < 0.30 THEN 'Y' ELSE 'N' END, 0.80, random()
    UNION ALL SELECT s.application_id, 'Q08', CASE WHEN random() < 0.03 THEN 'Y' ELSE 'N' END, 0.80, random()
    UNION ALL SELECT s.application_id, 'Q09', CASE WHEN random() < 0.01 THEN 'Y' ELSE 'N' END, 0.80, random()
    UNION ALL SELECT s.application_id, 'Q10', CASE WHEN random() < 0.02 THEN 'Y' ELSE 'N' END, 0.80, random()
) q
WHERE q.r >= q.need;

INSERT INTO underwriting.medical_exam (application_id, insured_customer_id, exam_date, exam_type, hospital_name, height_cm, weight_kg, systolic_bp, diastolic_bp, fasting_glucose, total_cholesterol, result_code, remarks)
SELECT s.application_id, s.insured_customer_id, s.application_date + 3 + (s.r_days % 7),
       CASE WHEN x.r1 < 0.6 THEN '01' WHEN x.r1 < 0.85 THEN '02' ELSE '03' END,
       CASE WHEN x.r1 < 0.6 THEN '(주)한국메디컬서비스 방문검진' ELSE hp.name END,
       round((CASE ai.gender WHEN 'F' THEN 160 ELSE 172 END + (x.r2 - 0.5) * 16)::numeric, 1),
       round((CASE ai.gender WHEN 'F' THEN 57 ELSE 74 END + (x.r3 - 0.5) * 26 + CASE WHEN x.r4 > 0.9 THEN 20 ELSE 0 END)::numeric, 1),
       (110 + floor(x.r5 * 40))::smallint, (70 + floor(x.r5 * 25))::smallint, (80 + floor(x.r2 * 40))::smallint, (150 + floor(x.r3 * 90))::smallint,
       CASE WHEN x.r4 < 0.80 THEN '01' WHEN x.r4 < 0.95 THEN '02' ELSE '03' END,
       CASE WHEN x.r4 >= 0.95 THEN '공복혈당 및 혈압 상승 소견, 재검 권고' WHEN x.r4 >= 0.80 THEN '경계 수준 콜레스테롤' END
FROM gen.app_stage s
JOIN gen.app_insured ai ON ai.application_id = s.application_id
CROSS JOIN LATERAL (SELECT s.application_id AS k, random() r0, random() r1, random() r2, random() r3, random() r4, random() r5, 1 + floor(random() * :n_hosp)::int AS hidx) x
JOIN gen.hosp_pool hp ON hp.idx = x.hidx
WHERE s.application_status NOT IN ('01','02','06','07')
  AND (x.r0 < 0.12 OR (ai.rate_age >= 50 AND x.r0 < 0.35) OR s.application_status IN ('04','05'));

INSERT INTO underwriting.underwriting_decision (application_id, decision_seq, decision_type, underwriter_user_id, decision_code, loading_rate, exclusion_coverage_id, exclusion_period_months, applied_rule_ids, decided_at, comments)
SELECT s.application_id, 1,
       CASE WHEN s.application_status = '03' AND x.r1 < 0.72 THEN '01' WHEN x.r1 < 0.90 THEN '02' ELSE '03' END,
       CASE WHEN s.application_status = '03' AND x.r1 < 0.72 THEN NULL ELSE a.underwriter_user_id END,
       CASE s.application_status WHEN '03' THEN '01' WHEN '06' THEN '01' WHEN '05' THEN '05' WHEN '07' THEN '06'
            ELSE CASE WHEN x.r2 < 0.60 THEN '02' WHEN x.r2 < 0.90 THEN '03' ELSE '04' END END,
       CASE WHEN s.application_status = '04' AND x.r2 < 0.60 THEN (ARRAY[25,50,75,100])[1 + floor(x.r3 * 4)::int] END,
       CASE WHEN s.application_status = '04' AND x.r2 >= 0.60 AND x.r2 < 0.90 THEN (SELECT coverage_id FROM product.coverage WHERE coverage_code = 'R_HOSP_DIS') END,
       CASE WHEN s.application_status = '04' AND x.r2 >= 0.60 AND x.r2 < 0.90 THEN (ARRAY[12,24,36,60])[1 + floor(x.r3 * 4)::int] END,
       CASE WHEN s.application_status = '03' AND x.r1 < 0.72 THEN ARRAY[(SELECT rule_id FROM product.underwriting_rule WHERE rule_code = 'ELECTRONIC_AUTO')]
            ELSE ARRAY[1 + floor(x.r3 * 20)::int, 1 + floor(x.r4 * 20)::int] END,
       COALESCE(a.decision_date, s.application_date + 1)::timestamp + interval '14 hours',
       CASE s.application_status WHEN '04' THEN CASE WHEN x.r2 < 0.60 THEN 'BMI 및 혈압 소견으로 사망담보 할증 적용' WHEN x.r2 < 0.90 THEN '고지사항(입원이력) 관련 질병입원 특약 부담보' ELSE '누적 가입금액 한도 초과로 감액 승낙' END
            WHEN '05' THEN (ARRAY['최근 5년 내 10대 질병 진단 이력','직업위험등급 5 해당','고지의무 위반 정황 확인'])[1 + floor(x.r3 * 3)::int]
            WHEN '07' THEN '추가 서류(건강검진 결과) 미제출로 보류 후 취소' END
FROM gen.app_stage s
JOIN underwriting.application a ON a.application_id = s.application_id
CROSS JOIN LATERAL (SELECT s.application_id AS k, random() r1, random() r2, random() r3, random() r4) x
WHERE s.application_status NOT IN ('01','02');
-- 2차 심사(보류→최종) 10%
INSERT INTO underwriting.underwriting_decision (application_id, decision_seq, decision_type, underwriter_user_id, decision_code, decided_at, comments)
SELECT d.application_id, 2, '02', d.underwriter_user_id, CASE WHEN a.application_status = '05' THEN '05' ELSE '01' END,
       d.decided_at + interval '3 days', '추가 서류 검토 후 최종 결정'
FROM underwriting.underwriting_decision d
JOIN underwriting.application a ON a.application_id = d.application_id
CROSS JOIN LATERAL (SELECT d.decision_id AS k, random() r) x
WHERE d.decision_seq = 1 AND a.application_status IN ('04','05') AND x.r < 0.25;

-- ============================================================================
-- 3. 보험계약 / 관계자 / 계약담보 / 상태이력
-- ============================================================================
\echo '3. 보험계약 생성'
CREATE TABLE gen.policy_stage AS
WITH appr AS (
    SELECT s.application_id, s.product_id, s.product_version_id, s.product_category, s.product_type, s.product_code, s.policyholder_customer_id, s.insured_customer_id,
           s.agent_id, s.org_id, s.channel_type, s.insurance_term, s.payment_term, s.payment_frequency, s.payment_method, s.application_status,
           a.decision_date AS contract_date, a.total_premium, a.main_sum_assured,
           c.customer_status AS insured_status, c.death_date AS insured_death_date
    FROM gen.app_stage s
    JOIN underwriting.application a ON a.application_id = s.application_id
    JOIN customer.customer c ON c.customer_id = s.insured_customer_id
    WHERE s.application_status IN ('03','04')
),
d1 AS (
    SELECT appr.*, x.r_term, x.r_type, x.r_when, x.r_reinst, x.r_bucket, x.r_wd, x.r_death, x.r_sur,
           appr.contract_date AS effective_date,
           CASE WHEN appr.insurance_term = 999 THEN NULL ELSE appr.contract_date + make_interval(years => appr.insurance_term) END::date AS maturity_date,
           CASE WHEN appr.payment_term = 0 THEN appr.contract_date ELSE (appr.contract_date + make_interval(years => appr.payment_term))::date END AS payment_end_date,
           (gen.as_of() - appr.contract_date) AS elapsed_days
    FROM appr
    CROSS JOIN LATERAL (SELECT appr.application_id AS k, random() r_term, random() r_type, random() r_when, random() r_reinst, random() r_bucket, random() r_wd, random() r_death, random() r_sur) x
),
d2 AS (
    SELECT d1.*,
      CASE
        WHEN r_wd < 0.015 AND elapsed_days > 20 THEN '07'                                                          -- 청약철회
        WHEN insured_status = '03' AND insured_death_date > effective_date AND insured_death_date <= gen.as_of() THEN '06' -- 사망 소멸
        WHEN maturity_date IS NOT NULL AND maturity_date <= gen.as_of() AND r_term >= 0.35 THEN '05'               -- 만기
        WHEN elapsed_days > 45 AND r_term < LEAST(0.55, 0.16 * power(elapsed_days / 365.25, 0.75)) THEN
             CASE WHEN r_type < 0.68 THEN '04' WHEN r_type < 0.93 THEN '03' ELSE '04' END                          -- 해지 / 실효 / 실효후해지
        WHEN payment_term > 0 AND payment_end_date <= gen.as_of() THEN '02'                                        -- 납입완료
        WHEN payment_term = 0 THEN '02'
        ELSE '01' END AS policy_status
    FROM d1
),
d3 AS (
    SELECT d2.*,
      CASE policy_status
        WHEN '07' THEN effective_date + 3 + floor(r_when * 12)::int
        WHEN '06' THEN insured_death_date
        WHEN '05' THEN maturity_date
        WHEN '04' THEN LEAST(COALESCE(maturity_date, gen.as_of()) - 1, effective_date + 45 + floor(r_when * (elapsed_days - 45))::int)
        WHEN '03' THEN LEAST(COALESCE(maturity_date, gen.as_of()) - 1, effective_date + 45 + floor(r_when * (elapsed_days - 45))::int)
        ELSE NULL END AS end_date,
      CASE WHEN policy_status = '04' THEN CASE WHEN r_type >= 0.93 THEN '02' WHEN r_sur < 0.03 THEN '06' ELSE '01' END
           WHEN policy_status = '05' THEN '03' WHEN policy_status = '06' THEN '04' WHEN policy_status = '07' THEN '05' END AS termination_reason_code,
      (policy_status IN ('01','02') AND elapsed_days > 400 AND r_reinst < 0.02) AS reinstated
    FROM d2
)
SELECT row_number() OVER (ORDER BY contract_date, application_id) AS policy_id,
       d3.*,
       CASE WHEN policy_status = '03' THEN end_date
            WHEN policy_status = '04' AND termination_reason_code = '02' THEN end_date - 60
            WHEN reinstated THEN effective_date + 60 + floor(r_when * (elapsed_days - 240))::int END AS lapse_date,
       CASE WHEN policy_status IN ('04','05','06','07') THEN end_date END AS termination_date,
       CASE payment_frequency WHEN '01' THEN 1 WHEN '02' THEN 3 WHEN '03' THEN 6 WHEN '04' THEN 12 ELSE NULL END AS freq_months,
       -- 납입 종료 기준일(수납이력 마감): 실효/종료/납입완료 중 이른 날
       LEAST(COALESCE(end_date, gen.as_of()), payment_end_date - 1, gen.as_of()) AS pay_until
FROM d3;
CREATE INDEX ON gen.policy_stage (policy_id);
CREATE INDEX ON gen.policy_stage (application_id);
ANALYZE gen.policy_stage;
SELECT count(*) AS n_pol FROM gen.policy_stage \gset
\echo '   계약 수' :n_pol

INSERT INTO policy.policy (policy_id, policy_no, application_id, product_id, product_version_id, policyholder_customer_id, insured_customer_id, agent_id, org_id, channel_type, ifrs17_group_id,
        contract_date, issue_date, effective_date, maturity_date, payment_end_date, insurance_term, payment_term, payment_frequency, payment_method,
        premium_amount, annualized_premium, main_sum_assured, policy_status, status_changed_date, lapse_date, termination_date, termination_reason_code,
        paid_installments, accumulated_premium, cash_value, reinstatement_count, currency_code, created_at, updated_at)
SELECT ps.policy_id, 'P' || to_char(ps.contract_date, 'YYYY') || lpad(ps.policy_id::text, 10, '0'), ps.application_id, ps.product_id, ps.product_version_id,
       ps.policyholder_customer_id, ps.insured_customer_id, ps.agent_id, ps.org_id, ps.channel_type, ig.group_id,
       ps.contract_date, ps.contract_date + 3, ps.effective_date, ps.maturity_date, ps.payment_end_date, ps.insurance_term, ps.payment_term, ps.payment_frequency, ps.payment_method,
       ps.total_premium,
       CASE ps.payment_frequency WHEN '01' THEN ps.total_premium * 12 WHEN '02' THEN ps.total_premium * 4 WHEN '03' THEN ps.total_premium * 2 WHEN '04' THEN ps.total_premium ELSE round(ps.total_premium * 0.1) END,
       ps.main_sum_assured, ps.policy_status,
       COALESCE(ps.end_date, ps.lapse_date, CASE WHEN ps.policy_status = '02' THEN ps.payment_end_date END, ps.effective_date),
       ps.lapse_date, ps.termination_date, ps.termination_reason_code,
       inst.paid_installments,
       inst.paid_installments * ps.total_premium,
       CASE WHEN ps.policy_status = '07' THEN 0
            ELSE round(inst.paid_installments * ps.total_premium * COALESCE(rf.surrender_rate, 0.5)) END,
       CASE WHEN ps.reinstated THEN 1 ELSE 0 END,
       'KRW', ps.contract_date::timestamp + interval '15 hours', COALESCE(ps.end_date, ps.lapse_date, ps.contract_date)::timestamp + interval '16 hours'
FROM gen.policy_stage ps
LEFT JOIN accounting.ifrs17_contract_group ig ON ig.product_id = ps.product_id AND ig.cohort_year = extract(year FROM ps.contract_date)
     AND ig.profitability_bucket = CASE WHEN ps.product_category IN ('09','11') AND ps.r_bucket < 0.3 THEN '02' ELSE '01' END
CROSS JOIN LATERAL (
    SELECT CASE WHEN ps.freq_months IS NULL THEN 1
                ELSE LEAST(CASE WHEN ps.payment_term = 0 THEN 1 ELSE ps.payment_term * 12 / ps.freq_months END,
                           GREATEST(0, ((extract(year FROM age(ps.pay_until, ps.effective_date)) * 12 + extract(month FROM age(ps.pay_until, ps.effective_date)))::int / ps.freq_months) + 1)) END::int AS paid_installments
) inst
LEFT JOIN product.reserve_factor rf ON rf.product_version_id = ps.product_version_id AND rf.payment_term = ps.payment_term
     AND rf.policy_year = LEAST(40, GREATEST(1, (extract(year FROM age(COALESCE(ps.end_date, gen.as_of()), ps.effective_date)))::int + 1));
SELECT setval(pg_get_serial_sequence('policy.policy', 'policy_id'), :n_pol);

-- 고객 최초계약일/생성일 정합성
UPDATE customer.customer c
   SET first_contract_date = f.first_dt,
       created_at = LEAST(c.created_at, (f.first_dt - 1)::timestamptz),
       updated_at = GREATEST(c.updated_at, LEAST(c.created_at, (f.first_dt - 1)::timestamptz))
  FROM (SELECT policyholder_customer_id AS customer_id, min(contract_date) AS first_dt FROM policy.policy GROUP BY 1) f
 WHERE f.customer_id = c.customer_id;

\echo '   계약관계자'
INSERT INTO policy.policy_party (policy_id, customer_id, party_role, beneficiary_share_rate, beneficiary_order, relation_to_insured, valid_from, valid_to)
-- 계약자
SELECT ps.policy_id, ps.policyholder_customer_id, '01'::varchar, NULL::numeric, NULL::smallint,
       CASE WHEN ps.policyholder_customer_id = ps.insured_customer_id THEN '01' WHEN ps.product_category IN ('08') OR ps.product_code = 'SV002' THEN '04' WHEN ps.product_category = '11' THEN '07' ELSE '02' END,
       ps.effective_date, ps.termination_date
FROM gen.policy_stage ps
UNION ALL
-- 주피보험자
SELECT ps.policy_id, ps.insured_customer_id, '02', NULL::numeric, NULL::smallint, '01', ps.effective_date, ps.termination_date FROM gen.policy_stage ps
UNION ALL
-- 사망수익자(보장성): 계약자≠피보험자면 계약자, 같으면 배우자(관계) 또는 법정상속인(계약자 자신으로 표기)
SELECT ps.policy_id, COALESCE(sp.related_customer_id, ps.policyholder_customer_id), '04', 100, 1,
       CASE WHEN ps.policyholder_customer_id <> ps.insured_customer_id THEN '02' WHEN sp.related_customer_id IS NOT NULL THEN '02' ELSE '06' END,
       ps.effective_date, ps.termination_date
FROM gen.policy_stage ps
LEFT JOIN LATERAL (SELECT related_customer_id FROM customer.customer_relation r WHERE r.customer_id = ps.insured_customer_id AND r.relation_type = '01' LIMIT 1) sp ON ps.policyholder_customer_id = ps.insured_customer_id
WHERE ps.product_type <> '02'
UNION ALL
-- 만기/생존수익자(저축성/연금): 계약자
SELECT ps.policy_id, ps.policyholder_customer_id, '05', 100, 1, CASE WHEN ps.policyholder_customer_id = ps.insured_customer_id THEN '01' ELSE '02' END, ps.effective_date, ps.termination_date
FROM gen.policy_stage ps WHERE ps.product_type = '02' OR ps.product_category IN ('06','05')
UNION ALL
-- 지정대리청구인 15%
SELECT ps.policy_id, :n_child + 1 + floor(ps.r_sur * :n_adult)::bigint, '06', NULL::numeric, NULL::smallint, '02', ps.effective_date, ps.termination_date
FROM gen.policy_stage ps WHERE ps.r_reinst >= 0.85 AND ps.product_category NOT IN ('11')
UNION ALL
-- 친권자(어린이 피보험자): 계약자
SELECT ps.policy_id, ps.policyholder_customer_id, '07', NULL::numeric, NULL::smallint, '04', ps.effective_date, ps.termination_date
FROM gen.policy_stage ps WHERE ps.product_category = '08' OR ps.product_code = 'SV002';

\echo '   계약담보'
INSERT INTO policy.policy_coverage (policy_id, coverage_id, sum_assured, premium, insurance_term, payment_term, coverage_start_date, coverage_end_date, coverage_status, loading_rate, exclusion_yn, exclusion_end_date, renewal_count)
SELECT ps.policy_id, ac.coverage_id, ac.sum_assured,
       CASE WHEN ud.decision_code = '02' AND c.benefit_type IN ('01','02') THEN round(ac.premium * (1 + ud.loading_rate / 100.0), -1) ELSE ac.premium END,
       ac.insurance_term, ac.payment_term, ps.effective_date,
       COALESCE(ps.termination_date, CASE WHEN ac.insurance_term = 999 THEN NULL ELSE (ps.effective_date + make_interval(years => ac.insurance_term))::date END),
       CASE ps.policy_status WHEN '04' THEN '02' WHEN '07' THEN '02' WHEN '05' THEN '04' WHEN '06' THEN '03'
            ELSE CASE WHEN c.coverage_type = '02' AND x.r < 0.04 THEN '02' ELSE '01' END END,
       CASE WHEN ud.decision_code = '02' AND c.benefit_type IN ('01','02') THEN ud.loading_rate END,
       CASE WHEN ud.decision_code = '03' AND ud.exclusion_coverage_id = ac.coverage_id THEN 'Y' ELSE 'N' END,
       CASE WHEN ud.decision_code = '03' AND ud.exclusion_coverage_id = ac.coverage_id THEN (ps.effective_date + make_interval(months => ud.exclusion_period_months))::date END,
       CASE WHEN c.renewable_yn = 'Y' THEN LEAST(15, extract(year FROM age(COALESCE(ps.termination_date, gen.as_of()), ps.effective_date))::int) ELSE 0 END
FROM gen.policy_stage ps
JOIN underwriting.application_coverage ac ON ac.application_id = ps.application_id
JOIN product.coverage c ON c.coverage_id = ac.coverage_id
LEFT JOIN underwriting.underwriting_decision ud ON ud.application_id = ps.application_id AND ud.decision_seq = 1 AND ps.application_status = '04'
CROSS JOIN LATERAL (SELECT ac.application_coverage_id AS k, random() r) x;

CREATE INDEX IF NOT EXISTS ix_policy_coverage_policy_id ON policy.policy_coverage (policy_id);
CREATE INDEX IF NOT EXISTS ix_policy_party_policy_id ON policy.policy_party (policy_id);
ANALYZE policy.policy_coverage; ANALYZE policy.policy_party; ANALYZE policy.policy;

\echo '   계약상태이력'
INSERT INTO policy.policy_status_history (policy_id, changed_at, old_status, new_status, reason_code, reason_detail, changed_by)
SELECT policy_id, effective_date::timestamp + interval '15 hours', NULL, '01', NULL, '신계약 성립(초회보험료 납입)', 'NB_SYSTEM' FROM gen.policy_stage
UNION ALL
SELECT policy_id, payment_end_date::timestamp + interval '2 hours', '01', '02', NULL, '납입기간 만료 → 납입완료', 'BAT_PREMIUM_COLLECT_CMS' FROM gen.policy_stage WHERE policy_status = '02' AND payment_term > 0
UNION ALL
SELECT policy_id, lapse_date::timestamp + interval '3 hours', '01', '03', NULL, '보험료 2회 연속 미납으로 실효', 'BAT_LAPSE_PROCESS' FROM gen.policy_stage WHERE policy_status = '03' OR (policy_status = '04' AND termination_reason_code = '02') OR reinstated
UNION ALL
SELECT policy_id, (lapse_date + 30 + floor(r_when * 120)::int)::timestamp + interval '11 hours', '03', '01', NULL, '연체보험료 납입 후 부활 승인', 'U' || lpad((1 + floor(r_when * 120)::int)::text, 5, '0') FROM gen.policy_stage WHERE reinstated
UNION ALL
SELECT policy_id, termination_date::timestamp + interval '14 hours', CASE WHEN termination_reason_code = '02' THEN '03' ELSE '01' END, '04', termination_reason_code,
       CASE termination_reason_code WHEN '02' THEN '실효 후 해지(해약환급금 지급)' WHEN '06' THEN '계약전 알릴의무 위반으로 해지' ELSE '계약자 임의해지' END,
       'U' || lpad((801 + floor(r_when * 399)::int)::text, 5, '0')
FROM gen.policy_stage WHERE policy_status = '04'
UNION ALL
SELECT policy_id, maturity_date::timestamp + interval '1 hour', CASE WHEN payment_end_date < maturity_date THEN '02' ELSE '01' END, '05', '03', '보험기간 만료', 'BAT_MATURITY_PROCESS' FROM gen.policy_stage WHERE policy_status = '05'
UNION ALL
SELECT policy_id, (termination_date + 20)::timestamp + interval '15 hours', '01', '06', '04', '피보험자 사망(사망보험금 지급 완료)', 'U' || lpad((121 + floor(r_when * 150)::int)::text, 5, '0') FROM gen.policy_stage WHERE policy_status = '06'
UNION ALL
SELECT policy_id, termination_date::timestamp + interval '16 hours', '01', '07', '05', '청약철회(보험료 전액 환급)', 'U' || lpad((801 + floor(r_when * 399)::int)::text, 5, '0') FROM gen.policy_stage WHERE policy_status = '07';

\echo '   계약변경(보전)'
INSERT INTO policy.policy_change (policy_id, change_type, requested_at, effective_date, change_status, request_channel, before_value, after_value, handled_by, completed_at)
SELECT ps.policy_id, x.ctype, x.req_at, (x.req_at + interval '1 day')::date,
       CASE WHEN x.req_at > gen.as_of()::timestamp - interval '5 days' THEN '01' WHEN x.r3 < 0.92 THEN '02' WHEN x.r3 < 0.96 THEN '03' ELSE '04' END,
       x.channel,
       CASE x.ctype WHEN '01' THEN jsonb_build_object('policyholder_customer_id', ps.policyholder_customer_id)
                    WHEN '02' THEN jsonb_build_object('beneficiary', '법정상속인', 'share_rate', 100)
                    WHEN '03' THEN jsonb_build_object('payment_method', ps.payment_method)
                    WHEN '04' THEN jsonb_build_object('bank_code', bp.bank_code, 'account_no_masked', gen.acct_masked())
                    WHEN '05' THEN jsonb_build_object('main_sum_assured', ps.main_sum_assured, 'premium_amount', ps.total_premium)
                    WHEN '06' THEN jsonb_build_object('rider', 'R_HOSP_DIS', 'status', '01')
                    WHEN '08' THEN jsonb_build_object('mobile_no', gen.phone())
                    WHEN '09' THEN jsonb_build_object('payment_frequency', ps.payment_frequency)
                    WHEN '10' THEN jsonb_build_object('annuity_start', NULL)
                    WHEN '11' THEN jsonb_build_object('issue_count', 1)
                    ELSE jsonb_build_object('rider', NULL) END,
       CASE x.ctype WHEN '01' THEN jsonb_build_object('policyholder_customer_id', :n_child + 1 + floor(x.r4 * :n_adult)::bigint, 'reason', '증여')
                    WHEN '02' THEN jsonb_build_object('beneficiary', np.name_f || '(배우자)', 'share_rate', 100)
                    WHEN '03' THEN jsonb_build_object('payment_method', CASE ps.payment_method WHEN '01' THEN '02' ELSE '01' END)
                    WHEN '04' THEN jsonb_build_object('bank_code', bp2.bank_code, 'account_no_masked', gen.acct_masked())
                    WHEN '05' THEN jsonb_build_object('main_sum_assured', round(ps.main_sum_assured * 0.5, -6), 'premium_amount', round(ps.total_premium * 0.55, -1))
                    WHEN '06' THEN jsonb_build_object('rider', 'R_HOSP_DIS', 'status', '02')
                    WHEN '08' THEN jsonb_build_object('mobile_no', gen.phone())
                    WHEN '09' THEN jsonb_build_object('payment_frequency', CASE ps.payment_frequency WHEN '01' THEN '04' ELSE '01' END)
                    WHEN '10' THEN jsonb_build_object('annuity_start', to_char(gen.as_of() + 90, 'YYYY-MM-DD'), 'payout_type', '종신연금형')
                    WHEN '11' THEN jsonb_build_object('issue_count', 2, 'reason', '분실')
                    ELSE jsonb_build_object('rider', 'R_FRACTURE', 'sum_assured', 1000000) END,
       CASE WHEN x.channel IN ('02','03') THEN 'CUSTOMER_SELF' ELSE 'U' || lpad((271 + floor(x.r4 * 400)::int)::text, 5, '0') END,
       CASE WHEN x.req_at > gen.as_of()::timestamp - interval '5 days' THEN NULL ELSE x.req_at + make_interval(hours => 2 + floor(x.r3 * 48)::int) END
FROM gen.policy_stage ps
CROSS JOIN LATERAL (
    SELECT ps.policy_id AS k, random() AS r0, random() AS r3, random() AS r4,
           gen.rts(ps.effective_date + 10, LEAST(COALESCE(ps.end_date, gen.as_of()), gen.as_of())) AS req_at,
           (ARRAY['08','08','08','04','04','04','03','02','02','05','06','09','11','01','12','10'])[1 + floor(random() * 16)::int] AS ctype,
           (ARRAY['01','01','02','02','02','03','04','05'])[1 + floor(random() * 8)::int] AS channel,
           1 + floor(random() * 19)::int AS bidx, 1 + floor(random() * 19)::int AS bidx2, 1 + floor(random() * 20000)::int AS nidx,
           g
    FROM generate_series(1, 3) g
) x
JOIN gen.bank_pool bp ON bp.idx = x.bidx
JOIN gen.bank_pool bp2 ON bp2.idx = x.bidx2
JOIN gen.name_pool np ON np.id = x.nidx
WHERE ps.elapsed_days > 12 AND x.r0 < CASE x.g WHEN 1 THEN 0.45 WHEN 2 THEN 0.25 ELSE 0.10 END
  AND NOT (x.ctype = '10' AND ps.product_category <> '05');
-- 부활 건은 변경유형 07 로 기록
INSERT INTO policy.policy_change (policy_id, change_type, requested_at, effective_date, change_status, request_channel, before_value, after_value, handled_by, completed_at)
SELECT ps.policy_id, '07', (ps.lapse_date + 25 + floor(ps.r_when * 120)::int)::timestamp + interval '10 hours', ps.lapse_date + 30 + floor(ps.r_when * 120)::int, '02', '04',
       jsonb_build_object('policy_status', '03', 'lapse_date', to_char(ps.lapse_date, 'YYYY-MM-DD')),
       jsonb_build_object('policy_status', '01', 'overdue_premium', ps.total_premium * 3),
       'U' || lpad((801 + floor(ps.r_when * 399)::int)::text, 5, '0'), (ps.lapse_date + 30 + floor(ps.r_when * 120)::int)::timestamp + interval '11 hours'
FROM gen.policy_stage ps WHERE ps.reinstated;

\echo '   부활/해지/약관대출'
INSERT INTO policy.reinstatement (policy_id, lapse_date, reinstatement_date, overdue_premium, overdue_interest, uw_required_yn, reinstatement_status)
SELECT ps.policy_id, ps.lapse_date, ps.lapse_date + 30 + floor(ps.r_when * 120)::int, ps.total_premium * (2 + floor(ps.r_when * 3)::int),
       round(ps.total_premium * (2 + floor(ps.r_when * 3)::int) * 0.02), CASE WHEN ps.r_when < 0.3 THEN 'Y' ELSE 'N' END, '02'
FROM gen.policy_stage ps WHERE ps.reinstated;
-- 부활 거절/신청 상태 소량 (실효 계약 3%)
INSERT INTO policy.reinstatement (policy_id, lapse_date, reinstatement_date, overdue_premium, overdue_interest, uw_required_yn, reinstatement_status)
SELECT ps.policy_id, ps.lapse_date, LEAST(gen.as_of(), ps.lapse_date + 20 + floor(ps.r_when * 60)::int), ps.total_premium * 2, round(ps.total_premium * 2 * 0.02), 'Y',
       CASE WHEN ps.r_type < 0.5 THEN '03' ELSE '01' END
FROM gen.policy_stage ps WHERE ps.policy_status = '03' AND ps.r_sur < 0.03;

INSERT INTO policy.surrender (policy_id, surrender_date, surrender_type, reserve_amount, surrender_charge, loan_offset_amount, unpaid_premium_offset, paid_amount, paid_at, bank_code, account_no_masked, reason_code)
SELECT p.policy_id, p.termination_date,
       CASE p.policy_status WHEN '07' THEN '03' ELSE CASE p.termination_reason_code WHEN '02' THEN '02' WHEN '06' THEN '05' ELSE CASE WHEN ps.r_sur < 0.05 THEN '04' ELSE '01' END END END,
       CASE WHEN p.policy_status = '07' THEN p.accumulated_premium ELSE p.cash_value END,
       CASE WHEN p.policy_status = '07' THEN 0 ELSE round(p.cash_value * CASE WHEN ps.elapsed_days < 730 THEN 0.12 WHEN ps.elapsed_days < 1825 THEN 0.06 ELSE 0.02 END) END,
       0,
       CASE WHEN p.termination_reason_code = '02' THEN p.premium_amount * 2 ELSE 0 END,
       GREATEST(0, CASE WHEN p.policy_status = '07' THEN p.accumulated_premium
                        ELSE p.cash_value - round(p.cash_value * CASE WHEN ps.elapsed_days < 730 THEN 0.12 WHEN ps.elapsed_days < 1825 THEN 0.06 ELSE 0.02 END)
                             - CASE WHEN p.termination_reason_code = '02' THEN p.premium_amount * 2 ELSE 0 END END),
       (p.termination_date + 1)::timestamp + interval '11 hours',
       bp.bank_code, gen.acct_masked(),
       CASE WHEN p.policy_status = '07' THEN '05' WHEN ps.r_type < 0.40 THEN '01' WHEN ps.r_type < 0.60 THEN '02' WHEN ps.r_type < 0.80 THEN '03' WHEN ps.r_type < 0.90 THEN '04' ELSE '05' END
FROM policy.policy p
JOIN gen.policy_stage ps ON ps.policy_id = p.policy_id
JOIN gen.bank_pool bp ON bp.idx = 1 + (p.policy_id % 19)
WHERE p.policy_status IN ('04','07');

CREATE TABLE gen.loan_stage AS
SELECT row_number() OVER (ORDER BY p.policy_id) AS loan_id, p.policy_id, p.cash_value,
       (p.effective_date + 365 + floor(x.r1 * GREATEST(1, ps.elapsed_days - 400))::int)::date AS loan_date,
       round(p.cash_value * (0.3 + 0.6 * x.r2)::numeric, -4) AS loan_amount,
       round((3.5 + x.r3 * 2.0)::numeric, 2) AS interest_rate,
       CASE WHEN x.r4 < 0.65 THEN '01' WHEN x.r4 < 0.93 THEN '02' ELSE '03' END AS loan_status,
       x.r5
FROM policy.policy p
JOIN gen.policy_stage ps ON ps.policy_id = p.policy_id
CROSS JOIN LATERAL (SELECT p.policy_id AS k, random() r0, random() r1, random() r2, random() r3, random() r4, random() r5) x
WHERE p.policy_status IN ('01','02') AND ps.elapsed_days > 400 AND p.cash_value >= 1000000 AND x.r0 < 0.14;
CREATE INDEX ON gen.loan_stage (loan_id);
SELECT count(*) AS n_loan FROM gen.loan_stage \gset

INSERT INTO policy.policy_loan (loan_id, loan_no, policy_id, loan_date, loan_amount, interest_rate, outstanding_balance, accrued_interest, loan_status, repaid_date, last_interest_date)
SELECT ls.loan_id, 'L' || to_char(ls.loan_date, 'YYYYMM') || lpad(ls.loan_id::text, 9, '0'), ls.policy_id, ls.loan_date, ls.loan_amount, ls.interest_rate,
       CASE ls.loan_status WHEN '02' THEN 0 ELSE round(ls.loan_amount * (0.4 + 0.6 * ls.r5)::numeric, -3) END,
       CASE ls.loan_status WHEN '03' THEN round(ls.loan_amount * ls.interest_rate / 100 / 12 * 3) ELSE 0 END,
       ls.loan_status,
       CASE ls.loan_status WHEN '02' THEN LEAST(gen.as_of(), ls.loan_date + 90 + floor(ls.r5 * 700)::int) END,
       CASE ls.loan_status WHEN '03' THEN gen.as_of() - 95 - floor(ls.r5 * 60)::int ELSE date_trunc('quarter', gen.as_of())::date END
FROM gen.loan_stage ls;
SELECT setval(pg_get_serial_sequence('policy.policy_loan', 'loan_id'), GREATEST(1, :n_loan));

-- 대출거래: 실행 1건 + 분기 이자납입 + (완제 시) 원금상환
INSERT INTO policy.policy_loan_transaction (loan_id, policy_id, txn_at, txn_type, amount, balance_after, channel_code)
SELECT l.loan_id, l.policy_id, l.loan_date::timestamp + interval '14 hours', '01', l.loan_amount, l.loan_amount, '04' FROM policy.policy_loan l
UNION ALL
SELECT l.loan_id, l.policy_id, q::timestamp + interval '10 hours', '03', round(l.loan_amount * l.interest_rate / 100 / 4), l.loan_amount, '01'
FROM policy.policy_loan l
CROSS JOIN LATERAL generate_series(l.loan_date + interval '3 months', LEAST(COALESCE(l.repaid_date, gen.as_of()), CASE WHEN l.loan_status = '03' THEN l.last_interest_date ELSE gen.as_of() END)::timestamp, interval '3 months') q
UNION ALL
SELECT l.loan_id, l.policy_id, l.repaid_date::timestamp + interval '15 hours', '02', l.loan_amount, 0, '02' FROM policy.policy_loan l WHERE l.loan_status = '02';

-- ============================================================================
-- 4. 수납 (납입계좌 / 회차별 수납이력 / 환급 / 최고통지)
-- ============================================================================
\echo '4. 수납 데이터 생성'
INSERT INTO billing.payment_account (policy_id, customer_id, payment_method, bank_code, bank_name, account_no_masked, account_no_hash, holder_name, transfer_day, is_active, valid_from, valid_to)
SELECT p.policy_id, p.policyholder_customer_id, p.payment_method,
       COALESCE(bp.bank_code, cp.bank_code), COALESCE(bp.bank_name, cp.bank_name),
       CASE WHEN p.payment_method = '02' THEN lpad(floor(x.r1 * 10000)::text, 4, '0') || '-****-****-' || lpad(floor(x.r2 * 10000)::text, 4, '0') ELSE gen.acct_masked() END,
       encode(sha256(('ACCT-' || p.policy_id || '-' || x.r1)::bytea), 'hex'),
       c.customer_name, (ARRAY[5,10,15,20,25])[1 + floor(x.r3 * 5)::int], true, p.effective_date, NULL
FROM policy.policy p
JOIN customer.customer c ON c.customer_id = p.policyholder_customer_id
CROSS JOIN LATERAL (SELECT p.policy_id AS k, random() r1, random() r2, random() r3, 1 + floor(random() * 19)::int AS bidx, 1 + floor(random() * 8)::int AS cidx) x
LEFT JOIN gen.bank_pool bp ON p.payment_method IN ('01','05') AND bp.idx = x.bidx
LEFT JOIN gen.card_pool cp ON p.payment_method = '02' AND cp.idx = x.cidx
WHERE p.payment_method IN ('01','02','05');
-- 과거 계좌(변경 이력) 10%
INSERT INTO billing.payment_account (policy_id, customer_id, payment_method, bank_code, bank_name, account_no_masked, account_no_hash, holder_name, transfer_day, is_active, valid_from, valid_to)
SELECT pa.policy_id, pa.customer_id, '01', bp.bank_code, bp.bank_name, gen.acct_masked(), encode(sha256(('OLD-' || pa.account_id)::bytea), 'hex'), pa.holder_name, pa.transfer_day, false,
       pa.valid_from, pa.valid_from + 200 + floor(x.r * 600)::int
FROM billing.payment_account pa
CROSS JOIN LATERAL (SELECT pa.account_id AS k, random() r0, random() r, 1 + floor(random() * 19)::int AS bidx) x
JOIN gen.bank_pool bp ON bp.idx = x.bidx
WHERE x.r0 < 0.10 AND pa.valid_from + 200 < gen.as_of();
UPDATE billing.payment_account pa SET valid_from = o.valid_to + 1
  FROM (SELECT policy_id, max(valid_to) AS valid_to FROM billing.payment_account WHERE NOT is_active GROUP BY policy_id) o
 WHERE pa.policy_id = o.policy_id AND pa.is_active;

\echo '   보험료수납이력 (최대 볼륨)'
INSERT INTO billing.premium_payment (policy_id, installment_no, due_date, premium_amount, paid_amount, payment_status, paid_at, payment_method, bank_code, receipt_no, retry_count, arrears_days)
SELECT ps.policy_id, d.n::int, d.due_date::date, ps.total_premium,
       CASE x.st WHEN '01' THEN ps.total_premium WHEN '03' THEN round(ps.total_premium * 0.5, -1) ELSE 0 END,
       x.st,
       CASE WHEN x.st IN ('01','03') THEN d.due_date::date + x.delay + make_interval(hours => 9 + floor(x.r * 9)::int, mins => floor(x.r * 59)::int) END,
       ps.payment_method, pa.bank_code,
       CASE WHEN x.st IN ('01','03') THEN 'R' || to_char(d.due_date, 'YYYYMMDD') || lpad(ps.policy_id::text, 10, '0') || lpad(d.n::text, 3, '0') END,
       CASE WHEN x.st IN ('01','03') AND x.delay > 4 THEN 1 + (x.delay / 7)::int WHEN x.st = '02' THEN LEAST(3, ((gen.as_of() - d.due_date::date) / 7))::int ELSE 0 END,
       CASE WHEN x.st IN ('01','03') THEN x.delay WHEN x.st = '02' THEN GREATEST(0, LEAST(COALESCE(ps.lapse_date, gen.as_of()), gen.as_of()) - d.due_date::date) ELSE 0 END
FROM gen.policy_stage ps
LEFT JOIN billing.payment_account pa ON pa.policy_id = ps.policy_id AND pa.is_active
CROSS JOIN LATERAL generate_series(ps.effective_date::timestamp, ps.pay_until::timestamp, make_interval(months => ps.freq_months)) WITH ORDINALITY AS d(due_date, n)
CROSS JOIN LATERAL (
    SELECT ps.policy_id AS k, random() AS r,
           CASE
             -- 실효(또는 실효후해지) 계약: 실효일 직전 2회차 미납
             WHEN ps.lapse_date IS NOT NULL AND NOT ps.reinstated AND d.due_date::date > ps.lapse_date - ps.freq_months * 31 - 5 THEN '02'
             -- 최근 회차: 진행 중 미납 비율 높음
             WHEN d.due_date::date > gen.as_of() - 12 THEN CASE WHEN random() < 0.85 THEN '01' ELSE '02' END
             ELSE CASE WHEN random() < 0.985 THEN '01' WHEN random() < 0.4 THEN '03' WHEN random() < 0.2 THEN '04' ELSE '02' END
           END AS st,
           CASE WHEN random() < 0.80 THEN 0 WHEN random() < 0.6 THEN 1 + floor(random() * 4)::int ELSE 5 + floor(random() * 20)::int END AS delay
) x
WHERE ps.freq_months IS NOT NULL AND ps.policy_status <> '07' AND d.due_date >= TIMESTAMP '2024-01-01';
-- 일시납: 초회 1건
INSERT INTO billing.premium_payment (policy_id, installment_no, due_date, premium_amount, paid_amount, payment_status, paid_at, payment_method, bank_code, receipt_no, retry_count, arrears_days)
SELECT ps.policy_id, 1, ps.effective_date, ps.total_premium, ps.total_premium, '01', ps.effective_date::timestamp + interval '11 hours', ps.payment_method, NULL,
       'R' || to_char(ps.effective_date, 'YYYYMMDD') || lpad(ps.policy_id::text, 10, '0') || '001', 0, 0
FROM gen.policy_stage ps WHERE ps.freq_months IS NULL AND ps.policy_status <> '07' AND ps.effective_date >= DATE '2024-01-01';

\echo '   환급/납입최고'
INSERT INTO billing.premium_refund (policy_id, payment_id, refund_type, refund_amount, requested_at, paid_at, refund_status, bank_code, account_no_masked)
SELECT p.policy_id, NULL, '02', p.accumulated_premium, p.termination_date::timestamp + interval '10 hours', (p.termination_date + 2)::timestamp + interval '15 hours', '02', bp.bank_code, gen.acct_masked()
FROM policy.policy p JOIN gen.bank_pool bp ON bp.idx = 1 + (p.policy_id % 19) WHERE p.policy_status = '07'
UNION ALL
SELECT pp.policy_id, pp.payment_id, '01', pp.premium_amount, pp.paid_at + interval '3 days', pp.paid_at + interval '6 days', '02', pp.bank_code, gen.acct_masked()
FROM billing.premium_payment pp
WHERE pp.payment_status = '01' AND pp.due_date >= DATE '2024-01-01' AND pp.retry_count >= 2 AND (pp.policy_id % 37) = 0;

INSERT INTO billing.lapse_notice (policy_id, notice_type, notice_date, delivery_channel, delivered_yn, unpaid_installments, unpaid_amount)
SELECT pp.policy_id, n.ntype, LEAST(gen.as_of(), pp.due_date + n.offset_days),
       (ARRAY['02','02','04','04','01','03'])[1 + (pp.policy_id + n.offset_days) % 6], CASE WHEN (pp.policy_id % 50) = 0 THEN 'N' ELSE 'Y' END,
       1, pp.premium_amount
FROM billing.premium_payment pp
CROSS JOIN LATERAL (VALUES ('01', 3), ('02', 20)) n(ntype, offset_days)
WHERE pp.payment_status = '02' AND pp.due_date + n.offset_days <= gen.as_of()
UNION ALL
SELECT ps.policy_id, n.ntype, ps.lapse_date + n.offset_days, '01', 'Y', 2, ps.total_premium * 2
FROM gen.policy_stage ps
CROSS JOIN LATERAL (VALUES ('03', -10), ('04', 1)) n(ntype, offset_days)
WHERE ps.lapse_date IS NOT NULL AND ps.lapse_date >= DATE '2019-01-01' AND ps.lapse_date + n.offset_days <= gen.as_of();

-- ============================================================================
-- 5. 보험금 청구 (사망 / 만기 / 생존급부) 및 심사·서류·조사·지급
-- ============================================================================
\echo '5. 보험금청구 생성'
CREATE TABLE gen.claim_stage AS
WITH death AS (   -- 사망보험금: 소멸(06) 계약
    SELECT ps.policy_id, ps.insured_customer_id, ps.policyholder_customer_id, '01'::text AS claim_type, ps.termination_date AS accident_date,
           CASE WHEN x.r1 < 0.80 THEN '01' WHEN x.r1 < 0.92 THEN '02' ELSE '03' END AS accident_type,
           ps.termination_date + 5 + floor(x.r2 * 25)::int AS receipt_date,
           ps.main_sum_assured AS claimed_amount, NULL::bigint AS policy_coverage_id, pc.coverage_id, x.r1, x.r2, x.r3, x.r4
    FROM gen.policy_stage ps
    JOIN LATERAL (SELECT pc.coverage_id FROM policy.policy_coverage pc JOIN product.coverage c ON c.coverage_id = pc.coverage_id WHERE pc.policy_id = ps.policy_id AND c.coverage_type = '01' LIMIT 1) pc ON true
    CROSS JOIN LATERAL (SELECT ps.policy_id AS k, random() r1, random() r2, random() r3, random() r4) x
    WHERE ps.policy_status = '06'
),
matured AS (      -- 만기보험금: 저축/교육 만기(05) 계약
    SELECT ps.policy_id, ps.insured_customer_id, ps.policyholder_customer_id, '06', ps.maturity_date, '04', ps.maturity_date + floor(x.r2 * 10)::int,
           ps.main_sum_assured, NULL::bigint, pc.coverage_id, x.r1, x.r2, x.r3, x.r4
    FROM gen.policy_stage ps
    JOIN LATERAL (SELECT pc.coverage_id FROM policy.policy_coverage pc JOIN product.coverage c ON c.coverage_id = pc.coverage_id WHERE pc.policy_id = ps.policy_id AND c.coverage_type = '01' LIMIT 1) pc ON true
    CROSS JOIN LATERAL (SELECT ps.policy_id AS k, random() r1, random() r2, random() r3, random() r4) x
    WHERE ps.policy_status = '05' AND ps.product_category IN ('06')
),
living AS (       -- 생존급부: 담보별 노출기간 × 발생률 샘플링
    SELECT ps.policy_id, ps.insured_customer_id, ps.policyholder_customer_id,
           CASE c.benefit_type WHEN '02' THEN '02' WHEN '03' THEN '03' WHEN '04' THEN '04' WHEN '08' THEN '09' WHEN '12' THEN '02' WHEN '11' THEN '03' WHEN '10' THEN '02' WHEN '05' THEN '05' ELSE '02' END,
           (pc.coverage_start_date + c.waiting_period_days + floor(x.r1 * GREATEST(1, x.exposure_days - c.waiting_period_days))::int)::date,
           CASE WHEN c.benefit_type IN ('12','05') OR c.coverage_code LIKE '%ACC%' THEN CASE WHEN x.r3 < 0.7 THEN '02' ELSE '03' END ELSE '01' END,
           NULL::date, -- receipt_date 후속 계산
           CASE c.benefit_basis WHEN '03' THEN pc.sum_assured * (3 + floor(x.r2 * 28)::int)
                                WHEN '02' THEN round((80000 + power(x.r2, 3) * 6000000)::numeric, -3)
                                ELSE CASE c.benefit_type WHEN '03' THEN pc.sum_assured * (ARRAY[0.2,0.4,0.6,1.0])[1 + floor(x.r2 * 4)::int] ELSE pc.sum_assured END END,
           pc.policy_coverage_id, pc.coverage_id, x.r1, x.r2, x.r3, x.r4
    FROM gen.policy_stage ps
    JOIN policy.policy_coverage pc ON pc.policy_id = ps.policy_id
    JOIN product.coverage c ON c.coverage_id = pc.coverage_id
    CROSS JOIN LATERAL (SELECT pc.policy_coverage_id AS k, random() r0, random() r1, random() r2, random() r3, random() r4,
                               (LEAST(COALESCE(ps.end_date, gen.as_of()), gen.as_of()) - pc.coverage_start_date) AS exposure_days) x
    WHERE c.benefit_type IN ('02','03','04','05','08','10','11','12') AND ps.policy_status <> '07'
      AND x.exposure_days > c.waiting_period_days + 30
      AND x.r0 < (x.exposure_days / 365.25) * CASE c.benefit_type WHEN '02' THEN 0.016 WHEN '03' THEN 0.045 WHEN '04' THEN 0.090 WHEN '05' THEN 0.004
                                                                  WHEN '08' THEN 0.50 WHEN '10' THEN 0.006 WHEN '11' THEN 0.20 ELSE 0.030 END
),
allc AS (
    SELECT * FROM death UNION ALL SELECT * FROM matured UNION ALL SELECT * FROM living
)
SELECT row_number() OVER (ORDER BY COALESCE(receipt_date, accident_date), policy_id, coverage_id) AS claim_id,
       a.policy_id, a.insured_customer_id, a.policyholder_customer_id, a.claim_type, a.accident_date, a.accident_type,
       LEAST(gen.as_of(), COALESCE(a.receipt_date, a.accident_date + 1 + floor(a.r3 * CASE WHEN a.claim_type = '09' THEN 20 ELSE 60 END)::int)) AS receipt_date,
       a.claimed_amount, a.policy_coverage_id, a.coverage_id, a.r1, a.r2, a.r3, a.r4,
       CASE WHEN a.claim_type IN ('01','06') THEN CASE WHEN a.r4 < 0.97 THEN '05' ELSE '02' END
            WHEN LEAST(gen.as_of(), COALESCE(a.receipt_date, a.accident_date + 1 + floor(a.r3 * 60)::int)) > gen.as_of() - 45 AND a.r4 < 0.50 THEN
                 CASE WHEN a.r4 < 0.12 THEN '01' WHEN a.r4 < 0.35 THEN '02' WHEN a.r4 < 0.42 THEN '03' ELSE '04' END
            WHEN a.r4 < 0.80 THEN '05' WHEN a.r4 < 0.86 THEN '07' WHEN a.r4 < 0.94 THEN '06' WHEN a.r4 < 0.96 THEN '08' ELSE '05' END AS claim_status
FROM allc a;
CREATE INDEX ON gen.claim_stage (claim_id);
CREATE INDEX ON gen.claim_stage (policy_id);
ANALYZE gen.claim_stage;
SELECT count(*) AS n_claim FROM gen.claim_stage \gset
\echo '   청구 수' :n_claim

INSERT INTO claim.claim (claim_id, claim_no, policy_id, insured_customer_id, claimant_customer_id, claim_type, accident_date, accident_type, diagnosis_code, hospital_name,
        receipt_date, receipt_channel, claimed_amount, approved_amount, paid_amount, claim_status, decision_date, adjuster_user_id, fraud_suspicion_yn, created_at, updated_at)
SELECT cs.claim_id, 'CL' || to_char(cs.receipt_date, 'YYYYMM') || lpad(cs.claim_id::text, 9, '0'), cs.policy_id, cs.insured_customer_id,
       CASE WHEN cs.claim_type = '01' THEN COALESCE(bf.customer_id, cs.policyholder_customer_id) ELSE cs.policyholder_customer_id END,
       cs.claim_type, cs.accident_date, cs.accident_type,
       dp.code, hp.name, cs.receipt_date,
       CASE WHEN cs.r1 < 0.45 THEN '01' WHEN cs.r1 < 0.60 THEN '02' WHEN cs.r1 < 0.65 THEN '03' WHEN cs.r1 < 0.75 THEN '04' ELSE '05' END,
       cs.claimed_amount,
       CASE cs.claim_status WHEN '05' THEN cs.claimed_amount WHEN '04' THEN cs.claimed_amount WHEN '07' THEN round(cs.claimed_amount * (0.3 + cs.r2 * 0.5)::numeric, -3) WHEN '06' THEN 0 WHEN '08' THEN 0 END,
       CASE cs.claim_status WHEN '05' THEN cs.claimed_amount WHEN '07' THEN round(cs.claimed_amount * (0.3 + cs.r2 * 0.5)::numeric, -3) WHEN '06' THEN 0 WHEN '08' THEN 0 END,
       cs.claim_status,
       CASE WHEN cs.claim_status IN ('04','05','06','07','08') THEN LEAST(gen.as_of(), cs.receipt_date + CASE WHEN cs.claim_type IN ('01','05') THEN 5 + floor(cs.r3 * 20)::int ELSE 1 + floor(cs.r3 * 6)::int END) END,
       CASE WHEN cs.claim_type = '09' AND cs.claimed_amount < 300000 AND cs.r2 < 0.6 THEN NULL ELSE up.user_id END,
       CASE WHEN cs.r4 > 0.985 OR (cs.claim_status = '03') THEN 'Y' ELSE 'N' END,
       cs.receipt_date::timestamp + interval '10 hours', COALESCE(LEAST(gen.as_of(), cs.receipt_date + 7), cs.receipt_date)::timestamp + interval '16 hours'
FROM gen.claim_stage cs
JOIN gen.diag_cnt dc ON dc.claim_type = CASE cs.claim_type WHEN '09' THEN '04' WHEN '01' THEN '02' WHEN '06' THEN '04' WHEN '05' THEN '03' WHEN '10' THEN '02' ELSE cs.claim_type END
JOIN gen.diag_pool dp ON dp.claim_type = dc.claim_type AND dp.idx = 1 + floor(cs.r2 * dc.cnt)::int
JOIN gen.hosp_pool hp ON hp.idx = 1 + floor(cs.r3 * :n_hosp)::int
LEFT JOIN gen.user_pool up ON up.role_code = 'CLAIM_ADJUSTER' AND up.idx = 1 + (cs.claim_id % :n_adj)
LEFT JOIN LATERAL (SELECT pp.customer_id FROM policy.policy_party pp WHERE pp.policy_id = cs.policy_id AND pp.party_role = '04' LIMIT 1) bf ON cs.claim_type = '01';
SELECT setval(pg_get_serial_sequence('claim.claim', 'claim_id'), GREATEST(1, :n_claim));

\echo '   청구담보/서류/심사/조사/지급'
INSERT INTO claim.claim_coverage (claim_id, policy_coverage_id, coverage_id, claimed_amount, assessed_amount, approved_amount, assessment_result, rejection_reason_code)
SELECT cs.claim_id, COALESCE(cs.policy_coverage_id, pcm.policy_coverage_id), cs.coverage_id, cs.claimed_amount,
       CASE WHEN c.claim_status IN ('01','02','03') THEN NULL ELSE c.approved_amount END,
       CASE WHEN c.claim_status IN ('01','02','03') THEN NULL ELSE c.approved_amount END,
       CASE c.claim_status WHEN '05' THEN '01' WHEN '04' THEN '01' WHEN '07' THEN '02' WHEN '06' THEN CASE WHEN cs.r3 < 0.5 THEN '03' ELSE '04' END WHEN '08' THEN NULL ELSE NULL END,
       CASE WHEN c.claim_status = '06' THEN (ARRAY['01','02','03','04','05'])[1 + floor(cs.r3 * 5)::int] WHEN c.claim_status = '07' THEN '03' END
FROM gen.claim_stage cs
JOIN claim.claim c ON c.claim_id = cs.claim_id
LEFT JOIN LATERAL (SELECT pc.policy_coverage_id FROM policy.policy_coverage pc WHERE pc.policy_id = cs.policy_id AND pc.coverage_id = cs.coverage_id LIMIT 1) pcm ON cs.policy_coverage_id IS NULL;
-- 2차 담보(입원일당 동반 청구) 30%
INSERT INTO claim.claim_coverage (claim_id, policy_coverage_id, coverage_id, claimed_amount, assessed_amount, approved_amount, assessment_result, rejection_reason_code)
SELECT cs.claim_id, pc.policy_coverage_id, pc.coverage_id, pc.sum_assured * (3 + floor(cs.r2 * 10)::int),
       CASE WHEN c.claim_status IN ('05','07','04') THEN pc.sum_assured * (3 + floor(cs.r2 * 10)::int) WHEN c.claim_status = '06' THEN 0 END,
       CASE WHEN c.claim_status IN ('05','07','04') THEN pc.sum_assured * (3 + floor(cs.r2 * 10)::int) WHEN c.claim_status = '06' THEN 0 END,
       CASE c.claim_status WHEN '05' THEN '01' WHEN '04' THEN '01' WHEN '07' THEN '01' WHEN '06' THEN '03' END, CASE WHEN c.claim_status = '06' THEN '03' END
FROM gen.claim_stage cs
JOIN claim.claim c ON c.claim_id = cs.claim_id
JOIN LATERAL (SELECT pc.policy_coverage_id, pc.coverage_id, pc.sum_assured FROM policy.policy_coverage pc JOIN product.coverage cv ON cv.coverage_id = pc.coverage_id
              WHERE pc.policy_id = cs.policy_id AND cv.benefit_type = '04' AND cv.benefit_basis = '03' AND pc.coverage_id <> cs.coverage_id LIMIT 1) pc ON true
WHERE cs.claim_type IN ('02','03') AND cs.r1 < 0.30;

INSERT INTO claim.claim_document (claim_id, document_type, file_name, file_size_bytes, storage_path, received_at, verified_yn, verified_by)
SELECT c.claim_id, d.dtype, cd.code_name || '_' || c.claim_no || '.pdf', (100000 + floor(x.r * 4900000))::int,
       '/ecm/claims/' || to_char(c.receipt_date, 'YYYY/MM') || '/' || c.claim_no || '/' || d.dtype || '.pdf',
       c.receipt_date::timestamp + interval '10 hours' + make_interval(mins => d.ord * 3),
       CASE WHEN c.claim_status IN ('01') THEN 'N' WHEN x.r < 0.97 THEN 'Y' ELSE 'N' END,
       CASE WHEN c.claim_status <> '01' AND x.r < 0.97 THEN c.adjuster_user_id END
FROM claim.claim c
CROSS JOIN LATERAL (
    SELECT c.claim_id AS k, '01' AS dtype, 1 AS ord, 0.0 AS need
    UNION ALL SELECT c.claim_id, '08', 2, 0.10
    UNION ALL SELECT c.claim_id, '09', 3, 0.10
    UNION ALL SELECT c.claim_id, CASE c.claim_type WHEN '01' THEN '06' WHEN '02' THEN '02' WHEN '03' THEN '05' WHEN '04' THEN '04' WHEN '09' THEN '03' WHEN '05' THEN '02' WHEN '06' THEN '10' ELSE '02' END, 4, 0.0
    UNION ALL SELECT c.claim_id, CASE c.claim_type WHEN '01' THEN '07' WHEN '03' THEN '02' WHEN '04' THEN '03' WHEN '09' THEN '02' ELSE '03' END, 5, 0.45
) d
JOIN common.code cd ON cd.code_group_id = 'DOCUMENT_TYPE' AND cd.code = d.dtype
CROSS JOIN LATERAL (SELECT random() AS r WHERE c.claim_id IS NOT NULL) x
WHERE x.r >= d.need;

INSERT INTO claim.claim_assessment (claim_id, assessment_seq, assessment_type, assessor_user_id, assessment_result, approved_amount, medical_advice_yn, assessed_at, comments)
SELECT c.claim_id, 1,
       CASE WHEN c.adjuster_user_id IS NULL THEN '01' ELSE '02' END, c.adjuster_user_id,
       CASE c.claim_status WHEN '05' THEN '01' WHEN '04' THEN '01' WHEN '07' THEN '02' WHEN '06' THEN '03' WHEN '03' THEN '04' WHEN '02' THEN '05' WHEN '08' THEN '05' ELSE '05' END,
       c.approved_amount, 'N',
       LEAST(gen.as_of(), c.receipt_date + 1 + floor(cs.r3 * 5)::int)::timestamp + interval '14 hours',
       CASE c.claim_status WHEN '05' THEN '서류 확인 완료, 약관상 지급사유 해당' WHEN '07' THEN '일부 담보 보장범위 외 → 일부지급' WHEN '06' THEN '면책기간 내 진단 또는 고지의무 위반으로 부지급' WHEN '03' THEN '사고경위 확인 필요, 조사 의뢰' WHEN '02' THEN '추가 서류(진료기록) 요청' END
FROM claim.claim c JOIN gen.claim_stage cs ON cs.claim_id = c.claim_id
WHERE c.claim_status <> '01';
INSERT INTO claim.claim_assessment (claim_id, assessment_seq, assessment_type, assessor_user_id, assessment_result, approved_amount, medical_advice_yn, assessed_at, comments)
SELECT c.claim_id, 2, CASE WHEN cs.r2 < 0.7 THEN '03' ELSE '04' END, up.user_id,
       CASE c.claim_status WHEN '05' THEN '01' WHEN '07' THEN '02' WHEN '06' THEN '03' ELSE '05' END, c.approved_amount, CASE WHEN cs.r2 < 0.7 THEN 'Y' ELSE 'N' END,
       LEAST(gen.as_of(), c.receipt_date + 5 + floor(cs.r3 * 10)::int)::timestamp + interval '16 hours',
       CASE WHEN cs.r2 < 0.7 THEN '의료자문 결과: 진단 확정 소견과 부합' ELSE '손해사정 보고서 검토 완료' END
FROM claim.claim c JOIN gen.claim_stage cs ON cs.claim_id = c.claim_id
JOIN gen.user_pool up ON up.role_code = 'CLAIM_ADJUSTER' AND up.idx = 1 + ((c.claim_id * 7) % :n_adj)
WHERE c.claim_status IN ('05','06','07') AND (c.claim_type IN ('01','02','05') OR c.claimed_amount > 20000000) AND cs.r1 < 0.30;

INSERT INTO claim.claim_investigation (claim_id, investigator_user_id, investigation_type, start_date, end_date, result_code, result_summary)
SELECT c.claim_id, up.user_id,
       CASE WHEN cs.r2 < 0.35 THEN '01' WHEN cs.r2 < 0.70 THEN '02' WHEN cs.r2 < 0.90 THEN '03' ELSE '04' END,
       c.receipt_date + 2,
       CASE WHEN c.claim_status = '03' THEN NULL ELSE LEAST(gen.as_of(), c.receipt_date + 9 + floor(cs.r3 * 25)::int) END,
       CASE WHEN c.claim_status = '03' THEN '05' WHEN cs.r3 < 0.60 THEN '01' WHEN cs.r3 < 0.75 THEN '02' WHEN cs.r3 < 0.88 THEN '03' ELSE '04' END,
       CASE WHEN c.claim_status = '03' THEN '병원 진료기록 및 사고 경위 확인 진행 중'
            WHEN cs.r3 < 0.60 THEN '진료기록·사고경위 확인 결과 특이사항 없음'
            WHEN cs.r3 < 0.75 THEN '청약 전 동일 부위 치료 이력 확인(고지의무 위반 소지)'
            WHEN cs.r3 < 0.88 THEN '다수 보험사 중복 가입 및 단기간 반복 청구 정황, SIU 이관'
            ELSE '사고 일시·장소가 청구서 기재와 상이함' END
FROM claim.claim c JOIN gen.claim_stage cs ON cs.claim_id = c.claim_id
JOIN gen.user_pool up ON up.role_code = 'INVESTIGATOR' AND up.idx = 1 + (c.claim_id % :n_inv)
WHERE c.fraud_suspicion_yn = 'Y' OR c.claim_status = '03' OR (cs.r4 > 0.96 AND c.claim_status IN ('05','06','07'));

INSERT INTO claim.claim_payment (claim_id, policy_id, paid_at, payment_seq, payment_type, amount, withholding_tax, net_amount, payee_customer_id, bank_code, account_no_masked, payment_status)
-- 단일 지급 (92%) / 가지급+잔여 (8%)
SELECT c.claim_id, c.policy_id, LEAST(gen.as_of(), c.decision_date + 1 + floor(cs.r1 * 2)::int)::timestamp + interval '11 hours', 1,
       CASE WHEN cs.r2 < 0.08 THEN '02' ELSE '01' END,
       CASE WHEN cs.r2 < 0.08 THEN round(c.paid_amount * 0.3, -3) ELSE c.paid_amount END, 0,
       CASE WHEN cs.r2 < 0.08 THEN round(c.paid_amount * 0.3, -3) ELSE c.paid_amount END,
       c.claimant_customer_id, bp.bank_code, gen.acct_masked(),
       CASE WHEN cs.r3 < 0.993 THEN '01' WHEN cs.r3 < 0.998 THEN '02' ELSE '03' END
FROM claim.claim c JOIN gen.claim_stage cs ON cs.claim_id = c.claim_id
JOIN gen.bank_pool bp ON bp.idx = 1 + (c.claim_id % 19)
WHERE c.claim_status IN ('05','07') AND c.paid_amount > 0
UNION ALL
SELECT c.claim_id, c.policy_id, LEAST(gen.as_of(), c.decision_date + 6 + floor(cs.r1 * 5)::int)::timestamp + interval '11 hours', 2, '01',
       c.paid_amount - round(c.paid_amount * 0.3, -3), 0, c.paid_amount - round(c.paid_amount * 0.3, -3), c.claimant_customer_id, bp.bank_code, gen.acct_masked(), '01'
FROM claim.claim c JOIN gen.claim_stage cs ON cs.claim_id = c.claim_id
JOIN gen.bank_pool bp ON bp.idx = 1 + (c.claim_id % 19)
WHERE c.claim_status IN ('05','07') AND c.paid_amount > 0 AND cs.r2 < 0.08
UNION ALL
-- 지연이자 2%
SELECT c.claim_id, c.policy_id, LEAST(gen.as_of(), c.decision_date + 12)::timestamp + interval '11 hours', 3, '03', round(c.paid_amount * 0.012, -2), 0, round(c.paid_amount * 0.012, -2),
       c.claimant_customer_id, bp.bank_code, gen.acct_masked(), '01'
FROM claim.claim c JOIN gen.claim_stage cs ON cs.claim_id = c.claim_id
JOIN gen.bank_pool bp ON bp.idx = 1 + (c.claim_id % 19)
WHERE c.claim_status IN ('05','07') AND c.paid_amount > 0 AND cs.r4 BETWEEN 0.50 AND 0.52;

-- ============================================================================
-- 6. 수수료 원장 (2024-01 이후 계약, 24개월)
-- ============================================================================
\echo '6. 수수료 원장 생성'
INSERT INTO commission.commission_ledger (agent_id, org_id, policy_id, settlement_month, commission_type, base_premium, rate, commission_amount, clawback_amount, tax_amount, net_amount, payment_status, paid_at)
SELECT p.agent_id, p.org_id, p.policy_id, m.sm, CASE WHEN n.n <= 12 THEN '01' ELSE '02' END,
       round(p.annualized_premium / 12), cr.rate,
       round(p.annualized_premium / 12 * cr.rate / 100, -1), 0,
       round(round(p.annualized_premium / 12 * cr.rate / 100, -1) * 0.033, -1),
       round(p.annualized_premium / 12 * cr.rate / 100, -1) - round(round(p.annualized_premium / 12 * cr.rate / 100, -1) * 0.033, -1),
       CASE WHEN m.sm >= date_trunc('month', gen.as_of())::date THEN '02' ELSE '03' END,
       CASE WHEN m.sm < date_trunc('month', gen.as_of())::date THEN (m.sm + 24)::timestamp + interval '10 hours' END
FROM policy.policy p
CROSS JOIN LATERAL generate_series(1, LEAST(CASE WHEN p.payment_frequency = '05' THEN 1 ELSE 24 END,
                                            ((extract(year FROM age(LEAST(COALESCE(p.lapse_date, p.termination_date, gen.as_of()), gen.as_of()), p.contract_date)) * 12
                                            + extract(month FROM age(LEAST(COALESCE(p.lapse_date, p.termination_date, gen.as_of()), gen.as_of()), p.contract_date)))::int + 1))) AS n
CROSS JOIN LATERAL (SELECT (date_trunc('month', p.contract_date) + make_interval(months => n.n))::date AS sm) m
JOIN commission.commission_rate cr ON cr.product_id = p.product_id AND cr.channel_type = p.channel_type
     AND cr.commission_type = CASE WHEN n.n <= 12 THEN '01' ELSE '02' END AND cr.policy_year = CASE WHEN n.n <= 12 THEN 1 ELSE 2 END
WHERE p.contract_date >= DATE '2024-01-01' AND m.sm <= date_trunc('month', gen.as_of())::date
UNION ALL
-- 13회차 유지율 보너스
SELECT p.agent_id, p.org_id, p.policy_id, (date_trunc('month', p.contract_date) + interval '13 months')::date, '03',
       round(p.annualized_premium / 12), cr.rate, round(p.annualized_premium / 12 * cr.rate / 100, -1), 0,
       round(round(p.annualized_premium / 12 * cr.rate / 100, -1) * 0.033, -1),
       round(p.annualized_premium / 12 * cr.rate / 100, -1) - round(round(p.annualized_premium / 12 * cr.rate / 100, -1) * 0.033, -1), '03',
       (date_trunc('month', p.contract_date) + interval '13 months' + interval '24 days')::timestamptz
FROM policy.policy p
JOIN commission.commission_rate cr ON cr.product_id = p.product_id AND cr.channel_type = p.channel_type AND cr.commission_type = '03' AND cr.policy_year = 2
WHERE p.contract_date >= DATE '2024-01-01' AND p.payment_frequency <> '05'
  AND (date_trunc('month', p.contract_date) + interval '13 months')::date <= date_trunc('month', gen.as_of())::date
  AND COALESCE(p.lapse_date, p.termination_date, gen.as_of()) > (p.contract_date + interval '13 months')::date
UNION ALL
-- 환수: 13개월 내 실효/해지
SELECT p.agent_id, p.org_id, p.policy_id, date_trunc('month', COALESCE(p.lapse_date, p.termination_date))::date + interval '1 month', '04',
       round(p.annualized_premium / 12), cr.rate, 0,
       round(p.annualized_premium / 12 * cr.rate / 100 * GREATEST(1, 13 - p.paid_installments) / 13.0 * p.paid_installments, -1),
       0,
       -round(p.annualized_premium / 12 * cr.rate / 100 * GREATEST(1, 13 - p.paid_installments) / 13.0 * p.paid_installments, -1), '03',
       (date_trunc('month', COALESCE(p.lapse_date, p.termination_date))::date + interval '1 month' + interval '24 days')::timestamptz
FROM policy.policy p
JOIN commission.commission_rate cr ON cr.product_id = p.product_id AND cr.channel_type = p.channel_type AND cr.commission_type = '01' AND cr.policy_year = 1
WHERE p.contract_date >= DATE '2024-01-01' AND p.policy_status IN ('03','04') AND p.payment_frequency <> '05'
  AND COALESCE(p.lapse_date, p.termination_date) < (p.contract_date + interval '13 months')::date
  AND (date_trunc('month', COALESCE(p.lapse_date, p.termination_date)) + interval '1 month')::date <= date_trunc('month', gen.as_of())::date;

-- ============================================================================
-- 7. 재보험 출재 / 정산
-- ============================================================================
\echo '7. 재보험 생성'
INSERT INTO reinsurance.cession (policy_coverage_id, policy_id, treaty_id, cession_date, ceded_sum_assured, cession_rate, cession_status)
SELECT DISTINCT ON (pc.policy_coverage_id) pc.policy_coverage_id, pc.policy_id, t.treaty_id, p.contract_date + 1 + (pc.policy_coverage_id % 20)::int,
       CASE t.treaty_type WHEN '02' THEN LEAST(t.treaty_limit, pc.sum_assured - t.retention_amount) WHEN '04' THEN pc.sum_assured - t.retention_amount ELSE round(pc.sum_assured * t.cession_rate) END,
       round((CASE t.treaty_type WHEN '02' THEN LEAST(t.treaty_limit, pc.sum_assured - t.retention_amount) WHEN '04' THEN pc.sum_assured - t.retention_amount ELSE round(pc.sum_assured * t.cession_rate) END / pc.sum_assured)::numeric, 4),
       CASE WHEN p.policy_status IN ('03','04','05','06','07') THEN '02' ELSE '01' END
FROM policy.policy_coverage pc
JOIN policy.policy p ON p.policy_id = pc.policy_id
JOIN product.coverage c ON c.coverage_id = pc.coverage_id
JOIN reinsurance.treaty t ON t.covered_benefit_type = c.benefit_type AND t.treaty_type <> '03'
     AND p.contract_date >= t.effective_from AND p.contract_date <= COALESCE(t.effective_to, DATE '9999-12-31')
     AND pc.sum_assured > t.retention_amount
     AND (t.treaty_code <> 'TR-GROUP-QS' OR p.channel_type = '06') AND (t.treaty_code = 'TR-GROUP-QS' OR p.channel_type <> '06')
     AND (t.treaty_type <> '04' OR pc.sum_assured > 1000000000)
WHERE (c.benefit_type IN ('01','02','05','10') OR (c.benefit_type = '08' AND c.coverage_type = '01'))
ORDER BY pc.policy_coverage_id, CASE t.treaty_type WHEN '04' THEN 0 WHEN '01' THEN 1 ELSE 2 END;

INSERT INTO reinsurance.cession_premium (cession_id, treaty_id, policy_id, settlement_month, ceded_premium, ri_commission, recovered_claim, settlement_status)
SELECT ce.cession_id, ce.treaty_id, ce.policy_id, q::date,
       round(pc.premium * CASE p.payment_frequency WHEN '01' THEN 3 WHEN '02' THEN 1 WHEN '03' THEN 0.5 WHEN '04' THEN 0.25 ELSE 0.05 END * ce.cession_rate, -1),
       round(pc.premium * CASE p.payment_frequency WHEN '01' THEN 3 WHEN '02' THEN 1 WHEN '03' THEN 0.5 WHEN '04' THEN 0.25 ELSE 0.05 END * ce.cession_rate * 0.25, -1),
       CASE WHEN (ce.cession_id + extract(month FROM q)::int) % 97 = 0 THEN round(ce.ceded_sum_assured * 0.1, -4) ELSE 0 END,
       CASE WHEN q::date >= date_trunc('quarter', gen.as_of())::date THEN '01' ELSE '03' END
FROM reinsurance.cession ce
JOIN policy.policy_coverage pc ON pc.policy_coverage_id = ce.policy_coverage_id
JOIN policy.policy p ON p.policy_id = ce.policy_id
CROSS JOIN LATERAL generate_series(date_trunc('quarter', GREATEST(ce.cession_date, DATE '2024-01-01'))::timestamp,
                                   LEAST(gen.as_of(), COALESCE(p.lapse_date, p.termination_date, gen.as_of()))::timestamp, interval '3 months') q
WHERE q::date >= date_trunc('quarter', ce.cession_date)::date;

-- ============================================================================
-- 8. 회계 (분개 / 책임준비금 스냅샷)
-- ============================================================================
\echo '8. 회계분개 생성'
CREATE SEQUENCE gen.jn_seq;
-- (a) 일별·지점별 보험료 수납 전표
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT d.dt, 'JB' || to_char(d.dt, 'YYYYMMDD') || lpad(d.org_id::text, 4, '0'), l.line_no,
       CASE l.line_no WHEN 1 THEN '1110' ELSE '2100' END,
       CASE l.line_no WHEN 1 THEN d.amt ELSE 0 END, CASE l.line_no WHEN 1 THEN 0 ELSE d.amt END,
       'BILLING', 'DAILY_COLLECTION', NULL, NULL, d.org_id, '보험료 수납(' || to_char(d.dt, 'YYYY-MM-DD') || ') ' || d.cnt || '건', 'Y', d.dt::timestamp + interval '22 hours'
FROM (SELECT pp.paid_at::date AS dt, p.org_id, sum(pp.paid_amount) AS amt, count(*) AS cnt
        FROM billing.premium_payment pp JOIN policy.policy p ON p.policy_id = pp.policy_id
       WHERE pp.payment_status IN ('01','03') AND pp.paid_at >= TIMESTAMPTZ '2024-01-01'
       GROUP BY 1, 2) d
CROSS JOIN (VALUES (1), (2)) l(line_no);
-- (b) 보험금 지급 전표(건별)
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT cp.paid_at::date, 'JC' || to_char(cp.paid_at, 'YYYYMMDD') || lpad(cp.payment_id::text, 10, '0'), l.line_no,
       CASE l.line_no WHEN 1 THEN CASE cp.payment_type WHEN '03' THEN '5410' ELSE '5110' END ELSE '1110' END,
       CASE l.line_no WHEN 1 THEN cp.net_amount ELSE 0 END, CASE l.line_no WHEN 1 THEN 0 ELSE cp.net_amount END,
       'CLAIM', 'CLAIM_PAYMENT', cp.payment_id, cp.policy_id, p.org_id, '보험금 지급 ' || c.claim_no, 'Y', cp.paid_at + interval '6 hours'
FROM claim.claim_payment cp JOIN claim.claim c ON c.claim_id = cp.claim_id JOIN policy.policy p ON p.policy_id = cp.policy_id
CROSS JOIN (VALUES (1), (2)) l(line_no)
WHERE cp.paid_at >= TIMESTAMPTZ '2024-01-01' AND cp.payment_status = '01';
-- (c) 모집인·월별 수수료 전표
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT (cl.settlement_month + 24)::date, 'JM' || to_char(cl.settlement_month, 'YYYYMM') || lpad(cl.agent_id::text, 7, '0'), l.line_no,
       CASE l.line_no WHEN 1 THEN '5210' ELSE '2310' END,
       CASE l.line_no WHEN 1 THEN cl.amt ELSE 0 END, CASE l.line_no WHEN 1 THEN 0 ELSE cl.amt END,
       'COMMISSION', 'AGENT_MONTHLY', cl.agent_id, NULL, cl.org_id, to_char(cl.settlement_month, 'YYYY-MM') || ' 모집수수료', 'Y', (cl.settlement_month + 24)::timestamp + interval '20 hours'
FROM (SELECT agent_id, org_id, settlement_month, sum(net_amount) AS amt FROM commission.commission_ledger WHERE payment_status = '03' GROUP BY 1, 2, 3) cl
CROSS JOIN (VALUES (1), (2)) l(line_no)
WHERE cl.amt <> 0;
-- (d) 해약환급금 지급 전표
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT s.paid_at::date, 'JS' || to_char(s.paid_at, 'YYYYMMDD') || lpad(s.surrender_id::text, 10, '0'), l.line_no,
       CASE l.line_no WHEN 1 THEN CASE s.surrender_type WHEN '03' THEN '5520' ELSE '5510' END ELSE '1110' END,
       CASE l.line_no WHEN 1 THEN s.paid_amount ELSE 0 END, CASE l.line_no WHEN 1 THEN 0 ELSE s.paid_amount END,
       'BILLING', 'SURRENDER', s.surrender_id, s.policy_id, p.org_id, CASE s.surrender_type WHEN '03' THEN '청약철회 환급' ELSE '해약환급금 지급' END, 'Y', s.paid_at + interval '5 hours'
FROM policy.surrender s JOIN policy.policy p ON p.policy_id = s.policy_id
CROSS JOIN (VALUES (1), (2)) l(line_no)
WHERE s.paid_at >= TIMESTAMPTZ '2024-01-01' AND s.paid_amount > 0;
-- (e) 약관대출 거래 전표
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT t.txn_at::date, 'JL' || to_char(t.txn_at, 'YYYYMMDD') || lpad(t.txn_id::text, 10, '0'), l.line_no,
       CASE t.txn_type WHEN '01' THEN CASE l.line_no WHEN 1 THEN '1310' ELSE '1110' END
                       WHEN '02' THEN CASE l.line_no WHEN 1 THEN '1110' ELSE '1310' END
                       ELSE CASE l.line_no WHEN 1 THEN '1110' ELSE '4220' END END,
       CASE l.line_no WHEN 1 THEN t.amount ELSE 0 END, CASE l.line_no WHEN 1 THEN 0 ELSE t.amount END,
       'LOAN', 'LOAN_TXN', t.txn_id, t.policy_id, p.org_id, CASE t.txn_type WHEN '01' THEN '약관대출 실행' WHEN '02' THEN '약관대출 원금상환' ELSE '약관대출 이자수입' END, 'Y', t.txn_at + interval '4 hours'
FROM policy.policy_loan_transaction t JOIN policy.policy p ON p.policy_id = t.policy_id
CROSS JOIN (VALUES (1), (2)) l(line_no)
WHERE t.txn_at >= TIMESTAMPTZ '2024-01-01';
-- (f) 월말 상품별 준비금 전입 전표
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT (m + interval '1 month' - interval '1 day')::date, 'JA' || to_char(m, 'YYYYMM') || lpad(p.product_id::text, 4, '0'), l.line_no,
       CASE l.line_no WHEN 1 THEN '5120' ELSE '2110' END,
       CASE l.line_no WHEN 1 THEN a.amt ELSE 0 END, CASE l.line_no WHEN 1 THEN 0 ELSE a.amt END,
       'ACTUARIAL', 'RESERVE_MOVEMENT', p.product_id, NULL, 1, to_char(m, 'YYYY-MM') || ' ' || p.product_code || ' 보험계약부채 전입', 'Y', (m + interval '1 month')::timestamp + interval '3 hours'
FROM product.product p
JOIN (SELECT product_id, round((sum(annualized_premium) / 12 * 0.6)::numeric, -3) AS amt FROM policy.policy WHERE policy_status IN ('01','02') GROUP BY product_id) a ON a.product_id = p.product_id
CROSS JOIN generate_series(DATE '2024-01-01', date_trunc('month', gen.as_of() - interval '1 month')::date, interval '1 month') m
CROSS JOIN (VALUES (1), (2)) l(line_no)
WHERE a.amt > 0;

\echo '   책임준비금 월말 스냅샷 (' :reserve_months '개월)'
INSERT INTO accounting.reserve_snapshot (snapshot_date, policy_id, product_id, ifrs17_group_id, policy_year, premium_reserve, unearned_premium_reserve, claim_reserve, surrender_value, best_estimate_liability, risk_adjustment, contractual_service_margin)
SELECT sd.snap, p.policy_id, p.product_id, p.ifrs17_group_id, py.policy_year,
       round(acc.acc_premium * COALESCE(rf.reserve_rate, 0.6)),
       CASE WHEN p.payment_frequency = '04' THEN round(p.premium_amount * (12 - (extract(month FROM age(sd.snap, p.effective_date))::int % 12)) / 12.0) ELSE 0 END,
       CASE WHEN (p.policy_id + extract(month FROM sd.snap)::int) % 40 = 0 THEN round(p.main_sum_assured * 0.05, -4) ELSE 0 END,
       round(acc.acc_premium * COALESCE(rf.surrender_rate, 0.5)),
       round(acc.acc_premium * COALESCE(rf.reserve_rate, 0.6) * (0.92 + ((p.policy_id * 13) % 100) / 1000.0)),
       round(acc.acc_premium * COALESCE(rf.reserve_rate, 0.6) * 0.04),
       GREATEST(0, round(acc.acc_premium * 0.08 * GREATEST(0, 1 - py.policy_year / NULLIF(GREATEST(p.payment_term, 1), 0)::numeric)))
FROM generate_series(1, :reserve_months) i
CROSS JOIN LATERAL (SELECT (date_trunc('month', gen.as_of()) - make_interval(months => i) + interval '1 month' - interval '1 day')::date AS snap) sd
JOIN policy.policy p ON p.effective_date <= sd.snap
     AND (p.termination_date IS NULL OR p.termination_date > sd.snap)
     AND (p.lapse_date IS NULL OR p.lapse_date > sd.snap OR p.reinstatement_count > 0)
     AND p.policy_status <> '07'
CROSS JOIN LATERAL (SELECT LEAST(40, extract(year FROM age(sd.snap, p.effective_date))::int + 1) AS policy_year) py
CROSS JOIN LATERAL (SELECT CASE WHEN p.payment_frequency = '05' THEN p.premium_amount
                                ELSE p.premium_amount * LEAST(p.paid_installments,
                                     ((extract(year FROM age(LEAST(sd.snap, p.payment_end_date), p.effective_date)) * 12 + extract(month FROM age(LEAST(sd.snap, p.payment_end_date), p.effective_date)))::int
                                       / CASE p.payment_frequency WHEN '01' THEN 1 WHEN '02' THEN 3 WHEN '03' THEN 6 ELSE 12 END) + 1) END AS acc_premium) acc
LEFT JOIN product.reserve_factor rf ON rf.product_version_id = p.product_version_id AND rf.payment_term = p.payment_term AND rf.policy_year = py.policy_year;

-- ============================================================================
-- 9. 고객서비스 (상담이력 / 민원)
-- ============================================================================
\echo '9. 상담이력/민원 생성'
INSERT INTO service.contact_history (customer_id, policy_id, contact_at, channel_code, contact_category, contact_summary, handled_by, handle_duration_sec, satisfaction_score, follow_up_required_yn)
SELECT p.policyholder_customer_id, CASE WHEN x.r1 < 0.65 THEN p.policy_id END, x.cat_at,
       x.channel, x.cat,
       CASE x.cat WHEN '01' THEN (ARRAY['계약 내용 및 보장 내역 안내','보험료 납입 현황 및 만기일 안내','증권 재발행 방법 안내','해약환급금 예시 안내'])[1 + floor(x.r2 * 4)::int]
                  WHEN '02' THEN (ARRAY['자동이체 출금일 변경 요청 처리','미납 보험료 납입 방법 안내(가상계좌)','카드 결제 변경 안내','보험료 납입 유예 제도 안내'])[1 + floor(x.r2 * 4)::int]
                  WHEN '03' THEN (ARRAY['보험금 청구 서류 안내 및 앱 접수 방법 설명','청구 진행 상태 안내(심사 중)','부지급 사유 설명 및 이의신청 절차 안내','입원일당 청구 가능 여부 확인'])[1 + floor(x.r2 * 4)::int]
                  WHEN '04' THEN (ARRAY['수익자 변경 절차 및 필요 서류 안내','납입방법 변경(월납→연납) 상담','특약 해지 시 보험료 변동 안내','계약자 변경 절차 안내'])[1 + floor(x.r2 * 4)::int]
                  WHEN '05' THEN (ARRAY['해지 시 환급금 안내 및 유지 권유(감액완납 제도)','실효 계약 부활 절차 안내','청약철회 가능 기간 안내'])[1 + floor(x.r2 * 3)::int]
                  WHEN '06' THEN (ARRAY['약관대출 가능금액 및 이율 안내','대출 이자 납입 방법 안내','대출 상환 처리 확인'])[1 + floor(x.r2 * 3)::int]
                  WHEN '07' THEN (ARRAY['암보험 신상품 보장 내용 문의','연금 개시 시점 및 수령 방법 문의','어린이보험 태아 가입 조건 문의'])[1 + floor(x.r2 * 3)::int]
                  WHEN '08' THEN (ARRAY['설계사 설명 불충분 관련 불만 접수','보험금 지급 지연 불만','상담 대기시간 불만'])[1 + floor(x.r2 * 3)::int]
                  WHEN '09' THEN (ARRAY['주소 변경 처리(이사)','휴대폰 번호 변경 처리','이메일 주소 등록'])[1 + floor(x.r2 * 3)::int]
                  ELSE (ARRAY['보험료 납입증명서 발급(연말정산)','보험가입확인서 발급','해지확인서 발급'])[1 + floor(x.r2 * 3)::int] END,
       CASE WHEN x.channel IN ('03','06','07') THEN NULL ELSE up.user_id END,
       CASE WHEN x.channel IN ('03','06') THEN 30 + floor(x.r3 * 240)::int ELSE 90 + floor(x.r3 * 900)::int END,
       CASE WHEN x.r4 < 0.5 THEN NULL WHEN x.r4 < 0.55 THEN 1 WHEN x.r4 < 0.62 THEN 2 WHEN x.r4 < 0.75 THEN 3 WHEN x.r4 < 0.90 THEN 4 ELSE 5 END,
       CASE WHEN x.cat IN ('03','08') AND x.r3 < 0.3 THEN 'Y' ELSE 'N' END
FROM policy.policy p
CROSS JOIN LATERAL (
    SELECT p.policy_id AS k, g, random() AS r0, random() AS r1, random() AS r2, random() AS r3, random() AS r4,
           gen.rts(GREATEST(p.contract_date, DATE '2024-01-01'), gen.as_of()) AS cat_at,
           (ARRAY['01','01','01','01','02','02','03','03','04','05','06','06','07','08'])[1 + floor(random() * 14)::int] AS channel,
           (ARRAY['01','01','01','02','02','03','03','04','05','06','07','08','09','09','10'])[1 + floor(random() * 15)::int] AS cat,
           1 + floor(random() * :n_cs)::int AS uidx
    FROM generate_series(1, 4) g
) x
JOIN gen.user_pool up ON up.role_code = 'CS_AGENT' AND up.idx = x.uidx
WHERE x.r0 < (:n_contact::numeric / :n_pol) / 4.0;

INSERT INTO service.complaint (complaint_no, customer_id, policy_id, claim_id, complaint_type, receipt_channel, received_at, due_date, completed_at, complaint_status, severity, handler_user_id, resolution_summary)
SELECT 'CP' || to_char(x.recv, 'YYYYMMDD') || lpad(row_number() OVER (ORDER BY x.recv)::text, 7, '0'),
       x.customer_id, x.policy_id, x.claim_id, x.ctype,
       CASE WHEN x.r1 < 0.70 THEN '01' WHEN x.r1 < 0.85 THEN '02' WHEN x.r1 < 0.90 THEN '03' ELSE '04' END,
       x.recv, (x.recv + interval '14 days')::date,
       CASE WHEN x.recv > gen.as_of()::timestamp - interval '10 days' THEN NULL ELSE x.recv + make_interval(days => 2 + floor(x.r2 * 12)::int) END,
       CASE WHEN x.recv > gen.as_of()::timestamp - interval '10 days' THEN CASE WHEN x.r2 < 0.5 THEN '01' ELSE '02' END WHEN x.r2 < 0.96 THEN '03' ELSE '04' END,
       CASE WHEN x.r3 < 0.75 THEN '01' WHEN x.r3 < 0.95 THEN '02' ELSE '03' END,
       up.user_id,
       CASE WHEN x.recv > gen.as_of()::timestamp - interval '10 days' THEN NULL
            ELSE CASE x.ctype WHEN '02' THEN '심사 결과 재설명 및 약관 근거 안내, 추가 서류 검토 후 일부 지급 결정' WHEN '01' THEN '판매 과정 녹취 확인, 설계사 교육 조치 및 고객 사과' WHEN '04' THEN '이체 오류 원인(은행 시스템) 확인 후 재출금 및 연체이자 면제' ELSE '담당자 조치 완료 및 고객 통보' END END
FROM (
    SELECT c.claimant_customer_id AS customer_id, c.policy_id, c.claim_id, '02'::text AS ctype,
           c.decision_date::timestamp + interval '1 day' + make_interval(hours => 9 + floor(random() * 8)::int) AS recv, random() r1, random() r2, random() r3, random() r0, 0.65 AS need
    FROM claim.claim c WHERE c.claim_status IN ('06','07') AND c.decision_date IS NOT NULL
    UNION ALL
    SELECT p.policyholder_customer_id, p.policy_id, NULL, (ARRAY['01','01','03','04','04','05','06'])[1 + floor(random() * 7)::int],
           gen.rts(GREATEST(p.contract_date, DATE '2019-01-01'), gen.as_of()), random(), random(), random(), random(), 0.985
    FROM policy.policy p
) x
JOIN gen.user_pool up ON up.role_code = 'CS_AGENT' AND up.idx = 1 + (x.policy_id % :n_cs)
WHERE x.r0 >= x.need;

-- ============================================================================
-- 10. 감사로그 / 개인정보접근기록 / 고객정보변경이력
-- ============================================================================
\echo '10. 감사/개인정보접근/고객변경이력 생성'
INSERT INTO audit.audit_log (logged_at, user_id, session_id, action_type, target_schema, target_table, target_key, customer_id, client_ip, app_name, before_data, after_data, result_code)
SELECT x.ts, ua.user_id, md5(ua.user_id || x.ts::date::text || (g / 50)::text),
       x.act, t.sch, t.tbl, x.key::text,
       CASE WHEN t.sch IN ('customer','policy','claim') AND x.r1 < 0.8 THEN :n_child + 1 + floor(x.r2 * :n_adult)::bigint END,
       ('10.' || (20 + floor(x.r3 * 30))::int || '.' || floor(x.r1 * 255)::int || '.' || (1 + floor(x.r2 * 253))::int)::inet,
       (ARRAY['LIFE-CORE','LIFE-CORE','CLAIM-WEB','CS-CRM','CS-CRM','UW-DESK','FIN-GL','ADMIN-PORTAL'])[1 + floor(x.r3 * 8)::int],
       CASE WHEN x.act = 'UPDATE' THEN CASE WHEN x.r2 < 0.4 THEN jsonb_build_object('policy_status', '01') WHEN x.r2 < 0.7 THEN jsonb_build_object('mobile_no', '010-****-' || lpad(floor(x.r1 * 10000)::text, 4, '0')) ELSE jsonb_build_object('address_line1', '서울특별시 강남구 테헤란로 ' || (1 + floor(x.r1 * 400))::int) END END,
       CASE WHEN x.act = 'UPDATE' THEN CASE WHEN x.r2 < 0.4 THEN jsonb_build_object('policy_status', '04') WHEN x.r2 < 0.7 THEN jsonb_build_object('mobile_no', '010-****-' || lpad(floor(x.r3 * 10000)::text, 4, '0')) ELSE jsonb_build_object('address_line1', '경기도 성남시 분당로 ' || (1 + floor(x.r3 * 300))::int) END END,
       CASE WHEN x.r3 < 0.98 THEN '00' WHEN x.r3 < 0.995 THEN '01' ELSE '02' END
FROM generate_series(1, :n_audit) g
CROSS JOIN LATERAL (
    SELECT g AS k, gen.rts(DATE '2024-01-01', gen.as_of()) AS ts, random() r1, random() r2, random() r3,
           (ARRAY['SELECT','SELECT','SELECT','SELECT','SELECT','SELECT','UPDATE','UPDATE','INSERT','LOGIN','EXPORT','DELETE'])[1 + floor(random() * 12)::int] AS act,
           1 + floor(random() * :n_users)::int AS uidx, 1 + floor(random() * 12)::int AS tidx, 1 + floor(random() * 1500000)::int AS key
) x
JOIN gen.user_all ua ON ua.idx = x.uidx
JOIN (VALUES (1,'customer','customer'),(2,'customer','customer_contact'),(3,'policy','policy'),(4,'policy','policy_party'),(5,'policy','policy_coverage'),(6,'claim','claim'),
             (7,'claim','claim_payment'),(8,'billing','premium_payment'),(9,'billing','payment_account'),(10,'underwriting','application'),(11,'commission','commission_ledger'),(12,'common','app_user')) t(idx, sch, tbl) ON t.idx = x.tidx;

INSERT INTO audit.personal_data_access_log (accessed_at, user_id, customer_id, access_type, purpose_code, menu_code, client_ip, record_count)
SELECT x.ts, ua.user_id, :n_child + 1 + floor(x.r1 * :n_adult)::bigint,
       CASE WHEN x.r2 < 0.90 THEN '01' WHEN x.r2 < 0.95 THEN '02' WHEN x.r2 < 0.98 THEN '03' WHEN x.r2 < 0.995 THEN '04' ELSE '05' END,
       CASE ua.role_code WHEN 'UNDERWRITER' THEN '01' WHEN 'CLAIM_ADJUSTER' THEN '02' WHEN 'INVESTIGATOR' THEN '02' WHEN 'CS_AGENT' THEN '03' WHEN 'ADMIN' THEN '05' WHEN 'BRANCH_STAFF' THEN '01' ELSE CASE WHEN x.r3 < 0.5 THEN '04' ELSE '05' END END,
       (ARRAY['CUST_INQ_001','CUST_INQ_002','POL_DETAIL','CLM_ASSESS','UW_REVIEW','CS_CALL_POPUP','MKT_TARGET_LIST','AUDIT_TRAIL'])[1 + floor(x.r3 * 8)::int],
       ('10.' || (20 + floor(x.r3 * 30))::int || '.' || floor(x.r1 * 255)::int || '.' || (1 + floor(x.r2 * 253))::int)::inet,
       CASE WHEN x.r2 >= 0.90 AND x.r2 < 0.95 THEN 10 + floor(x.r1 * 490)::int ELSE 1 END
FROM generate_series(1, :n_pda) g
CROSS JOIN LATERAL (SELECT g AS k, gen.rts(DATE '2024-01-01', gen.as_of()) AS ts, random() r1, random() r2, random() r3, 1 + floor(random() * :n_users)::int AS uidx) x
JOIN gen.user_all ua ON ua.idx = x.uidx;

INSERT INTO customer.customer_change_history (customer_id, changed_at, change_type, column_name, old_value, new_value, change_channel, changed_by)
SELECT x.cid, x.ts, x.ctype,
       CASE x.ctype WHEN '01' THEN 'customer_name' WHEN '02' THEN 'address_line1' WHEN '03' THEN 'contact_value' WHEN '04' THEN 'job_code' WHEN '05' THEN 'customer_status' ELSE 'marketing_consent_yn' END,
       CASE x.ctype WHEN '01' THEN np.name_m WHEN '02' THEN rp.sido_name || ' ' || rp.sigungu_name || ' ' || (:'road_arr'::text[])[1 + floor(x.r1 * cardinality(:'road_arr'::text[]))::int] || ' ' || (1 + floor(x.r2 * 400))::int
                    WHEN '03' THEN gen.phone() WHEN '04' THEN 'A01' WHEN '05' THEN '01' ELSE 'N' END,
       CASE x.ctype WHEN '01' THEN np.name_f WHEN '02' THEN rp2.sido_name || ' ' || rp2.sigungu_name || ' ' || (:'road_arr'::text[])[1 + floor(x.r2 * cardinality(:'road_arr'::text[]))::int] || ' ' || (1 + floor(x.r1 * 400))::int
                    WHEN '03' THEN gen.phone() WHEN '04' THEN (ARRAY['B01','B02','C01','J01','K01','F03'])[1 + floor(x.r1 * 6)::int] WHEN '05' THEN '02' ELSE 'Y' END,
       x.channel,
       CASE WHEN x.channel IN ('02','03') THEN 'CUSTOMER_SELF' WHEN x.channel = '05' THEN 'BAT_CUSTOMER_SYNC' ELSE ua.user_id END
FROM generate_series(1, :n_cust_change) g
CROSS JOIN LATERAL (
    SELECT g AS k, gen.rts(DATE '2019-01-01', gen.as_of()) AS ts, random() r1, random() r2,
           :n_child + 1 + floor(random() * :n_adult)::bigint AS cid,
           (ARRAY['02','02','02','02','03','03','03','01','04','05','06','06'])[1 + floor(random() * 12)::int] AS ctype,
           (ARRAY['01','01','02','02','02','03','04','05'])[1 + floor(random() * 8)::int] AS channel,
           1 + floor(random() * :n_region_pool)::int AS ridx, 1 + floor(random() * :n_region_pool)::int AS ridx2,
           1 + floor(random() * 20000)::int AS nidx, 1 + floor(random() * :n_users)::int AS uidx
) x
JOIN gen.region_pool rp ON rp.idx = x.ridx
JOIN gen.region_pool rp2 ON rp2.idx = x.ridx2
JOIN gen.name_pool np ON np.id = x.nidx
JOIN gen.user_all ua ON ua.idx = x.uidx;

-- ============================================================================
-- 마무리: 통계 갱신, 시퀀스 정렬
-- ============================================================================
\echo '마무리: ANALYZE'
ANALYZE customer.customer; ANALYZE customer.customer_address; ANALYZE customer.customer_contact; ANALYZE customer.customer_consent; ANALYZE customer.customer_relation;
ANALYZE underwriting.application; ANALYZE underwriting.application_coverage; ANALYZE underwriting.health_disclosure; ANALYZE underwriting.medical_exam; ANALYZE underwriting.underwriting_decision;
ANALYZE policy.policy; ANALYZE policy.policy_party; ANALYZE policy.policy_coverage; ANALYZE policy.policy_loan; ANALYZE policy.surrender;
ANALYZE billing.payment_account; ANALYZE billing.premium_payment; ANALYZE billing.lapse_notice;
ANALYZE claim.claim; ANALYZE claim.claim_coverage; ANALYZE claim.claim_document; ANALYZE claim.claim_assessment;
ANALYZE commission.commission_ledger; ANALYZE reinsurance.cession; ANALYZE reinsurance.cession_premium;
ANALYZE accounting.journal_entry; ANALYZE accounting.reserve_snapshot; ANALYZE service.contact_history; ANALYZE service.complaint;
ANALYZE audit.audit_log; ANALYZE audit.personal_data_access_log; ANALYZE customer.customer_change_history;

\echo '04_generate_data 완료'
