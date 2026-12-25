-- ============================================================================
--  lifeins : 생명보험사 업무 테스트용 데모 데이터베이스
--  04. 대량 업무 데이터 생성 (스케일팩터 :sf, SF=1 ≈ 10GB)
--
--  psql -v sf=1 -v reserve_months=6 -f 04_generate_data.sql
--    sf             : 데이터 규모 배수 (0.01 ~ 10). 고객 58만 × sf, 계약 약 81만 × sf
--    reserve_months : 책임준비금 월말 스냅샷 개월 수 (기본 6)
--
--  생성 원칙
--    - 모든 난수는 setseed 로 재현 가능 (병렬 쿼리와 autovacuum 을 끄고, 테이블을 늘 처음부터 읽는다)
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
SET synchronize_seqscans = off;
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
WHERE LEAST(COALESCE(a.termination_date, gen.as_of()), gen.as_of()) >= GREATEST(a.appointment_date, DATE '2019-01-01') AND a.channel_type <> '05';
SELECT count(*) AS n_agent_pool FROM gen.agent_pool \gset
SELECT agent_id AS web_agent, org_id AS web_org FROM sales.agent WHERE agent_code = 'ONLINE-WEB' \gset
SELECT agent_id AS app_agent, org_id AS app_org FROM sales.agent WHERE agent_code = 'ONLINE-APP' \gset

-- 온라인 채널이 신계약에서 차지하는 비중: 2019년 초 12% 에서 기준일 50% 까지 꾸준히 늘어난다
CREATE OR REPLACE FUNCTION gen.online_share(d date) RETURNS float8 LANGUAGE sql IMMUTABLE AS
$$ SELECT 0.12 + 0.38 * (d - DATE '2019-01-01')::float8 / (gen.as_of() - DATE '2019-01-01') $$;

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
           WHEN '05' THEN CASE p.product_code WHEN 'DR001' THEN 24 WHEN 'DR002' THEN 21 WHEN 'DR003' THEN 14 WHEN 'MD001' THEN 14 WHEN 'DR004' THEN 9 WHEN 'DR005' THEN 7 WHEN 'DR007' THEN 6 WHEN 'DR006' THEN 5 ELSE 0 END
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
-- 진단코드 풀: 진단 계열(dx) × 성별. 담보와 무관하거나 성별에 맞지 않는 진단이 청구에 붙지 않게 한다.
CREATE TABLE gen.dx_pool AS
SELECT v.dx, g.gender, u.code, row_number() OVER (PARTITION BY v.dx, g.gender ORDER BY u.ord) AS idx, count(*) OVER (PARTITION BY v.dx, g.gender) AS cnt
FROM (VALUES
 ('CANCER','C16.9,C18.9,C22.0,C34.9,C50.9,C61'),                              -- 위·결장·간·폐·유방(여)·전립선(남)
 ('CANCER_HIGH','C91.0'),('CANCER_MINOR','C73,D05.1'),                          -- 백혈병 / 갑상선·유방상피내암(여)
 ('CRITICAL','C16.9,C34.9,C50.9,C61,I21.9,I61.9,I63.9'),                       -- 중대질병: 암·급성심근경색·뇌출혈·뇌경색
 ('STROKE','I61.9'),('STROKE_ALL','I61.9,I63.9'),('AMI','I21.9'),('HEART','I20.0,I21.9'),
 ('DEMENTIA','F03,G30.9,I63.9'),('CHILD','A09.9,J18.9,J45.9,C91.0'),('DENTAL','K02.1,K04.7,K05.3,K08.1'),
 ('SURGERY','H25.9,K35.8,K80.2,M51.2,N20.0'),('HOSPITAL','A09.9,E11.9,I10,J18.9,J45.9,K29.7,K80.2,M51.2'),
 ('FRACTURE','S32.0,S42.2,S52.5,S82.3'),('BURN','T22.2'),('INJURY','S06.0,S32.0,S42.2,S52.5,S72.0,S82.3,S93.4'),
 ('DEATH','C16.9,C22.0,C34.9,I21.9,I61.9,I63.9,J18.9'),('DEATH_ACC','S02.9,S06.0,S27.3,S72.0')) v(dx, codes)
CROSS JOIN LATERAL unnest(string_to_array(v.codes, ',')) WITH ORDINALITY AS u(code, ord)
CROSS JOIN (VALUES ('M'),('F')) g(gender)
WHERE NOT (g.gender = 'F' AND u.code = 'C61') AND NOT (g.gender = 'M' AND u.code IN ('C50.9','D05.1'));
-- 담보별 진단 계열. 여기 없는 담보는 청구유형과 사고유형으로 정한다.
CREATE TABLE gen.coverage_dx (coverage_code text PRIMARY KEY, dx text);
INSERT INTO gen.coverage_dx VALUES
 ('MAIN_CA','CANCER'),('R_CANCER','CANCER'),('R_SURG_CANCER','CANCER'),('R_CANCER_TREAT','CANCER'),('R_TARGET_THERAPY','CANCER'),('R_CANCER_HIGH','CANCER_HIGH'),('R_CHILD_CANCER','CANCER_HIGH'),('R_CANCER_MINOR','CANCER_MINOR'),
 ('MAIN_CI','CRITICAL'),('MAIN_3D','CRITICAL'),('R_CRIT_ILL','CRITICAL'),('R_STROKE','STROKE'),('R_STROKE_ALL','STROKE_ALL'),('R_AMI','AMI'),('R_HEART','HEART'),('MAIN_CH','CHILD'),('R_NEWBORN','CHILD'),('R_CHILD_HOSP','CHILD'),
 ('MAIN_LT','DEMENTIA'),('R_LTC','DEMENTIA'),('R_DEMENTIA','DEMENTIA'),('MAIN_DT','DENTAL'),('R_DENTAL_CONS','DENTAL'),('R_DENTAL_IMPL','DENTAL'),('R_FRACTURE','FRACTURE'),('R_BURN','BURN');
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
            WHEN x.r_sts < 0.930 THEN '01' WHEN x.r_sts < 0.955 THEN '02' WHEN x.r_sts < 0.995 AND NOT x.is_child THEN '03' ELSE '04' END,
       CASE WHEN x.ctype = '01' AND NOT x.is_child AND x.r_sts >= 0.955 AND x.r_sts < 0.995 THEN gen.rdate(DATE '2019-06-01', gen.as_of() - 30) END,
       CASE WHEN x.r_ch < 0.50 THEN '01' WHEN x.r_ch < 0.78 THEN '02' WHEN x.r_ch < 0.86 THEN '03' WHEN x.r_ch < 0.93 THEN '04' WHEN x.r_ch < 0.97 THEN '05' ELSE '06' END,
       CASE WHEN x.r_mkt < 0.6 THEN 'Y' ELSE 'N' END,
       x.created, LEAST(x.created + make_interval(days => floor(random() * 200)::int), gen.as_of()::timestamptz)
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
JOIN gen.name_pool np ON np.id = 1 + ((g::bigint * 7919) % 20000)   -- int4 곱셈은 SF 0.47 이상에서 범위를 넘는다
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
\echo '   고객주소/관계'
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

-- 고객관계: 기혼 남녀의 80% 를 나이순으로 짝지어 부부를 만들고, 어린이는 모두 아버지와 24~38세 차이가 나는 부부의 자녀로 연결(배우자·부모 중복 없음)
ANALYZE customer.customer;
CREATE TABLE gen.couple AS
SELECT rn, m.customer_id AS husband_id, f.customer_id AS wife_id, m.birth_date AS husband_birth
FROM (SELECT customer_id, birth_date, row_number() OVER (ORDER BY birth_date, customer_id) AS rn FROM customer.customer WHERE customer_id > :n_child AND gender = 'M' AND marital_status = '02' AND customer_id % 10 < 8) m
JOIN (SELECT customer_id, row_number() OVER (ORDER BY birth_date, customer_id) AS rn FROM customer.customer WHERE customer_id > :n_child AND gender = 'F' AND marital_status = '02' AND customer_id % 10 < 8) f USING (rn);
CREATE INDEX ON gen.couple (husband_birth, rn);
CREATE UNIQUE INDEX ON gen.couple (rn);
ANALYZE gen.couple;
INSERT INTO customer.customer_relation (customer_id, related_customer_id, relation_type)
SELECT husband_id, wife_id, '01' FROM gen.couple;
CREATE TABLE gen.child_parent AS
SELECT c.customer_id AS child_id, k.husband_id AS father_id, k.wife_id AS mother_id
FROM customer.customer c
CROSS JOIN LATERAL (SELECT cp.rn FROM gen.couple cp WHERE cp.husband_birth <= c.birth_date - (8766 + c.customer_id * 7919 % 5114)::int ORDER BY cp.husband_birth DESC, cp.rn DESC LIMIT 1) t
JOIN gen.couple k ON k.rn = GREATEST(1, t.rn - c.customer_id * 31 % 50)   -- 같은 부부에게 자녀가 몰리지 않도록 이웃한 부부로 분산
WHERE c.customer_id <= :n_child;
CREATE UNIQUE INDEX ON gen.child_parent (child_id);
INSERT INTO customer.customer_relation (customer_id, related_customer_id, relation_type)
SELECT p.parent_id, cp.child_id, '02' FROM gen.child_parent cp CROSS JOIN LATERAL (VALUES (cp.father_id), (cp.mother_id)) p(parent_id);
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
-- 생년월일 순번표: 날짜 d 까지 태어난 고객 수. 청약일 기준으로 가입할 수 있는 나이의 고객만 순번 구간에서 뽑는다
CREATE TABLE gen.adult_rank AS SELECT row_number() OVER (ORDER BY birth_date, customer_id) AS rn, customer_id, birth_date FROM customer.customer WHERE customer_type = '01' AND customer_id > :n_child;
CREATE TABLE gen.child_rank AS SELECT row_number() OVER (ORDER BY birth_date, customer_id) AS rn, customer_id, birth_date FROM customer.customer WHERE customer_id <= :n_child;
CREATE UNIQUE INDEX ON gen.adult_rank (rn); CREATE UNIQUE INDEX ON gen.child_rank (rn);
CREATE TABLE gen.birth_bound AS
SELECT d::date AS d, COALESCE(sum(a.cnt) OVER w, 0)::int AS adult_rn, COALESCE(sum(c.cnt) OVER w, 0)::int AS child_rn
FROM generate_series(DATE '1930-01-01'::timestamp, gen.as_of()::timestamp, interval '1 day') d
LEFT JOIN (SELECT birth_date, count(*) AS cnt FROM gen.adult_rank GROUP BY 1) a ON a.birth_date = d::date
LEFT JOIN (SELECT birth_date, count(*) AS cnt FROM gen.child_rank GROUP BY 1) c ON c.birth_date = d::date
WINDOW w AS (ORDER BY d);
CREATE UNIQUE INDEX ON gen.birth_bound (d);
CREATE TABLE gen.spouse AS SELECT husband_id AS customer_id, wife_id AS spouse_id FROM gen.couple UNION ALL SELECT wife_id, husband_id FROM gen.couple;
CREATE UNIQUE INDEX ON gen.spouse (customer_id);
ANALYZE gen.adult_rank; ANALYZE gen.child_rank; ANALYZE gen.birth_bound; ANALYZE gen.spouse; ANALYZE gen.child_parent;

CREATE TABLE gen.app_stage WITH (autovacuum_enabled = false) AS
WITH base AS (
    SELECT g,
           x.aidx, x.pidx, x.r_date, x.r_ph, x.r_ins, x.r_same, x.r_freq, x.r_method, x.r_status, x.r_elec, x.r_tidx, x.r_uw, x.r_days, x.r_online, x.r_device
    FROM generate_series(1, :n_app) g
    CROSS JOIN LATERAL (SELECT g AS k,
                               1 + floor(power(random(), 1.6) * :n_agent_pool)::int AS aidx,
                               1 + floor(random() * 100)::int AS pidx,
                               random() AS r_date, random() AS r_ph, random() AS r_ins, random() AS r_same, random() AS r_freq, random() AS r_method,
                               random() AS r_status, random() AS r_elec, 1 + floor(random() * 10)::int AS r_tidx, random() AS r_uw, 1 + floor(random() * 14)::int AS r_days,
                               random() AS r_online, random() AS r_device) x
),
dated AS (
    SELECT b.*, ap.agent_id AS human_agent, ap.org_id AS human_org, ap.channel_type AS human_channel,
           (ap.lo + floor(b.r_date * (ap.hi - ap.lo + 1))::int)::date AS application_date
    FROM base b JOIN gen.agent_pool ap ON ap.idx = b.aidx
),
s1 AS (   -- 법인영업을 뺀 개인 청약의 일부를 온라인 직접가입으로 돌린다. 앱 비중도 해마다 커진다
    SELECT d.*, o.is_online, m.is_app,
           CASE WHEN o.is_online THEN '05' ELSE d.human_channel END AS channel_type,
           CASE WHEN m.is_app THEN :app_agent WHEN o.is_online THEN :web_agent ELSE d.human_agent END AS agent_id,
           CASE WHEN m.is_app THEN :app_org WHEN o.is_online THEN :web_org ELSE d.human_org END AS org_id
    FROM dated d
    CROSS JOIN LATERAL (SELECT d.human_channel <> '06' AND d.r_online < gen.online_share(d.application_date) AS is_online) o
    CROSS JOIN LATERAL (SELECT o.is_online AND d.r_device < 0.25 + gen.online_share(d.application_date) * 0.8 AS is_app) m
),
s2 AS (
    SELECT s1.*, pv.product_version_id, p.product_id, p.product_category, p.product_type, p.product_code, p.min_entry_age, p.max_entry_age,
           tp.insurance_term, CASE WHEN p.product_code = 'AN002' THEN 0 WHEN p.product_name LIKE '%세제적격%' AND tp.payment_term = 0 THEN 10 ELSE tp.payment_term END AS payment_term,
           CASE WHEN p.product_category = '08' OR p.product_code = 'SV002' THEN 'C' WHEN p.product_category = '11' THEN 'G' ELSE 'A' END AS insured_kind
    FROM s1
    JOIN gen.product_pool pp ON pp.channel_type = s1.channel_type AND pp.idx = s1.pidx
    JOIN product.product p ON p.product_id = pp.product_id
    JOIN product.product_version pv ON pv.product_id = p.product_id
         AND s1.application_date >= pv.effective_from AND s1.application_date <= COALESCE(pv.effective_to, DATE '9999-12-31')
    JOIN gen.term_pool tp ON tp.product_category = p.product_category AND tp.idx = s1.r_tidx
),
s3 AS (   -- 청약일에 가입할 수 있는 나이 구간(만 나이). 계약자가 되는 성인은 19세 이상, 온라인 가입자는 22~58세가 대부분이다
    SELECT s2.*, lo.adult_rn AS a_lo, hi.adult_rn AS a_hi, lo.child_rn AS c_lo, hi.child_rn AS c_hi
    FROM s2
    CROSS JOIN LATERAL (SELECT CASE WHEN insured_kind = 'C' THEN min_entry_age WHEN is_online THEN GREATEST(min_entry_age, 22) ELSE GREATEST(min_entry_age, 19) END AS age_lo,
                               CASE WHEN insured_kind <> 'C' AND is_online THEN LEAST(max_entry_age, 58) ELSE max_entry_age END AS age_hi) a
    JOIN gen.birth_bound hi ON hi.d = (s2.application_date - make_interval(years => a.age_lo))::date
    JOIN gen.birth_bound lo ON lo.d = (s2.application_date - make_interval(years => a.age_hi + 1))::date
),
s4 AS (   -- 어린이상품은 자녀를 먼저 고르고 부모가 계약자가 된다. 그 밖에는 계약자를 먼저 고르고 40% 는 배우자를 피보험자로 삼는다
    SELECT s3.*,
           CASE insured_kind WHEN 'G' THEN :n_child + :n_adult + 1 + floor(r_ph * (:n_cust - :n_child - :n_adult))::bigint
                             WHEN 'C' THEN CASE WHEN r_ph < 0.45 THEN cp.father_id ELSE cp.mother_id END ELSE ar.customer_id END AS policyholder_customer_id,
           CASE insured_kind WHEN 'C' THEN cr.customer_id WHEN 'G' THEN ar.customer_id
                ELSE CASE WHEN r_same < 0.40 AND sr.birth_date > (application_date - make_interval(years => max_entry_age + 1))::date
                               AND sr.birth_date <= (application_date - make_interval(years => GREATEST(min_entry_age, 19)))::date THEN sr.customer_id ELSE ar.customer_id END END AS insured_customer_id
    FROM s3
    LEFT JOIN gen.adult_rank ar ON insured_kind <> 'C' AND ar.rn = a_lo + 1 + floor(r_ins * (a_hi - a_lo))::int
    LEFT JOIN gen.spouse sp ON sp.customer_id = ar.customer_id
    LEFT JOIN customer.customer sr ON sr.customer_id = sp.spouse_id
    LEFT JOIN gen.child_rank cr ON insured_kind = 'C' AND cr.rn = c_lo + 1 + floor(r_ins * (c_hi - c_lo))::int
    LEFT JOIN gen.child_parent cp ON cp.child_id = cr.customer_id
),
s5 AS (   -- 실손의료비보험은 한 사람이 하나만 가입한다
    SELECT s4.*, row_number() OVER (PARTITION BY insured_customer_id, product_category ORDER BY application_date, g) AS nth
    FROM s4 WHERE policyholder_customer_id IS NOT NULL AND insured_customer_id IS NOT NULL
)
SELECT row_number() OVER (ORDER BY application_date, g) AS application_id,
       s5.*,
       CASE WHEN payment_term = 0 THEN '05' WHEN product_category = '11' THEN '04'
            WHEN r_freq < 0.80 THEN '01' WHEN r_freq < 0.85 THEN '02' WHEN r_freq < 0.90 THEN '03' ELSE '04' END AS payment_frequency,
       CASE WHEN product_category = '11' THEN '04' WHEN payment_term = 0 THEN '04'
            WHEN is_online THEN CASE WHEN r_method < 0.62 THEN '01' ELSE '02' END   -- 온라인은 자동이체와 카드만 받는다
            WHEN r_method < 0.70 THEN '01' WHEN r_method < 0.85 THEN '02' WHEN r_method < 0.88 THEN '03' WHEN r_method < 0.95 THEN '04' ELSE '05' END AS payment_method,
       CASE WHEN CASE WHEN is_online THEN application_date > gen.as_of() - 6 AND r_status < 0.22   -- 온라인은 자동심사에 걸린 청약만 심사자를 기다린다
                      ELSE (application_date > gen.as_of() - 20 AND r_status < 0.5) OR application_date + r_days > gen.as_of() END   -- 결정일이 기준일을 넘으면 아직 심사 중
                 THEN CASE WHEN r_status < 0.25 AND NOT is_online THEN '01' ELSE '02' END
            WHEN r_status < 0.82 THEN '03' WHEN r_status < 0.88 THEN '04' WHEN r_status < 0.92 THEN '05' WHEN r_status < 0.95 THEN '06'
            WHEN r_status < 0.97 THEN '07' ELSE '03' END AS application_status,
       CASE WHEN is_online THEN true WHEN application_date >= DATE '2021-01-01' THEN (r_elec < 0.65) ELSE (r_elec < 0.35) END AS is_electronic
FROM s5 WHERE product_category <> '09' OR nth = 1;
CREATE INDEX ON gen.app_stage (application_id);
ANALYZE gen.app_stage;
-- 온라인 표준체는 자동심사로 청약 당일에 결정된다
UPDATE gen.app_stage SET r_days = CASE WHEN application_status = '03' AND r_uw < 0.80 THEN 0 ELSE LEAST(r_days, gen.as_of() - application_date) END WHERE is_online;
SELECT count(*) AS n_app_real FROM gen.app_stage \gset
-- 사망일이 마지막 청약보다 앞서는 고객은 생존으로 되돌린다. 사망한 사람의 신계약이 생기지 않고, 연도별 사망 건수는 보유계약 증가에 비례한다.
UPDATE customer.customer c
   SET death_date = NULL, customer_status = '01'
  FROM (SELECT customer_id, max(application_date) AS last_dt
          FROM (SELECT policyholder_customer_id AS customer_id, application_date FROM gen.app_stage
                UNION ALL SELECT insured_customer_id, application_date FROM gen.app_stage) s
         GROUP BY customer_id) a
 WHERE a.customer_id = c.customer_id AND c.customer_status = '03' AND c.death_date <= a.last_dt + 45;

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
       CASE WHEN (s.r_uw < 0.30 AND NOT s.is_online) OR s.application_status IN ('04','05') THEN up.user_id END,
       s.application_date::timestamp + interval '9 hours', s.application_date::timestamp + interval '9 hours' + make_interval(days => s.r_days)
FROM gen.app_stage s
LEFT JOIN gen.user_pool up ON up.role_code = 'UNDERWRITER' AND up.idx = 1 + (s.application_id % :n_uw);
SELECT setval(pg_get_serial_sequence('underwriting.application', 'application_id'), :n_app_real);

-- 피보험자 속성(요율 조회용)
CREATE TABLE gen.app_insured AS
SELECT s.application_id, s.product_version_id, s.product_category, s.insurance_term, s.payment_term, s.payment_frequency, s.application_status,
       c.gender, COALESCE(c.smoker_yn, 'N') AS smoker_yn,
       -- 계약자 소득이 높을수록 큰 가입금액이 나오도록 난수를 치우치게 한다(1 = 평균)
       CASE h.income_band WHEN '01' THEN 1.7 WHEN '02' THEN 1.25 WHEN '03' THEN 0.95 WHEN '04' THEN 0.70 WHEN '05' THEN 0.50 ELSE 1.0 END AS income_skew,
       -- 3억 원을 넘는 사망보장의 비율. 고객 전체로는 6% 수준이다
       CASE h.income_band WHEN '01' THEN 0.012 WHEN '02' THEN 0.030 WHEN '03' THEN 0.060 WHEN '04' THEN 0.120 WHEN '05' THEN 0.300 ELSE 0.060 END AS big_rate,
       LEAST(GREATEST(COALESCE(extract(year FROM age(s.application_date, c.birth_date))::int, 40), s.min_entry_age), s.max_entry_age)::smallint AS rate_age
FROM gen.app_stage s
JOIN customer.customer c ON c.customer_id = s.insured_customer_id
JOIN customer.customer h ON h.customer_id = s.policyholder_customer_id;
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
CROSS JOIN LATERAL (SELECT ai.application_id + pc.coverage_id AS k, random() AS r_sel, random() AS r_sa0, random() AS r_big0) r0
CROSS JOIN LATERAL (SELECT r0.r_sel, power(r0.r_sa0, ai.income_skew) AS r_sa, r0.r_big0 * 0.060 / ai.big_rate AS r_big) r
CROSS JOIN LATERAL (
    SELECT LEAST(pc.max_sum_assured, GREATEST(pc.min_sum_assured,
                 CASE WHEN c.benefit_basis = '03' THEN round((pc.default_sum_assured * (ARRAY[0.5,1,1,1,1.5,2,3])[1 + floor(r.r_sa*7)::int])::numeric, -4)
                      -- 고액 계약(재보험 출재 대상): 개인 사망 주계약의 약 6%가 3억 초과, 그중 2%p가 5억 초과, 0.4%p가 10억 초과(소득이 높을수록 많다)
                      WHEN c.benefit_type = '01' AND c.coverage_type = '01' AND ai.product_category IN ('01','02','07') AND r.r_big < 0.060
                           THEN pc.default_sum_assured * CASE WHEN r.r_big < 0.004 THEN (ARRAY[12,15,20,30])[1 + floor(r.r_sa*4)::int]
                                                              WHEN r.r_big < 0.020 THEN (ARRAY[6,7,8,10])[1 + floor(r.r_sa*4)::int]
                                                              ELSE (ARRAY[4,4,5,5])[1 + floor(r.r_sa*4)::int] END
                      WHEN c.benefit_type = '01' THEN round((pc.default_sum_assured * (ARRAY[0.3,0.5,0.5,1,1,1,2,3])[1 + floor(r.r_sa*8)::int])::numeric, -6)
                      -- 고액 진단담보 1.5% (암진단 Surplus 특약 대상)
                      WHEN c.benefit_type = '02' AND pc.default_sum_assured >= 30000000 AND r.r_big < 0.015 THEN pc.max_sum_assured
                      WHEN pc.default_sum_assured >= 10000000 THEN round((pc.default_sum_assured * (ARRAY[0.5,1,1,1,1,2,3,5])[1 + floor(r.r_sa*8)::int])::numeric, -6)
                      ELSE round((pc.default_sum_assured * (ARRAY[0.5,1,1,1,2,3])[1 + floor(r.r_sa*6)::int])::numeric, -5) END)) AS sa
) x
LEFT JOIN product.premium_rate pr ON pr.product_version_id = ai.product_version_id AND pr.coverage_id = pc.coverage_id
     AND pr.gender = COALESCE(ai.gender, 'M') AND pr.entry_age = ai.rate_age AND pr.insurance_term = ai.insurance_term AND pr.payment_term = ai.payment_term
     AND pr.smoker_class = CASE WHEN c.benefit_type IN ('01','02') AND ai.product_category NOT IN ('08','11','09') THEN CASE WHEN ai.smoker_yn = 'Y' THEN 'S' ELSE 'N' END ELSE 'A' END
WHERE pc.is_mandatory OR r.r_sel < 0.40;

-- 청약 합계보험료/주계약 가입금액 반영. 가입금액 3억 초과는 언더라이터 심사 대상(규칙 SA_DEATH_300M)이므로 심사자를 배정한다.
UPDATE underwriting.application a
   SET total_premium = agg.total_premium, main_sum_assured = agg.main_sa,
       underwriter_user_id = CASE WHEN agg.main_sa > 300000000 THEN COALESCE(a.underwriter_user_id, up.user_id) ELSE a.underwriter_user_id END
  FROM (SELECT ac.application_id, sum(ac.premium) AS total_premium,
               max(CASE WHEN c.coverage_type = '01' THEN ac.sum_assured END) AS main_sa
          FROM underwriting.application_coverage ac
          JOIN product.coverage c ON c.coverage_id = ac.coverage_id
         GROUP BY ac.application_id) agg
  JOIN gen.user_pool up ON up.role_code = 'UNDERWRITER' AND up.idx = 1 + (agg.application_id % :n_uw)
 WHERE agg.application_id = a.application_id;

\echo '   고지/건강진단/인수심사'
INSERT INTO underwriting.health_disclosure (application_id, insured_customer_id, question_code, answer_yn, detail_text, disclosed_at)
SELECT s.application_id, s.insured_customer_id, q.qcode, q.ans,
       CASE WHEN q.qcode = 'Q11' THEN CASE WHEN ai.rate_age < 19 THEN h.cm || 'cm / ' || round(h.cm * h.cm * (15.4 + ai.rate_age * 0.25) / 10000) || 'kg'
                                           ELSE (CASE ai.gender WHEN 'F' THEN 160 ELSE 172 END + floor((random() - 0.5) * 14))::int || 'cm / ' || (CASE ai.gender WHEN 'F' THEN 56 ELSE 73 END + floor((random() - 0.5) * 20))::int || 'kg' END
            WHEN q.ans = 'Y' AND ai.rate_age < 19 THEN
            CASE q.qcode WHEN 'Q01' THEN (ARRAY['알레르기 비염 치료','중이염으로 2주 약물치료','아토피 피부염 치료','열성 경련 후 추적관찰'])[1 + floor(random()*4)::int]
                         WHEN 'Q02' THEN '영유아 검진 후 심장 잡음 재검 권고'
                         WHEN 'Q03' THEN CASE WHEN ai.rate_age < 2 THEN '출생 직후 신생아 황달로 3일 입원' ELSE '지난해 서혜부 탈장 수술(당일 퇴원)' END
                         WHEN 'Q05' THEN (ARRAY['알레르기약 복용','천식 흡입제 사용'])[1 + floor(random()*2)::int]
                         ELSE '가족과 함께 1년 해외 체류 예정' END
            WHEN q.ans = 'Y' THEN
            CASE q.qcode WHEN 'Q01' THEN (ARRAY['고혈압 약 복용 중','위염 진단 후 2주 약물치료','알레르기 비염 치료','당뇨 경계 소견으로 추적관찰'])[1 + floor(random()*4)::int]
                         WHEN 'Q02' THEN '건강검진 후 갑상선 결절 재검 권고'
                         WHEN 'Q03' THEN (extract(year FROM s.application_date)::int - 1 - floor(random()*4)::int) || (ARRAY['년 충수염 수술(3일 입원)','년 무릎 관절경 수술','년 담낭절제술'])[1 + floor(random()*3)::int]
                         WHEN 'Q04' THEN (extract(year FROM s.application_date)::int - 1 - floor(random()*4)::int) || (ARRAY['년 갑상선암 진단(수술 완료)','년 협심증 진단 후 스텐트 시술'])[1 + floor(random()*2)::int]
                         WHEN 'Q05' THEN (ARRAY['고지혈증약(스타틴) 복용','고혈압약 복용','갑상선호르몬제 복용'])[1 + floor(random()*3)::int]
                         WHEN 'Q06' THEN '1일 ' || (5 + floor(random()*15))::int || '개비, ' || (3 + floor(random()*20))::int || '년'
                         WHEN 'Q07' THEN '주 ' || (1 + floor(random()*4))::int || '회, 소주 1병 이내'
                         WHEN 'Q08' THEN (ARRAY['스쿠버다이빙(취미)','오토바이 배달 업무','암벽등반 동호회'])[1 + floor(random()*3)::int]
                         ELSE (extract(year FROM s.application_date)::int + 1) || '년 미국 1년 연수 예정' END END,
       s.application_date::timestamp + interval '10 hours'
FROM gen.app_stage s
JOIN gen.app_insured ai ON ai.application_id = s.application_id
CROSS JOIN LATERAL (SELECT s.is_online AND s.application_status = '03' AND s.r_days = 0 AS auto, s.is_online AND s.application_status = '02' AS waiting,
                           CASE WHEN ai.rate_age < 19 THEN s.application_id % 2 ELSE s.application_id % 3 END AS pick) v
CROSS JOIN LATERAL (SELECT (ARRAY[62,78,87,95,102,109,115,121,127,133,138,144,151,157,162,166,169,171,172])[LEAST(ai.rate_age, 18) + 1] + s.application_id % 7 - 3 AS cm) h
CROSS JOIN LATERAL (
    SELECT s.application_id AS k, 'Q06' AS qcode, CASE WHEN ai.smoker_yn = 'Y' THEN 'Y' ELSE 'N' END AS ans, 0.0 AS need, random() AS r
    UNION ALL SELECT s.application_id, 'Q01', CASE WHEN (random() < 0.08 AND NOT v.auto) OR (v.waiting AND v.pick = 0) THEN 'Y' ELSE 'N' END, CASE WHEN s.is_online THEN 0.0 ELSE 0.80 END, random()
    UNION ALL SELECT s.application_id, 'Q02', CASE WHEN random() < 0.05 THEN 'Y' ELSE 'N' END, CASE WHEN s.is_online THEN 0.0 ELSE 0.80 END, random()
    UNION ALL SELECT s.application_id, 'Q03', CASE WHEN (random() < 0.06 AND NOT v.auto) OR (v.waiting AND v.pick = 1) THEN 'Y' ELSE 'N' END, CASE WHEN s.is_online THEN 0.0 ELSE 0.80 END, random()
    UNION ALL SELECT s.application_id, 'Q04', CASE WHEN (random() < 0.03 AND NOT v.auto) OR (v.waiting AND v.pick = 2) THEN 'Y' ELSE 'N' END, CASE WHEN s.is_online THEN 0.0 ELSE 0.80 END, random()
    UNION ALL SELECT s.application_id, 'Q05', CASE WHEN random() < 0.10 THEN 'Y' ELSE 'N' END, CASE WHEN s.is_online THEN 0.0 ELSE 0.80 END, random()
    UNION ALL SELECT s.application_id, 'Q07', CASE WHEN random() < 0.30 THEN 'Y' ELSE 'N' END, CASE WHEN s.is_online THEN 0.0 ELSE 0.80 END, random()
    UNION ALL SELECT s.application_id, 'Q08', CASE WHEN random() < 0.03 AND NOT v.auto THEN 'Y' ELSE 'N' END, CASE WHEN s.is_online THEN 0.0 ELSE 0.80 END, random()
    UNION ALL SELECT s.application_id, 'Q11', 'N', 0.0, random() WHERE s.is_online AND s.product_type = '01'
    UNION ALL SELECT s.application_id, 'Q10', CASE WHEN random() < 0.02 AND NOT v.auto THEN 'Y' ELSE 'N' END, CASE WHEN s.is_online THEN 0.0 ELSE 0.80 END, random()
) q
WHERE q.r >= q.need AND (ai.rate_age >= 19 OR q.qcode NOT IN ('Q04','Q06','Q07','Q08'));

INSERT INTO underwriting.medical_exam (application_id, insured_customer_id, exam_date, exam_type, hospital_name, height_cm, weight_kg, systolic_bp, diastolic_bp, fasting_glucose, total_cholesterol, result_code, remarks)
SELECT s.application_id, s.insured_customer_id, LEAST(gen.as_of(), s.application_date + 3 + (s.r_days % 7)),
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
       CASE WHEN a.main_sum_assured > 500000000 THEN '03' WHEN a.main_sum_assured > 300000000 THEN '02' WHEN y.is_auto THEN '01' WHEN x.r1 < 0.90 THEN '02' ELSE '03' END,
       CASE WHEN y.is_auto THEN NULL ELSE a.underwriter_user_id END,
       CASE s.application_status WHEN '03' THEN '01' WHEN '06' THEN '01' WHEN '05' THEN '05' WHEN '07' THEN '06'
            ELSE CASE WHEN x.r2 < 0.60 THEN '02' WHEN x.r2 < 0.90 THEN '03' ELSE '04' END END,
       CASE WHEN s.application_status = '04' AND x.r2 < 0.60 THEN (ARRAY[25,50,75,100])[1 + floor(x.r3 * 4)::int] END,
       CASE WHEN s.application_status = '04' AND x.r2 >= 0.60 AND x.r2 < 0.90 THEN (SELECT coverage_id FROM product.coverage WHERE coverage_code = 'R_HOSP_DIS') END,
       CASE WHEN s.application_status = '04' AND x.r2 >= 0.60 AND x.r2 < 0.90 THEN (ARRAY[12,24,36,60])[1 + floor(x.r3 * 4)::int] END,
       CASE WHEN y.is_auto THEN ARRAY[(SELECT rule_id FROM product.underwriting_rule WHERE rule_code = 'ELECTRONIC_AUTO')]
            WHEN a.main_sum_assured > 300000000 THEN ARRAY[(SELECT rule_id FROM product.underwriting_rule WHERE rule_code = CASE WHEN a.main_sum_assured > 500000000 THEN 'SA_DEATH_500M' ELSE 'SA_DEATH_300M' END)]
            ELSE ARRAY[1 + floor(x.r3 * 20)::int, 1 + floor(x.r4 * 20)::int] END,
       COALESCE(a.decision_date, s.application_date + 1)::timestamp + interval '14 hours',
       CASE s.application_status WHEN '04' THEN CASE WHEN x.r2 < 0.60 THEN 'BMI 및 혈압 소견으로 사망담보 할증 적용' WHEN x.r2 < 0.90 THEN '고지사항(입원이력) 관련 질병입원 특약 부담보' ELSE '누적 가입금액 한도 초과로 감액 승낙' END
            WHEN '05' THEN (ARRAY['최근 5년 내 10대 질병 진단 이력','직업위험등급 5 해당','고지의무 위반 정황 확인'])[1 + floor(x.r3 * 3)::int]
            WHEN '07' THEN '추가 서류(건강검진 결과) 미제출로 보류 후 취소' END
FROM gen.app_stage s
JOIN underwriting.application a ON a.application_id = s.application_id
CROSS JOIN LATERAL (SELECT s.application_id AS k, random() r1, random() r2, random() r3, random() r4) x
CROSS JOIN LATERAL (SELECT s.application_status = '03' AND (x.r1 < 0.72 OR (s.is_online AND s.r_days = 0)) AND a.main_sum_assured <= 300000000 AS is_auto) y   -- 가입금액 3억 초과는 자동심사 불가
WHERE s.application_status NOT IN ('01','02');
-- 심사자를 기다리는 온라인 청약: 자동심사 결과는 보류이고, 걸린 규칙을 함께 남긴다
INSERT INTO underwriting.underwriting_decision (application_id, decision_seq, decision_type, decision_code, applied_rule_ids, decided_at, comments)
SELECT s.application_id, 1, '01', '06', array_agg(r.rule_id ORDER BY r.priority), s.application_date::timestamp + interval '10 hours 1 minute', '심사자 확인 필요: ' || string_agg(r.rule_name, ', ' ORDER BY r.priority)
FROM gen.app_stage s
JOIN underwriting.health_disclosure d ON d.application_id = s.application_id AND d.answer_yn = 'Y'
JOIN product.underwriting_rule r ON r.condition_json ->> 'question' = d.question_code AND r.action_code IN ('02','03')
WHERE s.is_online AND s.application_status = '02'
GROUP BY s.application_id, s.application_date;
-- 2차 심사(보류→최종) 10%
INSERT INTO underwriting.underwriting_decision (application_id, decision_seq, decision_type, underwriter_user_id, decision_code, decided_at, comments)
SELECT d.application_id, 2, '02', d.underwriter_user_id, CASE WHEN a.application_status = '05' THEN '05' ELSE '01' END,
       LEAST(d.decided_at + interval '3 days', gen.as_of() + interval '18 hours'), '추가 서류 검토 후 최종 결정'
FROM underwriting.underwriting_decision d
JOIN underwriting.application a ON a.application_id = d.application_id
CROSS JOIN LATERAL (SELECT d.decision_id AS k, random() r) x
WHERE d.decision_seq = 1 AND a.application_status IN ('04','05') AND x.r < 0.25;

-- ============================================================================
-- 3. 보험계약 / 수납이력 / 관계자 / 계약담보 / 상태이력
--    수납이력을 계약보다 먼저 만들어, 계약의 납입회차·납입누계·해약환급금을 실제 수납액으로 산출한다.
-- ============================================================================
\echo '3. 보험계약 생성'
-- 유지율 곡선: 경과월(m0~m1) 구간의 누적 유지율(s0→s1). 금융감독원 2025년 발표치(13회차 87.9%, 25회차 73.8%, 61회차 45.7%)를 기준점으로 쓰고 나머지는 보간
-- 계약연도와 무관한 고정 곡선이므로 계약연도(코호트)별 유지율을 그대로 비교할 수 있다.
CREATE TABLE gen.persistency_curve (m0 float8, s0 float8, m1 float8, s1 float8);
INSERT INTO gen.persistency_curve VALUES
 (1.5, 1.000, 13, 0.879), (13, 0.879, 25, 0.738), (25, 0.738, 37, 0.600), (37, 0.600, 49, 0.520), (49, 0.520, 61, 0.457), (61, 0.457, 85, 0.390), (85, 0.390, 121, 0.330);
-- 채널별 해지 강도(1 = 평균): 25회차 유지율이 전속 72.5%, GA 74.5%, 방카 79.5%, 온라인 75.5% 수준이 되도록 설정
CREATE TABLE gen.channel_lapse_factor (channel_type text PRIMARY KEY, factor float8);
INSERT INTO gen.channel_lapse_factor VALUES ('01', 1.06), ('02', 0.97), ('03', 0.76), ('04', 1.35), ('05', 0.93), ('06', 0.50);

-- [eff, until] 구간에 도래하는 납입회차 수 (freq 개월 주기, eff 가 1회차)
CREATE OR REPLACE FUNCTION gen.inst_count(eff date, until date, freq int) RETURNS int LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN until < eff THEN 0
              ELSE ((extract(year FROM until)::int - extract(year FROM eff)::int) * 12 + extract(month FROM until)::int - extract(month FROM eff)::int) / freq
                 + CASE WHEN (eff + make_interval(months => ((extract(year FROM until)::int - extract(year FROM eff)::int) * 12 + extract(month FROM until)::int - extract(month FROM eff)::int) / freq * freq))::date <= until THEN 1 ELSE 0 END
         END $$;

ANALYZE underwriting.application; ANALYZE underwriting.application_coverage; ANALYZE underwriting.underwriting_decision;
-- 할증 승낙 건의 할증 반영 보험료 (계약보험료 = 계약담보 보험료 합계가 되도록)
CREATE TABLE gen.loaded_premium AS
SELECT ac.application_id, sum(CASE WHEN c.benefit_type IN ('01','02') THEN round(ac.premium * (1 + ud.loading_rate / 100.0), -1) ELSE ac.premium END) AS total_premium
FROM underwriting.underwriting_decision ud
JOIN underwriting.application_coverage ac ON ac.application_id = ud.application_id
JOIN product.coverage c ON c.coverage_id = ac.coverage_id
WHERE ud.decision_seq = 1 AND ud.decision_code = '02'
GROUP BY ac.application_id;

CREATE TABLE gen.policy_stage AS
WITH appr AS (
    SELECT s.application_id, s.product_id, s.product_version_id, s.product_category, s.product_type, s.product_code, s.insured_kind, s.policyholder_customer_id, s.insured_customer_id,
           s.agent_id, s.org_id, s.channel_type, s.insurance_term, s.payment_term, s.payment_frequency, s.payment_method, s.application_status,
           a.decision_date AS contract_date, COALESCE(lp.total_premium, a.total_premium) AS total_premium, a.main_sum_assured,
           c.customer_status AS insured_status, c.death_date AS insured_death_date
    FROM gen.app_stage s
    JOIN underwriting.application a ON a.application_id = s.application_id
    JOIN customer.customer c ON c.customer_id = s.insured_customer_id
    LEFT JOIN gen.loaded_premium lp ON lp.application_id = s.application_id
    WHERE s.application_status IN ('03','04')
),
d1 AS (
    SELECT appr.*, x.r_type, x.r_when, x.r_reinst, x.r_bucket, x.r_wd, x.r_sur,
           appr.contract_date AS effective_date,
           CASE WHEN appr.insurance_term = 999 THEN NULL ELSE appr.contract_date + make_interval(years => appr.insurance_term) END::date AS maturity_date,
           CASE WHEN appr.payment_term = 0 THEN appr.contract_date ELSE (appr.contract_date + make_interval(years => appr.payment_term))::date END AS payment_end_date,
           (gen.as_of() - appr.contract_date) AS elapsed_days,
           CASE appr.payment_frequency WHEN '01' THEN 1 WHEN '02' THEN 3 WHEN '03' THEN 6 WHEN '04' THEN 12 END AS freq_months,
           -- 유지율 곡선에서 뽑은 중도 종료일(NULL = 곡선 끝까지 유지)
           appr.contract_date + round((pc.m0 + (pc.s0 - x.u) / (pc.s0 - pc.s1) * (pc.m1 - pc.m0)) * 30.4375)::int AS term_date
    FROM appr
    JOIN gen.channel_lapse_factor lf ON lf.channel_type = appr.channel_type
    CROSS JOIN LATERAL (SELECT appr.application_id AS k, power(random(), 1 / lf.factor) AS u, random() r_type, random() r_when, random() r_reinst, random() r_bucket, random() r_wd, random() r_sur) x
    LEFT JOIN gen.persistency_curve pc ON x.u <= pc.s0 AND x.u > pc.s1
),
d2 AS (   -- 보험료를 내고 있는 계약만 실효될 수 있다: 월납은 2회 연속 미납 시점, 그 외 주기는 1회 미납 후 45~64일
    SELECT d1.*,
           (freq_months IS NOT NULL AND term_date < payment_end_date
            AND term_date >= (effective_date + make_interval(months => GREATEST(2, freq_months), days => 10))::date) AS can_lapse,
           CASE WHEN freq_months = 1 THEN term_date
                WHEN freq_months > 1 THEN LEAST(gen.as_of(), (effective_date + make_interval(months => (gen.inst_count(effective_date, term_date, freq_months) - 1) * freq_months))::date + 45 + floor(r_when * 20)::int) END AS lapse_at,
           LEAST(elapsed_days, payment_end_date - effective_date) AS pay_days
    FROM d1
),
d3 AS (
    SELECT d2.*,
      CASE
        WHEN r_wd < 0.015 AND elapsed_days > 20 THEN '07'                                                                    -- 청약철회
        WHEN insured_status = '03' AND insured_death_date > effective_date AND insured_death_date <= gen.as_of()
             AND insured_death_date < LEAST(term_date, maturity_date, DATE '9999-12-31') THEN '06'                            -- 사망 소멸
        WHEN term_date <= gen.as_of() AND term_date < COALESCE(maturity_date, DATE '9999-12-31') THEN
             CASE WHEN can_lapse AND r_type >= 0.68 AND NOT (r_type >= 0.93 AND lapse_at + 60 <= gen.as_of()) THEN '03'       -- 실효
                  ELSE '04' END                                                                                              -- 해지 / 실효 후 해지
        WHEN maturity_date <= gen.as_of() THEN '05'                                                                          -- 만기
        WHEN payment_term = 0 OR payment_end_date <= gen.as_of() THEN '02'                                                   -- 납입완료
        ELSE '01' END AS policy_status
    FROM d2
),
d4 AS (
    SELECT d3.*,
           (policy_status = '04' AND can_lapse AND r_type >= 0.93) AS lapsed_then_surrendered,
           (policy_status IN ('01','02') AND freq_months = 1 AND pay_days > 400 AND r_reinst < 0.024) AS reinstated
    FROM d3
),
d5 AS (
    SELECT d4.*,
      CASE policy_status
        WHEN '07' THEN effective_date + 3 + floor(r_when * 12)::int
        WHEN '06' THEN insured_death_date
        WHEN '05' THEN maturity_date
        WHEN '04' THEN CASE WHEN lapsed_then_surrendered THEN LEAST(lapse_at + 60, maturity_date - 1) ELSE term_date END
        WHEN '03' THEN lapse_at END AS end_date,
      CASE WHEN policy_status = '04' THEN CASE WHEN lapsed_then_surrendered THEN '02' WHEN r_sur < 0.03 THEN '06' ELSE '01' END
           WHEN policy_status = '05' THEN '03' WHEN policy_status = '06' THEN '04' WHEN policy_status = '07' THEN '05' END AS termination_reason_code,
      CASE WHEN policy_status = '03' OR lapsed_then_surrendered THEN lapse_at
           WHEN reinstated THEN effective_date + 75 + floor(r_when * (pay_days - 255))::int END AS lapse_date
    FROM d4
),
d6 AS (
    SELECT d5.*,
           CASE WHEN reinstated THEN lapse_date + 30 + floor(r_when * 120)::int END AS reinst_date,
           CASE WHEN policy_status IN ('04','05','06','07') THEN end_date END AS termination_date,
           -- 청구 마감일: 실효 계약은 실효일, 그 외는 종료일·납입완료일·기준일 중 이른 날
           CASE WHEN policy_status = '07' THEN effective_date
                WHEN lapse_date IS NOT NULL AND NOT reinstated THEN lapse_date
                ELSE LEAST(COALESCE(end_date, gen.as_of()), payment_end_date - 1, gen.as_of()) END AS pay_until
    FROM d5
),
d7 AS (
    SELECT d6.*, CASE WHEN freq_months IS NULL THEN 1 ELSE gen.inst_count(effective_date, pay_until, freq_months) END AS inst_last FROM d6
)
SELECT row_number() OVER (ORDER BY contract_date, application_id) AS policy_id,
       d7.*,
       -- 연체 회차 구간: 실효 계약은 마지막 2회(월납) / 1회(그 외), 부활 계약은 실효 직전 2회부터 부활일까지
       CASE WHEN reinstated THEN gen.inst_count(effective_date, lapse_date, 1) - 1
            WHEN lapse_date IS NOT NULL THEN inst_last - CASE WHEN freq_months = 1 THEN 1 ELSE 0 END END AS od_from,
       CASE WHEN reinstated THEN gen.inst_count(effective_date, reinst_date, 1)
            WHEN lapse_date IS NOT NULL THEN inst_last END AS od_to
FROM d7;
CREATE INDEX ON gen.policy_stage (policy_id);
CREATE INDEX ON gen.policy_stage (application_id);
ANALYZE gen.policy_stage;
SELECT count(*) AS n_pol FROM gen.policy_stage \gset
\echo '   계약 수' :n_pol

\echo '   납입계좌'
INSERT INTO billing.payment_account (policy_id, customer_id, payment_method, bank_code, bank_name, account_no_masked, account_no_hash, holder_name, transfer_day, is_active, valid_from, valid_to)
SELECT ps.policy_id, ps.policyholder_customer_id, ps.payment_method,
       COALESCE(bp.bank_code, cp.bank_code), COALESCE(bp.bank_name, cp.bank_name),
       CASE WHEN ps.payment_method = '02' THEN lpad(floor(x.r1 * 10000)::text, 4, '0') || '-****-****-' || lpad(floor(x.r2 * 10000)::text, 4, '0') ELSE gen.acct_masked() END,
       encode(sha256(('ACCT-' || ps.policy_id || '-' || x.r1)::bytea), 'hex'),
       c.customer_name, (ARRAY[5,10,15,20,25])[1 + floor(x.r3 * 5)::int], true, ps.effective_date, NULL
FROM gen.policy_stage ps
JOIN customer.customer c ON c.customer_id = ps.policyholder_customer_id
CROSS JOIN LATERAL (SELECT ps.policy_id AS k, random() r1, random() r2, random() r3, 1 + floor(random() * 19)::int AS bidx, 1 + floor(random() * 8)::int AS cidx) x
LEFT JOIN gen.bank_pool bp ON ps.payment_method IN ('01','05') AND bp.idx = x.bidx
LEFT JOIN gen.card_pool cp ON ps.payment_method = '02' AND cp.idx = x.cidx
WHERE ps.payment_method IN ('01','02','05');
-- 과거 계좌(변경 이력) 10%
INSERT INTO billing.payment_account (policy_id, customer_id, payment_method, bank_code, bank_name, account_no_masked, account_no_hash, holder_name, transfer_day, is_active, valid_from, valid_to)
SELECT pa.policy_id, pa.customer_id, '01', bp.bank_code, bp.bank_name, gen.acct_masked(), encode(sha256(('OLD-' || pa.account_id)::bytea), 'hex'), pa.holder_name, pa.transfer_day, false,
       pa.valid_from, LEAST(gen.as_of() - 1, pa.valid_from + 200 + floor(x.r * 600)::int)
FROM billing.payment_account pa
CROSS JOIN LATERAL (SELECT pa.account_id AS k, random() r0, random() r, 1 + floor(random() * 19)::int AS bidx) x
JOIN gen.bank_pool bp ON bp.idx = x.bidx
WHERE x.r0 < 0.10 AND pa.valid_from + 200 < gen.as_of();
UPDATE billing.payment_account pa SET valid_from = o.valid_to + 1
  FROM (SELECT policy_id, max(valid_to) AS valid_to FROM billing.payment_account WHERE NOT is_active GROUP BY policy_id) o
 WHERE pa.policy_id = o.policy_id AND pa.is_active;
ANALYZE billing.payment_account;

\echo '   보험료수납이력 (최대 볼륨)'
INSERT INTO billing.premium_payment (policy_id, installment_no, due_date, premium_amount, paid_amount, payment_status, paid_at, payment_method, bank_code, receipt_no, retry_count, arrears_days)
SELECT ps.policy_id, n.no, d.due_date, ps.total_premium,
       CASE WHEN x.st IN ('01','06') THEN ps.total_premium WHEN x.st = '03' THEN round(ps.total_premium * 0.5, -1) ELSE 0 END,
       x.st,
       CASE WHEN x.st IN ('01','03','06') THEN y.paid_date + make_interval(hours => 9 + floor(x.r * 9)::int, mins => floor(x.r * 59)::int) END,
       ps.payment_method, pa.bank_code,
       CASE WHEN x.st IN ('01','03','06') THEN 'R' || to_char(d.due_date, 'YYYYMMDD') || lpad(ps.policy_id::text, 10, '0') || lpad(n.no::text, 3, '0') END,
       CASE WHEN x.st = '02' THEN LEAST(3, (gen.as_of() - d.due_date) / 7) WHEN y.paid_date - d.due_date > 4 THEN LEAST(5, 1 + (y.paid_date - d.due_date) / 7) ELSE 0 END,
       CASE WHEN x.st = '02' THEN GREATEST(0, LEAST(COALESCE(ps.lapse_date, gen.as_of()), gen.as_of()) - d.due_date) WHEN x.st IN ('01','03') THEN y.paid_date - d.due_date ELSE 0 END
FROM gen.policy_stage ps
LEFT JOIN billing.payment_account pa ON pa.policy_id = ps.policy_id AND pa.is_active
-- 온라인 보관 구간(2024-01~) 직전 회차부터 생성하고 납입기일로 거른다
CROSS JOIN LATERAL generate_series(GREATEST(1, ((2024 - extract(year FROM ps.effective_date)::int) * 12 + 1 - extract(month FROM ps.effective_date)::int) / ps.freq_months), ps.inst_last) AS n(no)
CROSS JOIN LATERAL (SELECT (ps.effective_date + make_interval(months => (n.no - 1) * ps.freq_months))::date AS due_date) d
CROSS JOIN LATERAL (
    SELECT n.no AS k, random() AS r,
           CASE
             WHEN ps.policy_status = '07' THEN '06'                                                          -- 청약철회: 초회보험료 수납 후 환급
             WHEN n.no BETWEEN ps.od_from AND ps.od_to THEN CASE WHEN ps.reinstated THEN '01' ELSE '02' END  -- 실효 직전 미납 / 부활 시 연체분 일괄 납입
             WHEN n.no = 1 THEN '01'                                                                         -- 초회보험료
             WHEN d.due_date > gen.as_of() - 12 THEN CASE WHEN random() < 0.85 THEN '01' ELSE '02' END       -- 최근 청구분(출금 대기 포함)
             WHEN d.due_date > gen.as_of() - 62 THEN CASE WHEN random() < 0.97 THEN '01' ELSE '02' END       -- 납입 유예기간 안의 연체
             ELSE CASE WHEN random() < 0.994 THEN '01' WHEN random() < 0.6 THEN '03' ELSE '04' END
           END AS st,
           CASE WHEN n.no = 1 OR random() < 0.80 THEN 0 WHEN random() < 0.6 THEN 1 + floor(random() * 4)::int ELSE 5 + floor(random() * 20)::int END AS delay
) x
CROSS JOIN LATERAL (SELECT CASE WHEN ps.reinstated AND n.no BETWEEN ps.od_from AND ps.od_to THEN ps.reinst_date ELSE LEAST(gen.as_of(), d.due_date + x.delay) END AS paid_date) y
WHERE ps.freq_months IS NOT NULL AND d.due_date >= DATE '2024-01-01';
-- 일시납: 초회 1건
INSERT INTO billing.premium_payment (policy_id, installment_no, due_date, premium_amount, paid_amount, payment_status, paid_at, payment_method, bank_code, receipt_no, retry_count, arrears_days)
SELECT ps.policy_id, 1, ps.effective_date, ps.total_premium, ps.total_premium, CASE WHEN ps.policy_status = '07' THEN '06' ELSE '01' END, ps.effective_date::timestamp + interval '11 hours', ps.payment_method, NULL,
       'R' || to_char(ps.effective_date, 'YYYYMMDD') || lpad(ps.policy_id::text, 10, '0') || '001', 0, 0
FROM gen.policy_stage ps WHERE ps.freq_months IS NULL AND ps.effective_date >= DATE '2024-01-01';

-- 온라인 수납 집계. 그 이전(아카이브 구간) 회차는 정상 납입으로 본다.
CREATE TABLE gen.paid_stage AS
SELECT policy_id, min(installment_no) AS first_no, count(*) FILTER (WHERE payment_status IN ('01','04','06')) AS paid_cnt, sum(paid_amount) AS paid_amount
FROM billing.premium_payment GROUP BY policy_id;
ANALYZE gen.paid_stage; ANALYZE billing.premium_payment;

INSERT INTO policy.policy (policy_id, policy_no, application_id, product_id, product_version_id, policyholder_customer_id, insured_customer_id, agent_id, org_id, channel_type, ifrs17_group_id,
        contract_date, issue_date, effective_date, maturity_date, payment_end_date, insurance_term, payment_term, payment_frequency, payment_method,
        premium_amount, annualized_premium, main_sum_assured, policy_status, status_changed_date, lapse_date, termination_date, termination_reason_code,
        paid_installments, accumulated_premium, cash_value, reinstatement_count, currency_code, created_at, updated_at)
SELECT ps.policy_id, 'P' || to_char(ps.contract_date, 'YYYY') || lpad(ps.policy_id::text, 10, '0'), ps.application_id, ps.product_id, ps.product_version_id,
       ps.policyholder_customer_id, ps.insured_customer_id, ps.agent_id, ps.org_id, ps.channel_type, ig.group_id,
       ps.contract_date, LEAST(gen.as_of(), ps.contract_date + 3), ps.effective_date, ps.maturity_date, ps.payment_end_date, ps.insurance_term, ps.payment_term, ps.payment_frequency, ps.payment_method,
       ps.total_premium,
       CASE ps.payment_frequency WHEN '01' THEN ps.total_premium * 12 WHEN '02' THEN ps.total_premium * 4 WHEN '03' THEN ps.total_premium * 2 WHEN '04' THEN ps.total_premium ELSE round(ps.total_premium * 0.1) END,
       ps.main_sum_assured, ps.policy_status,
       COALESCE(ps.end_date, ps.reinst_date, CASE WHEN ps.policy_status = '02' THEN ps.payment_end_date END, ps.effective_date),
       ps.lapse_date, ps.termination_date, ps.termination_reason_code,
       inst.paid_installments, inst.accumulated_premium,
       CASE WHEN ps.policy_status IN ('01','02','03') THEN round(inst.accumulated_premium * rf.surrender_rate) ELSE 0 END,   -- 끝난 계약에는 환급금이 남지 않는다
       CASE WHEN ps.reinstated THEN 1 ELSE 0 END,
       'KRW', ps.contract_date::timestamp + interval '15 hours', COALESCE(ps.end_date, ps.reinst_date, ps.contract_date)::timestamp + interval '16 hours'
FROM gen.policy_stage ps
LEFT JOIN accounting.ifrs17_contract_group ig ON ig.product_id = ps.product_id AND ig.cohort_year = extract(year FROM ps.contract_date)
     AND ig.profitability_bucket = CASE WHEN ps.product_category IN ('09','11') AND ps.r_bucket < 0.3 THEN '02' ELSE '01' END
LEFT JOIN gen.paid_stage pd ON pd.policy_id = ps.policy_id
CROSS JOIN LATERAL (SELECT LEAST(COALESCE(pd.first_no, ps.inst_last + 1), CASE WHEN NOT ps.reinstated THEN ps.od_from END) - 1 AS archived) ar
CROSS JOIN LATERAL (SELECT (ar.archived + COALESCE(pd.paid_cnt, 0))::int AS paid_installments, ar.archived * ps.total_premium + COALESCE(pd.paid_amount, 0) AS accumulated_premium) inst
LEFT JOIN product.reserve_factor rf ON rf.product_version_id = ps.product_version_id AND rf.insurance_term = ps.insurance_term AND rf.payment_term = ps.payment_term
     AND rf.policy_year = LEAST(40, GREATEST(1, (extract(year FROM age(COALESCE(ps.end_date, gen.as_of()), ps.effective_date)))::int + 1));
SELECT setval(pg_get_serial_sequence('policy.policy', 'policy_id'), :n_pol);

-- 고객 최초계약일/생성일 정합성
UPDATE customer.customer c
   SET first_contract_date = f.first_dt,
       acquisition_channel = f.channel_type,
       created_at = LEAST(c.created_at, (f.first_dt - 1)::timestamptz),
       updated_at = GREATEST(c.updated_at, LEAST(c.created_at, (f.first_dt - 1)::timestamptz))
  FROM (SELECT DISTINCT ON (policyholder_customer_id) policyholder_customer_id AS customer_id, contract_date AS first_dt, channel_type FROM policy.policy ORDER BY policyholder_customer_id, contract_date, policy_id) f
 WHERE f.customer_id = c.customer_id;
-- 고객 등록일은 태어난 뒤이면서 첫 청약(계약자·피보험자) 이전이다
UPDATE customer.customer c
   SET created_at = GREATEST(c.birth_date::timestamp + interval '10 hours', LEAST(c.created_at, (a.first_dt - 1)::timestamptz))
  FROM (SELECT customer_id, min(application_date) AS first_dt
          FROM (SELECT policyholder_customer_id AS customer_id, application_date FROM gen.app_stage UNION ALL SELECT insured_customer_id, application_date FROM gen.app_stage) x GROUP BY 1) a
 WHERE a.customer_id = c.customer_id AND c.customer_type = '01';
UPDATE customer.customer SET created_at = birth_date::timestamp + interval '10 hours' WHERE customer_type = '01' AND created_at < birth_date::timestamptz;
UPDATE customer.customer SET updated_at = created_at WHERE updated_at < created_at;

-- 온라인회원: 온라인으로 청약한 계약자 전원 + 그 밖의 계약자 35%(계약 조회·청구용으로 가입)
CREATE TABLE gen.online_member AS
SELECT row_number() OVER (ORDER BY v.joined_at, c.customer_id) AS account_id, c.customer_id, c.customer_status, v.joined_at, x.r2, x.r3,
       CASE WHEN c.customer_status = '03' THEN c.death_date END AS closed_dt,
       CASE WHEN o.is_app OR (o.customer_id IS NULL AND x.r3 < 0.55) THEN '03' WHEN x.r2 < 0.6 THEN '01' ELSE '02' END AS join_channel
FROM customer.customer c
LEFT JOIN (SELECT policyholder_customer_id AS customer_id, min(application_date) AS first_dt, bool_or(is_app) AS is_app FROM gen.app_stage WHERE is_online GROUP BY 1) o ON o.customer_id = c.customer_id
LEFT JOIN (SELECT policyholder_customer_id AS customer_id, min(contract_date) AS first_dt FROM policy.policy GROUP BY 1) p ON p.customer_id = c.customer_id
CROSS JOIN LATERAL (SELECT c.customer_id AS k, random() r1, random() r2, random() r3, random() r4) x
CROSS JOIN LATERAL (SELECT CASE WHEN o.customer_id IS NOT NULL THEN o.first_dt::timestamp + interval '8 hours' + make_interval(mins => floor(x.r4 * 50)::int)
                                ELSE (p.first_dt + floor(x.r4 * (LEAST(COALESCE(c.death_date, gen.as_of()), gen.as_of()) - p.first_dt))::int)::timestamp + make_interval(hours => 8 + floor(x.r2 * 14)::int, mins => floor(x.r3 * 60)::int) END AS joined_at) v
WHERE c.customer_type = '01' AND c.customer_id > :n_child AND (o.customer_id IS NOT NULL OR (p.customer_id IS NOT NULL AND x.r1 < 0.35));
CREATE UNIQUE INDEX ON gen.online_member (customer_id);
ANALYZE gen.online_member;

\echo '   고객연락처/동의'
-- 연락처: 휴대폰(개인 전체) / 이메일 70%(온라인회원은 전원) / 자택전화 15% / 법인: 직장전화+이메일
INSERT INTO customer.customer_contact (customer_id, contact_type, contact_value, is_primary, verified_yn, verified_at)
SELECT c.customer_id, t.ctype, t.val, t.is_primary, CASE WHEN t.r < 0.9 THEN 'Y' ELSE 'N' END, CASE WHEN t.r < 0.9 THEN c.created_at + interval '1 day' END
FROM customer.customer c
LEFT JOIN gen.online_member om ON om.customer_id = c.customer_id
CROSS JOIN LATERAL (
    SELECT c.customer_id AS k, '01' AS ctype, gen.phone() AS val, true AS is_primary, random() AS r, 0.0 AS need WHERE c.customer_type = '01'
    UNION ALL
    SELECT c.customer_id, '04', 'user' || c.customer_id || '@' || (ARRAY['example.com','example.net','example.org'])[1 + c.customer_id % 3], false, random(), CASE WHEN om.customer_id IS NULL THEN 0.30 ELSE 0.0 END WHERE c.customer_type = '01'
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

\echo '   계약관계자'
INSERT INTO policy.policy_party (policy_id, customer_id, party_role, beneficiary_share_rate, beneficiary_order, relation_to_insured, valid_from, valid_to)
-- 계약자
SELECT ps.policy_id, ps.policyholder_customer_id, '01'::varchar, NULL::numeric, NULL::smallint,
       CASE WHEN ps.policyholder_customer_id = ps.insured_customer_id THEN '01' WHEN ps.insured_kind = 'C' THEN '04' WHEN ps.product_category = '11' THEN '07' ELSE '02' END,
       ps.effective_date, ps.termination_date
FROM gen.policy_stage ps
UNION ALL
-- 주피보험자
SELECT ps.policy_id, ps.insured_customer_id, '02', NULL::numeric, NULL::smallint, '01', ps.effective_date, ps.termination_date FROM gen.policy_stage ps
UNION ALL
-- 사망수익자(보장성): 계약자≠피보험자면 계약자, 같으면 배우자(관계) 또는 법정상속인(계약자 자신으로 표기)
SELECT ps.policy_id, COALESCE(sp.related_customer_id, ps.policyholder_customer_id), '04', 100, 1,
       CASE WHEN ps.insured_kind = 'C' THEN '04' WHEN ps.insured_kind = 'G' THEN '07' WHEN ps.policyholder_customer_id <> ps.insured_customer_id THEN '02' WHEN sp.related_customer_id IS NOT NULL THEN '02' ELSE '06' END,
       ps.effective_date, ps.termination_date
FROM gen.policy_stage ps
LEFT JOIN LATERAL (SELECT related_customer_id FROM customer.customer_relation r WHERE r.customer_id = ps.insured_customer_id AND r.relation_type = '01' LIMIT 1) sp ON ps.policyholder_customer_id = ps.insured_customer_id
WHERE ps.product_type <> '02'
UNION ALL
-- 만기/생존수익자(저축성/연금): 계약자
SELECT ps.policy_id, ps.policyholder_customer_id, '05', 100, 1, CASE WHEN ps.policyholder_customer_id = ps.insured_customer_id THEN '01' WHEN ps.insured_kind = 'C' THEN '04' ELSE '02' END, ps.effective_date, ps.termination_date
FROM gen.policy_stage ps WHERE ps.product_type = '02' OR ps.product_category IN ('06','05')
UNION ALL
-- 지정대리청구인: 배우자가 있는 계약의 30%
SELECT ps.policy_id, sp.spouse_id, '06', NULL::numeric, NULL::smallint, '02', ps.effective_date, ps.termination_date
FROM gen.policy_stage ps JOIN gen.spouse sp ON sp.customer_id = ps.insured_customer_id WHERE ps.r_reinst >= 0.70 AND ps.insured_kind = 'A'
UNION ALL
-- 친권자(어린이 피보험자): 계약자
SELECT ps.policy_id, ps.policyholder_customer_id, '07', NULL::numeric, NULL::smallint, '04', ps.effective_date, ps.termination_date
FROM gen.policy_stage ps WHERE ps.insured_kind = 'C';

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
-- 납입완료: 이후 해지·만기·사망으로 끝난 계약도 납입기간을 채웠으면 기록한다(일시납은 성립 직후)
SELECT policy_id, CASE WHEN payment_term = 0 THEN effective_date::timestamp + interval '15 hours 1 minute' ELSE payment_end_date::timestamp + interval '2 hours' END, '01', '02', NULL,
       CASE WHEN payment_term = 0 THEN '일시납 납입완료' ELSE '납입기간 만료 → 납입완료' END, 'BAT_PREMIUM_COLLECT_CMS'
FROM gen.policy_stage WHERE payment_end_date <= gen.as_of() AND payment_end_date < COALESCE(end_date, DATE '9999-12-31') AND policy_status <> '07' AND (lapse_date IS NULL OR reinstated)
UNION ALL
SELECT policy_id, lapse_date::timestamp + interval '3 hours', '01', '03', NULL, CASE WHEN freq_months = 1 THEN '보험료 2회 연속 미납으로 실효' ELSE '보험료 미납(납입유예기간 경과)으로 실효' END, 'BAT_LAPSE_PROCESS' FROM gen.policy_stage WHERE lapse_date IS NOT NULL
UNION ALL
SELECT policy_id, reinst_date::timestamp + interval '11 hours', '03', '01', NULL, '연체보험료 납입 후 부활 승인', 'U' || lpad((1 + floor(r_when * 120)::int)::text, 5, '0') FROM gen.policy_stage WHERE reinstated
UNION ALL
SELECT policy_id, termination_date::timestamp + interval '14 hours', CASE WHEN termination_reason_code = '02' THEN '03' WHEN payment_end_date < termination_date THEN '02' ELSE '01' END, '04', termination_reason_code,
       CASE termination_reason_code WHEN '02' THEN '실효 후 해지(해약환급금 지급)' WHEN '06' THEN '계약전 알릴의무 위반으로 해지' ELSE '계약자 임의해지' END,
       'U' || lpad((801 + floor(r_when * 399)::int)::text, 5, '0')
FROM gen.policy_stage WHERE policy_status = '04'
UNION ALL
SELECT policy_id, maturity_date::timestamp + interval '1 hour', CASE WHEN payment_end_date < maturity_date THEN '02' ELSE '01' END, '05', '03', '보험기간 만료', 'BAT_MATURITY_PROCESS' FROM gen.policy_stage WHERE policy_status = '05'
UNION ALL
SELECT policy_id, LEAST(gen.as_of(), termination_date + 20)::timestamp + interval '15 hours', CASE WHEN payment_end_date < termination_date THEN '02' ELSE '01' END, '06', '04', '피보험자 사망으로 계약 소멸', 'U' || lpad((121 + floor(r_when * 150)::int)::text, 5, '0') FROM gen.policy_stage WHERE policy_status = '06'
UNION ALL
SELECT policy_id, termination_date::timestamp + interval '16 hours', '01', '07', '05', '청약철회(보험료 전액 환급)', 'U' || lpad((801 + floor(r_when * 399)::int)::text, 5, '0') FROM gen.policy_stage WHERE policy_status = '07';

\echo '   계약변경(보전)'
INSERT INTO policy.policy_change (policy_id, change_type, requested_at, effective_date, change_status, request_channel, before_value, after_value, handled_by, completed_at)
SELECT ps.policy_id, x.ctype, x.req_at, (x.req_at + interval '1 day')::date,
       CASE WHEN x.req_at > gen.as_of()::timestamp - interval '5 days' THEN '01' WHEN x.r3 < 0.92 THEN '02' WHEN x.r3 < 0.96 THEN '03' ELSE '04' END,
       ch.channel,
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
                    WHEN '05' THEN jsonb_build_object('main_sum_assured', round(ps.main_sum_assured * 0.5, -4), 'premium_amount', round(ps.total_premium * 0.55, -1))
                    WHEN '06' THEN jsonb_build_object('rider', 'R_HOSP_DIS', 'status', '02')
                    WHEN '08' THEN jsonb_build_object('mobile_no', gen.phone())
                    WHEN '09' THEN jsonb_build_object('payment_frequency', CASE ps.payment_frequency WHEN '01' THEN '04' ELSE '01' END)
                    WHEN '10' THEN jsonb_build_object('annuity_start', to_char(gen.as_of() + 90, 'YYYY-MM-DD'), 'payout_type', '종신연금형')
                    WHEN '11' THEN jsonb_build_object('issue_count', 2, 'reason', '분실')
                    ELSE jsonb_build_object('rider', 'R_FRACTURE', 'sum_assured', 1000000) END,
       CASE WHEN ch.channel IN ('02','03') THEN 'CUSTOMER_SELF' ELSE 'U' || lpad((271 + floor(x.r4 * 400)::int)::text, 5, '0') END,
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
CROSS JOIN LATERAL (SELECT CASE WHEN ps.channel_type = '05' AND x.channel IN ('04','05') THEN '03' ELSE x.channel END AS channel) ch   -- 온라인 계약은 지점·설계사를 거치지 않는다
JOIN gen.bank_pool bp ON bp.idx = x.bidx
JOIN gen.bank_pool bp2 ON bp2.idx = x.bidx2
JOIN gen.name_pool np ON np.id = x.nidx
WHERE ps.elapsed_days > 12 AND x.r0 < CASE x.g WHEN 1 THEN 0.45 WHEN 2 THEN 0.25 ELSE 0.10 END
  AND NOT (x.ctype = '10' AND ps.product_category <> '05');
-- 부활 건은 변경유형 07 로 기록
INSERT INTO policy.policy_change (policy_id, change_type, requested_at, effective_date, change_status, request_channel, before_value, after_value, handled_by, completed_at)
SELECT ps.policy_id, '07', (ps.reinst_date - 5)::timestamp + interval '10 hours', ps.reinst_date, '02', '04',
       jsonb_build_object('policy_status', '03', 'lapse_date', to_char(ps.lapse_date, 'YYYY-MM-DD')),
       jsonb_build_object('policy_status', '01', 'overdue_premium', ps.total_premium * (ps.od_to - ps.od_from + 1)),
       'U' || lpad((801 + floor(ps.r_when * 399)::int)::text, 5, '0'), ps.reinst_date::timestamp + interval '11 hours'
FROM gen.policy_stage ps WHERE ps.reinstated;

\echo '   부활/해지/약관대출'
INSERT INTO policy.reinstatement (policy_id, lapse_date, reinstatement_date, overdue_premium, overdue_interest, uw_required_yn, reinstatement_status)
SELECT ps.policy_id, ps.lapse_date, ps.reinst_date, ps.total_premium * (ps.od_to - ps.od_from + 1),
       round(ps.total_premium * (ps.od_to - ps.od_from + 1) * 0.02), CASE WHEN ps.r_when < 0.3 THEN 'Y' ELSE 'N' END, '02'
FROM gen.policy_stage ps WHERE ps.reinstated;
-- 부활 거절/신청 상태 소량 (실효 계약 3%)
INSERT INTO policy.reinstatement (policy_id, lapse_date, reinstatement_date, overdue_premium, overdue_interest, uw_required_yn, reinstatement_status)
SELECT ps.policy_id, ps.lapse_date, LEAST(gen.as_of(), ps.lapse_date + 20 + floor(ps.r_when * 60)::int), ps.total_premium * (ps.od_to - ps.od_from + 1), round(ps.total_premium * (ps.od_to - ps.od_from + 1) * 0.02), 'Y',
       CASE WHEN ps.r_type < 0.80 THEN '03' ELSE '01' END
FROM gen.policy_stage ps WHERE ps.policy_status = '03' AND ps.r_sur < 0.03;

INSERT INTO policy.surrender (policy_id, surrender_date, surrender_type, reserve_amount, surrender_charge, loan_offset_amount, unpaid_premium_offset, paid_amount, paid_at, bank_code, account_no_masked, reason_code)
SELECT p.policy_id, p.termination_date,
       CASE p.policy_status WHEN '07' THEN '03' ELSE CASE p.termination_reason_code WHEN '02' THEN '02' WHEN '06' THEN '05' ELSE CASE WHEN ps.r_sur < 0.05 THEN '04' ELSE '01' END END END,
       v.reserve, v.charge, 0, v.unpaid, GREATEST(0, v.reserve - v.charge - v.unpaid),
       LEAST(gen.as_of(), p.termination_date + 1)::timestamp + interval '17 hours',
       bp.bank_code, gen.acct_masked(),
       CASE WHEN p.policy_status = '07' THEN '05' WHEN ps.r_when < 0.40 THEN '01' WHEN ps.r_when < 0.60 THEN '02' WHEN ps.r_when < 0.80 THEN '03' WHEN ps.r_when < 0.90 THEN '04' ELSE '05' END
FROM policy.policy p
JOIN gen.policy_stage ps ON ps.policy_id = p.policy_id
JOIN gen.bank_pool bp ON bp.idx = 1 + (p.policy_id % 19)
-- 준비금과 해약공제는 해지 시점 경과년도의 준비금계수로 구한다(공제 = 준비금 - 해약환급금). 청약철회는 낸 보험료를 그대로 돌려준다
JOIN product.reserve_factor rf ON rf.product_version_id = p.product_version_id AND rf.insurance_term = p.insurance_term AND rf.payment_term = p.payment_term
     AND rf.policy_year = LEAST(40, GREATEST(1, extract(year FROM age(p.termination_date, p.effective_date))::int + 1))
CROSS JOIN LATERAL (SELECT CASE WHEN p.policy_status = '07' THEN p.accumulated_premium ELSE round(p.accumulated_premium * rf.reserve_rate) END AS reserve,
                           CASE WHEN p.policy_status = '07' THEN 0 ELSE round(p.accumulated_premium * rf.reserve_rate) - round(p.accumulated_premium * rf.surrender_rate) END AS charge,
                           CASE WHEN p.termination_reason_code = '02' THEN p.premium_amount * (ps.od_to - ps.od_from + 1) ELSE 0 END AS unpaid) v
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
       CASE ls.loan_status WHEN '02' THEN 0 ELSE ls.loan_amount END,   -- 거래이력에 원금 일부상환이 없으므로 잔액 = 원금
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
-- 4. 수납 부속 (환급 / 최고통지)  — 납입계좌와 회차별 수납이력은 3단계에서 생성
-- ============================================================================
\echo '4. 환급/납입최고 생성'
INSERT INTO billing.premium_refund (policy_id, payment_id, refund_type, refund_amount, requested_at, paid_at, refund_status, bank_code, account_no_masked)
SELECT p.policy_id, pp.payment_id, '02', p.accumulated_premium, p.termination_date::timestamp + interval '10 hours', LEAST(gen.as_of(), p.termination_date + 1)::timestamp + interval '17 hours', '02', bp.bank_code, gen.acct_masked()
FROM policy.policy p
JOIN gen.bank_pool bp ON bp.idx = 1 + (p.policy_id % 19)
LEFT JOIN billing.premium_payment pp ON pp.policy_id = p.policy_id AND pp.payment_status = '06'
WHERE p.policy_status = '07'
UNION ALL
SELECT pp.policy_id, pp.payment_id, '01', pp.premium_amount, pp.paid_at + interval '3 days', pp.paid_at + interval '6 days', '02', pp.bank_code, gen.acct_masked()
FROM billing.premium_payment pp
WHERE pp.payment_status = '01' AND pp.due_date >= DATE '2024-01-01' AND pp.retry_count >= 2 AND (pp.policy_id % 37) = 0 AND pp.paid_at < (gen.as_of() - 6)::timestamptz;

INSERT INTO billing.lapse_notice (policy_id, notice_type, notice_date, delivery_channel, delivered_yn, unpaid_installments, unpaid_amount)
SELECT pp.policy_id, n.ntype, LEAST(gen.as_of(), pp.due_date + n.offset_days),
       (ARRAY['02','02','04','04','01','03'])[1 + (pp.policy_id + n.offset_days) % 6], CASE WHEN (pp.policy_id % 50) = 0 THEN 'N' ELSE 'Y' END,
       1, pp.premium_amount
FROM billing.premium_payment pp
CROSS JOIN LATERAL (VALUES ('01', 3), ('02', 20)) n(ntype, offset_days)
WHERE pp.payment_status = '02' AND pp.due_date + n.offset_days <= gen.as_of()
UNION ALL
SELECT ps.policy_id, n.ntype, ps.lapse_date + n.offset_days, '01', 'Y', u.cnt, ps.total_premium * u.cnt
FROM gen.policy_stage ps
CROSS JOIN LATERAL (VALUES ('03', -10), ('04', 1)) n(ntype, offset_days)
CROSS JOIN LATERAL (SELECT CASE WHEN ps.freq_months = 1 THEN 2 ELSE 1 END AS cnt) u
WHERE ps.lapse_date IS NOT NULL AND ps.lapse_date + n.offset_days <= gen.as_of();

-- ============================================================================
-- 5. 보험금 청구 (사망 / 만기 / 생존급부) 및 심사·서류·조사·지급
-- ============================================================================
\echo '5. 보험금청구 생성'
-- 급부유형별 목표 손해율(영업보험료 대비 청구액)과 담보당 최대 청구 횟수. 발생률 = 담보 연간보험료 × 목표 손해율 ÷ 평균 청구액
-- 나이·성별·가입금액 차이는 보험료에 이미 반영돼 있으므로 상품별 손해율이 현실적인 범위에 놓인다. 실손은 적자 구조(100% 초과)를 반영
CREATE TABLE gen.claim_assumption (benefit_type text PRIMARY KEY, loss_ratio float8, max_cnt int);
INSERT INTO gen.claim_assumption VALUES ('02', 0.45, 1), ('03', 0.55, 6), ('04', 0.60, 10), ('05', 0.35, 1), ('08', 1.30, 40), ('10', 0.35, 1), ('11', 0.65, 3), ('12', 0.55, 4);
CREATE TABLE gen.claim_stage AS
WITH death AS (   -- 사망보험금: 소멸(06) 계약
    SELECT ps.policy_id, ps.insured_customer_id, ps.policyholder_customer_id, '01'::text AS claim_type, ps.termination_date AS accident_date,
           CASE WHEN x.r1 < 0.80 THEN '01' WHEN x.r1 < 0.92 THEN '02' ELSE '03' END AS accident_type,
           ps.termination_date + 5 + floor(x.r2 * 25)::int AS receipt_date,
           ps.main_sum_assured AS claimed_amount, NULL::bigint AS policy_coverage_id, pc.coverage_id, x.r1, x.r2, x.r3, x.r4
    FROM gen.policy_stage ps
    JOIN LATERAL (SELECT pc.coverage_id FROM policy.policy_coverage pc JOIN product.coverage c ON c.coverage_id = pc.coverage_id WHERE pc.policy_id = ps.policy_id AND c.coverage_type = '01' AND c.benefit_type = '01' LIMIT 1) pc ON true   -- 주계약이 사망담보인 계약만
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
living AS (       -- 생존급부: 담보별 노출기간 × 발생률(gen.claim_assumption)
    SELECT ps.policy_id, ps.insured_customer_id, ps.policyholder_customer_id,
           CASE c.benefit_type WHEN '02' THEN '02' WHEN '03' THEN '03' WHEN '04' THEN '04' WHEN '08' THEN '09' WHEN '12' THEN '02' WHEN '11' THEN '03' WHEN '10' THEN '02' WHEN '05' THEN '05' ELSE '02' END,
           (pc.coverage_start_date + c.waiting_period_days + floor(x.r1 * GREATEST(1, e.exposure_days - c.waiting_period_days))::int)::date,
           CASE WHEN c.benefit_type IN ('12','05') OR c.coverage_code LIKE '%ACC%' THEN CASE WHEN x.r3 < 0.7 THEN '02' ELSE '03' END ELSE '01' END,
           NULL::date, -- receipt_date 후속 계산
           CASE c.benefit_basis WHEN '03' THEN pc.sum_assured * (3 + floor(x.r2 * 28)::int)
                                WHEN '02' THEN round((50000 + power(x.r2, 3) * 2200000)::numeric, -3)
                                ELSE CASE c.benefit_type WHEN '03' THEN pc.sum_assured * (ARRAY[0.2,0.4,0.6,1.0])[1 + floor(x.r2 * 4)::int] ELSE pc.sum_assured END END,
           pc.policy_coverage_id, pc.coverage_id, x.r1, x.r2, x.r3, x.r4
    FROM gen.policy_stage ps
    JOIN policy.policy_coverage pc ON pc.policy_id = ps.policy_id
    JOIN product.coverage c ON c.coverage_id = pc.coverage_id
    JOIN gen.claim_assumption ca ON ca.benefit_type = c.benefit_type
    JOIN gen.product_rate_factor rf ON rf.product_id = ps.product_id
    CROSS JOIN LATERAL (SELECT (LEAST(COALESCE(ps.end_date, gen.as_of()), gen.as_of()) - pc.coverage_start_date) AS exposure_days,
                               pc.premium * CASE ps.payment_frequency WHEN '01' THEN 12 WHEN '02' THEN 4 WHEN '03' THEN 2 WHEN '04' THEN 1 ELSE 0.1 END / rf.factor AS annual_premium,   -- 다이렉트 할인은 사업비 절감분이므로 위험은 할인 전 보험료로 잰다
                               CASE c.benefit_basis WHEN '03' THEN pc.sum_assured * 16.5 WHEN '02' THEN 600000 ELSE pc.sum_assured * CASE c.benefit_type WHEN '03' THEN 0.55 ELSE 1 END END AS avg_claim) e
    CROSS JOIN LATERAL generate_series(1, LEAST(ca.max_cnt, floor((e.exposure_days - c.waiting_period_days) / 365.25 * (e.annual_premium / e.avg_claim)::float8 * ca.loss_ratio + random())::int)) AS g(no)
    CROSS JOIN LATERAL (SELECT g.no AS k, random() r1, random() r2, random() r3, random() r4) x
    WHERE ps.policy_status <> '07' AND e.exposure_days > c.waiting_period_days + 30
),
allc AS (
    SELECT * FROM death UNION ALL SELECT * FROM matured UNION ALL SELECT * FROM living
)
SELECT row_number() OVER (ORDER BY d.receipt_date, a.policy_id, a.coverage_id, a.r1) AS claim_id,
       a.policy_id, a.insured_customer_id, a.policyholder_customer_id, a.claim_type, a.accident_date, a.accident_type, d.receipt_date,
       a.claimed_amount, a.policy_coverage_id, a.coverage_id, a.r1, a.r2, a.r3, a.r4, s.claim_status,
       (f.investigated AND s.claim_status IN ('05','06','07')) OR s.claim_status = '03' AS investigated,
       CASE WHEN s.claim_status IN ('04','05','06','07','08') THEN LEAST(gen.as_of(), d.receipt_date + f.decide_days) END AS decision_date
FROM allc a
CROSS JOIN LATERAL (SELECT CASE WHEN a.receipt_date IS NOT NULL THEN LEAST(gen.as_of(), a.receipt_date) ELSE a.accident_date + 1 + floor(a.r3 * CASE WHEN a.claim_type = '09' THEN 20 ELSE 60 END)::int END AS receipt_date) d
-- 결정까지 걸리는 날: 조사 건 11~35일, 사망·장해 5~24일, 실손 0~3일, 그 외 1~6일
CROSS JOIN LATERAL (SELECT a.claim_type <> '06' AND a.r4 > 0.96 AS investigated,
                           CASE WHEN a.claim_type <> '06' AND a.r4 > 0.96 THEN 11 + floor(a.r3 * 25)::int WHEN a.claim_type IN ('01','05') THEN 5 + floor(a.r3 * 20)::int WHEN a.claim_type = '09' THEN floor(a.r3 * a.r3 * 4)::int ELSE 1 + floor(power(a.r3, 1.7) * 6)::int END AS decide_days,
                           gen.as_of() - d.receipt_date AS age) f
CROSS JOIN LATERAL (SELECT CASE WHEN f.age < f.decide_days THEN CASE WHEN f.investigated AND f.age >= 2 THEN '03' WHEN f.age = 0 OR a.r1 < 0.30 THEN '01' ELSE '02' END                 -- 아직 결정 전
                                WHEN a.r4 < 0.10 * (1 - f.age / 45.0) THEN CASE WHEN a.claim_type <> '06' AND a.r1 < 0.20 THEN '03' ELSE '02' END                                              -- 서류 보완·조사로 지연된 건
                                WHEN f.investigated THEN CASE WHEN a.r3 < 0.60 THEN '05' WHEN a.r3 < 0.88 THEN '06' ELSE '07' END                                                            -- 조사 결과에 따라 지급/부지급/일부지급
                                WHEN a.claim_type NOT IN ('01','06') AND a.r4 >= 0.80 THEN CASE WHEN a.r4 < 0.86 THEN '07' WHEN a.r4 < 0.94 THEN '06' ELSE '08' END
                                WHEN f.age < f.decide_days + 1 + floor(a.r1 * 2) THEN '04'                                                                                                     -- 결정 후 지급 대기
                                ELSE '05' END AS claim_status) s
WHERE d.receipt_date <= gen.as_of();   -- 사고는 났지만 아직 청구 전인 건(IBNR)은 만들지 않는다
CREATE INDEX ON gen.claim_stage (claim_id);
CREATE INDEX ON gen.claim_stage (policy_id);
ANALYZE gen.claim_stage;
SELECT count(*) AS n_claim FROM gen.claim_stage \gset
\echo '   청구 수' :n_claim

INSERT INTO claim.claim (claim_id, claim_no, policy_id, insured_customer_id, claimant_customer_id, claim_type, accident_date, accident_type, diagnosis_code, hospital_name,
        receipt_date, receipt_channel, claimed_amount, approved_amount, paid_amount, claim_status, decision_date, adjuster_user_id, fraud_suspicion_yn, accident_detail, payout_bank_code, payout_account_no_masked,
        created_at, updated_at)
SELECT cs.claim_id, 'CL' || to_char(cs.receipt_date, 'YYYYMM') || lpad(cs.claim_id::text, 9, '0'), cs.policy_id, cs.insured_customer_id,
       CASE WHEN cs.claim_type = '01' THEN COALESCE(bf.customer_id, cs.policyholder_customer_id) ELSE cs.policyholder_customer_id END,
       cs.claim_type, cs.accident_date, cs.accident_type,
       CASE WHEN cs.claim_type <> '06' THEN dp.code END, CASE WHEN cs.claim_type <> '06' THEN hp.name END, cs.receipt_date,   -- 만기보험금은 진단·병원이 없다
       CASE WHEN po.channel_type = '05' THEN CASE WHEN cs.r1 < 0.50 THEN '01' WHEN cs.r1 < 0.88 THEN '06' WHEN cs.r1 < 0.97 THEN '02' ELSE '04' END   -- 온라인 계약: 앱 50%, 홈페이지 38%
            WHEN cs.r1 < 0.38 THEN '01' WHEN cs.r1 < 0.48 THEN '06' WHEN cs.r1 < 0.62 THEN '02' WHEN cs.r1 < 0.67 THEN '03' WHEN cs.r1 < 0.77 THEN '04' ELSE '05' END,
       cs.claimed_amount,
       CASE cs.claim_status WHEN '05' THEN cs.claimed_amount WHEN '04' THEN cs.claimed_amount WHEN '07' THEN round(cs.claimed_amount * (0.3 + cs.r2 * 0.5)::numeric, -3) WHEN '06' THEN 0 WHEN '08' THEN 0 END,
       CASE cs.claim_status WHEN '05' THEN cs.claimed_amount WHEN '07' THEN round(cs.claimed_amount * (0.3 + cs.r2 * 0.5)::numeric, -3) WHEN '06' THEN 0 WHEN '08' THEN 0 END,
       cs.claim_status,
       cs.decision_date,
       CASE WHEN cs.claim_type = '09' AND cs.claimed_amount < 300000 AND cs.r2 < 0.6 THEN NULL ELSE up.user_id END,
       CASE WHEN cs.investigated AND (cs.claim_status = '03' OR cs.r3 >= 0.75) THEN 'Y' ELSE 'N' END,
       CASE cs.claim_type WHEN '06' THEN '보험기간 만료에 따른 만기보험금 청구'
            WHEN '01' THEN CASE cs.accident_type WHEN '01' THEN '질병으로 치료받던 중 사망' WHEN '02' THEN '재해로 사망' ELSE '교통사고로 사망' END
            WHEN '09' THEN CASE WHEN cs.r2 < 0.6 THEN '통원 진료와 약 처방' ELSE '입원 치료' END
            ELSE CASE cs.accident_type WHEN '01' THEN (ARRAY['정기 검진에서 이상 소견이 나와 정밀검사 후 진단','증상이 계속돼 병원에서 검사 후 진단','응급실로 옮겨져 진단'])[1 + floor(cs.r1 * 3)::int]
                                       WHEN '02' THEN (ARRAY['집에서 미끄러져 넘어짐','운동 중 다침','계단에서 발을 헛디딤'])[1 + floor(cs.r1 * 3)::int] ELSE '운전 중 다른 차량과 충돌' END END,
       bk.bank_code, gen.acct_masked(),
       cs.receipt_date::timestamp + interval '10 hours', LEAST(gen.as_of(), COALESCE(cs.decision_date + 2, cs.receipt_date + 1))::timestamp + interval '18 hours'
FROM gen.claim_stage cs
JOIN policy.policy po ON po.policy_id = cs.policy_id
JOIN gen.bank_pool bk ON bk.idx = 1 + (cs.claim_id % 19)
JOIN customer.customer ins ON ins.customer_id = cs.insured_customer_id
JOIN product.coverage cv ON cv.coverage_id = cs.coverage_id
LEFT JOIN gen.coverage_dx cd ON cd.coverage_code = cv.coverage_code
LEFT JOIN gen.dx_pool dp ON dp.gender = COALESCE(ins.gender, 'M') AND dp.idx = 1 + floor(cs.r2 * dp.cnt)::int
     AND dp.dx = CASE WHEN cs.claim_type = '01' THEN CASE WHEN cs.accident_type = '01' THEN 'DEATH' ELSE 'DEATH_ACC' END
                      WHEN cd.dx IS NOT NULL THEN cd.dx WHEN cs.accident_type IN ('02','03') THEN 'INJURY' WHEN cs.claim_type = '03' THEN 'SURGERY' ELSE 'HOSPITAL' END
JOIN gen.hosp_pool hp ON hp.idx = 1 + floor(cs.r3 * :n_hosp)::int
LEFT JOIN gen.user_pool up ON up.role_code = 'CLAIM_ADJUSTER' AND up.idx = 1 + (cs.claim_id % :n_adj)
LEFT JOIN LATERAL (SELECT pp.customer_id FROM policy.policy_party pp WHERE pp.policy_id = cs.policy_id AND pp.party_role = '04' LIMIT 1) bf ON cs.claim_type = '01';
SELECT setval(pg_get_serial_sequence('claim.claim', 'claim_id'), GREATEST(1, :n_claim));

\echo '   청구담보/서류/심사/조사/지급'
INSERT INTO claim.claim_coverage (claim_id, policy_coverage_id, coverage_id, medical_expense, claimed_amount, assessed_amount, approved_amount, assessment_result, rejection_reason_code)
SELECT cs.claim_id, COALESCE(cs.policy_coverage_id, pcm.policy_coverage_id), cs.coverage_id,
       CASE WHEN cv.benefit_basis = '02' THEN GREATEST(round(cs.claimed_amount / (1 - cv.self_pay_rate / 100), -1), cs.claimed_amount + cv.self_pay_min) END, cs.claimed_amount,
       CASE WHEN c.claim_status IN ('01','02','03') THEN NULL ELSE c.approved_amount END,
       CASE WHEN c.claim_status IN ('01','02','03') THEN NULL ELSE c.approved_amount END,
       CASE c.claim_status WHEN '05' THEN '01' WHEN '04' THEN '01' WHEN '07' THEN '02' WHEN '06' THEN CASE WHEN cs.r3 < 0.5 THEN '03' ELSE '04' END WHEN '08' THEN NULL ELSE NULL END,
       CASE WHEN c.claim_status = '06' THEN CASE WHEN cs.investigated THEN CASE WHEN cs.r3 < 0.75 THEN '02' ELSE '05' END ELSE (ARRAY['01','02','03','04','05'])[1 + floor(cs.r3 * 5)::int] END WHEN c.claim_status = '07' THEN '03' END
FROM gen.claim_stage cs
JOIN claim.claim c ON c.claim_id = cs.claim_id
JOIN product.coverage cv ON cv.coverage_id = cs.coverage_id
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

-- 복수 담보 청구는 청구 건의 금액을 담보 합계에 맞춘다
UPDATE claim.claim c
   SET claimed_amount = s.claimed,
       approved_amount = CASE WHEN c.approved_amount IS NOT NULL THEN s.approved END,
       paid_amount = CASE WHEN c.paid_amount IS NOT NULL THEN s.approved END
  FROM (SELECT claim_id, sum(claimed_amount) AS claimed, sum(approved_amount) AS approved FROM claim.claim_coverage GROUP BY claim_id HAVING count(*) > 1) s
 WHERE s.claim_id = c.claim_id;
ANALYZE claim.claim; ANALYZE claim.claim_coverage;   -- 이후 INSERT 의 실행 계획(=난수·ID 배정 순서)을 고정해 재현성을 지킨다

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
       CASE WHEN cs.investigated THEN '04' ELSE CASE c.claim_status WHEN '05' THEN '01' WHEN '04' THEN '01' WHEN '07' THEN '02' WHEN '06' THEN '03' ELSE '05' END END,   -- 조사 건의 1차 결과는 '추가조사'
       CASE WHEN NOT cs.investigated THEN c.approved_amount END, 'N',
       LEAST(gen.as_of(), c.decision_date, c.receipt_date + CASE WHEN cs.investigated THEN 1 ELSE 1 + floor(cs.r3 * 5)::int END)::timestamp + interval '14 hours',
       CASE CASE WHEN cs.investigated THEN '03' ELSE c.claim_status END WHEN '05' THEN '서류 확인 완료, 약관상 지급사유 해당' WHEN '04' THEN '서류 확인 완료, 약관상 지급사유 해당' WHEN '07' THEN '일부 담보 보장범위 외 → 일부지급' WHEN '06' THEN '면책기간 내 진단 또는 고지의무 위반으로 부지급' WHEN '03' THEN '사고경위 확인 필요, 조사 의뢰' WHEN '02' THEN '추가 서류(진료기록) 요청' END
FROM claim.claim c JOIN gen.claim_stage cs ON cs.claim_id = c.claim_id
WHERE c.claim_status <> '01'
ORDER BY c.claim_id;
INSERT INTO claim.claim_assessment (claim_id, assessment_seq, assessment_type, assessor_user_id, assessment_result, approved_amount, medical_advice_yn, assessed_at, comments)
SELECT c.claim_id, 2, CASE WHEN cs.investigated THEN '02' WHEN cs.r2 < 0.7 THEN '03' ELSE '04' END, up.user_id,
       CASE c.claim_status WHEN '05' THEN '01' WHEN '07' THEN '02' WHEN '06' THEN '03' ELSE '05' END, c.approved_amount, CASE WHEN NOT cs.investigated AND cs.r2 < 0.7 THEN 'Y' ELSE 'N' END,
       c.decision_date::timestamp + interval '16 hours',
       CASE WHEN cs.investigated THEN CASE c.claim_status WHEN '05' THEN '조사 결과 이상 없음, 약관상 지급사유 해당' WHEN '06' THEN '조사 결과를 반영하여 부지급 결정' ELSE '조사 결과를 반영하여 일부지급 결정' END WHEN cs.r2 < 0.7 THEN '의료자문 결과: 진단 확정 소견과 부합' ELSE '손해사정 보고서 검토 완료' END
FROM claim.claim c JOIN gen.claim_stage cs ON cs.claim_id = c.claim_id
JOIN gen.user_pool up ON up.role_code = 'CLAIM_ADJUSTER' AND up.idx = 1 + ((c.claim_id * 7) % :n_adj)
WHERE c.claim_status IN ('05','06','07') AND (cs.investigated OR ((c.claim_type IN ('01','02','05') OR c.claimed_amount > 20000000) AND cs.r1 < 0.30))
ORDER BY c.claim_id;

INSERT INTO claim.claim_investigation (claim_id, investigator_user_id, investigation_type, start_date, end_date, result_code, result_summary)
SELECT c.claim_id, up.user_id,
       CASE WHEN cs.r2 < 0.35 THEN '01' WHEN cs.r2 < 0.70 THEN '02' WHEN cs.r2 < 0.90 THEN '03' ELSE '04' END,
       LEAST(gen.as_of(), c.receipt_date + 2),
       CASE WHEN c.claim_status = '03' THEN NULL ELSE c.decision_date - 2 END,
       CASE WHEN c.claim_status = '03' THEN '05' WHEN cs.r3 < 0.60 THEN '01' WHEN cs.r3 < 0.75 THEN '02' WHEN cs.r3 < 0.88 THEN '03' ELSE '04' END,
       CASE WHEN c.claim_status = '03' THEN '병원 진료기록 및 사고 경위 확인 진행 중'
            WHEN cs.r3 < 0.60 THEN '진료기록·사고경위 확인 결과 특이사항 없음'
            WHEN cs.r3 < 0.75 THEN '청약 전 동일 부위 치료 이력 확인(고지의무 위반 소지)'
            WHEN cs.r3 < 0.88 THEN '다수 보험사 중복 가입 및 단기간 반복 청구 정황, SIU 이관'
            ELSE '사고 일시·장소가 청구서 기재와 상이함' END
FROM claim.claim c JOIN gen.claim_stage cs ON cs.claim_id = c.claim_id
JOIN gen.user_pool up ON up.role_code = 'INVESTIGATOR' AND up.idx = 1 + (c.claim_id % :n_inv)
WHERE cs.investigated
ORDER BY c.claim_id;

INSERT INTO claim.claim_payment (claim_id, policy_id, paid_at, payment_seq, payment_type, amount, withholding_tax, net_amount, payee_customer_id, bank_code, account_no_masked, payment_status)
-- 단일 지급 (92%) / 가지급+잔여 (8%)
SELECT c.claim_id, c.policy_id, LEAST(gen.as_of(), c.decision_date + 1 + floor(cs.r1 * 2)::int)::timestamp + interval '17 hours', 1,
       CASE WHEN cs.r2 < 0.08 THEN '02' ELSE '01' END,
       CASE WHEN cs.r2 < 0.08 THEN round(c.paid_amount * 0.3, -3) ELSE c.paid_amount END, 0,
       CASE WHEN cs.r2 < 0.08 THEN round(c.paid_amount * 0.3, -3) ELSE c.paid_amount END,
       c.claimant_customer_id, c.payout_bank_code, c.payout_account_no_masked,
       CASE WHEN cs.r3 < 0.993 THEN '01' WHEN cs.r3 < 0.998 THEN '02' ELSE '03' END
FROM claim.claim c JOIN gen.claim_stage cs ON cs.claim_id = c.claim_id
WHERE c.claim_status IN ('05','07') AND c.paid_amount > 0
UNION ALL
SELECT c.claim_id, c.policy_id, LEAST(gen.as_of(), c.decision_date + 6 + floor(cs.r1 * 5)::int)::timestamp + interval '17 hours', 2, '01',
       c.paid_amount - round(c.paid_amount * 0.3, -3), 0, c.paid_amount - round(c.paid_amount * 0.3, -3), c.claimant_customer_id, c.payout_bank_code, c.payout_account_no_masked, '01'
FROM claim.claim c JOIN gen.claim_stage cs ON cs.claim_id = c.claim_id
WHERE c.claim_status IN ('05','07') AND c.paid_amount > 0 AND cs.r2 < 0.08
UNION ALL
-- 지연이자 2%
SELECT c.claim_id, c.policy_id, LEAST(gen.as_of(), c.decision_date + 12)::timestamp + interval '17 hours', 3, '03', round(c.paid_amount * 0.012, -2), 0, round(c.paid_amount * 0.012, -2),
       c.claimant_customer_id, c.payout_bank_code, c.payout_account_no_masked, '01'
FROM claim.claim c JOIN gen.claim_stage cs ON cs.claim_id = c.claim_id
WHERE c.claim_status IN ('05','07') AND c.paid_amount > 0 AND cs.r4 BETWEEN 0.50 AND 0.52;

-- ============================================================================
-- 6. 수수료 원장 (정산월 2024-01 이후: 2022년 이후 계약의 1~24개월분)
--    commission_rate.rate 는 월환산보험료 대비 연간 지급률(%)이므로 12개월로 나눠 지급한다(일시납은 1회 지급).
--    초년도 합계는 전속 700%, GA 805% 로 감독규정 한도(1,200%) 안에 있다.
-- ============================================================================
\echo '6. 수수료 원장 생성'
CREATE TABLE gen.comm_base AS
SELECT p.policy_id, p.agent_id, p.org_id, p.product_id, p.channel_type, p.contract_date, p.payment_frequency, p.policy_status, p.annualized_premium / 12 AS month_premium, e.end_date,
       LEAST(CASE WHEN p.payment_frequency = '05' THEN 1 ELSE 24 END, gen.inst_count(p.contract_date, LEAST(COALESCE(e.end_date, gen.as_of()), gen.as_of()), 1)) AS months_paid
FROM policy.policy p
CROSS JOIN LATERAL (SELECT COALESCE(CASE WHEN p.reinstatement_count = 0 THEN p.lapse_date END, p.termination_date) AS end_date) e
WHERE p.contract_date >= DATE '2022-01-01' AND p.policy_status <> '07';   -- 청약철회 계약은 수수료가 발생하지 않는다
ANALYZE gen.comm_base;

INSERT INTO commission.commission_ledger (agent_id, org_id, policy_id, settlement_month, commission_type, base_premium, rate, commission_amount, clawback_amount, tax_amount, net_amount, payment_status, paid_at)
SELECT u.agent_id, u.org_id, u.policy_id, u.sm, u.ctype, round(u.month_premium), u.mrate, u.amt, u.clawback, round(u.amt * 0.033, -1), u.amt - round(u.amt * 0.033, -1) - u.clawback,
       CASE WHEN u.sm >= date_trunc('month', gen.as_of())::date THEN '02' ELSE '03' END,
       CASE WHEN u.sm < date_trunc('month', gen.as_of())::date THEN (u.sm + 24)::timestamp + interval '10 hours' END
FROM (
    -- 초년도(1~12개월) / 계속(13~24개월) 수수료
    SELECT b.agent_id, b.org_id, b.policy_id, m.sm, cr.commission_type AS ctype, b.month_premium, r.mrate, round(b.month_premium * r.mrate / 100, -1) AS amt, 0::numeric AS clawback
    FROM gen.comm_base b
    CROSS JOIN LATERAL generate_series(1, b.months_paid) AS n(no)
    CROSS JOIN LATERAL (SELECT (date_trunc('month', b.contract_date) + make_interval(months => n.no))::date AS sm) m
    JOIN commission.commission_rate cr ON cr.product_id = b.product_id AND cr.channel_type = b.channel_type
         AND cr.commission_type = CASE WHEN n.no <= 12 THEN '01' ELSE '02' END AND cr.policy_year = CASE WHEN n.no <= 12 THEN 1 ELSE 2 END
    CROSS JOIN LATERAL (SELECT round(cr.rate / CASE WHEN b.payment_frequency = '05' THEN 1 ELSE 12 END, 4) AS mrate) r
    UNION ALL
    -- 13회차 유지율 보너스
    SELECT b.agent_id, b.org_id, b.policy_id, (date_trunc('month', b.contract_date) + interval '13 months')::date, '03', b.month_premium, cr.rate, round(b.month_premium * cr.rate / 100, -1), 0
    FROM gen.comm_base b
    JOIN commission.commission_rate cr ON cr.product_id = b.product_id AND cr.channel_type = b.channel_type AND cr.commission_type = '03' AND cr.policy_year = 2
    WHERE b.payment_frequency <> '05' AND COALESCE(b.end_date, gen.as_of()) > (b.contract_date + interval '13 months')::date
    UNION ALL
    -- 환수: 13개월 안에 실효·해지된 계약은 지급한 초년도 수수료 중 미경과분
    SELECT b.agent_id, b.org_id, b.policy_id, (date_trunc('month', b.end_date) + interval '1 month')::date, '04', b.month_premium, r.mrate, 0,
           round(b.month_premium * r.mrate / 100 * LEAST(12, b.months_paid) * GREATEST(1, 13 - b.months_paid) / 13.0, -1)
    FROM gen.comm_base b
    JOIN commission.commission_rate cr ON cr.product_id = b.product_id AND cr.channel_type = b.channel_type AND cr.commission_type = '01' AND cr.policy_year = 1
    CROSS JOIN LATERAL (SELECT round(cr.rate / 12, 4) AS mrate) r
    WHERE b.policy_status IN ('03','04') AND b.payment_frequency <> '05' AND b.end_date < (b.contract_date + interval '13 months')::date
) u
WHERE u.sm BETWEEN DATE '2024-01-01' AND date_trunc('month', gen.as_of())::date
ORDER BY u.sm, u.policy_id, u.ctype;

-- ============================================================================
-- 7. 재보험 출재 / 정산
--    가입금액이 넘긴 보유한도 중 가장 높은 특약에 출재한다: 사망 3억 초과 QS → 5억 초과 Surplus → 10억 초과 임의재보험
-- ============================================================================
\echo '7. 재보험 생성'
INSERT INTO reinsurance.cession (policy_coverage_id, policy_id, treaty_id, cession_date, ceded_sum_assured, cession_rate, cession_status)
SELECT DISTINCT ON (pc.policy_coverage_id) pc.policy_coverage_id, pc.policy_id, t.treaty_id, LEAST(gen.as_of(), p.contract_date + 1 + (pc.policy_coverage_id % 20)::int),
       CASE t.treaty_type WHEN '02' THEN LEAST(t.treaty_limit, pc.sum_assured - t.retention_amount) WHEN '04' THEN pc.sum_assured - t.retention_amount ELSE round(pc.sum_assured * t.cession_rate) END,
       round((CASE t.treaty_type WHEN '02' THEN LEAST(t.treaty_limit, pc.sum_assured - t.retention_amount) WHEN '04' THEN pc.sum_assured - t.retention_amount ELSE round(pc.sum_assured * t.cession_rate) END / pc.sum_assured)::numeric, 4),
       CASE WHEN p.policy_status IN ('03','04','05','06') THEN '02' ELSE '01' END
FROM policy.policy_coverage pc
JOIN policy.policy p ON p.policy_id = pc.policy_id
JOIN product.coverage c ON c.coverage_id = pc.coverage_id
JOIN reinsurance.treaty t ON t.covered_benefit_type = c.benefit_type AND t.treaty_type <> '03'
     AND p.contract_date >= t.effective_from AND p.contract_date <= COALESCE(t.effective_to, DATE '9999-12-31')
     AND pc.sum_assured > t.retention_amount
     AND (t.treaty_code <> 'TR-GROUP-QS' OR p.channel_type = '06') AND (t.treaty_code = 'TR-GROUP-QS' OR p.channel_type <> '06')
WHERE p.policy_status <> '07' AND (c.benefit_type IN ('01','02','05','10') OR (c.benefit_type = '08' AND c.coverage_type = '01'))
ORDER BY pc.policy_coverage_id, t.retention_amount DESC;

ANALYZE reinsurance.cession; ANALYZE claim.claim; ANALYZE claim.claim_coverage; ANALYZE claim.claim_payment;
INSERT INTO reinsurance.cession_premium (cession_id, treaty_id, policy_id, settlement_month, ceded_premium, ri_commission, recovered_claim, settlement_status)
WITH prem AS (   -- 출재 유효기간의 분기별 출재보험료
    SELECT ce.cession_id, q::date AS qm,
           round(pc.premium * CASE p.payment_frequency WHEN '01' THEN 3 WHEN '02' THEN 1 WHEN '03' THEN 0.5 WHEN '04' THEN 0.25 ELSE 0.025 END * ce.cession_rate, -1) AS ceded_premium
    FROM reinsurance.cession ce
    JOIN policy.policy_coverage pc ON pc.policy_coverage_id = ce.policy_coverage_id
    JOIN policy.policy p ON p.policy_id = ce.policy_id
    CROSS JOIN LATERAL generate_series(date_trunc('quarter', GREATEST(ce.cession_date, DATE '2024-01-01'))::timestamp,
                                       LEAST(gen.as_of(), COALESCE(CASE WHEN p.reinstatement_count = 0 THEN p.lapse_date END, p.termination_date, gen.as_of()))::timestamp, interval '3 months') q
),
recov AS (   -- 출재 담보에 실제로 지급된 보험금 × 출재율(지급 분기)
    SELECT ce.cession_id, date_trunc('quarter', cp.paid_at)::date AS qm, round(sum(cc.approved_amount * ce.cession_rate)) AS recovered_claim
    FROM reinsurance.cession ce
    JOIN claim.claim_coverage cc ON cc.policy_coverage_id = ce.policy_coverage_id AND cc.approved_amount > 0
    JOIN claim.claim_payment cp ON cp.claim_id = cc.claim_id AND cp.payment_seq = 1 AND cp.payment_status = '01' AND cp.paid_at >= TIMESTAMPTZ '2024-01-01'
    GROUP BY 1, 2
)
SELECT ce.cession_id, ce.treaty_id, ce.policy_id, s.qm, s.ceded_premium, round(s.ceded_premium * 0.25, -1), s.recovered_claim,
       CASE WHEN s.qm >= date_trunc('quarter', gen.as_of())::date THEN '01' ELSE '03' END
FROM (SELECT cession_id, qm, sum(ceded_premium) AS ceded_premium, sum(recovered_claim) AS recovered_claim
        FROM (SELECT cession_id, qm, ceded_premium, 0 AS recovered_claim FROM prem UNION ALL SELECT cession_id, qm, 0, recovered_claim FROM recov) u
       GROUP BY cession_id, qm) s
JOIN reinsurance.cession ce ON ce.cession_id = s.cession_id;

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
       WHERE pp.payment_status IN ('01','03','06') AND pp.paid_at >= TIMESTAMPTZ '2024-01-01'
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
-- (c) 모집인·월별 수수료 지급 전표(지급일 25일): 비용은 세전(수수료 - 환수), 원천세는 예수금, 실지급액은 보통예금. 환수가 더 큰 달은 차·대변을 바꿔 기록한다
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT (cl.settlement_month + 24)::date, 'JM' || to_char(cl.settlement_month, 'YYYYMM') || lpad(cl.agent_id::text, 7, '0'), l.line_no, l.account_code,
       GREATEST(l.signed_amt, 0), GREATEST(-l.signed_amt, 0),
       'COMMISSION', 'AGENT_MONTHLY', cl.agent_id, NULL, cl.org_id, to_char(cl.settlement_month, 'YYYY-MM') || ' 모집수수료', 'Y', (cl.settlement_month + 24)::timestamp + interval '20 hours'
FROM (SELECT agent_id, org_id, settlement_month, sum(commission_amount - clawback_amount) AS gross, sum(tax_amount) AS tax, sum(net_amount) AS net FROM commission.commission_ledger WHERE payment_status = '03' GROUP BY 1, 2, 3) cl
CROSS JOIN LATERAL (VALUES (1, '5210', cl.gross), (2, '2500', -cl.tax), (3, '1110', -cl.net)) l(line_no, account_code, signed_amt)
WHERE l.signed_amt <> 0;
-- (c-2) 수수료 원천세 납부 전표: 다음 달 10일
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT d.pay_date, 'JW' || to_char(t.settlement_month, 'YYYYMM') || '0000001', l.line_no, l.account_code, l.dr, l.cr,
       'COMMISSION', 'TAX_REMITTANCE', NULL, NULL, 1, to_char(t.settlement_month, 'YYYY-MM') || ' 모집수수료 원천세 납부', 'Y', d.pay_date::timestamp + interval '15 hours'
FROM (SELECT settlement_month, sum(tax_amount) AS tax FROM commission.commission_ledger WHERE payment_status = '03' GROUP BY 1) t
CROSS JOIN LATERAL (SELECT (t.settlement_month + interval '1 month' + interval '9 days')::date AS pay_date) d
CROSS JOIN LATERAL (VALUES (1, '2500', t.tax, 0), (2, '1110', 0, t.tax)) l(line_no, account_code, dr, cr)
WHERE d.pay_date <= gen.as_of() AND t.tax > 0;
-- (d) 해약환급금 지급 전표 (청약철회 환급은 비용이 아니라 수납 시 쌓은 부채의 반환)
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT s.paid_at::date, 'JS' || to_char(s.paid_at, 'YYYYMMDD') || lpad(s.surrender_id::text, 10, '0'), l.line_no,
       CASE l.line_no WHEN 1 THEN CASE s.surrender_type WHEN '03' THEN '2100' ELSE '5510' END ELSE '1110' END,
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
-- (f) 월말 보험수익 인식 전표(상품별): 보험료는 수납 시 부채(2100)로 쌓고, 그 달 제공분을 수익으로 대체한다
--     예상 보험금·환급금·사업비(4110) + CSM 상각(4120) + RA 해제(4130). 손실부담 상품군은 손실요소(5120)를 추가 적립
--     비율은 상품군별 수납보험료 대비 가정치이며, 실제 보험금과의 차이가 상품군별 손익 차이로 나타난다
CREATE TABLE gen.revenue_assumption (product_category text PRIMARY KEY, expected_rate numeric, csm_rate numeric, ra_rate numeric, loss_rate numeric);
INSERT INTO gen.revenue_assumption VALUES
 ('01', 0.300, 0.060, 0.010, 0), ('02', 0.550, 0.080, 0.015, 0), ('03', 0.540, 0.070, 0.015, 0), ('04', 0.570, 0.070, 0.015, 0),
 ('05', 0.365, 0.015, 0.003, 0), ('06', 0.560, 0.010, 0.003, 0), ('07', 0.490, 0.030, 0.005, 0), ('08', 0.530, 0.070, 0.015, 0),
 ('09', 1.080, 0, 0.020, 0.040), ('10', 0.540, 0.070, 0.015, 0), ('11', 1.050, 0, 0.020, 0.020);
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT (pm.m + interval '1 month' - interval '1 day')::date, 'JA' || to_char(pm.m, 'YYYYMM') || lpad(p.product_id::text, 4, '0'), l.line_no, l.account_code, l.dr, l.cr,
       'ACTUARIAL', CASE WHEN l.line_no <= 4 THEN 'REVENUE_RECOG' ELSE 'LOSS_COMPONENT' END, p.product_id, NULL, 1,
       to_char(pm.m, 'YYYY-MM') || ' ' || p.product_code || CASE WHEN l.line_no <= 4 THEN ' 보험수익 인식' ELSE ' 손실요소 적립' END, 'Y', (pm.m + interval '1 month')::timestamp + interval '3 hours'
FROM (SELECT date_trunc('month', pp.paid_at)::date AS m, po.product_id, sum(pp.paid_amount) AS amt
        FROM billing.premium_payment pp JOIN policy.policy po ON po.policy_id = pp.policy_id
       WHERE pp.payment_status IN ('01','03') AND pp.paid_at >= TIMESTAMPTZ '2024-01-01' AND pp.paid_at < date_trunc('month', gen.as_of())
       GROUP BY 1, 2) pm
JOIN product.product p ON p.product_id = pm.product_id
JOIN gen.revenue_assumption ra ON ra.product_category = p.product_category
CROSS JOIN LATERAL (SELECT round(pm.amt * ra.expected_rate) AS expected, round(pm.amt * ra.csm_rate) AS csm, round(pm.amt * ra.ra_rate) AS risk, round(pm.amt * ra.loss_rate) AS loss) v
CROSS JOIN LATERAL (VALUES (1, '2100', v.expected + v.csm + v.risk, 0), (2, '4110', 0, v.expected), (3, '4120', 0, v.csm), (4, '4130', 0, v.risk),
                           (5, '5120', v.loss, 0), (6, '2110', 0, v.loss)) l(line_no, account_code, dr, cr)
WHERE l.dr + l.cr > 0;
-- (g) 재보험 분기 전표(특약별): 분기말에 출재보험료(미지급)와 출재수수료·재보험금 회수(미수)를 인식한다
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT (s.settlement_month + interval '3 months' - interval '1 day')::date, 'JR' || to_char(s.settlement_month, 'YYYYMM') || lpad(s.treaty_id::text, 4, '0'), l.line_no, l.account_code, l.dr, l.cr,
       'REINSURANCE', 'TREATY_QUARTER', s.treaty_id, NULL, 1, to_char(s.settlement_month, 'YYYY"년" Q"분기"') || ' ' || t.treaty_code || ' 정산', 'Y', (s.settlement_month + interval '3 months')::timestamp + interval '2 hours'
FROM (SELECT treaty_id, settlement_month, sum(ceded_premium) AS ceded, sum(ri_commission) AS ri_comm, sum(recovered_claim) AS recovered
        FROM reinsurance.cession_premium WHERE settlement_status = '03' GROUP BY 1, 2) s
JOIN reinsurance.treaty t ON t.treaty_id = s.treaty_id
CROSS JOIN LATERAL (VALUES (1, '5310', s.ceded, 0), (2, '2330', 0, s.ceded), (3, '1410', s.ri_comm + s.recovered, 0), (4, '4310', 0, s.ri_comm), (5, '4300', 0, s.recovered)) l(line_no, account_code, dr, cr)
WHERE l.dr + l.cr > 0;
-- (g-2) 재보험 정산 전표: 다음 달 말에 미지급재보험료와 재보험미수금을 상계하고 차액을 주고받는다
INSERT INTO accounting.journal_entry (entry_date, journal_no, line_no, account_code, debit_amount, credit_amount, source_system, source_ref_type, source_ref_id, policy_id, cost_center_org_id, description, posted_yn, posted_at)
SELECT d.pay_date, 'JT' || to_char(s.settlement_month, 'YYYYMM') || lpad(s.treaty_id::text, 4, '0'), l.line_no, l.account_code, GREATEST(l.signed_amt, 0), GREATEST(-l.signed_amt, 0),
       'REINSURANCE', 'TREATY_PAYMENT', s.treaty_id, NULL, 1, to_char(s.settlement_month, 'YYYY"년" Q"분기"') || ' ' || t.treaty_code || ' 정산대금', 'Y', d.pay_date::timestamp + interval '15 hours'
FROM (SELECT treaty_id, settlement_month, sum(ceded_premium) AS ceded, sum(ri_commission + recovered_claim) AS receivable
        FROM reinsurance.cession_premium WHERE settlement_status = '03' GROUP BY 1, 2) s
JOIN reinsurance.treaty t ON t.treaty_id = s.treaty_id
CROSS JOIN LATERAL (SELECT (s.settlement_month + interval '4 months' - interval '1 day')::date AS pay_date) d
CROSS JOIN LATERAL (VALUES (1, '2330', s.ceded), (2, '1410', -s.receivable), (3, '1110', s.receivable - s.ceded)) l(line_no, account_code, signed_amt)
WHERE d.pay_date <= gen.as_of() AND l.signed_amt <> 0;
\echo '   책임준비금 월말 스냅샷 (' :reserve_months '개월)'
INSERT INTO accounting.reserve_snapshot (snapshot_date, policy_id, product_id, ifrs17_group_id, policy_year, premium_reserve, unearned_premium_reserve, claim_reserve, surrender_value, best_estimate_liability, risk_adjustment, contractual_service_margin)
SELECT sd.snap, p.policy_id, p.product_id, p.ifrs17_group_id, py.policy_year,
       round(acc.acc_premium * COALESCE(rf.reserve_rate, 0.6)),
       CASE WHEN p.payment_frequency = '04' THEN round(p.premium_amount * (12 - (extract(month FROM age(sd.snap, p.effective_date))::int % 12)) / 12.0) ELSE 0 END,
       CASE WHEN (p.policy_id + extract(month FROM sd.snap)::int) % 40 = 0 THEN round(p.main_sum_assured * 0.05, -4) ELSE 0 END,
       round(acc.acc_premium * COALESCE(rf.surrender_rate, 0.5)),
       round(acc.acc_premium * COALESCE(rf.reserve_rate, 0.6) * (0.92 + ((p.policy_id * 13) % 100) / 1000.0)),
       round(acc.acc_premium * COALESCE(rf.reserve_rate, 0.6) * 0.04),
       CASE WHEN g.measurement_model = 'PAA' OR g.profitability_bucket = '02' THEN 0   -- PAA 와 손실부담 계약그룹에는 CSM 이 없다
            ELSE GREATEST(0, round(acc.acc_premium * 0.08 * GREATEST(0, 1 - py.policy_year / GREATEST(p.payment_term, 1)::numeric))) END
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
LEFT JOIN product.reserve_factor rf ON rf.product_version_id = p.product_version_id AND rf.insurance_term = p.insurance_term AND rf.payment_term = p.payment_term AND rf.policy_year = py.policy_year
LEFT JOIN accounting.ifrs17_contract_group g ON g.group_id = p.ifrs17_group_id;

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
SELECT 'CP' || to_char(x.recv, 'YYYYMMDD') || lpad(row_number() OVER (ORDER BY x.recv, x.policy_id, x.r0)::text, 7, '0'),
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
    FROM claim.claim c WHERE c.claim_status IN ('06','07') AND c.decision_date < gen.as_of()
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
-- 11. 디지털채널 (청약관계자 / 회원 / 로그인 / 본인인증 / 설계 / 청약진행 / 전자서명 / 결제 / 문의 / 알림 / 증명서)
--     업무 데이터를 모두 만든 뒤 덧붙이므로, 이 단계를 바꿔도 앞 단계의 난수는 달라지지 않는다.
-- ============================================================================
\echo '11. 디지털채널 생성'
-- 청약관계자: 계약이 된 청약은 계약관계자와 같고, 나머지는 보장성 = 법정상속인, 저축성 = 계약자 본인으로 둔다
INSERT INTO underwriting.application_party (application_id, party_role, customer_id, party_name, relation_to_insured, beneficiary_share_rate, created_at)
SELECT s.application_id, pp.party_role, CASE WHEN pp.relation_to_insured <> '06' THEN pp.customer_id END,
       CASE WHEN pp.relation_to_insured = '06' THEN '법정상속인' ELSE left(c.customer_name, 50) END, pp.relation_to_insured, pp.beneficiary_share_rate, s.application_date::timestamp + interval '9 hours'
FROM policy.policy_party pp
JOIN policy.policy p ON p.policy_id = pp.policy_id
JOIN gen.app_stage s ON s.application_id = p.application_id
JOIN customer.customer c ON c.customer_id = pp.customer_id
WHERE pp.party_role IN ('04','05','06')
UNION ALL
SELECT s.application_id, CASE WHEN s.product_type = '02' THEN '05' ELSE '04' END, CASE WHEN s.product_type = '02' THEN s.policyholder_customer_id END,
       CASE WHEN s.product_type = '02' THEN left(c.customer_name, 50) ELSE '법정상속인' END,
       CASE WHEN s.product_type <> '02' THEN '06' WHEN s.policyholder_customer_id = s.insured_customer_id THEN '01' WHEN s.insured_kind = 'C' THEN '04' ELSE '02' END, 100, s.application_date::timestamp + interval '9 hours'
FROM gen.app_stage s JOIN customer.customer c ON c.customer_id = s.policyholder_customer_id
WHERE s.application_status NOT IN ('03','04');

-- 온라인회원
INSERT INTO digital.online_account (account_id, customer_id, login_id, account_status, join_channel, joined_at, withdrawn_at)
SELECT m.account_id, m.customer_id, 'user' || m.customer_id,
       CASE WHEN m.customer_status IN ('03','04') THEN '04' WHEN m.customer_status = '02' THEN '03' ELSE '01' END, m.join_channel, m.joined_at,
       CASE WHEN m.customer_status = '03' THEN LEAST(gen.as_of(), m.closed_dt + 30)::timestamp + interval '10 hours'
            WHEN m.customer_status = '04' THEN LEAST(gen.as_of()::timestamptz, m.joined_at + make_interval(days => 30 + floor(m.r3 * 400)::int)) END
FROM gen.online_member m;
SELECT count(*) AS n_member FROM digital.online_account \gset
SELECT setval(pg_get_serial_sequence('digital.online_account', 'account_id'), GREATEST(1, :n_member));

-- 로그인이력: 회원마다 1~16회. 앱은 간편비밀번호·생체인증, 웹은 비밀번호·인증서
INSERT INTO digital.login_history (account_id, logged_in_at, login_method, access_channel, result_code, client_ip)
SELECT a.account_id, x.ts,
       CASE WHEN ch.channel = '03' THEN CASE WHEN x.r2 < 0.45 THEN '02' WHEN x.r2 < 0.85 THEN '03' ELSE '04' END ELSE CASE WHEN x.r2 < 0.6 THEN '01' ELSE '04' END END,
       ch.channel, CASE WHEN x.r3 < 0.955 THEN '00' WHEN x.r3 < 0.995 THEN '01' ELSE '02' END,
       (CASE WHEN x.r1 < 0.5 THEN '121.' ELSE '211.' END || (1 + floor(x.r1 * 253))::int || '.' || (1 + floor(x.r2 * 253))::int || '.' || (1 + floor(x.r3 * 253))::int)::inet
FROM (SELECT account_id, join_channel, GREATEST(joined_at::date, DATE '2024-01-01') AS lo, LEAST(COALESCE(withdrawn_at::date, gen.as_of()), gen.as_of()) AS hi, joined_at, 1 + floor(power(random(), 2) * 16)::int AS cnt FROM digital.online_account) a
CROSS JOIN LATERAL (SELECT a.account_id AS k, g, random() r1, random() r2, random() r3, random() r4,
                           gen.rdate(a.lo, a.hi)::timestamp + make_interval(hours => 7 + floor(random() * 17)::int, mins => floor(random() * 60)::int, secs => floor(random() * 60)) AS ts FROM generate_series(1, a.cnt) g) x
CROSS JOIN LATERAL (SELECT CASE WHEN x.r4 < 0.75 THEN a.join_channel WHEN x.r4 < 0.90 THEN '03' ELSE '01' END AS channel) ch
WHERE a.hi >= a.lo AND x.ts > a.joined_at;
UPDATE digital.online_account a SET last_login_at = h.ts FROM (SELECT account_id, max(logged_in_at) AS ts FROM digital.login_history WHERE result_code = '00' GROUP BY 1) h WHERE h.account_id = a.account_id;

-- 온라인 청약의 접속 채널과 작성 시각
CREATE TABLE gen.online_app AS
SELECT s.application_id, s.policyholder_customer_id AS customer_id, s.product_id, s.product_version_id, s.product_type, s.application_status, s.payment_frequency, s.insurance_term, s.payment_term,
       CASE WHEN s.is_app THEN '03' WHEN x.r1 < 0.55 THEN '01' ELSE '02' END AS access_channel,
       s.application_date::timestamp + interval '9 hours' AS submitted_at, s.application_date, x.r1, x.r2, x.r3
FROM gen.app_stage s CROSS JOIN LATERAL (SELECT s.application_id AS k, random() r1, random() r2, random() r3) x
WHERE s.is_online;
CREATE UNIQUE INDEX ON gen.online_app (application_id);
ANALYZE gen.online_app;

-- 본인인증: 회원가입 · 온라인 청약 · 온라인 보험금청구(최근 3년)
INSERT INTO digital.identity_verification (customer_id, purpose_code, method_code, result_code, verified_at)
SELECT v.customer_id, v.purpose, CASE WHEN x.r1 < 0.62 THEN '01' WHEN x.r1 < 0.72 THEN '02' ELSE '03' END, r.result, v.ts - CASE r.result WHEN '01' THEN interval '2 minutes' ELSE interval '4 minutes' END
FROM (SELECT customer_id, '01' AS purpose, joined_at AS ts FROM digital.online_account WHERE joined_at >= TIMESTAMPTZ '2024-01-02'
      UNION ALL SELECT customer_id, '02', submitted_at FROM gen.online_app WHERE application_date >= DATE '2024-01-02'
      UNION ALL SELECT claimant_customer_id, '03', created_at FROM claim.claim WHERE receipt_channel IN ('01','06') AND receipt_date >= DATE '2024-01-02') v
CROSS JOIN LATERAL (SELECT v.customer_id AS k, v.ts AS t, random() r1, random() r2) x
CROSS JOIN LATERAL (SELECT '01' AS result UNION ALL SELECT '02' WHERE x.r2 < 0.04) r;

\echo '   설계/청약진행/전자서명'
-- 보험료설계(최근 12개월): 청약으로 이어진 설계 + 계산만 해 본 설계(상품에 따라 2~10배. 저축·연금은 비교만 하고 떠나는 경우가 많다). 후자는 실제 청약과 같은 조건에서 가입금액만 바꾼 것이다
CREATE TABLE gen.quote_stage AS
SELECT row_number() OVER (ORDER BY q.quoted_at, q.template_id, q.n) AS quote_id, q.* FROM (
    SELECT o.application_id AS template_id, 0 AS n, o.submitted_at - make_interval(mins => 6 + floor(o.r2 * 20)::int) AS quoted_at, o.access_channel, 1.0 AS sa_factor, o.customer_id, '03' AS quote_status, o.application_id
    FROM gen.online_app o WHERE o.application_date > gen.as_of() - 365
    UNION ALL
    SELECT o.application_id, g, x.ts, CASE WHEN x.r2 < 0.42 THEN '03' WHEN x.r2 < 0.75 THEN '02' ELSE '01' END, (ARRAY[0.5, 1.0, 1.0, 1.5, 2.0])[1 + floor(x.r3 * 5)::int],
           CASE WHEN x.r4 < 0.35 THEN o.customer_id END,
           CASE WHEN x.r4 >= 0.14 THEN '01' WHEN x.ts > gen.as_of() - 30 THEN '02' ELSE '04' END, NULL::bigint
    FROM gen.online_app o JOIN product.product p ON p.product_id = o.product_id
    CROSS JOIN LATERAL (SELECT o.application_id AS k, g, random() r2, random() r3, random() r4,
                               gen.rdate(gen.as_of() - 364, gen.as_of())::timestamp + make_interval(hours => 7 + floor(random() * 17)::int, mins => floor(random() * 60)::int) AS ts
                        FROM generate_series(1, (CASE p.product_code WHEN 'MD001' THEN 2 WHEN 'DR002' THEN 3 WHEN 'DR004' THEN 3 WHEN 'DR001' THEN 4 WHEN 'DR003' THEN 4 WHEN 'DR007' THEN 5 WHEN 'DR005' THEN 7 ELSE 8 END + floor(o.r3 * 3))::int) g) x
    WHERE o.application_date > gen.as_of() - 365) q;
CREATE UNIQUE INDEX ON gen.quote_stage (quote_id); CREATE INDEX ON gen.quote_stage (template_id);
ANALYZE gen.quote_stage;
CREATE TABLE gen.quote_cov AS
SELECT q.quote_id, ac.coverage_id, c.coverage_type, v.sa,
       CASE WHEN q.sa_factor = 1.0 THEN ac.premium
            ELSE GREATEST(100, round((v.sa / 1000.0 * pr.rate_per_1000 * CASE ai.payment_frequency WHEN '01' THEN 1 WHEN '02' THEN 3 * 0.99 WHEN '03' THEN 6 * 0.98 WHEN '04' THEN 12 * 0.97 ELSE 1 END)::numeric, -1)) END AS premium
FROM gen.quote_stage q
JOIN gen.app_insured ai ON ai.application_id = q.template_id
JOIN underwriting.application_coverage ac ON ac.application_id = q.template_id
JOIN product.coverage c ON c.coverage_id = ac.coverage_id
JOIN product.product_coverage pc ON pc.product_version_id = ai.product_version_id AND pc.coverage_id = ac.coverage_id
JOIN product.premium_rate pr ON pr.product_version_id = ai.product_version_id AND pr.coverage_id = ac.coverage_id AND pr.gender = ai.gender AND pr.entry_age = ai.rate_age
     AND pr.insurance_term = ai.insurance_term AND pr.payment_term = ai.payment_term
     AND pr.smoker_class = CASE WHEN c.benefit_type IN ('01','02') AND ai.product_category NOT IN ('08','11','09') THEN CASE WHEN ai.smoker_yn = 'Y' THEN 'S' ELSE 'N' END ELSE 'A' END
CROSS JOIN LATERAL (SELECT CASE WHEN q.sa_factor = 1.0 THEN ac.sum_assured ELSE LEAST(pc.max_sum_assured, GREATEST(pc.min_sum_assured, round(ac.sum_assured * q.sa_factor, -4))) END AS sa) v;
INSERT INTO digital.premium_quote (quote_id, customer_id, product_id, product_version_id, quoted_at, access_channel, insured_birth_date, gender, smoker_yn, insurance_term, payment_term, payment_frequency, main_sum_assured, total_premium, quote_status, application_id)
SELECT q.quote_id, q.customer_id, o.product_id, o.product_version_id, q.quoted_at, q.access_channel, i.birth_date, i.gender, COALESCE(i.smoker_yn, 'N'), o.insurance_term, o.payment_term, o.payment_frequency, t.main_sa, t.premium, q.quote_status, q.application_id
FROM gen.quote_stage q
JOIN gen.online_app o ON o.application_id = q.template_id
JOIN underwriting.application a ON a.application_id = q.template_id
JOIN customer.customer i ON i.customer_id = a.insured_customer_id
JOIN (SELECT quote_id, sum(premium) AS premium, max(sa) FILTER (WHERE coverage_type = '01') AS main_sa FROM gen.quote_cov GROUP BY 1) t ON t.quote_id = q.quote_id;
INSERT INTO digital.premium_quote_coverage (quote_id, coverage_id, sum_assured, premium) SELECT quote_id, coverage_id, sa, premium FROM gen.quote_cov;
SELECT setval(pg_get_serial_sequence('digital.premium_quote', 'quote_id'), GREATEST(1, (SELECT max(quote_id) FROM digital.premium_quote)));

-- 온라인청약진행(최근 12개월): 제출한 청약 + 작성하다 그만둔 청약(1.2배, 앞 단계일수록 많다). 입력값은 개인정보라 남기지 않는다
-- 회원번호가 가입일 순이므로, 날짜별 누적 회원 수 안에서 뽑으면 그날 이미 가입한 회원만 나온다
CREATE TABLE gen.member_bound AS
SELECT d::date AS d, (SELECT count(*) FROM gen.online_member m WHERE m.joined_at < d)::int AS n FROM generate_series((gen.as_of() - 364)::timestamp, gen.as_of()::timestamp, interval '1 day') d;
INSERT INTO digital.application_draft (draft_key, customer_id, product_id, quote_id, application_id, current_step, draft_status, access_channel, started_at, updated_at, expires_at)
SELECT md5('draft-' || d.k)::uuid, d.customer_id, d.product_id, d.quote_id, d.application_id, d.step, d.status, d.access_channel, d.started_at, d.updated_at, d.started_at + interval '7 days'
FROM (
    SELECT 'S' || o.application_id AS k, o.customer_id, o.product_id, q.quote_id, o.application_id, CASE WHEN p.policy_id IS NOT NULL THEN 6 WHEN o.application_status = '06' THEN 5 ELSE 4 END AS step, '02' AS status, o.access_channel,
           o.submitted_at - make_interval(mins => 5 + floor(o.r3 * 12)::int) AS started_at, o.submitted_at AS updated_at
    FROM gen.online_app o LEFT JOIN gen.quote_stage q ON q.application_id = o.application_id LEFT JOIN policy.policy p ON p.application_id = o.application_id
    WHERE o.application_date > gen.as_of() - 365
    UNION ALL
    SELECT 'A' || x.g, m.customer_id, pp.product_id, NULL, NULL, CASE WHEN x.r1 < 0.46 THEN 1 WHEN x.r1 < 0.80 THEN 2 ELSE 3 END, CASE WHEN x.d < gen.as_of() - 6 THEN '03' ELSE '01' END, CASE WHEN x.r3 < 0.55 THEN '03' WHEN x.r3 < 0.82 THEN '02' ELSE '01' END,
           t.ts, t.ts + make_interval(mins => 1 + floor(x.r1 * 14)::int)
    FROM (SELECT g, gen.as_of() - 364 + floor(power(random(), 0.85) * 365)::int AS d, random() r1, random() r2, random() r3, 1 + floor(random() * 100)::int AS pidx FROM generate_series(1, (SELECT (count(*) * 1.2)::int FROM gen.online_app WHERE application_date > gen.as_of() - 365)) g) x
    JOIN gen.member_bound mb ON mb.d = x.d
    JOIN gen.online_member m ON m.account_id = 1 + floor(x.r2 * mb.n)::int AND m.customer_status = '01'
    JOIN gen.product_pool pp ON pp.channel_type = '05' AND pp.idx = x.pidx
    CROSS JOIN LATERAL (SELECT x.d::timestamp + make_interval(hours => 8 + floor(x.r3 * 15)::int, mins => floor(x.r1 * 45)::int) AS ts) t
    WHERE mb.n > 0) d
ORDER BY d.started_at, d.k;

-- 전자서명: 온라인 청약(최근 3년) 서류 4종, 온라인 보험금청구서
INSERT INTO digital.electronic_signature (customer_id, document_type, target_type, target_id, document_hash, signed_at, client_ip)
SELECT o.customer_id, d.doc, 'APPLICATION', o.application_id, encode(sha256(('APPLICATION-' || o.application_id || '-' || d.doc)::bytea), 'hex'), o.submitted_at - interval '1 minute' + make_interval(secs => d.doc::int * 8),
       ('121.' || (1 + floor(o.r1 * 253))::int || '.' || (1 + floor(o.r2 * 253))::int || '.' || (1 + floor(o.r3 * 253))::int)::inet
FROM gen.online_app o CROSS JOIN (VALUES ('01'),('02'),('03'),('04')) d(doc)
WHERE o.application_date >= DATE '2024-01-01'
UNION ALL
SELECT c.claimant_customer_id, '06', 'CLAIM', c.claim_id, encode(sha256(('CLAIM-' || c.claim_id || '-06')::bytea), 'hex'), c.created_at, ('211.' || (1 + c.claim_id % 253) || '.' || (1 + c.claim_id * 7 % 253) || '.' || (1 + c.claim_id * 31 % 253))::inet
FROM claim.claim c WHERE c.receipt_channel IN ('01','06') AND c.receipt_date >= DATE '2024-01-01';

\echo '   온라인결제/문의/알림/증명서'
-- 온라인결제거래: 초회보험료(4% 는 한 번 실패 후 승인) + 연체 후 직접 납입한 계속보험료 + 앱으로 갚은 약관대출
INSERT INTO billing.payment_transaction (txn_no, customer_id, policy_id, application_id, payment_purpose, payment_method, bank_code, account_no_masked, amount, txn_status, approval_no, result_message, access_channel, requested_at, approved_at)
SELECT 'T' || to_char(t.ts, 'YYYYMMDD') || lpad(row_number() OVER (ORDER BY t.ts, t.policy_id, t.status DESC)::text, 10, '0'), t.customer_id, t.policy_id, t.application_id, t.purpose, t.method, t.bank_code, t.account_no, t.amount, t.status,
       CASE WHEN t.status = '01' THEN lpad(floor(random() * 100000000)::text, 8, '0') END, CASE WHEN t.status = '01' THEN '정상 승인' WHEN t.method = '02' THEN '카드 한도 초과' ELSE '출금계좌 잔액 부족' END,
       t.channel, t.ts, CASE WHEN t.status = '01' THEN t.ts END
FROM (
    SELECT p.policyholder_customer_id AS customer_id, p.policy_id, p.application_id, '01' AS purpose, CASE WHEN p.payment_method = '02' THEN '02' WHEN o.r3 < 0.3 THEN '03' ELSE '01' END AS method, pa.bank_code, pa.account_no_masked AS account_no,
           pp.paid_amount AS amount, r.status, pp.paid_at - CASE r.status WHEN '02' THEN interval '3 minutes' ELSE interval '0' END AS ts, o.access_channel AS channel
    FROM gen.online_app o
    JOIN policy.policy p ON p.application_id = o.application_id
    JOIN billing.premium_payment pp ON pp.policy_id = p.policy_id AND pp.installment_no = 1 AND pp.due_date = p.effective_date
    LEFT JOIN billing.payment_account pa ON pa.policy_id = p.policy_id AND pa.is_active
    CROSS JOIN LATERAL (SELECT '01' AS status UNION ALL SELECT '02' WHERE o.r2 < 0.04) r
    WHERE pp.paid_at >= TIMESTAMPTZ '2024-01-01' AND pp.paid_amount > 0
    UNION ALL
    SELECT m.customer_id, p.policy_id, NULL, '02', CASE WHEN pp.bank_code LIKE 'C%' THEN '02' WHEN pp.payment_id % 5 < 2 THEN '03' ELSE '01' END, pp.bank_code, NULL, pp.paid_amount, '01', pp.paid_at, CASE WHEN pp.payment_id % 3 = 0 THEN '02' ELSE '03' END
    FROM billing.premium_payment pp JOIN policy.policy p ON p.policy_id = pp.policy_id JOIN gen.online_member m ON m.customer_id = p.policyholder_customer_id AND m.joined_at < pp.paid_at
    WHERE pp.payment_status = '01' AND pp.arrears_days BETWEEN 5 AND 60 AND pp.installment_no > 1 AND pp.payment_id % 100 < 35 AND pp.due_date >= DATE '2024-01-01'
    UNION ALL
    SELECT m.customer_id, t.policy_id, NULL, '04', '01', NULL, NULL, t.amount, '01', t.txn_at, '03'
    FROM policy.policy_loan_transaction t JOIN policy.policy p ON p.policy_id = t.policy_id JOIN gen.online_member m ON m.customer_id = p.policyholder_customer_id AND m.joined_at < t.txn_at
    WHERE t.txn_type = '02' AND t.channel_code = '02' AND t.txn_at >= TIMESTAMPTZ '2024-01-01') t;

-- 1:1문의
CREATE TABLE gen.inquiry_text (idx int PRIMARY KEY, cat text, title text, content text, answer text);
INSERT INTO gen.inquiry_text VALUES
 (1,'01','보장 내용이 궁금합니다','가입한 지 오래돼서 어떤 보장이 들어 있는지 헷갈립니다. 입원하면 하루에 얼마를 받을 수 있나요?','마이페이지에서 해당 계약을 선택하시면 담보별 가입금액을 보실 수 있습니다. 입원일당 특약이 있다면 그 금액이 하루에 받으실 금액입니다.'),
 (2,'01','만기가 언제인가요','보험 만기일과 납입이 끝나는 날을 알고 싶습니다.','계약 상세 화면의 계약정보에서 만기일과 납입완료 예정일을 확인하실 수 있습니다.'),
 (3,'02','이번 달 보험료가 두 번 빠져나갔어요','통장을 보니 같은 날 보험료가 두 번 출금된 것 같습니다. 확인 부탁드립니다.','확인해 보니 지난달 미납분과 이번 달 보험료가 같은 날 출금되었습니다. 납입 내역에서 회차별로 보실 수 있습니다.'),
 (4,'02','이체일을 바꾸고 싶어요','월급날이 바뀌어서 자동이체 날짜를 25일로 옮기고 싶습니다.','계약 상세 화면의 납입정보에서 이체일을 직접 바꾸실 수 있습니다. 바꾸신 날짜는 다음 납입일부터 적용됩니다.'),
 (5,'02','카드로 바꿀 수 있나요','지금은 계좌이체인데 신용카드로 납입방법을 바꾸고 싶습니다.','보장성 보험은 신용카드 납입이 가능합니다. 계약 상세 화면의 납입정보에서 바꾸실 수 있습니다.'),
 (6,'03','청구 서류를 추가로 올렸어요','어제 청구한 건에 진단서를 빠뜨려서 다시 올렸습니다. 확인되셨나요?','추가로 올려 주신 진단서를 확인했습니다. 심사 결과가 나오면 알림으로 안내해 드리겠습니다.'),
 (7,'03','보험금이 생각보다 적어요','수술비로 청구했는데 입금된 금액이 가입금액보다 적습니다. 이유가 궁금합니다.','수술비 특약은 수술 종류에 따라 가입금액의 20~100%를 지급합니다. 받으신 수술은 2종에 해당해 40%가 지급되었습니다.'),
 (8,'03','통원 치료비도 청구되나요','물리치료를 다섯 번 받았는데 한꺼번에 청구해도 되나요?','네, 한 번에 청구하실 수 있습니다. 날짜별 진료비 영수증을 함께 올려 주세요.'),
 (9,'04','수익자를 배우자로 바꾸려고 합니다','결혼해서 사망보험금 수익자를 배우자로 지정하고 싶습니다.','계약 상세 화면의 관계자 정보에서 수익자를 바꾸실 수 있습니다. 배우자가 고객으로 등록되어 있지 않으면 이름과 생년월일을 입력하시면 됩니다.'),
 (10,'05','해지하면 얼마나 받나요','사정이 생겨 해지를 고민 중입니다. 환급금이 얼마인지 알고 싶습니다.','계약 상세 화면에서 오늘 기준 해약환급금을 확인하실 수 있습니다. 보험료가 부담되신다면 해지 전에 가입금액을 줄이는 방법도 살펴봐 주세요.'),
 (11,'05','효력이 멈춘 보험을 되살리고 싶어요','보험료를 못 내서 실효됐다고 문자를 받았습니다. 다시 살릴 수 있나요?','실효된 날부터 3년 안에 밀린 보험료와 연체이자를 내시면 부활을 신청하실 수 있습니다. 계약 상세 화면에서 금액을 확인하실 수 있습니다.'),
 (12,'06','대출 이자율이 궁금합니다','약관대출을 받으면 이자가 몇 퍼센트인가요?','상품의 예정이율에 2%포인트를 더한 이율이 적용됩니다. 대출 화면에서 고객님 계약의 이율과 가능 금액을 확인하실 수 있습니다.'),
 (13,'07','암보험 가입할 때 검진이 필요한가요','40대인데 온라인으로 암보험에 가입하려고 합니다. 따로 검진을 받아야 하나요?','대부분은 계약 전 알릴의무 답변만으로 바로 심사됩니다. 치료 이력이 있으면 심사자가 추가로 확인할 수 있습니다.'),
 (14,'07','어린이보험은 몇 살까지 가입되나요','아이가 초등학교 4학년인데 지금 가입해도 되나요?','다이렉트 어린이보험은 만 15세까지 가입하실 수 있습니다.'),
 (15,'08','상담 연결이 너무 오래 걸립니다','고객센터에 전화했는데 20분 넘게 기다렸습니다. 개선해 주세요.','불편을 드려 죄송합니다. 점심시간과 월요일 오전에 대기가 길어 상담 인원을 조정하고 있습니다. 간단한 업무는 홈페이지에서 바로 처리하실 수 있습니다.'),
 (16,'09','이사했습니다','주소가 바뀌었는데 어디서 수정하나요?','마이페이지의 내 정보에서 주소를 바꾸시면 모든 계약에 한 번에 적용됩니다.'),
 (17,'10','납입증명서가 필요합니다','연말정산에 쓸 납입증명서를 어디서 받나요?','계약 상세 화면의 증명서에서 납입증명서를 발급하실 수 있습니다. 연도를 선택하신 뒤 인쇄하거나 저장하시면 됩니다.'),
 (18,'10','영문 증명서도 되나요','비자 신청에 영문 가입확인서가 필요하다고 합니다.','영문 증명서는 고객센터에서 발급해 드리고 있습니다. 필요하신 계약과 받으실 이메일을 남겨 주시면 보내 드리겠습니다.');
CREATE TABLE gen.member_policy AS   -- 회원별 대표 계약(최근 계약)
SELECT DISTINCT ON (p.policyholder_customer_id) p.policyholder_customer_id AS customer_id, p.policy_id FROM policy.policy p JOIN gen.online_member m ON m.customer_id = p.policyholder_customer_id ORDER BY 1, p.contract_date DESC, p.policy_id;
CREATE UNIQUE INDEX ON gen.member_policy (customer_id);
INSERT INTO digital.inquiry (customer_id, policy_id, inquiry_category, title, content, inquiry_status, inquired_at, answer, answered_by, answered_at)
SELECT m.customer_id, CASE WHEN t.cat NOT IN ('07','08','09') THEN mp.policy_id END, t.cat, t.title, t.content, CASE WHEN x.ans <= gen.as_of() + interval '18 hours' THEN '02' ELSE '01' END, x.ts,
       CASE WHEN x.ans <= gen.as_of() + interval '18 hours' THEN t.answer END, CASE WHEN x.ans <= gen.as_of() + interval '18 hours' THEN up.user_id END, CASE WHEN x.ans <= gen.as_of() + interval '18 hours' THEN x.ans END
FROM (SELECT g, 1 + floor(random() * :n_member)::int AS midx, 1 + floor(random() * 18)::int AS tidx, random() r1, random() r2, random() r3 FROM generate_series(1, (45000 * :sf)::int) g) r
JOIN gen.online_member m ON m.account_id = r.midx
JOIN gen.inquiry_text t ON t.idx = r.tidx
LEFT JOIN gen.member_policy mp ON mp.customer_id = m.customer_id
CROSS JOIN LATERAL (SELECT GREATEST(m.joined_at::date + 1, DATE '2024-01-01') AS lo) b
CROSS JOIN LATERAL (SELECT (b.lo + floor(r.r1 * (gen.as_of() - b.lo + 1))::int)::timestamp + make_interval(hours => 8 + floor(r.r2 * 15)::int, mins => floor(r.r3 * 60)::int) AS ts) x0
CROSS JOIN LATERAL (SELECT x0.ts, x0.ts::date + CASE WHEN r.r3 < 0.75 THEN 1 ELSE 2 END + make_interval(hours => 9 + floor(r.r3 * 8)::int, mins => floor(r.r2 * 60)::int) AS ans) x
JOIN gen.user_pool up ON up.role_code = 'CS_AGENT' AND up.idx = 1 + r.g % :n_cs
WHERE b.lo <= gen.as_of() AND m.closed_dt IS NULL AND m.customer_status = '01'
ORDER BY x.ts, r.g;
-- 답변한 문의는 고객 상담이력에도 남는다
INSERT INTO service.contact_history (customer_id, policy_id, contact_at, channel_code, contact_category, contact_summary, handled_by, follow_up_required_yn)
SELECT customer_id, policy_id, answered_at, '09', inquiry_category, '1:1문의 답변: ' || title, answered_by, 'N' FROM digital.inquiry WHERE inquiry_status = '02';

-- 알림(최근 90일): 납입·미납, 보험금 접수·지급, 청약 심사결과, 문의답변
INSERT INTO digital.notification (customer_id, notification_type, title, body, link_path, sent_at, read_at)
SELECT n.customer_id, n.ntype, n.title, n.body, n.link, n.ts, CASE WHEN x.r < 0.72 THEN LEAST(n.ts + make_interval(mins => 5 + floor(x.r * 2800)::int), gen.as_of() + interval '23 hours 59 minutes') END
FROM (
    SELECT m.customer_id, '02' AS ntype, '보험료가 납입되었습니다' AS title, to_char(pp.due_date, 'FMMM"월"') || ' 보험료 ' || to_char(pp.paid_amount, 'FM999,999,999') || '원이 납입되었습니다.' AS body, '/my/policies/' || p.policy_id AS link, pp.paid_at + interval '1 hour' AS ts
    FROM billing.premium_payment pp JOIN policy.policy p ON p.policy_id = pp.policy_id JOIN gen.online_member m ON m.customer_id = p.policyholder_customer_id AND m.customer_status = '01'
    WHERE pp.payment_status = '01' AND pp.due_date >= gen.as_of() - 90 AND pp.paid_at::date BETWEEN gen.as_of() - 89 AND gen.as_of() AND pp.installment_no > 1
    UNION ALL
    SELECT m.customer_id, '02', '보험료가 출금되지 않았습니다', to_char(pp.due_date, 'FMMM"월"') || ' 보험료 ' || to_char(pp.premium_amount, 'FM999,999,999') || '원이 아직 납입되지 않았습니다. 마이페이지에서 바로 낼 수 있습니다.', '/my/policies/' || p.policy_id, pp.due_date::timestamp + interval '1 day 10 hours'
    FROM billing.premium_payment pp JOIN policy.policy p ON p.policy_id = pp.policy_id AND p.policy_status = '01' JOIN gen.online_member m ON m.customer_id = p.policyholder_customer_id AND m.customer_status = '01'
    WHERE pp.payment_status = '02' AND pp.due_date BETWEEN gen.as_of() - 89 AND gen.as_of() - 1
    UNION ALL
    SELECT m.customer_id, '03', '보험금 청구가 접수되었습니다', c.claim_no || ' 청구를 접수했습니다. 심사 결과가 나오면 알려 드리겠습니다.', '/my/claims/' || c.claim_id, c.created_at + interval '5 minutes'
    FROM claim.claim c JOIN gen.online_member m ON m.customer_id = c.claimant_customer_id AND m.customer_status = '01' WHERE c.receipt_date BETWEEN gen.as_of() - 89 AND gen.as_of()
    UNION ALL
    SELECT m.customer_id, '03', '보험금이 지급되었습니다', to_char(cp.net_amount, 'FM999,999,999') || '원을 등록하신 계좌로 보냈습니다.', '/my/claims/' || cp.claim_id, cp.paid_at + interval '10 minutes'
    FROM claim.claim_payment cp JOIN gen.online_member m ON m.customer_id = cp.payee_customer_id AND m.customer_status = '01' WHERE cp.payment_status = '01' AND cp.paid_at::date BETWEEN gen.as_of() - 89 AND gen.as_of()
    UNION ALL
    SELECT m.customer_id, '01', CASE WHEN a.application_status = '05' THEN '청약 심사 결과를 확인해 주세요' ELSE '보험 가입이 승낙되었습니다' END, a.application_no || ' 청약의 심사가 끝났습니다.', '/my/applications/' || a.application_id, a.decision_date::timestamp + interval '15 hours'
    FROM underwriting.application a JOIN gen.online_app o ON o.application_id = a.application_id JOIN gen.online_member m ON m.customer_id = a.policyholder_customer_id AND m.customer_status = '01'
    WHERE a.decision_date BETWEEN gen.as_of() - 89 AND gen.as_of() AND a.application_status IN ('03','04','05')
    UNION ALL
    SELECT customer_id, '05', '문의하신 내용에 답변드렸습니다', left(title, 60), '/my/inquiries/' || inquiry_id, answered_at FROM digital.inquiry WHERE answered_at::date BETWEEN gen.as_of() - 89 AND gen.as_of()
    ORDER BY ts, customer_id, link, body) n
CROSS JOIN LATERAL (SELECT n.customer_id AS k, n.ts AS t, random() r) x
WHERE n.ts <= gen.as_of() + interval '23 hours 59 minutes'
ORDER BY n.ts, n.customer_id, n.link, n.body;

-- 증명서 발급
INSERT INTO policy.certificate_issue (certificate_no, policy_id, customer_id, certificate_type, target_year, issue_channel, issued_at)
SELECT 'D' || to_char(x.ts, 'YYYYMM') || lpad(row_number() OVER (ORDER BY x.ts, x.policy_id)::text, 9, '0'), x.policy_id, x.policyholder_customer_id, x.ctype,
       CASE WHEN x.ctype = '02' THEN extract(year FROM x.ts)::int - 1 END,
       CASE WHEN x.is_member THEN CASE WHEN x.r2 < 0.5 THEN '02' ELSE '03' END ELSE CASE WHEN x.r2 < 0.7 THEN '01' ELSE '04' END END, x.ts
FROM (SELECT p.policy_id, p.policyholder_customer_id, (m.customer_id IS NOT NULL) AS is_member, r.r2,
             CASE WHEN r.r3 < 0.55 AND p.contract_date < date_trunc('year', t.ts) AND t.ts >= TIMESTAMPTZ '2025-01-01' THEN '02' WHEN r.r3 < 0.80 THEN '01' WHEN r.r3 < 0.95 THEN '03' ELSE '04' END AS ctype, t.ts
      FROM (SELECT g, 1 + floor(random() * :n_pol)::bigint AS pid, random() r1, random() r2, random() r3 FROM generate_series(1, (200000 * :sf)::int) g) r
      JOIN policy.policy p ON p.policy_id = r.pid AND p.policy_status IN ('01','02')
      LEFT JOIN gen.online_member m ON m.customer_id = p.policyholder_customer_id
      CROSS JOIN LATERAL (SELECT GREATEST(p.contract_date + 1, DATE '2024-01-01') AS lo) b
      CROSS JOIN LATERAL (SELECT (b.lo + floor(r.r1 * (gen.as_of() - b.lo + 1))::int)::timestamp + make_interval(hours => 9 + floor(r.r2 * 10)::int, mins => floor(r.r3 * 60)::int) AS ts) t
      WHERE b.lo <= gen.as_of()) x;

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
ANALYZE underwriting.application_party; ANALYZE billing.payment_transaction; ANALYZE policy.certificate_issue;
ANALYZE digital.online_account; ANALYZE digital.login_history; ANALYZE digital.identity_verification; ANALYZE digital.premium_quote; ANALYZE digital.premium_quote_coverage;
ANALYZE digital.application_draft; ANALYZE digital.electronic_signature; ANALYZE digital.inquiry; ANALYZE digital.notification;

CALL gen.set_autovacuum(true);

\echo '04_generate_data 완료'
