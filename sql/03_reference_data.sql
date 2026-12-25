-- ============================================================================
--  lifeins : 생명보험사 업무 테스트용 데모 데이터베이스
--  03. 기준정보 (공통코드, 행정구역, 상품/담보/요율, 조직/모집인, 사용자, 재보험, 계정과목, 디지털 콘텐츠, 업무 파라미터)
--  대상: PostgreSQL 16 이상
-- ============================================================================
\set ON_ERROR_STOP on
\if :{?sf}
\else
\set sf 1
\endif
SET client_min_messages = warning;
SET timezone TO 'Asia/Seoul';
SET max_parallel_workers_per_gather = 0;   -- 재현 가능한 난수 생성을 위해 병렬 비활성화
SET synchronize_seqscans = off;            -- 테이블을 늘 처음부터 읽는다
SET work_mem = '256MB';
SELECT setseed(0.2026);

-- ============================================================================
-- 0. 생성 헬퍼 (schema gen)
-- ============================================================================
CREATE OR REPLACE FUNCTION gen.as_of() RETURNS date LANGUAGE sql IMMUTABLE AS $$ SELECT DATE '2026-09-15' $$;
COMMENT ON FUNCTION gen.as_of() IS '데모 데이터 기준일(오늘)';

CREATE OR REPLACE PROCEDURE gen.set_autovacuum(p_on boolean) LANGUAGE plpgsql AS $$
DECLARE r record;
BEGIN
    FOR r IN SELECT c.oid::regclass AS tbl FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
             WHERE c.relkind = 'r' AND n.nspname IN ('common','sales','customer','product','underwriting','policy','billing','claim','commission','reinsurance','accounting','service','audit','digital')
    LOOP
        EXECUTE format(CASE WHEN p_on THEN 'ALTER TABLE %s RESET (autovacuum_enabled)' ELSE 'ALTER TABLE %s SET (autovacuum_enabled = false)' END, r.tbl);
    END LOOP;
END $$;
COMMENT ON PROCEDURE gen.set_autovacuum(boolean) IS '적재 중 autovacuum 중지/복원';
-- autovacuum 이 적재 도중에 끼어들면 행의 저장 순서와 통계가 달라져 난수가 다른 행에 붙는다. 다시 만들어도 같은 데이터가 나오도록 04 가 끝날 때까지 멈춘다
CALL gen.set_autovacuum(false);

CREATE OR REPLACE FUNCTION gen.pick(arr anyarray) RETURNS anyelement LANGUAGE sql VOLATILE AS
$$ SELECT arr[1 + floor(random() * cardinality(arr))::int] $$;

CREATE OR REPLACE FUNCTION gen.rint(lo int, hi int) RETURNS int LANGUAGE sql VOLATILE AS
$$ SELECT lo + floor(random() * (hi - lo + 1))::int $$;

CREATE OR REPLACE FUNCTION gen.rdate(lo date, hi date) RETURNS date LANGUAGE sql VOLATILE AS
$$ SELECT lo + floor(random() * (GREATEST(hi - lo, 0) + 1))::int $$;

-- 업무시간(09~18시)에 치우친 임의 시각
CREATE OR REPLACE FUNCTION gen.rts(lo date, hi date) RETURNS timestamptz LANGUAGE sql VOLATILE AS
$$ SELECT (lo + floor(random() * (GREATEST(hi - lo, 0) + 1))::int)::timestamp
          + make_interval(hours => 9 + floor(random() * 10)::int, mins => floor(random() * 60)::int, secs => floor(random() * 60)) $$;

-- 국번이 0·1 로 시작하는 010 번호는 실제로 쓰이지 않는다. 남의 번호가 우연히 만들어지지 않게 이 범위만 쓴다
CREATE OR REPLACE FUNCTION gen.phone() RETURNS text LANGUAGE sql VOLATILE AS
$$ SELECT '010-' || lpad(floor(random() * 2000)::text, 4, '0') || '-' || lpad(floor(random() * 10000)::text, 4, '0') $$;

CREATE OR REPLACE FUNCTION gen.acct_masked() RETURNS text LANGUAGE sql VOLATILE AS
$$ SELECT lpad(floor(random() * 1000)::text, 3, '0') || '-' || lpad(floor(random() * 100)::text, 2, '0') || '-****' || lpad(floor(random() * 1000)::text, 3, '0') $$;

-- 한글 성(빈도 반영: 김·이·박 다수) / 이름 음절
CREATE TABLE gen.surname (name text);
INSERT INTO gen.surname SELECT unnest(string_to_array(
 '김,김,김,김,김,김,김,김,김,김,김,김,김,김,김,김,김,김,김,김,김,이,이,이,이,이,이,이,이,이,이,이,이,이,이,이,박,박,박,박,박,박,박,박,최,최,최,최,최,정,정,정,정,정,강,강,조,조,윤,윤,장,장,임,임,한,오,서,신,권,황,안,송,류,전,홍,고,문,양,손,배,백,허,유,남,심,노,하,곽,성,차,주,우,구,민,진,나,지,엄,채,원,천,방,공,현,함,변,염,여,추,도,소,석,선,설,마,길,연,위,표,명,기,반,왕,금,옥,육,인,맹,제,모,남궁,탁,국,어,은,편,용', ','));
CREATE TABLE gen.syl_m (s text);
INSERT INTO gen.syl_m SELECT unnest(string_to_array('민,준,서,현,우,도,지,하,성,진,재,승,영,철,호,동,수,석,태,규,찬,건,윤,시,율,은,상,경,한,원,선,기,훈,환,범,혁,빈,용,욱,람,담,강,결,휘,정,광,병,종,운,열,익,해', ','));
CREATE TABLE gen.syl_f (s text);
INSERT INTO gen.syl_f SELECT unnest(string_to_array('서,연,지,수,민,은,아,유,하,윤,예,채,소,다,나,현,진,영,미,경,희,정,주,혜,선,원,율,빈,린,리,가,라,별,솔,봄,시,온,효,인,자,옥,순,숙,자,애,란,화,향,금,월,님', ','));

CREATE OR REPLACE FUNCTION gen.kname(g char) RETURNS text LANGUAGE sql VOLATILE AS
$$ SELECT (SELECT name FROM gen.surname ORDER BY random() LIMIT 1) ||
          CASE WHEN g = 'F' THEN (SELECT s FROM gen.syl_f ORDER BY random() LIMIT 1) || (SELECT s FROM gen.syl_f ORDER BY random() LIMIT 1)
               ELSE (SELECT s FROM gen.syl_m ORDER BY random() LIMIT 1) || (SELECT s FROM gen.syl_m ORDER BY random() LIMIT 1) END $$;

-- 대량 생성용(배열 버전, 빠름)
CREATE TABLE gen.name_pool (id int PRIMARY KEY, name_m text, name_f text);
INSERT INTO gen.name_pool
SELECT g,
       sn[1 + floor(random()*cardinality(sn))::int] || sm[1 + floor(random()*cardinality(sm))::int] || sm[1 + floor(random()*cardinality(sm))::int],
       sn[1 + floor(random()*cardinality(sn))::int] || sf[1 + floor(random()*cardinality(sf))::int] || sf[1 + floor(random()*cardinality(sf))::int]
FROM generate_series(1, 20000) g,
     (SELECT array_agg(name) sn FROM gen.surname) a,
     (SELECT array_agg(s) sm FROM gen.syl_m) b,
     (SELECT array_agg(s) sf FROM gen.syl_f) c;

CREATE TABLE gen.road_name (name text);
INSERT INTO gen.road_name SELECT unnest(string_to_array('테헤란로,세종대로,강남대로,올림픽로,중앙로,번영로,해안로,대학로,종로,을지로,충장로,동성로,광복로,월드컵로,공항대로,시민대로,경인로,중부대로,수성로,달구벌대로,용두산길,백범로,독립문로,사직로,율곡로,반포대로,남부순환로,동작대로,경춘로,금강로,계룡로,둔산로,상무대로,무진대로,첨단과학로,유성대로,도안대로,정자로,분당로,판교로,광교로,영통로,인계로,장안로,미사대로,위례성대로,하남대로,송도과학로,센트럴로,아트센터대로,해운대해변로,마린시티로,달맞이길,광안해변로,수영로,황령대로,중앙대로,연산로,사상로,낙동대로,금정로,기장대로,양산대로,울산대로,삼산로,번영로,태화로,화봉로,서귀포로,중문관광로,노형로,연동로,애월해안로,춘천로,소양로,원주로,강릉대로,경포로,속초로,설악로,청주대로,상당로,흥덕로,충주대로,천안대로,불당대로,아산로,서산로,당진로,전주로,백제대로,홍산로,군산로,익산로,목포로,여수로,순천로,광양로,포항로,경주로,구미로,안동로,창원대로,진주대로,김해대로,거제대로,통영로,밀양대로', ','));
CREATE TABLE gen.corp_word (w text);
INSERT INTO gen.corp_word SELECT unnest(string_to_array('한빛,미래,대한,동양,서울,글로벌,하나,삼우,태양,신성,우리,푸른,금성,성원,대성,현대,동아,한국,제일,유진,세종,중앙,신한,경동,한라,대림,효성,코리아,이노,스마트,넥스트,오션,그린,블루,에코,디지털,테크,유니온,프라임,골든', ','));
CREATE TABLE gen.corp_suffix (w text);
INSERT INTO gen.corp_suffix SELECT unnest(string_to_array('물산,산업,건설,전자,식품,유통,화학,정보통신,테크놀로지,엔지니어링,물류,제약,바이오,금속,섬유,기계,에너지,소프트,시스템,디자인,교육,병원,의료재단,학원,컨설팅', ','));
CREATE TABLE gen.hospital (name text);
INSERT INTO gen.hospital SELECT unnest(string_to_array('구름대학교병원,흰구름대학교병원,새털구름병원,뭉게구름병원,양떼구름의료원,조각구름대학교병원,노을구름대학교병원,하늘바라기대학교병원,별바라기대학교병원,달마루대학교병원,해돋이언덕병원,솔바람언덕병원,이슬비대학교병원,여우비대학교병원,무지개언덕병원,봄비대학교병원,첫눈대학교병원,함박눈대학교병원,산들바람대학교병원,하늬바람의료원,높새바람대학교병원,마파람대학교병원,샛바람대학교병원,은하수마을대학교병원,북두칠성대학교병원,초승달기념병원,보름달언덕병원,물안개대학교병원,아지랑이대학교병원,서리꽃대학교병원,구름암센터,구름마을의원,아침안개안과의원,돌담길정형외과의원,오솔길내과의원,징검다리척추병원,바른걸음구름병원,나뭇잎배병원,뒷동산병원,조약돌치과의원,하얀구름치과의원,디딤돌구름정형외과의원,느티나무언덕요양병원,노을언덕요양병원', ','));

-- 상품분류별 (보험기간, 납입기간, 가중치) 옵션 — 요율 생성과 청약 생성에 공통 사용
CREATE TABLE gen.term_option (product_category text, insurance_term smallint, payment_term smallint, weight int);
INSERT INTO gen.term_option VALUES
 ('01',999,10,2),('01',999,15,2),('01',999,20,5),('01',999,30,1),
 ('02',10,10,2),('02',20,20,5),('02',30,30,2),('02',20,10,1),
 ('03',20,10,2),('03',20,20,3),('03',30,30,2),('03',999,20,2),('03',999,30,1),
 ('04',20,10,2),('04',20,20,3),('04',30,30,2),('04',999,20,2),('04',999,30,1),
 ('05',999,10,3),('05',999,20,5),('05',999,0,2),
 ('06',5,5,2),('06',10,10,4),('06',10,5,1),('06',10,0,2),('06',5,0,1),
 ('07',10,10,2),('07',10,5,1),('07',20,10,2),('07',20,20,2),('07',999,20,2),('07',999,10,1),
 ('08',30,30,3),('08',30,20,3),('08',999,20,2),('08',999,30,2),
 ('09',5,5,10),   -- 4세대 실손은 재가입 주기가 5년이다
 ('10',10,10,3),('10',20,20,4),('10',999,20,3),
 ('11',1,1,10);
-- 가중치 전개(분류별 idx 1~10)
CREATE TABLE gen.term_pool AS
SELECT product_category, insurance_term, payment_term,
       row_number() OVER (PARTITION BY product_category ORDER BY insurance_term, payment_term, g) AS idx
FROM gen.term_option, generate_series(1, weight) g;

-- ============================================================================
-- 1. 공통코드
-- ============================================================================
INSERT INTO common.code_group (code_group_id, code_group_name, description) VALUES
 ('CUSTOMER_TYPE','고객구분','개인/법인'),('GENDER','성별',NULL),('MARITAL_STATUS','결혼여부',NULL),('INCOME_BAND','소득구간',NULL),
 ('VIP_GRADE','VIP등급',NULL),('CUSTOMER_STATUS','고객상태',NULL),('ADDRESS_TYPE','주소구분',NULL),('CONTACT_TYPE','연락처구분',NULL),
 ('CONSENT_TYPE','동의유형',NULL),('CONSENT_CHANNEL','동의채널',NULL),('RELATION_TYPE','고객관계유형',NULL),('CUST_CHANGE_TYPE','고객정보변경유형',NULL),
 ('CUST_CHANGE_CHANNEL','고객정보변경채널',NULL),('JOB_CODE','직업코드','attr1=직업위험등급'),('REGION_GROUP','권역구분',NULL),
 ('PRODUCT_CATEGORY','상품분류',NULL),('PRODUCT_TYPE','상품유형',NULL),('PRODUCT_STATUS','상품상태',NULL),('COVERAGE_TYPE','담보구분',NULL),
 ('BENEFIT_TYPE','급부유형',NULL),('BENEFIT_BASIS','급부산정기준',NULL),('RISK_TYPE','위험률유형',NULL),('UW_RULE_TYPE','인수규칙유형',NULL),
 ('UW_ACTION','인수규칙조치',NULL),('ORG_LEVEL','조직레벨',NULL),('CHANNEL_TYPE','채널유형',NULL),('AGENT_STATUS','모집인상태',NULL),
 ('AGENT_GRADE','모집인등급',NULL),('ASSIGNMENT_REASON','소속변경사유',NULL),('TARGET_TYPE','영업목표유형',NULL),
 ('PAYMENT_FREQUENCY','납입주기',NULL),('PAYMENT_METHOD','납입방법',NULL),('APPLICATION_STATUS','청약상태',NULL),
 ('DISCLOSURE_QUESTION','고지질문',NULL),('EXAM_TYPE','건강진단유형',NULL),('EXAM_RESULT','건강진단판정',NULL),
 ('UW_DECISION_TYPE','심사유형',NULL),('UW_DECISION_CODE','인수심사결정',NULL),('POLICY_STATUS','계약상태',NULL),
 ('TERMINATION_REASON','계약종료사유',NULL),('PARTY_ROLE','계약관계자역할',NULL),('RELATION_TO_INSURED','피보험자와의관계',NULL),
 ('COVERAGE_STATUS','담보상태',NULL),('POLICY_CHANGE_TYPE','계약변경유형',NULL),('CHANGE_STATUS','변경처리상태',NULL),
 ('REQUEST_CHANNEL','신청채널',NULL),('LOAN_STATUS','대출상태',NULL),('LOAN_TXN_TYPE','대출거래유형',NULL),
 ('SURRENDER_TYPE','해지유형',NULL),('SURRENDER_REASON','해지사유',NULL),('REINSTATEMENT_STATUS','부활상태',NULL),
 ('PAYMENT_STATUS','수납상태',NULL),('REFUND_TYPE','환급유형',NULL),('REFUND_STATUS','환급상태',NULL),('NOTICE_TYPE','통지유형',NULL),
 ('DELIVERY_CHANNEL','발송채널',NULL),('BANK_CODE','은행/카드사코드','attr1=BANK|CARD'),
 ('CLAIM_TYPE','청구유형',NULL),('ACCIDENT_TYPE','사고유형',NULL),('RECEIPT_CHANNEL','접수채널',NULL),('CLAIM_STATUS','청구상태',NULL),
 ('CLAIM_COVERAGE_RESULT','청구담보사정결과',NULL),('REJECTION_REASON','부지급사유',NULL),('DOCUMENT_TYPE','청구서류유형',NULL),
 ('CLAIM_ASSESSMENT_TYPE','보험금심사유형',NULL),('CLAIM_ASSESSMENT_RESULT','보험금심사결과',NULL),
 ('INVESTIGATION_TYPE','사고조사유형',NULL),('INVESTIGATION_RESULT','사고조사결과',NULL),
 ('CLAIM_PAYMENT_TYPE','보험금지급유형',NULL),('CLAIM_PAYMENT_STATUS','보험금지급상태',NULL),
 ('COMMISSION_TYPE','수수료유형',NULL),('COMMISSION_PAYMENT_STATUS','수수료지급상태',NULL),
 ('TREATY_TYPE','재보험특약유형',NULL),('CESSION_STATUS','출재상태',NULL),('SETTLEMENT_STATUS','정산상태',NULL),
 ('ACCOUNT_TYPE','계정유형',NULL),('PROFITABILITY_BUCKET','IFRS17수익성구분',NULL),('MEASUREMENT_MODEL','IFRS17측정모형',NULL),
 ('SOURCE_SYSTEM','회계소스시스템',NULL),('CONTACT_CHANNEL','상담채널',NULL),('CONTACT_CATEGORY','상담유형',NULL),
 ('COMPLAINT_TYPE','민원유형',NULL),('COMPLAINT_CHANNEL','민원접수경로',NULL),('COMPLAINT_STATUS','민원처리상태',NULL),('SEVERITY','중요도',NULL),
 ('AUDIT_ACTION','감사행위유형',NULL),('PDA_ACCESS_TYPE','개인정보접근유형',NULL),('PDA_PURPOSE','개인정보접근목적',NULL),
 ('USER_ROLE','사용자역할',NULL),('USER_STATUS','사용자상태',NULL),('JOB_STATUS','배치실행상태',NULL),
 ('ACCESS_CHANNEL','접속채널',NULL),('ONLINE_ACCOUNT_STATUS','온라인회원상태',NULL),('LOGIN_METHOD','로그인방법',NULL),('LOGIN_RESULT','로그인결과',NULL),
 ('VERIFY_PURPOSE','본인인증목적',NULL),('VERIFY_METHOD','본인인증수단',NULL),('VERIFY_RESULT','본인인증결과',NULL),
 ('QUOTE_STATUS','보험료설계상태',NULL),('DRAFT_STEP','온라인청약단계',NULL),('DRAFT_STATUS','온라인청약진행상태',NULL),
 ('SIGN_DOCUMENT_TYPE','전자서명문서',NULL),('INQUIRY_STATUS','문의처리상태',NULL),('NOTIFICATION_TYPE','알림유형',NULL),('NOTICE_CATEGORY','공지유형',NULL),
 ('PRODUCT_DOCUMENT_TYPE','상품공시문서유형',NULL),('CERTIFICATE_TYPE','증명서유형',NULL),('ANSWER_TYPE','고지답변형식',NULL),
 ('PAYMENT_PURPOSE','온라인결제목적',NULL),('PAYMENT_TXN_METHOD','온라인결제수단',NULL),('PAYMENT_TXN_STATUS','온라인결제상태',NULL),('BUSINESS_DAY_STATUS','영업상태',NULL);

INSERT INTO common.code (code_group_id, code, code_name, code_name_eng, sort_order, attr1)
SELECT g, c, n, e, row_number() OVER (PARTITION BY g ORDER BY ord), a
FROM (VALUES
 ('CUSTOMER_TYPE','01','개인','Individual',1,NULL),('CUSTOMER_TYPE','02','법인','Corporate',2,NULL),
 ('GENDER','M','남성','Male',1,NULL),('GENDER','F','여성','Female',2,NULL),
 ('MARITAL_STATUS','01','미혼','Single',1,NULL),('MARITAL_STATUS','02','기혼','Married',2,NULL),('MARITAL_STATUS','03','이혼','Divorced',3,NULL),('MARITAL_STATUS','04','사별','Widowed',4,NULL),
 ('INCOME_BAND','01','3천만원 미만','< 30M',1,NULL),('INCOME_BAND','02','3천~5천만원','30M-50M',2,NULL),('INCOME_BAND','03','5천~8천만원','50M-80M',3,NULL),('INCOME_BAND','04','8천만~1.2억원','80M-120M',4,NULL),('INCOME_BAND','05','1.2억원 이상','>= 120M',5,NULL),
 ('VIP_GRADE','01','일반','Standard',1,NULL),('VIP_GRADE','02','실버','Silver',2,NULL),('VIP_GRADE','03','골드','Gold',3,NULL),('VIP_GRADE','04','플래티넘','Platinum',4,NULL),
 ('CUSTOMER_STATUS','01','정상','Active',1,NULL),('CUSTOMER_STATUS','02','휴면','Dormant',2,NULL),('CUSTOMER_STATUS','03','사망','Deceased',3,NULL),('CUSTOMER_STATUS','04','거래종료','Closed',4,NULL),
 ('ADDRESS_TYPE','01','자택','Home',1,NULL),('ADDRESS_TYPE','02','직장','Work',2,NULL),('ADDRESS_TYPE','03','우편물수령지','Mailing',3,NULL),
 ('CONTACT_TYPE','01','휴대폰','Mobile',1,NULL),('CONTACT_TYPE','02','자택전화','Home phone',2,NULL),('CONTACT_TYPE','03','직장전화','Work phone',3,NULL),('CONTACT_TYPE','04','이메일','Email',4,NULL),
 ('CONSENT_TYPE','01','개인(신용)정보 수집·이용','Personal data collection/use',1,NULL),('CONSENT_TYPE','02','마케팅 활용','Marketing',2,NULL),('CONSENT_TYPE','03','제3자 제공','Third-party sharing',3,NULL),('CONSENT_TYPE','04','민감정보(건강) 처리','Sensitive(health) data',4,NULL),('CONSENT_TYPE','05','전자문서 수신','Electronic documents',5,NULL),
 ('CONSENT_CHANNEL','01','서면','Paper',1,NULL),('CONSENT_CHANNEL','02','전자서명','e-Signature',2,NULL),('CONSENT_CHANNEL','03','ARS','ARS',3,NULL),('CONSENT_CHANNEL','04','모바일앱','Mobile app',4,NULL),('CONSENT_CHANNEL','05','홈페이지','Web',5,NULL),
 ('RELATION_TYPE','01','배우자','Spouse',1,NULL),('RELATION_TYPE','02','자녀','Child',2,NULL),('RELATION_TYPE','03','부모','Parent',3,NULL),('RELATION_TYPE','04','형제자매','Sibling',4,NULL),('RELATION_TYPE','05','법정대리인','Legal guardian',5,NULL),
 ('CUST_CHANGE_TYPE','01','성명','Name',1,NULL),('CUST_CHANGE_TYPE','02','주소','Address',2,NULL),('CUST_CHANGE_TYPE','03','연락처','Contact',3,NULL),('CUST_CHANGE_TYPE','04','직업','Occupation',4,NULL),('CUST_CHANGE_TYPE','05','상태','Status',5,NULL),('CUST_CHANGE_TYPE','06','동의','Consent',6,NULL),
 ('CUST_CHANGE_CHANNEL','01','콜센터','Call center',1,NULL),('CUST_CHANGE_CHANNEL','02','모바일앱','Mobile app',2,NULL),('CUST_CHANGE_CHANNEL','03','홈페이지','Web',3,NULL),('CUST_CHANGE_CHANNEL','04','지점','Branch',4,NULL),('CUST_CHANGE_CHANNEL','05','배치(공공데이터연계)','Batch',5,NULL),
 ('JOB_CODE','A01','사무직','Office worker',1,'1'),('JOB_CODE','A02','전문직(의사·변호사·회계사)','Professional',2,'1'),('JOB_CODE','A03','교육직','Education',3,'1'),
 ('JOB_CODE','B01','판매/서비스직','Sales/Service',4,'2'),('JOB_CODE','B02','자영업','Self-employed',5,'2'),('JOB_CODE','C01','생산/기술직','Manufacturing/Technical',6,'3'),
 ('JOB_CODE','C02','운전직','Driver',7,'3'),('JOB_CODE','D01','건설/현장직','Construction',8,'4'),('JOB_CODE','D02','경비/보안','Security',9,'3'),
 ('JOB_CODE','E01','고위험직(광업·어업·소방)','High-risk',10,'5'),('JOB_CODE','F01','학생','Student',11,'1'),('JOB_CODE','F02','주부','Homemaker',12,'1'),
 ('JOB_CODE','F03','무직/은퇴','Unemployed/Retired',13,'1'),('JOB_CODE','F04','군인','Military',14,'3'),('JOB_CODE','G01','농림축산업','Agriculture',15,'3'),
 ('JOB_CODE','H01','예술/스포츠','Arts/Sports',16,'3'),('JOB_CODE','I01','의료종사자(간호·의료기사)','Healthcare worker',17,'2'),('JOB_CODE','J01','IT/연구개발','IT/R&D',18,'1'),
 ('JOB_CODE','K01','금융/보험','Finance/Insurance',19,'1'),('JOB_CODE','L01','공무원','Civil servant',20,'1'),
 ('REGION_GROUP','01','수도권','Capital area',1,NULL),('REGION_GROUP','02','충청권','Chungcheong',2,NULL),('REGION_GROUP','03','호남권','Honam',3,NULL),('REGION_GROUP','04','영남권','Yeongnam',4,NULL),('REGION_GROUP','05','강원권','Gangwon',5,NULL),('REGION_GROUP','06','제주권','Jeju',6,NULL),
 ('PRODUCT_CATEGORY','01','종신','Whole life',1,NULL),('PRODUCT_CATEGORY','02','정기','Term life',2,NULL),('PRODUCT_CATEGORY','03','CI/건강','CI/Health',3,NULL),('PRODUCT_CATEGORY','04','암','Cancer',4,NULL),('PRODUCT_CATEGORY','05','연금','Annuity',5,NULL),('PRODUCT_CATEGORY','06','저축','Savings/Endowment',6,NULL),('PRODUCT_CATEGORY','07','변액','Variable',7,NULL),('PRODUCT_CATEGORY','08','어린이','Children',8,NULL),('PRODUCT_CATEGORY','09','실손의료','Medical indemnity',9,NULL),('PRODUCT_CATEGORY','10','치아/간병','Dental/LTC',10,NULL),('PRODUCT_CATEGORY','11','단체','Group',11,NULL),
 ('PRODUCT_TYPE','01','보장성','Protection',1,NULL),('PRODUCT_TYPE','02','저축성','Savings',2,NULL),('PRODUCT_TYPE','03','변액','Variable',3,NULL),
 ('PRODUCT_STATUS','01','판매중','On sale',1,NULL),('PRODUCT_STATUS','02','판매중지','Withdrawn',2,NULL),('PRODUCT_STATUS','03','개발중','In development',3,NULL),
 ('COVERAGE_TYPE','01','주계약','Main',1,NULL),('COVERAGE_TYPE','02','특약','Rider',2,NULL),
 ('BENEFIT_TYPE','01','사망','Death',1,NULL),('BENEFIT_TYPE','02','진단','Diagnosis',2,NULL),('BENEFIT_TYPE','03','수술','Surgery',3,NULL),('BENEFIT_TYPE','04','입원','Hospitalization',4,NULL),('BENEFIT_TYPE','05','장해','Disability',5,NULL),('BENEFIT_TYPE','06','만기/생존','Maturity/Survival',6,NULL),('BENEFIT_TYPE','07','연금','Annuity',7,NULL),('BENEFIT_TYPE','08','실손의료','Medical indemnity',8,NULL),('BENEFIT_TYPE','09','납입면제','Premium waiver',9,NULL),('BENEFIT_TYPE','10','간병(LTC)','Long-term care',10,NULL),('BENEFIT_TYPE','11','치아','Dental',11,NULL),('BENEFIT_TYPE','12','골절/화상','Fracture/Burn',12,NULL),
 ('BENEFIT_BASIS','01','정액','Fixed amount',1,NULL),('BENEFIT_BASIS','02','실손','Indemnity',2,NULL),('BENEFIT_BASIS','03','일당','Daily benefit',3,NULL),
 ('RISK_TYPE','01','사망률','Mortality',1,NULL),('RISK_TYPE','02','암발생률','Cancer incidence',2,NULL),('RISK_TYPE','03','입원률','Hospitalization rate',3,NULL),('RISK_TYPE','04','수술률','Surgery rate',4,NULL),
 ('UW_RULE_TYPE','01','연령','Age',1,NULL),('UW_RULE_TYPE','02','가입금액한도','Sum assured limit',2,NULL),('UW_RULE_TYPE','03','직업위험','Occupation risk',3,NULL),('UW_RULE_TYPE','04','BMI','BMI',4,NULL),('UW_RULE_TYPE','05','고지사항','Disclosure',5,NULL),('UW_RULE_TYPE','06','누적가입금액','Accumulated sum assured',6,NULL),('UW_RULE_TYPE','07','흡연','Smoking',7,NULL),
 ('UW_ACTION','01','자동승인','Auto approve',1,NULL),('UW_ACTION','02','언더라이터심사','Refer to underwriter',2,NULL),('UW_ACTION','03','의무심사(건강진단)','Medical exam required',3,NULL),('UW_ACTION','04','거절','Decline',4,NULL),
 ('ORG_LEVEL','01','본사','Head office',1,NULL),('ORG_LEVEL','02','사업본부','Division',2,NULL),('ORG_LEVEL','03','지역단','Region',3,NULL),('ORG_LEVEL','04','지점','Branch',4,NULL),
 ('CHANNEL_TYPE','01','전속FC','Tied agent (FC)',1,NULL),('CHANNEL_TYPE','02','GA','General agency',2,NULL),('CHANNEL_TYPE','03','방카슈랑스','Bancassurance',3,NULL),('CHANNEL_TYPE','04','TM','Telemarketing',4,NULL),('CHANNEL_TYPE','05','온라인/다이렉트','Online/Direct',5,NULL),('CHANNEL_TYPE','06','법인영업','Corporate sales',6,NULL),
 ('AGENT_STATUS','01','활동','Active',1,NULL),('AGENT_STATUS','02','휴직','On leave',2,NULL),('AGENT_STATUS','03','해촉','Terminated',3,NULL),
 ('AGENT_GRADE','01','신인','Rookie',1,NULL),('AGENT_GRADE','02','일반','Regular',2,NULL),('AGENT_GRADE','03','우수','Senior',3,NULL),('AGENT_GRADE','04','MDRT','MDRT',4,NULL),
 ('ASSIGNMENT_REASON','01','신규위촉','New appointment',1,NULL),('ASSIGNMENT_REASON','02','조직개편','Reorganization',2,NULL),('ASSIGNMENT_REASON','03','전보','Transfer',3,NULL),('ASSIGNMENT_REASON','04','승격','Promotion',4,NULL),
 ('TARGET_TYPE','01','신계약건수','New policies',1,NULL),('TARGET_TYPE','02','월납환산초회보험료','Monthly-equivalent first premium',2,NULL),('TARGET_TYPE','03','13회차유지율','13th-month persistency',3,NULL),
 ('PAYMENT_FREQUENCY','01','월납','Monthly',1,NULL),('PAYMENT_FREQUENCY','02','3월납','Quarterly',2,NULL),('PAYMENT_FREQUENCY','03','6월납','Semi-annual',3,NULL),('PAYMENT_FREQUENCY','04','연납','Annual',4,NULL),('PAYMENT_FREQUENCY','05','일시납','Single',5,NULL),
 ('PAYMENT_METHOD','01','자동이체','Bank transfer',1,NULL),('PAYMENT_METHOD','02','신용카드','Credit card',2,NULL),('PAYMENT_METHOD','03','지로','Giro',3,NULL),('PAYMENT_METHOD','04','가상계좌','Virtual account',4,NULL),('PAYMENT_METHOD','05','급여이체','Payroll deduction',5,NULL),
 ('APPLICATION_STATUS','01','접수','Received',1,NULL),('APPLICATION_STATUS','02','심사중','Under review',2,NULL),('APPLICATION_STATUS','03','승낙','Accepted',3,NULL),('APPLICATION_STATUS','04','조건부승낙','Accepted with conditions',4,NULL),('APPLICATION_STATUS','05','거절','Declined',5,NULL),('APPLICATION_STATUS','06','철회','Withdrawn',6,NULL),('APPLICATION_STATUS','07','취소','Cancelled',7,NULL),
 ('DISCLOSURE_QUESTION','Q01','최근 3개월 내 의사 진찰·검사·투약','Consult/medication in last 3 months',1,NULL),('DISCLOSURE_QUESTION','Q02','최근 1년 내 추가검사(재검사)','Re-examination in last year',2,NULL),('DISCLOSURE_QUESTION','Q03','최근 5년 내 입원·수술','Hospitalization/surgery in 5 years',3,NULL),('DISCLOSURE_QUESTION','Q04','최근 5년 내 10대 질병 진단','Major disease in 5 years',4,NULL),('DISCLOSURE_QUESTION','Q05','현재 복용 중인 약물','Current medication',5,NULL),('DISCLOSURE_QUESTION','Q06','흡연 여부','Smoking',6,NULL),('DISCLOSURE_QUESTION','Q07','음주 습관','Drinking',7,NULL),('DISCLOSURE_QUESTION','Q08','위험 직업·취미','Hazardous occupation/hobby',8,NULL),('DISCLOSURE_QUESTION','Q09','장애 여부(2018.10 폐지)','Disability (abolished)',9,NULL),('DISCLOSURE_QUESTION','Q10','해외 체류 계획','Overseas stay plan',10,NULL),('DISCLOSURE_QUESTION','Q11','키·몸무게','Height and weight',11,NULL),
 ('EXAM_TYPE','01','방문검진(간호사)','Paramedical visit',1,NULL),('EXAM_TYPE','02','병원검진','Hospital exam',2,NULL),('EXAM_TYPE','03','건강검진결과 제출','Submitted checkup result',3,NULL),
 ('EXAM_RESULT','01','정상','Normal',1,NULL),('EXAM_RESULT','02','경계','Borderline',2,NULL),('EXAM_RESULT','03','이상소견','Abnormal',3,NULL),
 ('UW_DECISION_TYPE','01','자동심사','Automatic',1,NULL),('UW_DECISION_TYPE','02','언더라이터심사','Underwriter',2,NULL),('UW_DECISION_TYPE','03','의무심사','Medical',3,NULL),
 ('UW_DECISION_CODE','01','표준체 승낙','Standard',1,NULL),('UW_DECISION_CODE','02','할증 승낙','Rated (loading)',2,NULL),('UW_DECISION_CODE','03','부담보 승낙','Exclusion',3,NULL),('UW_DECISION_CODE','04','조건부(감액) 승낙','Reduced sum assured',4,NULL),('UW_DECISION_CODE','05','거절','Declined',5,NULL),('UW_DECISION_CODE','06','보류(추가서류)','Pending documents',6,NULL),('UW_DECISION_CODE','07','연기','Postponed',7,NULL),
 ('POLICY_STATUS','01','정상(유지)','In force',1,NULL),('POLICY_STATUS','02','납입완료','Paid-up',2,NULL),('POLICY_STATUS','03','실효','Lapsed',3,NULL),('POLICY_STATUS','04','해지','Surrendered',4,NULL),('POLICY_STATUS','05','만기','Matured',5,NULL),('POLICY_STATUS','06','소멸(사망)','Terminated by death',6,NULL),('POLICY_STATUS','07','청약철회/취소','Withdrawn/Cancelled',7,NULL),
 ('TERMINATION_REASON','01','임의해지','Voluntary surrender',1,NULL),('TERMINATION_REASON','02','실효후해지','Surrender after lapse',2,NULL),('TERMINATION_REASON','03','만기','Maturity',3,NULL),('TERMINATION_REASON','04','사망','Death',4,NULL),('TERMINATION_REASON','05','청약철회','Withdrawal',5,NULL),('TERMINATION_REASON','06','고지의무위반','Non-disclosure',6,NULL),
 ('PARTY_ROLE','01','계약자','Policyholder',1,NULL),('PARTY_ROLE','02','주피보험자','Main insured',2,NULL),('PARTY_ROLE','03','종피보험자','Secondary insured',3,NULL),('PARTY_ROLE','04','사망수익자','Death beneficiary',4,NULL),('PARTY_ROLE','05','만기/생존수익자','Maturity beneficiary',5,NULL),('PARTY_ROLE','06','지정대리청구인','Designated claimant',6,NULL),('PARTY_ROLE','07','친권자/법정대리인','Legal guardian',7,NULL),
 ('RELATION_TO_INSURED','01','본인','Self',1,NULL),('RELATION_TO_INSURED','02','배우자','Spouse',2,NULL),('RELATION_TO_INSURED','03','자녀','Child',3,NULL),('RELATION_TO_INSURED','04','부모','Parent',4,NULL),('RELATION_TO_INSURED','05','형제자매','Sibling',5,NULL),('RELATION_TO_INSURED','06','법정상속인','Legal heir',6,NULL),('RELATION_TO_INSURED','07','기타','Other',7,NULL),
 ('COVERAGE_STATUS','01','유효','Active',1,NULL),('COVERAGE_STATUS','02','해지','Cancelled',2,NULL),('COVERAGE_STATUS','03','소멸','Terminated',3,NULL),('COVERAGE_STATUS','04','만기','Expired',4,NULL),
 ('POLICY_CHANGE_TYPE','01','계약자변경','Policyholder change',1,NULL),('POLICY_CHANGE_TYPE','02','수익자변경','Beneficiary change',2,NULL),('POLICY_CHANGE_TYPE','03','납입방법변경','Payment method change',3,NULL),('POLICY_CHANGE_TYPE','04','자동이체계좌변경','Bank account change',4,NULL),('POLICY_CHANGE_TYPE','05','보험료감액','Premium reduction',5,NULL),('POLICY_CHANGE_TYPE','06','특약해지','Rider cancellation',6,NULL),('POLICY_CHANGE_TYPE','07','부활','Reinstatement',7,NULL),('POLICY_CHANGE_TYPE','08','주소/연락처변경','Address/contact change',8,NULL),('POLICY_CHANGE_TYPE','09','납입주기변경','Payment frequency change',9,NULL),('POLICY_CHANGE_TYPE','10','연금개시신청','Annuity commencement',10,NULL),('POLICY_CHANGE_TYPE','11','증권재발행','Policy reissue',11,NULL),('POLICY_CHANGE_TYPE','12','담보추가','Rider addition',12,NULL),
 ('CHANGE_STATUS','01','접수','Received',1,NULL),('CHANGE_STATUS','02','처리완료','Completed',2,NULL),('CHANGE_STATUS','03','반려','Rejected',3,NULL),('CHANGE_STATUS','04','취소','Cancelled',4,NULL),
 ('REQUEST_CHANNEL','01','콜센터','Call center',1,NULL),('REQUEST_CHANNEL','02','모바일앱','Mobile app',2,NULL),('REQUEST_CHANNEL','03','홈페이지','Web',3,NULL),('REQUEST_CHANNEL','04','지점','Branch',4,NULL),('REQUEST_CHANNEL','05','설계사','Agent',5,NULL),
 ('LOAN_STATUS','01','정상','Normal',1,NULL),('LOAN_STATUS','02','완제','Repaid',2,NULL),('LOAN_STATUS','03','연체','Overdue',3,NULL),('LOAN_STATUS','04','상계처리','Offset',4,NULL),
 ('LOAN_TXN_TYPE','01','대출실행','Disbursement',1,NULL),('LOAN_TXN_TYPE','02','원금상환','Principal repayment',2,NULL),('LOAN_TXN_TYPE','03','이자납입','Interest payment',3,NULL),('LOAN_TXN_TYPE','04','이자원가산입','Interest capitalization',4,NULL),('LOAN_TXN_TYPE','05','상계','Offset',5,NULL),
 ('SURRENDER_TYPE','01','임의해지','Voluntary',1,NULL),('SURRENDER_TYPE','02','실효후해지','After lapse',2,NULL),('SURRENDER_TYPE','03','청약철회','Withdrawal',3,NULL),('SURRENDER_TYPE','04','품질보증해지','Quality guarantee',4,NULL),('SURRENDER_TYPE','05','고지의무위반해지','Non-disclosure',5,NULL),
 ('SURRENDER_REASON','01','경제적사유','Financial',1,NULL),('SURRENDER_REASON','02','타상품가입','Replacement',2,NULL),('SURRENDER_REASON','03','보장불필요','No longer needed',3,NULL),('SURRENDER_REASON','04','불만','Dissatisfaction',4,NULL),('SURRENDER_REASON','05','기타','Other',5,NULL),
 ('REINSTATEMENT_STATUS','01','신청','Requested',1,NULL),('REINSTATEMENT_STATUS','02','승인','Approved',2,NULL),('REINSTATEMENT_STATUS','03','거절','Declined',3,NULL),
 ('PAYMENT_STATUS','01','수납완료','Paid',1,NULL),('PAYMENT_STATUS','02','미납','Unpaid',2,NULL),('PAYMENT_STATUS','03','부분납','Partially paid',3,NULL),('PAYMENT_STATUS','04','납입면제','Waived',4,NULL),('PAYMENT_STATUS','05','유예','Deferred',5,NULL),('PAYMENT_STATUS','06','환급/취소','Refunded/Cancelled',6,NULL),
 ('REFUND_TYPE','01','과납환급','Overpayment',1,NULL),('REFUND_TYPE','02','청약철회환급','Withdrawal refund',2,NULL),('REFUND_TYPE','03','계약무효환급','Void contract refund',3,NULL),('REFUND_TYPE','04','감액환급','Reduction refund',4,NULL),
 ('REFUND_STATUS','01','요청','Requested',1,NULL),('REFUND_STATUS','02','지급완료','Paid',2,NULL),('REFUND_STATUS','03','반려','Rejected',3,NULL),
 ('NOTICE_TYPE','01','납입안내','Payment reminder',1,NULL),('NOTICE_TYPE','02','납입최고(독촉)','Demand notice',2,NULL),('NOTICE_TYPE','03','실효예고','Lapse warning',3,NULL),('NOTICE_TYPE','04','실효통지','Lapse notice',4,NULL),
 ('DELIVERY_CHANNEL','01','우편','Mail',1,NULL),('DELIVERY_CHANNEL','02','SMS','SMS',2,NULL),('DELIVERY_CHANNEL','03','이메일','Email',3,NULL),('DELIVERY_CHANNEL','04','알림톡','KakaoTalk notice',4,NULL),
 ('BANK_CODE','004','KB국민은행','KB Kookmin',1,'BANK'),('BANK_CODE','011','NH농협은행','NH Nonghyup',2,'BANK'),('BANK_CODE','020','우리은행','Woori',3,'BANK'),('BANK_CODE','081','하나은행','Hana',4,'BANK'),('BANK_CODE','088','신한은행','Shinhan',5,'BANK'),('BANK_CODE','003','IBK기업은행','IBK',6,'BANK'),('BANK_CODE','023','SC제일은행','SC First',7,'BANK'),('BANK_CODE','032','부산은행','Busan',8,'BANK'),('BANK_CODE','031','iM뱅크(대구은행)','iM Bank',9,'BANK'),('BANK_CODE','034','광주은행','Gwangju',10,'BANK'),('BANK_CODE','039','경남은행','Kyongnam',11,'BANK'),('BANK_CODE','037','전북은행','Jeonbuk',12,'BANK'),('BANK_CODE','035','제주은행','Jeju',13,'BANK'),('BANK_CODE','071','우체국','Korea Post',14,'BANK'),('BANK_CODE','045','새마을금고','MG',15,'BANK'),('BANK_CODE','048','신협','CU',16,'BANK'),('BANK_CODE','089','케이뱅크','K bank',17,'BANK'),('BANK_CODE','090','카카오뱅크','Kakao Bank',18,'BANK'),('BANK_CODE','092','토스뱅크','Toss Bank',19,'BANK'),
 ('BANK_CODE','C01','신한카드','Shinhan Card',20,'CARD'),('BANK_CODE','C02','삼성카드','Samsung Card',21,'CARD'),('BANK_CODE','C03','현대카드','Hyundai Card',22,'CARD'),('BANK_CODE','C04','KB국민카드','KB Card',23,'CARD'),('BANK_CODE','C05','롯데카드','Lotte Card',24,'CARD'),('BANK_CODE','C06','하나카드','Hana Card',25,'CARD'),('BANK_CODE','C07','우리카드','Woori Card',26,'CARD'),('BANK_CODE','C08','BC카드','BC Card',27,'CARD'),
 ('CLAIM_TYPE','01','사망','Death',1,NULL),('CLAIM_TYPE','02','진단','Diagnosis',2,NULL),('CLAIM_TYPE','03','수술','Surgery',3,NULL),('CLAIM_TYPE','04','입원','Hospitalization',4,NULL),('CLAIM_TYPE','05','장해','Disability',5,NULL),('CLAIM_TYPE','06','만기','Maturity',6,NULL),('CLAIM_TYPE','07','생존/축하금','Survival benefit',7,NULL),('CLAIM_TYPE','08','연금','Annuity',8,NULL),('CLAIM_TYPE','09','실손의료','Medical indemnity',9,NULL),('CLAIM_TYPE','10','납입면제','Premium waiver',10,NULL),
 ('ACCIDENT_TYPE','01','질병','Disease',1,NULL),('ACCIDENT_TYPE','02','상해(재해)','Accident',2,NULL),('ACCIDENT_TYPE','03','교통사고','Traffic accident',3,NULL),('ACCIDENT_TYPE','04','만기/생존','Maturity/Survival',4,NULL),
 ('RECEIPT_CHANNEL','01','모바일앱','Mobile app',1,NULL),('RECEIPT_CHANNEL','02','콜센터','Call center',2,NULL),('RECEIPT_CHANNEL','03','방문','Visit',3,NULL),('RECEIPT_CHANNEL','04','팩스/우편','Fax/Mail',4,NULL),('RECEIPT_CHANNEL','05','설계사','Agent',5,NULL),('RECEIPT_CHANNEL','06','홈페이지','Web',6,NULL),
 ('CLAIM_STATUS','01','접수','Received',1,NULL),('CLAIM_STATUS','02','심사중','Under assessment',2,NULL),('CLAIM_STATUS','03','조사중','Under investigation',3,NULL),('CLAIM_STATUS','04','지급결정','Approved',4,NULL),('CLAIM_STATUS','05','지급완료','Paid',5,NULL),('CLAIM_STATUS','06','부지급','Declined',6,NULL),('CLAIM_STATUS','07','일부지급','Partially paid',7,NULL),('CLAIM_STATUS','08','취하','Withdrawn',8,NULL),
 ('CLAIM_COVERAGE_RESULT','01','지급','Payable',1,NULL),('CLAIM_COVERAGE_RESULT','02','일부지급','Partially payable',2,NULL),('CLAIM_COVERAGE_RESULT','03','부지급','Not payable',3,NULL),('CLAIM_COVERAGE_RESULT','04','면책','Excluded',4,NULL),
 ('REJECTION_REASON','01','면책기간','Waiting period',1,NULL),('REJECTION_REASON','02','고지의무위반','Non-disclosure',2,NULL),('REJECTION_REASON','03','보장범위외','Not covered',3,NULL),('REJECTION_REASON','04','서류미비','Missing documents',4,NULL),('REJECTION_REASON','05','중복청구','Duplicate claim',5,NULL),
 ('DOCUMENT_TYPE','01','보험금청구서','Claim form',1,NULL),('DOCUMENT_TYPE','02','진단서','Medical certificate',2,NULL),('DOCUMENT_TYPE','03','진료비영수증','Medical receipt',3,NULL),('DOCUMENT_TYPE','04','입퇴원확인서','Admission/discharge cert.',4,NULL),('DOCUMENT_TYPE','05','수술확인서','Surgery cert.',5,NULL),('DOCUMENT_TYPE','06','사망진단서','Death certificate',6,NULL),('DOCUMENT_TYPE','07','가족관계증명서','Family relation cert.',7,NULL),('DOCUMENT_TYPE','08','신분증','ID',8,NULL),('DOCUMENT_TYPE','09','통장사본','Bank account copy',9,NULL),('DOCUMENT_TYPE','10','기타','Other',10,NULL),
 ('CLAIM_ASSESSMENT_TYPE','01','자동심사','Automatic',1,NULL),('CLAIM_ASSESSMENT_TYPE','02','심사자심사','Adjuster',2,NULL),('CLAIM_ASSESSMENT_TYPE','03','의료자문','Medical advice',3,NULL),('CLAIM_ASSESSMENT_TYPE','04','손해사정','Loss adjusting',4,NULL),
 ('CLAIM_ASSESSMENT_RESULT','01','지급','Pay',1,NULL),('CLAIM_ASSESSMENT_RESULT','02','일부지급','Partial pay',2,NULL),('CLAIM_ASSESSMENT_RESULT','03','부지급','Decline',3,NULL),('CLAIM_ASSESSMENT_RESULT','04','추가조사','Investigate',4,NULL),('CLAIM_ASSESSMENT_RESULT','05','보류','Hold',5,NULL),
 ('INVESTIGATION_TYPE','01','현장조사','Field',1,NULL),('INVESTIGATION_TYPE','02','의료기록조사','Medical records',2,NULL),('INVESTIGATION_TYPE','03','특별조사(SIU)','SIU',3,NULL),('INVESTIGATION_TYPE','04','외부위탁조사','Outsourced',4,NULL),
 ('INVESTIGATION_RESULT','01','이상없음','No issue',1,NULL),('INVESTIGATION_RESULT','02','고지의무위반','Non-disclosure',2,NULL),('INVESTIGATION_RESULT','03','보험사기의심','Suspected fraud',3,NULL),('INVESTIGATION_RESULT','04','사고경위불일치','Inconsistent facts',4,NULL),('INVESTIGATION_RESULT','05','진행중','In progress',5,NULL),
 ('CLAIM_PAYMENT_TYPE','01','보험금','Benefit',1,NULL),('CLAIM_PAYMENT_TYPE','02','가지급금','Advance payment',2,NULL),('CLAIM_PAYMENT_TYPE','03','지연이자','Delay interest',3,NULL),('CLAIM_PAYMENT_TYPE','04','추가지급','Additional payment',4,NULL),('CLAIM_PAYMENT_TYPE','05','환수','Recovery',5,NULL),
 ('CLAIM_PAYMENT_STATUS','01','지급완료','Paid',1,NULL),('CLAIM_PAYMENT_STATUS','02','지급실패','Failed',2,NULL),('CLAIM_PAYMENT_STATUS','03','반환','Returned',3,NULL),
 ('COMMISSION_TYPE','01','초년도(신계약)수수료','First-year commission',1,NULL),('COMMISSION_TYPE','02','계속(유지)수수료','Renewal commission',2,NULL),('COMMISSION_TYPE','03','유지율보너스','Persistency bonus',3,NULL),('COMMISSION_TYPE','04','환수','Clawback',4,NULL),
 ('COMMISSION_PAYMENT_STATUS','01','계산','Calculated',1,NULL),('COMMISSION_PAYMENT_STATUS','02','확정','Confirmed',2,NULL),('COMMISSION_PAYMENT_STATUS','03','지급완료','Paid',3,NULL),('COMMISSION_PAYMENT_STATUS','04','보류','Held',4,NULL),
 ('TREATY_TYPE','01','비례-Quota Share','Quota share',1,NULL),('TREATY_TYPE','02','비례-Surplus','Surplus',2,NULL),('TREATY_TYPE','03','비비례-XoL','Excess of loss',3,NULL),('TREATY_TYPE','04','임의재보험','Facultative',4,NULL),
 ('CESSION_STATUS','01','유효','Active',1,NULL),('CESSION_STATUS','02','종료','Terminated',2,NULL),
 ('SETTLEMENT_STATUS','01','산출','Calculated',1,NULL),('SETTLEMENT_STATUS','02','확정','Confirmed',2,NULL),('SETTLEMENT_STATUS','03','정산완료','Settled',3,NULL),
 ('ACCOUNT_TYPE','01','자산','Asset',1,NULL),('ACCOUNT_TYPE','02','부채','Liability',2,NULL),('ACCOUNT_TYPE','03','자본','Equity',3,NULL),('ACCOUNT_TYPE','04','수익','Revenue',4,NULL),('ACCOUNT_TYPE','05','비용','Expense',5,NULL),
 ('PROFITABILITY_BUCKET','01','수익성계약','Profitable',1,NULL),('PROFITABILITY_BUCKET','02','손실부담계약','Onerous',2,NULL),('PROFITABILITY_BUCKET','03','기타(손실전환가능)','Other',3,NULL),
 ('MEASUREMENT_MODEL','GMM','일반모형','General measurement model',1,NULL),('MEASUREMENT_MODEL','PAA','보험료배분접근법','Premium allocation approach',2,NULL),('MEASUREMENT_MODEL','VFA','변동수수료접근법','Variable fee approach',3,NULL),
 ('SOURCE_SYSTEM','BILLING','수납','Billing',1,NULL),('SOURCE_SYSTEM','CLAIM','보험금지급','Claims',2,NULL),('SOURCE_SYSTEM','COMMISSION','수수료','Commission',3,NULL),('SOURCE_SYSTEM','REINSURANCE','재보험','Reinsurance',4,NULL),('SOURCE_SYSTEM','ACTUARIAL','계리','Actuarial',5,NULL),('SOURCE_SYSTEM','LOAN','약관대출','Policy loan',6,NULL),('SOURCE_SYSTEM','GL','총계정원장','General ledger',7,NULL),
 ('CONTACT_CHANNEL','01','콜센터 인바운드','Inbound call',1,NULL),('CONTACT_CHANNEL','02','콜센터 아웃바운드','Outbound call',2,NULL),('CONTACT_CHANNEL','03','챗봇','Chatbot',3,NULL),('CONTACT_CHANNEL','04','채팅상담','Live chat',4,NULL),('CONTACT_CHANNEL','05','방문(고객플라자)','Walk-in',5,NULL),('CONTACT_CHANNEL','06','모바일앱','Mobile app',6,NULL),('CONTACT_CHANNEL','07','이메일','Email',7,NULL),('CONTACT_CHANNEL','08','설계사','Agent',8,NULL),('CONTACT_CHANNEL','09','홈페이지(1:1문의)','Web inquiry',9,NULL),
 ('CONTACT_CATEGORY','01','계약조회','Policy inquiry',1,NULL),('CONTACT_CATEGORY','02','보험료납입/이체','Premium/transfer',2,NULL),('CONTACT_CATEGORY','03','보험금청구','Claim',3,NULL),('CONTACT_CATEGORY','04','계약변경','Policy change',4,NULL),('CONTACT_CATEGORY','05','해지/환급금','Surrender',5,NULL),('CONTACT_CATEGORY','06','대출','Loan',6,NULL),('CONTACT_CATEGORY','07','상품문의','Product inquiry',7,NULL),('CONTACT_CATEGORY','08','불만/민원','Complaint',8,NULL),('CONTACT_CATEGORY','09','주소/연락처변경','Address/contact change',9,NULL),('CONTACT_CATEGORY','10','증명서발급','Certificate issuance',10,NULL),
 ('COMPLAINT_TYPE','01','불완전판매','Mis-selling',1,NULL),('COMPLAINT_TYPE','02','보험금 지급지연/부지급','Claim delay/denial',2,NULL),('COMPLAINT_TYPE','03','계약변경 처리','Policy change handling',3,NULL),('COMPLAINT_TYPE','04','보험료 이체오류','Premium transfer error',4,NULL),('COMPLAINT_TYPE','05','상담불친절','Service attitude',5,NULL),('COMPLAINT_TYPE','06','개인정보','Personal data',6,NULL),
 ('COMPLAINT_CHANNEL','01','당사접수','Direct',1,NULL),('COMPLAINT_CHANNEL','02','금융감독원','FSS',2,NULL),('COMPLAINT_CHANNEL','03','소비자원','KCA',3,NULL),('COMPLAINT_CHANNEL','04','온라인','Online',4,NULL),
 ('COMPLAINT_STATUS','01','접수','Received',1,NULL),('COMPLAINT_STATUS','02','처리중','In progress',2,NULL),('COMPLAINT_STATUS','03','완료','Completed',3,NULL),('COMPLAINT_STATUS','04','이관','Transferred',4,NULL),
 ('SEVERITY','01','일반','Normal',1,NULL),('SEVERITY','02','중요','Important',2,NULL),('SEVERITY','03','긴급','Urgent',3,NULL),
 ('AUDIT_ACTION','SELECT','조회','Select',1,NULL),('AUDIT_ACTION','INSERT','입력','Insert',2,NULL),('AUDIT_ACTION','UPDATE','수정','Update',3,NULL),('AUDIT_ACTION','DELETE','삭제','Delete',4,NULL),('AUDIT_ACTION','LOGIN','로그인','Login',5,NULL),('AUDIT_ACTION','LOGOUT','로그아웃','Logout',6,NULL),('AUDIT_ACTION','EXPORT','다운로드','Export',7,NULL),('AUDIT_ACTION','PRINT','출력','Print',8,NULL),
 ('PDA_ACCESS_TYPE','01','조회','View',1,NULL),('PDA_ACCESS_TYPE','02','다운로드','Download',2,NULL),('PDA_ACCESS_TYPE','03','출력','Print',3,NULL),('PDA_ACCESS_TYPE','04','수정','Modify',4,NULL),('PDA_ACCESS_TYPE','05','삭제','Delete',5,NULL),
 ('PDA_PURPOSE','01','계약업무','Policy administration',1,NULL),('PDA_PURPOSE','02','보험금심사','Claims assessment',2,NULL),('PDA_PURPOSE','03','고객상담','Customer service',3,NULL),('PDA_PURPOSE','04','마케팅','Marketing',4,NULL),('PDA_PURPOSE','05','감사/검사','Audit',5,NULL),
 ('USER_ROLE','UNDERWRITER','인수심사자','Underwriter',1,NULL),('USER_ROLE','CLAIM_ADJUSTER','보상심사자','Claims adjuster',2,NULL),('USER_ROLE','CS_AGENT','상담원','CS agent',3,NULL),('USER_ROLE','ACCOUNTANT','회계담당','Accountant',4,NULL),('USER_ROLE','ACTUARY','계리담당','Actuary',5,NULL),('USER_ROLE','ADMIN','시스템관리자','Administrator',6,NULL),('USER_ROLE','BRANCH_STAFF','지점직원','Branch staff',7,NULL),('USER_ROLE','INVESTIGATOR','사고조사자','Investigator',8,NULL),
 ('USER_STATUS','01','재직','Active',1,NULL),('USER_STATUS','02','휴직','On leave',2,NULL),('USER_STATUS','03','퇴직','Resigned',3,NULL),
 ('JOB_STATUS','01','성공','Success',1,NULL),('JOB_STATUS','02','실패','Failed',2,NULL),('JOB_STATUS','03','실행중','Running',3,NULL),
 -- 디지털채널
 ('ACCESS_CHANNEL','01','PC웹','PC web',1,NULL),('ACCESS_CHANNEL','02','모바일웹','Mobile web',2,NULL),('ACCESS_CHANNEL','03','모바일앱','Mobile app',3,NULL),
 ('ONLINE_ACCOUNT_STATUS','01','정상','Active',1,NULL),('ONLINE_ACCOUNT_STATUS','02','잠금','Locked',2,NULL),('ONLINE_ACCOUNT_STATUS','03','휴면','Dormant',3,NULL),('ONLINE_ACCOUNT_STATUS','04','탈퇴','Withdrawn',4,NULL),
 ('LOGIN_METHOD','01','아이디·비밀번호','ID/Password',1,NULL),('LOGIN_METHOD','02','간편비밀번호','PIN',2,NULL),('LOGIN_METHOD','03','생체인증','Biometric',3,NULL),('LOGIN_METHOD','04','간편인증서','Simple certificate',4,NULL),('LOGIN_METHOD','05','체험 로그인','Demo login',5,NULL),
 ('LOGIN_RESULT','00','성공','Success',1,NULL),('LOGIN_RESULT','01','비밀번호 불일치','Wrong password',2,NULL),('LOGIN_RESULT','02','계정 잠김','Account locked',3,NULL),
 ('VERIFY_PURPOSE','01','회원가입','Sign-up',1,NULL),('VERIFY_PURPOSE','02','보험청약','Application',2,NULL),('VERIFY_PURPOSE','03','보험금청구','Claim',3,NULL),('VERIFY_PURPOSE','04','계약변경','Policy change',4,NULL),('VERIFY_PURPOSE','05','대출·해지','Loan/Surrender',5,NULL),
 ('VERIFY_METHOD','01','휴대폰','Mobile phone',1,NULL),('VERIFY_METHOD','02','공동인증서','Joint certificate',2,NULL),('VERIFY_METHOD','03','간편인증서','Simple certificate',3,NULL),
 ('VERIFY_RESULT','01','성공','Success',1,NULL),('VERIFY_RESULT','02','실패','Failed',2,NULL),
 ('QUOTE_STATUS','01','계산','Calculated',1,NULL),('QUOTE_STATUS','02','저장','Saved',2,NULL),('QUOTE_STATUS','03','청약전환','Converted',3,NULL),('QUOTE_STATUS','04','만료','Expired',4,NULL),
 ('DRAFT_STEP','1','가입자정보','Applicant',1,NULL),('DRAFT_STEP','2','계약 전 알릴의무','Disclosure',2,NULL),('DRAFT_STEP','3','약관·서명','Terms & signature',3,NULL),('DRAFT_STEP','4','심사결과','Decision',4,NULL),('DRAFT_STEP','5','초회보험료','First premium',5,NULL),('DRAFT_STEP','6','가입완료','Completed',6,NULL),
 ('DRAFT_STATUS','01','작성중','In progress',1,NULL),('DRAFT_STATUS','02','제출완료','Submitted',2,NULL),('DRAFT_STATUS','03','중단','Abandoned',3,NULL),
 ('SIGN_DOCUMENT_TYPE','01','청약서','Application form',1,NULL),('SIGN_DOCUMENT_TYPE','02','계약 전 알릴의무 확인','Disclosure',2,NULL),('SIGN_DOCUMENT_TYPE','03','상품설명서 확인','Product summary',3,NULL),('SIGN_DOCUMENT_TYPE','04','약관 수령','Terms received',4,NULL),
 ('SIGN_DOCUMENT_TYPE','05','보전신청서','Policy change form',5,NULL),('SIGN_DOCUMENT_TYPE','06','보험금청구서','Claim form',6,NULL),('SIGN_DOCUMENT_TYPE','07','대출약정서','Loan agreement',7,NULL),('SIGN_DOCUMENT_TYPE','08','해지신청서','Surrender form',8,NULL),
 ('INQUIRY_STATUS','01','답변 대기','Open',1,NULL),('INQUIRY_STATUS','02','답변 완료','Answered',2,NULL),
 ('NOTIFICATION_TYPE','01','청약','Application',1,NULL),('NOTIFICATION_TYPE','02','납입','Payment',2,NULL),('NOTIFICATION_TYPE','03','보험금','Claim',3,NULL),('NOTIFICATION_TYPE','04','계약관리','Policy',4,NULL),('NOTIFICATION_TYPE','05','문의답변','Inquiry',5,NULL),
 ('NOTICE_CATEGORY','01','안내','General',1,NULL),('NOTICE_CATEGORY','02','상품','Product',2,NULL),('NOTICE_CATEGORY','03','시스템','System',3,NULL),('NOTICE_CATEGORY','04','소비자보호','Consumer protection',4,NULL),
 ('PRODUCT_DOCUMENT_TYPE','01','보험약관','Policy terms',1,NULL),('PRODUCT_DOCUMENT_TYPE','02','상품요약서','Product summary',2,NULL),('PRODUCT_DOCUMENT_TYPE','03','사업방법서','Business methods',3,NULL),('PRODUCT_DOCUMENT_TYPE','04','상품설명서','Product guide',4,NULL),
 ('CERTIFICATE_TYPE','01','보험증권','Policy certificate',1,NULL),('CERTIFICATE_TYPE','02','보험료 납입증명서','Premium payment certificate',2,NULL),('CERTIFICATE_TYPE','03','보험가입확인서','Coverage confirmation',3,NULL),('CERTIFICATE_TYPE','04','해약환급금 확인서','Surrender value statement',4,NULL),
 ('ANSWER_TYPE','01','예/아니오','Yes/No',1,NULL),('ANSWER_TYPE','02','수치 입력','Number',2,NULL),
 ('PAYMENT_PURPOSE','01','초회보험료','First premium',1,NULL),('PAYMENT_PURPOSE','02','계속보험료','Renewal premium',2,NULL),('PAYMENT_PURPOSE','03','부활보험료','Reinstatement',3,NULL),('PAYMENT_PURPOSE','04','약관대출 상환','Loan repayment',4,NULL),
 ('PAYMENT_TXN_METHOD','01','계좌이체','Bank transfer',1,NULL),('PAYMENT_TXN_METHOD','02','신용카드','Credit card',2,NULL),('PAYMENT_TXN_METHOD','03','간편결제','Easy pay',3,NULL),
 ('PAYMENT_TXN_STATUS','01','승인','Approved',1,NULL),('PAYMENT_TXN_STATUS','02','실패','Failed',2,NULL),('PAYMENT_TXN_STATUS','03','취소','Cancelled',3,NULL),
 ('BUSINESS_DAY_STATUS','01','영업중','Open',1,NULL),('BUSINESS_DAY_STATUS','02','마감','Closed',2,NULL)
) v(g, c, n, e, ord, a);

-- ============================================================================
-- 2. 행정구역 (시도/시군구 229개, zip_prefix = 우편번호 앞 2자리 대표값)
-- ============================================================================
INSERT INTO common.region (region_code, sido_name, sigungu_name, region_group, zip_prefix)
SELECT code, sido, sigungu, grp, zp FROM (VALUES
 ('11110','서울특별시','종로구','01','03'),('11140','서울특별시','중구','01','04'),('11170','서울특별시','용산구','01','04'),('11200','서울특별시','성동구','01','04'),('11215','서울특별시','광진구','01','04'),
 ('11230','서울특별시','동대문구','01','02'),('11260','서울특별시','중랑구','01','02'),('11290','서울특별시','성북구','01','02'),('11305','서울특별시','강북구','01','01'),('11320','서울특별시','도봉구','01','01'),
 ('11350','서울특별시','노원구','01','01'),('11380','서울특별시','은평구','01','03'),('11410','서울특별시','서대문구','01','03'),('11440','서울특별시','마포구','01','03'),('11470','서울특별시','양천구','01','07'),
 ('11500','서울특별시','강서구','01','07'),('11530','서울특별시','구로구','01','08'),('11545','서울특별시','금천구','01','08'),('11560','서울특별시','영등포구','01','07'),('11590','서울특별시','동작구','01','06'),
 ('11620','서울특별시','관악구','01','08'),('11650','서울특별시','서초구','01','06'),('11680','서울특별시','강남구','01','06'),('11710','서울특별시','송파구','01','05'),('11740','서울특별시','강동구','01','05'),
 ('26110','부산광역시','중구','04','48'),('26140','부산광역시','서구','04','49'),('26170','부산광역시','동구','04','48'),('26200','부산광역시','영도구','04','49'),('26230','부산광역시','부산진구','04','47'),
 ('26260','부산광역시','동래구','04','47'),('26290','부산광역시','남구','04','48'),('26320','부산광역시','북구','04','46'),('26350','부산광역시','해운대구','04','48'),('26380','부산광역시','사하구','04','49'),
 ('26410','부산광역시','금정구','04','46'),('26440','부산광역시','강서구','04','46'),('26470','부산광역시','연제구','04','47'),('26500','부산광역시','수영구','04','48'),('26530','부산광역시','사상구','04','46'),('26710','부산광역시','기장군','04','46'),
 ('27110','대구광역시','중구','04','41'),('27140','대구광역시','동구','04','41'),('27170','대구광역시','서구','04','41'),('27200','대구광역시','남구','04','42'),('27230','대구광역시','북구','04','41'),
 ('27260','대구광역시','수성구','04','42'),('27290','대구광역시','달서구','04','42'),('27710','대구광역시','달성군','04','43'),('27720','대구광역시','군위군','04','43'),
 ('28110','인천광역시','중구','01','22'),('28140','인천광역시','동구','01','22'),('28177','인천광역시','미추홀구','01','22'),('28185','인천광역시','연수구','01','21'),('28200','인천광역시','남동구','01','21'),
 ('28237','인천광역시','부평구','01','21'),('28245','인천광역시','계양구','01','21'),('28260','인천광역시','서구','01','22'),('28710','인천광역시','강화군','01','23'),('28720','인천광역시','옹진군','01','23'),
 ('29110','광주광역시','동구','03','61'),('29140','광주광역시','서구','03','61'),('29155','광주광역시','남구','03','61'),('29170','광주광역시','북구','03','61'),('29200','광주광역시','광산구','03','62'),
 ('30110','대전광역시','동구','02','34'),('30140','대전광역시','중구','02','34'),('30170','대전광역시','서구','02','35'),('30200','대전광역시','유성구','02','34'),('30230','대전광역시','대덕구','02','34'),
 ('31110','울산광역시','중구','04','44'),('31140','울산광역시','남구','04','44'),('31170','울산광역시','동구','04','44'),('31200','울산광역시','북구','04','44'),('31710','울산광역시','울주군','04','45'),
 ('36110','세종특별자치시','세종시','02','30'),
 ('41110','경기도','수원시','01','16'),('41130','경기도','성남시','01','13'),('41150','경기도','의정부시','01','11'),('41170','경기도','안양시','01','14'),('41190','경기도','부천시','01','14'),
 ('41210','경기도','광명시','01','14'),('41220','경기도','평택시','01','17'),('41250','경기도','동두천시','01','11'),('41270','경기도','안산시','01','15'),('41280','경기도','고양시','01','10'),
 ('41290','경기도','과천시','01','13'),('41310','경기도','구리시','01','11'),('41360','경기도','남양주시','01','12'),('41370','경기도','오산시','01','18'),('41390','경기도','시흥시','01','15'),
 ('41410','경기도','군포시','01','15'),('41430','경기도','의왕시','01','16'),('41450','경기도','하남시','01','12'),('41460','경기도','용인시','01','17'),('41480','경기도','파주시','01','10'),
 ('41500','경기도','이천시','01','17'),('41550','경기도','안성시','01','17'),('41570','경기도','김포시','01','10'),('41590','경기도','화성시','01','18'),('41610','경기도','광주시','01','12'),
 ('41630','경기도','양주시','01','11'),('41650','경기도','포천시','01','11'),('41670','경기도','여주시','01','12'),('41800','경기도','연천군','01','11'),('41820','경기도','가평군','01','12'),('41830','경기도','양평군','01','12'),
 ('51110','강원특별자치도','춘천시','05','24'),('51130','강원특별자치도','원주시','05','26'),('51150','강원특별자치도','강릉시','05','25'),('51170','강원특별자치도','동해시','05','25'),('51190','강원특별자치도','태백시','05','26'),
 ('51210','강원특별자치도','속초시','05','24'),('51230','강원특별자치도','삼척시','05','25'),('51720','강원특별자치도','홍천군','05','25'),('51730','강원특별자치도','횡성군','05','25'),('51750','강원특별자치도','영월군','05','26'),
 ('51760','강원특별자치도','평창군','05','25'),('51770','강원특별자치도','정선군','05','26'),('51780','강원특별자치도','철원군','05','24'),('51790','강원특별자치도','화천군','05','24'),('51800','강원특별자치도','양구군','05','24'),
 ('51810','강원특별자치도','인제군','05','24'),('51820','강원특별자치도','고성군','05','24'),('51830','강원특별자치도','양양군','05','25'),
 ('43110','충청북도','청주시','02','28'),('43130','충청북도','충주시','02','27'),('43150','충청북도','제천시','02','27'),('43720','충청북도','보은군','02','28'),('43730','충청북도','옥천군','02','29'),
 ('43740','충청북도','영동군','02','29'),('43745','충청북도','증평군','02','27'),('43750','충청북도','진천군','02','27'),('43760','충청북도','괴산군','02','28'),('43770','충청북도','음성군','02','27'),('43800','충청북도','단양군','02','27'),
 ('44130','충청남도','천안시','02','31'),('44150','충청남도','공주시','02','32'),('44180','충청남도','보령시','02','33'),('44200','충청남도','아산시','02','31'),('44210','충청남도','서산시','02','31'),
 ('44230','충청남도','논산시','02','32'),('44250','충청남도','계룡시','02','32'),('44270','충청남도','당진시','02','31'),('44710','충청남도','금산군','02','32'),('44760','충청남도','부여군','02','33'),
 ('44770','충청남도','서천군','02','33'),('44790','충청남도','청양군','02','33'),('44800','충청남도','홍성군','02','32'),('44810','충청남도','예산군','02','32'),('44825','충청남도','태안군','02','32'),
 ('52110','전북특별자치도','전주시','03','54'),('52130','전북특별자치도','군산시','03','54'),('52140','전북특별자치도','익산시','03','54'),('52180','전북특별자치도','정읍시','03','56'),('52190','전북특별자치도','남원시','03','55'),
 ('52210','전북특별자치도','김제시','03','54'),('52710','전북특별자치도','완주군','03','55'),('52720','전북특별자치도','진안군','03','55'),('52730','전북특별자치도','무주군','03','55'),('52740','전북특별자치도','장수군','03','55'),
 ('52750','전북특별자치도','임실군','03','55'),('52770','전북특별자치도','순창군','03','56'),('52790','전북특별자치도','고창군','03','56'),('52800','전북특별자치도','부안군','03','56'),
 ('46110','전라남도','목포시','03','58'),('46130','전라남도','여수시','03','59'),('46150','전라남도','순천시','03','57'),('46170','전라남도','나주시','03','58'),('46230','전라남도','광양시','03','57'),
 ('46710','전라남도','담양군','03','57'),('46720','전라남도','곡성군','03','57'),('46730','전라남도','구례군','03','57'),('46770','전라남도','고흥군','03','59'),('46780','전라남도','보성군','03','59'),
 ('46790','전라남도','화순군','03','58'),('46800','전라남도','장흥군','03','59'),('46810','전라남도','강진군','03','59'),('46820','전라남도','해남군','03','59'),('46830','전라남도','영암군','03','58'),
 ('46840','전라남도','무안군','03','58'),('46860','전라남도','함평군','03','57'),('46870','전라남도','영광군','03','57'),('46880','전라남도','장성군','03','57'),('46890','전라남도','완도군','03','59'),
 ('46900','전라남도','진도군','03','58'),('46910','전라남도','신안군','03','58'),
 ('47110','경상북도','포항시','04','37'),('47130','경상북도','경주시','04','38'),('47150','경상북도','김천시','04','39'),('47170','경상북도','안동시','04','36'),('47190','경상북도','구미시','04','39'),
 ('47210','경상북도','영주시','04','36'),('47230','경상북도','영천시','04','38'),('47250','경상북도','상주시','04','37'),('47280','경상북도','문경시','04','36'),('47290','경상북도','경산시','04','38'),
 ('47730','경상북도','의성군','04','37'),('47750','경상북도','청송군','04','37'),('47760','경상북도','영양군','04','36'),('47770','경상북도','영덕군','04','36'),('47820','경상북도','청도군','04','38'),
 ('47830','경상북도','고령군','04','40'),('47840','경상북도','성주군','04','40'),('47850','경상북도','칠곡군','04','39'),('47900','경상북도','예천군','04','36'),('47920','경상북도','봉화군','04','36'),
 ('47930','경상북도','울진군','04','36'),('47940','경상북도','울릉군','04','40'),
 ('48120','경상남도','창원시','04','51'),('48170','경상남도','진주시','04','52'),('48220','경상남도','통영시','04','53'),('48240','경상남도','사천시','04','52'),('48250','경상남도','김해시','04','50'),
 ('48270','경상남도','밀양시','04','50'),('48310','경상남도','거제시','04','53'),('48330','경상남도','양산시','04','50'),('48720','경상남도','의령군','04','52'),('48730','경상남도','함안군','04','52'),
 ('48740','경상남도','창녕군','04','50'),('48820','경상남도','고성군','04','52'),('48840','경상남도','남해군','04','52'),('48850','경상남도','하동군','04','52'),('48860','경상남도','산청군','04','52'),
 ('48870','경상남도','함양군','04','50'),('48880','경상남도','거창군','04','50'),('48890','경상남도','합천군','04','50'),
 ('50110','제주특별자치도','제주시','06','63'),('50130','제주특별자치도','서귀포시','06','63')
) v(code, sido, sigungu, grp, zp);

-- ============================================================================
-- 3. 영업조직 (본사 > 사업본부 6 > 지역단 28 > 지점 224)
-- ============================================================================
INSERT INTO sales.organization (org_id, org_code, org_name, org_level, parent_org_id, channel_type, region_code, open_date, org_status)
VALUES (1, 'HQ000', '클라우드브로생명 본사', '01', NULL, '01', '11680', DATE '1990-03-01', '01');

INSERT INTO sales.organization (org_id, org_code, org_name, org_level, parent_org_id, channel_type, region_code, open_date)
VALUES (2,'DV001','FC영업본부','02',1,'01','11680',DATE '1990-03-01'),
       (3,'DV002','GA영업본부','02',1,'02','11680',DATE '2008-01-01'),
       (4,'DV003','방카슈랑스영업본부','02',1,'03','11140',DATE '2003-09-01'),
       (5,'DV004','TM영업본부','02',1,'04','11530',DATE '2005-01-01'),
       (6,'DV005','디지털영업본부','02',1,'05','11680',DATE '2016-06-01'),
       (7,'DV006','법인영업본부','02',1,'06','11140',DATE '1995-01-01');

-- 지역단
CREATE TEMP TABLE tmp_region_unit (org_id int, org_code text, org_name text, parent_org_id int, channel_type text, sido text[], region_code text);
INSERT INTO tmp_region_unit VALUES
 (11,'RG001','서울강남지역단',2,'01',ARRAY['서울특별시'],'11680'),(12,'RG002','서울강북지역단',2,'01',ARRAY['서울특별시'],'11290'),
 (13,'RG003','서울서부지역단',2,'01',ARRAY['서울특별시'],'11440'),(14,'RG004','경기남부지역단',2,'01',ARRAY['경기도'],'41110'),
 (15,'RG005','경기북부지역단',2,'01',ARRAY['경기도'],'41280'),(16,'RG006','인천지역단',2,'01',ARRAY['인천광역시'],'28200'),
 (17,'RG007','부산경남지역단',2,'01',ARRAY['부산광역시','경상남도','울산광역시'],'26350'),(18,'RG008','대구경북지역단',2,'01',ARRAY['대구광역시','경상북도'],'27260'),
 (19,'RG009','광주전라지역단',2,'01',ARRAY['광주광역시','전라남도','전북특별자치도'],'29140'),(20,'RG010','대전충청지역단',2,'01',ARRAY['대전광역시','충청남도','충청북도','세종특별자치시'],'30170'),
 (21,'RG011','강원지역단',2,'01',ARRAY['강원특별자치도'],'51110'),(22,'RG012','제주지역단',2,'01',ARRAY['제주특별자치도'],'50110'),
 (23,'RG013','GA수도권1지역단',3,'02',NULL,'11680'),(24,'RG014','GA수도권2지역단',3,'02',NULL,'41130'),(25,'RG015','GA중부지역단',3,'02',NULL,'30170'),
 (26,'RG016','GA영남지역단',3,'02',NULL,'26350'),(27,'RG017','GA호남지역단',3,'02',NULL,'29140'),(28,'RG018','GA강원제주지역단',3,'02',NULL,'51110'),
 (29,'RG019','방카은행제휴1지역단',4,'03',NULL,'11140'),(30,'RG020','방카은행제휴2지역단',4,'03',NULL,'11140'),(31,'RG021','방카증권제휴지역단',4,'03',NULL,'11560'),
 (32,'RG022','TM1센터',5,'04',NULL,'11530'),(33,'RG023','TM2센터',5,'04',NULL,'41190'),(34,'RG024','TM3센터',5,'04',NULL,'26230'),
 (35,'RG025','다이렉트영업단',6,'05',NULL,'11680'),
 (36,'RG026','법인영업1지역단',7,'06',NULL,'11140'),(37,'RG027','법인영업2지역단',7,'06',NULL,'26110'),(38,'RG028','법인영업3지역단',7,'06',NULL,'30140');
INSERT INTO sales.organization (org_id, org_code, org_name, org_level, parent_org_id, channel_type, region_code, open_date)
SELECT org_id, org_code, org_name, '03', parent_org_id, channel_type, region_code, gen.rdate(DATE '1995-01-01', DATE '2015-12-31') FROM tmp_region_unit;

-- FC 지점: 지역단 담당 시도의 시군구 이름 사용 (지역단당 최대 12개)
CREATE TEMP TABLE tmp_branch AS
WITH fc AS (
  SELECT ru.org_id AS parent_org_id, ru.channel_type, r.region_code, r.sigungu_name,
         row_number() OVER (PARTITION BY ru.org_id ORDER BY md5(r.region_code || ru.org_code)) AS rn,
         row_number() OVER (PARTITION BY r.region_code ORDER BY ru.org_id) AS dup   -- 서울/경기는 여러 지역단이 공유 → 분배
  FROM tmp_region_unit ru
  JOIN common.region r ON r.sido_name = ANY(ru.sido)
  WHERE ru.channel_type = '01'
),
fc2 AS (
  SELECT *, row_number() OVER (PARTITION BY parent_org_id ORDER BY rn) AS rn2
  FROM fc
  WHERE (parent_org_id NOT IN (11,12,13,14,15))
     OR (parent_org_id = 11 AND dup = 1 AND rn % 3 = 0) OR (parent_org_id = 12 AND dup = 2 AND rn % 3 = 1) OR (parent_org_id = 13 AND dup = 3 AND rn % 3 = 2)
     OR (parent_org_id = 14 AND dup = 1 AND rn % 2 = 0) OR (parent_org_id = 15 AND dup = 2 AND rn % 2 = 1)
)
SELECT parent_org_id, channel_type, region_code,
       regexp_replace(sigungu_name, '(구|시|군)$', '') || '지점' AS org_name
FROM fc2 WHERE rn2 <= 12;
-- 서울/경기 지역단 지점 수 보정: 부족하면 시군구 재사용(N지점)
INSERT INTO tmp_branch
SELECT ru.org_id, ru.channel_type, ru.region_code, replace(ru.org_name, '지역단', '') || g || '지점'
FROM tmp_region_unit ru
CROSS JOIN LATERAL (SELECT generate_series(1, 12 - (SELECT count(*) FROM tmp_branch b WHERE b.parent_org_id = ru.org_id)::int) g) s
WHERE ru.channel_type = '01';
-- 기타 채널 지점
INSERT INTO tmp_branch
SELECT ru.org_id, ru.channel_type, ru.region_code,
       CASE ru.channel_type WHEN '02' THEN replace(ru.org_name,'지역단','') || g || '지점'
                            WHEN '03' THEN replace(ru.org_name,'지역단','') || g || '지점'
                            WHEN '04' THEN ru.org_name || ' ' || g || '팀'
                            WHEN '05' THEN (ARRAY['다이렉트웹센터','다이렉트앱센터'])[g]
                            ELSE replace(ru.org_name,'지역단','') || g || '지점' END
FROM tmp_region_unit ru
CROSS JOIN LATERAL (SELECT generate_series(1, CASE ru.channel_type WHEN '02' THEN 8 WHEN '03' THEN 4 WHEN '04' THEN 3 WHEN '05' THEN 2 ELSE 3 END) g) s
WHERE ru.channel_type <> '01';

INSERT INTO sales.organization (org_id, org_code, org_name, org_level, parent_org_id, channel_type, region_code, open_date)
SELECT 100 + row_number() OVER (ORDER BY parent_org_id, org_name),
       'BR' || lpad((row_number() OVER (ORDER BY parent_org_id, org_name))::text, 3, '0'),
       org_name, '04', parent_org_id, channel_type, region_code, gen.rdate(DATE '2000-01-01', DATE '2018-12-31')
FROM tmp_branch;
SELECT setval(pg_get_serial_sequence('sales.organization', 'org_id'), (SELECT max(org_id) FROM sales.organization));

-- ============================================================================
-- 4. 모집인 (SF 비례, 최소 300명)
-- ============================================================================
-- 온라인 지점에는 사람 모집인을 배정하지 않는다(아래에서 온라인 모집코드를 따로 만든다)
CREATE TEMP TABLE tmp_branch_pool AS
SELECT org_id, channel_type, row_number() OVER (ORDER BY org_id) AS idx FROM sales.organization WHERE org_level = '04' AND channel_type <> '05';

INSERT INTO sales.agent (agent_id, agent_code, agent_name, org_id, channel_type, license_no, variable_license_yn, appointment_date, termination_date,
                         agent_status, agent_grade, birth_date, gender, mobile_no, email, ga_company_name, recruiter_agent_id)
SELECT g, 'AG' || lpad(g::text, 6, '0'),
       CASE WHEN gnd = 'F' THEN np.name_f ELSE np.name_m END,
       b.org_id, b.channel_type,
       'L' || lpad((1000000 + g)::text, 8, '0'),
       CASE WHEN random() < 0.45 THEN 'Y' ELSE 'N' END,
       appt,
       CASE WHEN st = '03' THEN gen.rdate(appt + 90, gen.as_of()) END,
       st,
       (ARRAY['01','02','02','02','03','03','04'])[1 + floor(random()*7)::int],
       (gen.as_of() - (25 + floor(random()*38))::int * 365 - floor(random()*365)::int)::date,
       gnd, gen.phone(),
       'agent' || g || '@cloudbrolife.co.kr',
       CASE WHEN b.channel_type = '02' THEN (ARRAY['지에이코리아','글로벌금융판매','인카금융서비스','에이플러스에셋','피플라이프','한국보험금융','메가','리치앤코','굿리치','KGA에셋'])[1 + floor(random()*10)::int] END,
       CASE WHEN g > 50 AND random() < 0.3 THEN gen.rint(1, g - 1) END
FROM generate_series(1, GREATEST(300, (20000 * :sf)::int)) g
CROSS JOIN LATERAL (SELECT g AS k, CASE WHEN random() < 0.62 THEN 'F' ELSE 'M' END AS gnd,
                           gen.rdate(DATE '2003-01-01', gen.as_of() - 30) AS appt,
                           (ARRAY['01','01','01','01','01','01','01','01','01','01','01','01','01','01','01','02','03','03','03','03'])[1 + floor(random()*20)::int] AS st,
                           1 + floor(random() * (SELECT count(*) FROM tmp_branch_pool))::int AS bidx) x
JOIN tmp_branch_pool b ON b.idx = x.bidx
JOIN gen.name_pool np ON np.id = 1 + (g % 20000);
-- 온라인 모집코드: 고객이 홈페이지·앱에서 직접 가입한 계약에 붙는다. 사람이 아니므로 자격번호·생년월일이 없고 모집수수료도 없다
INSERT INTO sales.agent (agent_id, agent_code, agent_name, org_id, channel_type, appointment_date, agent_status, agent_grade)
SELECT (SELECT max(agent_id) FROM sales.agent) + v.ord, v.code, v.name, o.org_id, '05', DATE '2018-06-01', '01', '02'
FROM (VALUES (1, 'ONLINE-WEB', '온라인 웹', '다이렉트웹센터'), (2, 'ONLINE-APP', '온라인 앱', '다이렉트앱센터')) v(ord, code, name, org_name)
JOIN sales.organization o ON o.org_name = v.org_name;
SELECT setval(pg_get_serial_sequence('sales.agent', 'agent_id'), (SELECT max(agent_id) FROM sales.agent));

INSERT INTO sales.agent_assignment_history (agent_id, org_id, from_date, to_date, reason_code)
SELECT agent_id, org_id, appointment_date, NULL, '01' FROM sales.agent;
-- 소속 이동 50%: 현재 소속(agent.org_id)을 마지막 이력으로 두고, 위촉 당시 소속은 같은 채널의 다른 지점으로 바꾼다
INSERT INTO sales.agent_assignment_history (agent_id, org_id, from_date, to_date, reason_code)
SELECT a.agent_id, a.org_id, gen.rdate(a.appointment_date + 365, LEAST(COALESCE(a.termination_date, gen.as_of()), gen.as_of())), NULL, (ARRAY['02','03','03','04'])[1 + floor(random()*4)::int]
FROM sales.agent a
CROSS JOIN LATERAL (SELECT a.agent_id AS k, random() AS r) x
WHERE a.channel_type <> '05' AND a.appointment_date + 365 < LEAST(COALESCE(a.termination_date, gen.as_of()), gen.as_of()) AND x.r < 0.5;
UPDATE sales.agent_assignment_history h SET to_date = n.from_date - 1, org_id = n.prev_org_id
FROM (SELECT m.agent_id, m.from_date, (SELECT b.org_id FROM tmp_branch_pool b WHERE b.channel_type = a.channel_type AND b.org_id <> a.org_id ORDER BY md5(a.agent_id || '-' || b.org_id) LIMIT 1) AS prev_org_id
        FROM sales.agent_assignment_history m JOIN sales.agent a ON a.agent_id = m.agent_id WHERE m.reason_code <> '01') n
WHERE h.agent_id = n.agent_id AND h.reason_code = '01';

-- 영업목표 (지점 × 2024-01 ~ 2026-12 × 3유형)
INSERT INTO sales.sales_target (org_id, target_month, target_type, target_value)
SELECT o.org_id, m::date, t,
       CASE t WHEN '01' THEN 20 + floor(random()*60) WHEN '02' THEN round(((3 + random()*12) * 1000000)::numeric, 0) ELSE round((80 + random()*12)::numeric, 1) END
FROM sales.organization o
CROSS JOIN generate_series(DATE '2024-01-01', DATE '2026-12-01', interval '1 month') m
CROSS JOIN unnest(ARRAY['01','02','03']) t
WHERE o.org_level = '04';

-- ============================================================================
-- 5. 시스템 사용자 (1,200명)
-- ============================================================================
INSERT INTO common.app_user (user_id, user_name, dept_name, role_code, org_id, email, user_status, last_login_at)
SELECT 'U' || lpad(g::text, 5, '0'),
       CASE WHEN random() < 0.5 THEN np.name_f ELSE np.name_m END,
       CASE r WHEN 'UNDERWRITER' THEN '인수심사부' WHEN 'CLAIM_ADJUSTER' THEN '보험금심사부' WHEN 'CS_AGENT' THEN '고객서비스센터'
              WHEN 'ACCOUNTANT' THEN '회계부' WHEN 'ACTUARY' THEN '계리부' WHEN 'ADMIN' THEN 'IT운영부' WHEN 'INVESTIGATOR' THEN '보험조사부' ELSE '영업지원' END,
       r,
       CASE WHEN r = 'BRANCH_STAFF' THEN b.org_id END,
       'user' || g || '@cloudbrolife.co.kr',
       CASE WHEN random() < 0.95 THEN '01' WHEN random() < 0.5 THEN '02' ELSE '03' END,
       gen.rts(gen.as_of() - 30, gen.as_of())
FROM generate_series(1, 1200) g
JOIN gen.name_pool np ON np.id = 20000 - (g % 20000)
CROSS JOIN LATERAL (SELECT CASE WHEN g <= 120 THEN 'UNDERWRITER' WHEN g <= 270 THEN 'CLAIM_ADJUSTER' WHEN g <= 670 THEN 'CS_AGENT'
                                WHEN g <= 710 THEN 'ACCOUNTANT' WHEN g <= 740 THEN 'ACTUARY' WHEN g <= 760 THEN 'ADMIN'
                                WHEN g <= 800 THEN 'INVESTIGATOR' ELSE 'BRANCH_STAFF' END AS r,
                           1 + floor(random() * (SELECT count(*) FROM tmp_branch_pool))::int AS bidx) x
LEFT JOIN tmp_branch_pool b ON b.idx = x.bidx;

-- ============================================================================
-- 6. 상품 / 담보 / 상품담보구성
-- ============================================================================
INSERT INTO product.product (product_id, product_code, product_name, product_category, product_type, participating_yn, renewable_yn, sales_start_date, sales_end_date, product_status, min_entry_age, max_entry_age, description)
SELECT id, code, name, cat, typ, part, renew, s, e, CASE WHEN e IS NULL THEN '01' ELSE '02' END, mina, maxa, descr FROM (VALUES
 (1,'WL001','(무)클라우드브로 평생든든 종신보험','01','01','N','N',DATE '2016-04-01',NULL,15,70,'언제 사망하더라도 약속한 보험금을 지급하는 기본형 종신보험입니다.'),
 (2,'WL002','(무)클라우드브로 알찬 종신보험(저해지환급형)','01','01','N','N',DATE '2019-04-01',NULL,15,65,'납입기간 중 해약환급금을 줄인 대신 매달 내는 보험료를 낮춘 종신보험입니다.'),
 (3,'WL003','(무)클라우드브로 프리미어 종신보험','01','01','N','N',DATE '2014-01-01',DATE '2022-03-31',20,65,'2022년 3월까지 판매한 종신보험입니다.'),
 (4,'TL001','(무)클라우드브로 정기보험','02','01','N','N',DATE '2017-01-01',NULL,20,60,'정해 둔 기간 동안 사망을 보장하는 순수보장형 정기보험입니다.'),
 (5,'TL002','(무)클라우드브로 가족사랑 정기보험','02','01','N','N',DATE '2020-07-01',NULL,20,60,'자녀가 독립할 때까지 가족의 생활비를 지키는 데 초점을 둔 정기보험입니다.'),
 (6,'CI001','(무)클라우드브로 CI보험','03','01','N','N',DATE '2015-01-01',NULL,15,65,'중대한 암·뇌졸중·급성심근경색증을 진단받으면 보험금을 지급합니다.'),
 (7,'HL001','(무)클라우드브로 건강보험(갱신형)','03','01','N','Y',DATE '2018-01-01',NULL,15,70,'입원과 수술부터 3대 질병 진단까지 폭넓게 담은 갱신형 건강보험입니다.'),
 (8,'HL002','(무)클라우드브로 3대질병 보장보험','03','01','N','N',DATE '2021-04-01',NULL,15,70,'암·뇌혈관질환·심장질환의 진단비와 치료비를 집중해서 보장합니다.'),
 (9,'CA001','(무)클라우드브로 암보험','04','01','N','N',DATE '2016-01-01',NULL,15,70,'암 진단비와 수술비, 항암치료비를 함께 준비하는 암보험입니다.'),
 (10,'CA002','(무)클라우드브로 실속 암보험(비갱신형)','04','01','N','N',DATE '2022-01-01',NULL,15,65,'처음 정한 보험료가 만기까지 오르지 않는 비갱신형 암보험입니다.'),
 (11,'AN001','(무)클라우드브로 연금저축보험(세제적격)','05','02','N','N',DATE '2015-01-01',NULL,15,65,'낸 보험료에 대해 연말정산 세액공제를 받으면서 노후 연금을 준비합니다.'),
 (12,'AN002','(무)클라우드브로 즉시연금보험','05','02','N','N',DATE '2017-01-01',NULL,45,80,'목돈을 맡기고 곧바로 연금을 받기 시작하는 상품입니다.'),
 (13,'AN003','(무)클라우드브로 변액연금보험','07','03','N','N',DATE '2018-04-01',NULL,15,65,'펀드 운용 실적에 따라 연금액이 달라지는 연금보험입니다. 원금 손실이 생길 수 있습니다.'),
 (14,'SV001','(무)클라우드브로 저축보험','06','02','N','N',DATE '2016-01-01',NULL,15,75,'만기까지 유지하면 약속한 목돈을 받는 저축보험입니다.'),
 (15,'SV002','(무)클라우드브로 교육보험','06','02','N','N',DATE '2019-01-01',NULL,0,15,'자녀의 입학과 진학 시기에 맞춰 교육자금을 받는 보험입니다.'),
 (16,'VL001','(무)클라우드브로 변액유니버셜 종신보험','07','03','N','N',DATE '2016-07-01',NULL,15,65,'사망보장과 펀드 투자를 함께 하는 종신보험입니다. 원금 손실이 생길 수 있습니다.'),
 (17,'VL002','(무)클라우드브로 변액적립보험','07','03','N','N',DATE '2020-01-01',NULL,15,70,'펀드에 투자해 장기 목돈을 만드는 보험입니다. 원금 손실이 생길 수 있습니다.'),
 (18,'CH001','(무)클라우드브로 어린이보험(태아형)','08','01','N','N',DATE '2017-01-01',NULL,0,15,'출생 직후부터 필요한 보장을 담은 어린이보험입니다.'),
 (19,'CH002','(무)클라우드브로 자녀사랑 어린이보험','08','01','N','N',DATE '2021-01-01',NULL,0,15,'입원·수술·골절처럼 자라면서 겪는 질병과 사고를 보장하는 어린이보험입니다.'),
 (20,'MD001','(무)클라우드브로 실손의료비보험(4세대)','09','01','N','Y',DATE '2021-07-01',NULL,0,70,'병원에서 실제로 쓴 의료비를 한도 안에서 보장합니다. 1년마다 보험료가 달라질 수 있습니다.'),
 (21,'DT001','(무)클라우드브로 치아보험','10','01','N','N',DATE '2018-01-01',NULL,15,65,'임플란트·브릿지·틀니 같은 보철치료와 충전치료를 보장합니다.'),
 (22,'LT001','(무)클라우드브로 간병보험(LTC)','10','01','N','N',DATE '2019-01-01',NULL,30,75,'장기요양 등급을 받으면 간병에 필요한 자금을 지급합니다.'),
 (23,'SN001','(무)클라우드브로 시니어 건강보험(간편심사)','03','01','N','N',DATE '2020-01-01',NULL,40,80,'세 가지 질문에 해당하지 않으면 지병이 있어도 가입할 수 있는 간편심사 건강보험입니다.'),
 (24,'SN002','(무)클라우드브로 실버 정기보험','02','01','N','N',DATE '2018-01-01',NULL,50,75,'50세부터 75세까지 가입할 수 있는 정기보험입니다.'),
 (25,'GR001','(무)클라우드브로 단체정기보험','11','01','N','Y',DATE '2010-01-01',NULL,15,70,'회사가 임직원을 위해 가입하는 1년 만기 단체정기보험입니다.'),
 (26,'GR002','(무)클라우드브로 단체상해보험','11','01','N','Y',DATE '2010-01-01',NULL,15,70,'임직원이 업무와 일상에서 겪는 상해를 보장하는 1년 만기 단체보험입니다.'),
 (27,'DR001','(무)클라우드브로 다이렉트 정기보험','02','01','N','N',DATE '2018-06-01',NULL,20,60,'온라인에서 직접 가입해 보험료를 낮춘 정기보험입니다. 정해 둔 기간 동안 사망을 보장합니다.'),
 (28,'DR002','(무)클라우드브로 다이렉트 암보험','04','01','N','N',DATE '2019-06-01',NULL,20,65,'온라인에서 직접 가입하는 비갱신형 암보험입니다. 암으로 진단 확정되면 진단비를 한 번에 지급합니다.'),
 (29,'BK001','(무)클라우드브로 방카 저축보험','06','02','N','N',DATE '2016-01-01',NULL,15,75,'은행 창구에서 가입하는 저축보험입니다.'),
 (30,'BK002','(무)클라우드브로 방카 연금보험','05','02','N','N',DATE '2016-01-01',NULL,15,70,'은행 창구에서 가입하는 연금보험입니다.'),
 (31,'PA001','(유)클라우드브로 배당 종신보험','01','01','Y','N',DATE '2012-01-01',DATE '2020-12-31',20,65,'2020년까지 판매한 유배당 종신보험입니다.'),
 (32,'DR003','(무)클라우드브로 다이렉트 건강보험','03','01','N','N',DATE '2020-03-01',NULL,20,60,'암·뇌출혈·급성심근경색증을 하나의 진단비로 묶어 보장하는 온라인 전용 건강보험입니다.'),
 (33,'DR004','(무)클라우드브로 다이렉트 어린이보험','08','01','N','N',DATE '2021-06-01',NULL,0,15,'부모가 온라인에서 직접 가입하는 어린이보험입니다. 진단비와 입원·골절·응급실 비용을 보장합니다.'),
 (34,'DR005','(무)클라우드브로 다이렉트 연금저축보험(세제적격)','05','02','N','N',DATE '2019-09-01',NULL,20,65,'온라인에서 가입하는 연금저축보험입니다. 낸 보험료에 대해 연말정산 세액공제를 받을 수 있습니다.'),
 (35,'DR006','(무)클라우드브로 다이렉트 저축보험','06','02','N','N',DATE '2019-01-01',NULL,20,65,'온라인에서 가입하는 저축보험입니다. 만기까지 유지하면 약속한 목돈을 받습니다.'),
 (36,'DR007','(무)클라우드브로 다이렉트 치아보험','10','01','N','N',DATE '2020-09-01',NULL,20,60,'온라인에서 가입하는 치아보험입니다. 임플란트·브릿지·틀니와 충전치료를 보장합니다.')
) v(id, code, name, cat, typ, part, renew, s, e, mina, maxa, descr);
SELECT setval(pg_get_serial_sequence('product.product', 'product_id'), 36);

-- 상품버전: 판매개시 시점 v1, 이후 개정(2021.04, 2024.04)
INSERT INTO product.product_version (product_id, version_no, version_name, effective_from, effective_to, filing_no, assumed_interest_rate, expense_loading_rate, version_status)
SELECT p.product_id, v.vn,
       CASE v.vn WHEN 1 THEN '최초 판매' ELSE to_char(v.ef, 'YYYY.MM') || ' 개정' END,
       v.ef, v.et,
       'FSS-' || p.product_code || '-' || to_char(v.ef, 'YYYYMM'),
       round((0.0200 + random() * 0.0125)::numeric, 4), round((0.08 + random() * 0.07)::numeric, 4),
       CASE WHEN v.et IS NULL THEN '01' ELSE '02' END
FROM product.product p
CROSS JOIN LATERAL (
    SELECT 1 AS vn, p.sales_start_date AS ef,
           CASE WHEN p.sales_end_date IS NOT NULL AND p.sales_end_date < DATE '2021-04-01' THEN p.sales_end_date
                WHEN p.sales_start_date < DATE '2021-04-01' THEN DATE '2021-03-31'
                WHEN p.sales_start_date < DATE '2024-04-01' THEN DATE '2024-03-31' END AS et
    UNION ALL
    SELECT 2, DATE '2021-04-01', CASE WHEN p.sales_end_date IS NOT NULL AND p.sales_end_date < DATE '2024-04-01' THEN p.sales_end_date ELSE DATE '2024-03-31' END
     WHERE p.sales_start_date < DATE '2021-04-01' AND COALESCE(p.sales_end_date, DATE '9999-12-31') > DATE '2021-04-01'
    UNION ALL
    SELECT CASE WHEN p.sales_start_date < DATE '2021-04-01' THEN 3 ELSE 2 END, DATE '2024-04-01', NULL
     WHERE p.sales_start_date < DATE '2024-04-01' AND p.sales_end_date IS NULL
) v;

-- 담보 마스터
INSERT INTO product.coverage (coverage_code, coverage_name, coverage_type, benefit_type, benefit_basis, waiting_period_days, max_payment_count, renewable_yn, renewal_cycle_years)
SELECT code, name, ctype, btype, basis, wp, mpc, renew, CASE WHEN renew = 'Y' THEN 1 END FROM (VALUES
 ('MAIN_WL','종신 사망보험금','01','01','01',0,1,'N'),('MAIN_WL_LS','종신 사망보험금(저해지환급형)','01','01','01',0,1,'N'),
 ('MAIN_TL','정기 사망보험금','01','01','01',0,1,'N'),('MAIN_CI','CI(중대질병) 진단보험금','01','02','01',90,1,'N'),
 ('MAIN_CA','암 진단보험금(일반암)','01','02','01',90,1,'N'),('MAIN_HL','질병사망·고도장해 보험금','01','01','01',0,1,'N'),
 ('MAIN_AN','연금개시 후 연금월액','01','07','01',0,NULL,'N'),('MAIN_AN_IM','즉시연금 연금월액','01','07','01',0,NULL,'N'),
 ('MAIN_SV','만기보험금(저축)','01','06','01',0,1,'N'),('MAIN_ED','교육자금(학자금) 급부','01','06','01',0,4,'N'),
 ('MAIN_VL','변액 사망보험금','01','01','01',0,1,'N'),('MAIN_VLA','변액 적립금(해약환급금)','01','06','01',0,1,'N'),
 ('MAIN_CH','어린이 종합보장 진단보험금','01','02','01',0,1,'N'),('MAIN_MD','실손 질병입원의료비','01','08','02',0,NULL,'Y'),
 ('MAIN_DT','치아 보철치료비','01','11','01',180,3,'N'),('MAIN_LT','장기요양(간병)연금','01','10','01',0,NULL,'N'),
 ('MAIN_SN','유병자 사망보험금','01','01','01',0,1,'N'),('MAIN_GR','단체 사망보험금','01','01','01',0,1,'Y'),
 ('MAIN_GA','단체 상해사망·후유장해','01','05','01',0,1,'Y'),('MAIN_PA','배당 종신 사망보험금','01','01','01',0,1,'N'),
 ('R_ACC_DEATH','재해사망특약','02','01','01',0,1,'N'),('R_DISAB','재해장해특약(3~100%)','02','05','01',0,NULL,'N'),
 ('R_CANCER','암진단특약(일반암)','02','02','01',90,1,'N'),('R_CANCER_MINOR','유사암진단특약(갑상선·기타피부·제자리·경계성)','02','02','01',90,1,'N'),
 ('R_CANCER_HIGH','고액암진단특약(백혈병·뇌·골수)','02','02','01',90,1,'N'),('R_STROKE','뇌출혈진단특약','02','02','01',0,1,'N'),
 ('R_STROKE_ALL','뇌혈관질환진단특약','02','02','01',0,1,'N'),('R_AMI','급성심근경색증진단특약','02','02','01',0,1,'N'),
 ('R_HEART','허혈성심장질환진단특약','02','02','01',0,1,'N'),('R_CRIT_ILL','3대질병(암·뇌·심) 통합진단특약','02','02','01',90,1,'N'),
 ('R_HOSP_DIS','질병입원일당특약(1일~120일)','02','04','03',0,120,'N'),('R_HOSP_ACC','상해입원일당특약','02','04','03',0,120,'N'),
 ('R_HOSP_GEN','종합병원입원일당특약','02','04','03',0,120,'N'),('R_SURG_1_5','질병수술비특약(1~5종)','02','03','01',0,NULL,'N'),
 ('R_SURG_ACC','상해수술비특약','02','03','01',0,NULL,'N'),('R_SURG_CANCER','암수술비특약','02','03','01',90,NULL,'N'),
 ('R_CANCER_TREAT','항암치료비특약(항암방사선·약물)','02','03','01',90,1,'N'),('R_TARGET_THERAPY','표적항암약물허가치료비특약','02','03','01',90,1,'N'),
 ('R_WAIVER','보험료납입면제특약','02','09','01',0,1,'N'),('R_FRACTURE','골절진단특약','02','12','01',0,NULL,'N'),
 ('R_BURN','화상진단특약','02','12','01',0,NULL,'N'),('R_ER','응급실내원특약','02','04','01',0,NULL,'N'),
 ('R_LTC','장기요양진단특약(1~2등급)','02','10','01',0,1,'N'),('R_DEMENTIA','중증치매진단특약','02','02','01',0,1,'N'),
 ('R_CHILD_CANCER','소아암진단특약','02','02','01',90,1,'N'),('R_CHILD_HOSP','어린이입원일당특약','02','04','03',0,120,'N'),
 ('R_NEWBORN','신생아특정질병특약','02','02','01',0,1,'N'),('R_DENTAL_CONS','치아보존치료특약','02','11','01',90,NULL,'N'),
 ('R_DENTAL_IMPL','임플란트치료특약','02','11','01',180,3,'N'),
 ('R_MD_DIS_IN','실손 질병입원의료비특약','02','08','02',0,NULL,'Y'),('R_MD_ACC_IN','실손 상해입원의료비특약','02','08','02',0,NULL,'Y'),
 ('R_MD_DIS_OUT','실손 질병통원의료비특약','02','08','02',0,NULL,'Y'),('R_MD_ACC_OUT','실손 상해통원의료비특약','02','08','02',0,NULL,'Y'),
 ('R_MD_NONPAY_PT','비급여 도수·체외충격파·증식치료특약','02','08','02',0,50,'Y'),('R_MD_NONPAY_INJ','비급여 주사료특약','02','08','02',0,50,'Y'),
 ('R_MD_NONPAY_MRI','비급여 자기공명영상진단(MRI/MRA)특약','02','08','02',0,NULL,'Y'),
 ('R_PENSION_CONV','연금전환특약','02','07','01',0,NULL,'N'),('R_FAMILY_INCOME','가족생활자금특약(사망 후 월지급)','02','01','01',0,120,'N'),
 ('R_SPOUSE_DEATH','배우자 정기사망특약','02','01','01',0,1,'N'),('R_GROUP_MED','단체 실손의료비특약','02','08','02',0,NULL,'Y'),
 ('MAIN_3D','3대질병(암·뇌출혈·급성심근경색증) 진단보험금','01','02','01',90,1,'N')
) v(code, name, ctype, btype, basis, wp, mpc, renew);
-- 담보 설명: 고객 화면에 그대로 보이는 문구
-- 실손 담보의 자기부담: 급여 20%, 비급여 30%. 통원은 최소 공제액이 있다
UPDATE product.coverage SET self_pay_rate = CASE WHEN coverage_code LIKE 'R_MD_NONPAY%' THEN 30 ELSE 20 END,
       self_pay_min = CASE WHEN coverage_code LIKE 'R_MD_NONPAY%' THEN 30000 WHEN coverage_code LIKE '%OUT' OR coverage_code = 'R_GROUP_MED' THEN 10000 ELSE 0 END
 WHERE benefit_basis = '02';
UPDATE product.coverage c SET description = v.descr FROM (VALUES
 ('MAIN_WL','보험기간 중 사망하면 가입금액을 지급합니다.'),
 ('MAIN_WL_LS','보험기간 중 사망하면 가입금액을 지급합니다. 납입기간 중에 해지하면 환급금이 적거나 없습니다.'),
 ('MAIN_TL','보험기간 중 사망하면 가입금액을 지급합니다. 만기에 돌려받는 돈은 없습니다.'),
 ('MAIN_CI','중대한 암, 중대한 뇌졸중, 중대한 급성심근경색증으로 진단 확정되면 가입금액을 최초 1회 지급합니다.'),
 ('MAIN_CA','암보장개시일 이후 일반암으로 진단 확정되면 가입금액을 최초 1회 지급합니다.'),
 ('MAIN_HL','질병으로 사망하거나 고도장해 상태가 되면 가입금액을 지급합니다.'),
 ('MAIN_AN','연금 개시 후 매달 가입금액만큼 연금을 지급합니다.'),
 ('MAIN_AN_IM','가입한 다음 달부터 매달 가입금액만큼 연금을 지급합니다.'),
 ('MAIN_SV','만기까지 유지하면 가입금액을 지급합니다.'),
 ('MAIN_ED','자녀가 입학·진학하는 시기에 교육자금을 나누어 지급합니다.'),
 ('MAIN_VL','보험기간 중 사망하면 가입금액과 투자 실적에 따른 변동보험금을 지급합니다.'),
 ('MAIN_VLA','투자 실적에 따라 적립금이 늘거나 줄며, 만기에 적립금을 지급합니다.'),
 ('MAIN_CH','약관에서 정한 어린이 주요 질병으로 진단 확정되면 가입금액을 최초 1회 지급합니다.'),
 ('MAIN_MD','질병으로 입원해 실제로 낸 의료비를 한도 안에서 지급합니다.'),
 ('MAIN_DT','임플란트·브릿지·틀니 치료를 받으면 치아 1개당 가입금액을 지급합니다(연간 한도 3개).'),
 ('MAIN_LT','장기요양 1~2등급 판정을 받으면 간병 자금을 지급합니다.'),
 ('MAIN_SN','보험기간 중 사망하면 가입금액을 지급합니다. 유병자도 간편심사로 가입할 수 있습니다.'),
 ('MAIN_GR','재직 중 사망하면 유가족에게 가입금액을 지급합니다.'),
 ('MAIN_GA','상해로 사망하거나 후유장해가 남으면 가입금액을 기준으로 지급합니다.'),
 ('MAIN_PA','보험기간 중 사망하면 가입금액을 지급하고, 이익이 생기면 배당금을 드립니다.'),
 ('MAIN_3D','암, 뇌출혈, 급성심근경색증 가운데 하나로 진단 확정되면 가입금액을 최초 1회 지급합니다.'),
 ('R_ACC_DEATH','재해로 사망하면 주계약 보험금에 더해 가입금액을 지급합니다.'),
 ('R_DISAB','재해로 장해가 남으면 장해지급률에 따라 가입금액의 3~100%를 지급합니다.'),
 ('R_CANCER','암보장개시일 이후 일반암으로 진단 확정되면 가입금액을 지급합니다.'),
 ('R_CANCER_MINOR','갑상선암, 기타피부암, 제자리암, 경계성종양으로 진단 확정되면 지급합니다.'),
 ('R_CANCER_HIGH','백혈병, 뇌암, 골수암처럼 치료비가 많이 드는 암으로 진단 확정되면 추가로 지급합니다.'),
 ('R_STROKE','뇌출혈로 진단 확정되면 가입금액을 지급합니다.'),
 ('R_STROKE_ALL','뇌출혈과 뇌경색을 포함한 뇌혈관질환으로 진단 확정되면 지급합니다.'),
 ('R_AMI','급성심근경색증으로 진단 확정되면 가입금액을 지급합니다.'),
 ('R_HEART','협심증을 포함한 허혈성심장질환으로 진단 확정되면 지급합니다.'),
 ('R_CRIT_ILL','암, 뇌출혈, 급성심근경색증 가운데 하나로 진단 확정되면 가입금액을 지급합니다.'),
 ('R_HOSP_DIS','질병으로 입원하면 1일당 가입금액을 최대 120일까지 지급합니다.'),
 ('R_HOSP_ACC','상해로 입원하면 1일당 가입금액을 최대 120일까지 지급합니다.'),
 ('R_HOSP_GEN','종합병원에 입원하면 1일당 가입금액을 최대 120일까지 추가로 지급합니다.'),
 ('R_SURG_1_5','질병으로 수술을 받으면 수술 종류(1~5종)에 따라 가입금액의 20~100%를 지급합니다.'),
 ('R_SURG_ACC','상해로 수술을 받으면 수술 종류에 따라 지급합니다.'),
 ('R_SURG_CANCER','암 치료를 직접 목적으로 수술을 받을 때마다 지급합니다.'),
 ('R_CANCER_TREAT','항암방사선치료나 항암약물치료를 받으면 최초 1회 지급합니다.'),
 ('R_TARGET_THERAPY','표적항암약물허가치료를 받으면 최초 1회 지급합니다.'),
 ('R_WAIVER','약관에서 정한 질병이나 장해 상태가 되면 이후 보험료를 내지 않아도 보장이 유지됩니다.'),
 ('R_FRACTURE','골절로 진단 확정될 때마다 지급합니다.'),
 ('R_BURN','심재성 2도 이상 화상으로 진단 확정될 때마다 지급합니다.'),
 ('R_ER','응급환자로 응급실 치료를 받을 때마다 지급합니다.'),
 ('R_LTC','장기요양 1~2등급 판정을 받으면 최초 1회 지급합니다.'),
 ('R_DEMENTIA','중증치매로 진단 확정되면 최초 1회 지급합니다.'),
 ('R_CHILD_CANCER','소아암으로 진단 확정되면 추가로 지급합니다.'),
 ('R_CHILD_HOSP','자녀가 입원하면 1일당 가입금액을 최대 120일까지 지급합니다.'),
 ('R_NEWBORN','신생아에게 생기는 특정 질병으로 진단 확정되면 지급합니다.'),
 ('R_DENTAL_CONS','충전치료(레진·인레이)나 크라운치료를 받으면 지급합니다.'),
 ('R_DENTAL_IMPL','임플란트 치료를 받으면 치아 1개당 추가로 지급합니다(연간 한도 3개).'),
 ('R_MD_DIS_IN','질병으로 입원해 실제로 낸 의료비를 한도 안에서 지급합니다.'),
 ('R_MD_ACC_IN','상해로 입원해 실제로 낸 의료비를 한도 안에서 지급합니다.'),
 ('R_MD_DIS_OUT','질병으로 통원하거나 약을 처방받아 낸 의료비를 한도 안에서 지급합니다.'),
 ('R_MD_ACC_OUT','상해로 통원하거나 약을 처방받아 낸 의료비를 한도 안에서 지급합니다.'),
 ('R_MD_NONPAY_PT','비급여 도수치료·체외충격파·증식치료 비용을 연간 50회까지 지급합니다.'),
 ('R_MD_NONPAY_INJ','비급여 주사료를 연간 50회까지 지급합니다.'),
 ('R_MD_NONPAY_MRI','비급여 MRI·MRA 검사비를 한도 안에서 지급합니다.'),
 ('R_PENSION_CONV','종신보험의 해약환급금을 연금으로 바꿔 받을 수 있습니다.'),
 ('R_FAMILY_INCOME','사망하면 유가족에게 생활자금을 매달 지급합니다.'),
 ('R_SPOUSE_DEATH','배우자가 보험기간 중 사망하면 가입금액을 지급합니다.'),
 ('R_GROUP_MED','임직원이 실제로 낸 의료비를 한도 안에서 지급합니다.')
) v(code, descr) WHERE c.coverage_code = v.code;
DO $$ BEGIN
  IF EXISTS (SELECT 1 FROM product.coverage WHERE description IS NULL) THEN RAISE EXCEPTION '설명이 없는 담보가 있습니다'; END IF;
END $$;

-- 상품별 주계약 + 허용 특약 (텍스트 매핑 → product_coverage)
CREATE TEMP TABLE tmp_prod_cov (product_code text, coverage_code text, is_mandatory boolean);
INSERT INTO tmp_prod_cov
SELECT p, unnest(string_to_array(m, ',')), true FROM (VALUES
 ('WL001','MAIN_WL'),('WL002','MAIN_WL_LS'),('WL003','MAIN_WL'),('TL001','MAIN_TL'),('TL002','MAIN_TL'),('CI001','MAIN_CI'),('HL001','MAIN_HL'),('HL002','MAIN_HL'),
 ('CA001','MAIN_CA'),('CA002','MAIN_CA'),('AN001','MAIN_AN'),('AN002','MAIN_AN_IM'),('AN003','MAIN_AN'),('SV001','MAIN_SV'),('SV002','MAIN_ED'),('VL001','MAIN_VL'),
 ('VL002','MAIN_VLA'),('CH001','MAIN_CH'),('CH002','MAIN_CH'),('MD001','MAIN_MD'),('DT001','MAIN_DT'),('LT001','MAIN_LT'),('SN001','MAIN_SN'),('SN002','MAIN_TL'),
 ('GR001','MAIN_GR'),('GR002','MAIN_GA'),('DR001','MAIN_TL'),('DR002','MAIN_CA'),('BK001','MAIN_SV'),('BK002','MAIN_AN'),('PA001','MAIN_PA'),
 ('DR003','MAIN_3D'),('DR004','MAIN_CH'),('DR005','MAIN_AN'),('DR006','MAIN_SV'),('DR007','MAIN_DT')
) v(p, m);
INSERT INTO tmp_prod_cov
SELECT p, unnest(string_to_array(r, ',')), false FROM (VALUES
 ('WL001','R_ACC_DEATH,R_DISAB,R_CANCER,R_STROKE,R_AMI,R_HOSP_DIS,R_SURG_1_5,R_WAIVER,R_FAMILY_INCOME,R_SPOUSE_DEATH,R_PENSION_CONV'),
 ('WL002','R_ACC_DEATH,R_DISAB,R_CANCER,R_CANCER_MINOR,R_STROKE_ALL,R_HEART,R_HOSP_DIS,R_SURG_1_5,R_WAIVER,R_FAMILY_INCOME'),
 ('WL003','R_ACC_DEATH,R_DISAB,R_CANCER,R_STROKE,R_AMI,R_HOSP_DIS,R_WAIVER'),
 ('TL001','R_ACC_DEATH,R_DISAB,R_CANCER,R_STROKE,R_AMI,R_WAIVER,R_FAMILY_INCOME'),
 ('TL002','R_ACC_DEATH,R_DISAB,R_CRIT_ILL,R_WAIVER,R_FAMILY_INCOME,R_SPOUSE_DEATH'),
 ('CI001','R_ACC_DEATH,R_CANCER_HIGH,R_STROKE,R_AMI,R_HOSP_DIS,R_SURG_1_5,R_CANCER_TREAT,R_WAIVER'),
 ('HL001','R_CANCER,R_CANCER_MINOR,R_STROKE_ALL,R_HEART,R_HOSP_DIS,R_HOSP_ACC,R_HOSP_GEN,R_SURG_1_5,R_SURG_ACC,R_FRACTURE,R_ER,R_WAIVER'),
 ('HL002','R_CANCER,R_CANCER_MINOR,R_CANCER_HIGH,R_STROKE_ALL,R_HEART,R_CANCER_TREAT,R_TARGET_THERAPY,R_SURG_CANCER,R_HOSP_DIS,R_WAIVER'),
 ('CA001','R_CANCER_MINOR,R_CANCER_HIGH,R_SURG_CANCER,R_CANCER_TREAT,R_TARGET_THERAPY,R_HOSP_DIS,R_WAIVER'),
 ('CA002','R_CANCER_MINOR,R_CANCER_HIGH,R_SURG_CANCER,R_CANCER_TREAT,R_WAIVER'),
 ('AN001','R_ACC_DEATH,R_WAIVER'),('AN002','R_ACC_DEATH'),('AN003','R_ACC_DEATH,R_WAIVER'),
 ('SV001','R_ACC_DEATH,R_DISAB'),('SV002','R_ACC_DEATH,R_CHILD_HOSP,R_WAIVER'),
 ('VL001','R_ACC_DEATH,R_DISAB,R_CANCER,R_STROKE,R_AMI,R_WAIVER,R_PENSION_CONV'),('VL002','R_ACC_DEATH'),
 ('CH001','R_CHILD_CANCER,R_CHILD_HOSP,R_NEWBORN,R_FRACTURE,R_BURN,R_SURG_1_5,R_ER,R_WAIVER'),
 ('CH002','R_CHILD_CANCER,R_CHILD_HOSP,R_FRACTURE,R_BURN,R_SURG_1_5,R_SURG_ACC,R_ER,R_WAIVER,R_MD_DIS_OUT'),
 ('MD001','R_MD_ACC_IN,R_MD_DIS_OUT,R_MD_ACC_OUT,R_MD_NONPAY_PT,R_MD_NONPAY_INJ,R_MD_NONPAY_MRI'),
 ('DT001','R_DENTAL_CONS,R_DENTAL_IMPL'),('LT001','R_LTC,R_DEMENTIA,R_HOSP_DIS,R_FRACTURE'),
 ('SN001','R_CANCER,R_STROKE_ALL,R_HEART,R_HOSP_DIS,R_SURG_1_5,R_FRACTURE'),('SN002','R_ACC_DEATH,R_FRACTURE,R_HOSP_ACC'),
 ('GR001','R_ACC_DEATH,R_DISAB,R_GROUP_MED'),('GR002','R_HOSP_ACC,R_SURG_ACC,R_FRACTURE,R_GROUP_MED'),
 ('DR001','R_ACC_DEATH,R_CRIT_ILL'),('DR002','R_CANCER_MINOR,R_CANCER_HIGH,R_SURG_CANCER'),
 ('DR003','R_CANCER_MINOR,R_STROKE_ALL,R_HEART,R_HOSP_DIS,R_SURG_1_5'),('DR004','R_CHILD_CANCER,R_CHILD_HOSP,R_FRACTURE,R_BURN,R_ER'),('DR006','R_ACC_DEATH'),('DR007','R_DENTAL_CONS,R_DENTAL_IMPL'),
 ('BK001','R_ACC_DEATH'),('BK002','R_ACC_DEATH,R_WAIVER'),('PA001','R_ACC_DEATH,R_DISAB,R_CANCER,R_HOSP_DIS,R_WAIVER')
) v(p, r);

-- 급부유형별 기본/최소/최대 가입금액 (일당형은 1일 금액, 연금은 월 연금액)
CREATE TABLE gen.sa_default (benefit_type text, benefit_basis text, min_sa numeric, def_sa numeric, max_sa numeric, base_rate numeric, age_slope numeric, age_curve numeric);
INSERT INTO gen.sa_default VALUES
 ('01','01', 10000000, 100000000, 3000000000, 1.00, 0.020, 0.00060),   -- 사망(정액). 최대 30억: 임의재보험(10억 초과) 대상 포함
 ('02','01', 10000000,  30000000,  200000000, 0.45, 0.015, 0.00045),   -- 진단
 ('03','01',  1000000,   3000000,   30000000, 2.50, 0.010, 0.00030),   -- 수술
 ('04','03',    10000,     30000,     100000, 180.0, 0.008, 0.00020),  -- 입원일당
 ('04','01',   100000,    300000,    3000000, 3.00, 0.008, 0.00020),   -- 응급실내원(정액)
 ('05','01', 10000000,  50000000,  500000000, 0.15, 0.005, 0.00010),   -- 장해
 ('06','01', 10000000,  30000000,  500000000, 8.00, 0.000, 0.00000),   -- 만기/생존
 ('07','01',   100000,    500000,    5000000, 600.0, 0.000, 0.00000),  -- 연금 월액
 ('08','02',  5000000,  50000000,  100000000, 0.25, 0.012, 0.00040),   -- 실손(한도)
 ('09','01',  1000000,   1000000,    1000000, 3.00, 0.010, 0.00030),   -- 납입면제(명목)
 ('10','01',  5000000,  20000000,  100000000, 0.60, 0.020, 0.00080),   -- 간병
 ('11','01',   500000,   1000000,    3000000, 6.00, 0.005, 0.00010),   -- 치아
 ('12','01',   500000,   1000000,   10000000, 1.50, 0.003, 0.00005);   -- 골절/화상

-- 담보별 요율 보정계수 (재해사망·유사암 등 저렴한 담보 반영)
CREATE TABLE gen.cov_factor (coverage_code text PRIMARY KEY, factor numeric);
INSERT INTO gen.cov_factor VALUES
 ('MAIN_WL',1.0),('MAIN_WL_LS',0.85),('MAIN_TL',1.0),('MAIN_CI',1.3),('MAIN_CA',1.0),('MAIN_HL',0.5),('MAIN_AN',1.0),('MAIN_AN_IM',1.0),('MAIN_SV',1.0),('MAIN_ED',1.0),
 ('MAIN_VL',1.1),('MAIN_VLA',1.0),('MAIN_CH',4.0),('MAIN_MD',1.0),('MAIN_DT',2.0),('MAIN_LT',1.0),('MAIN_SN',1.6),('MAIN_GR',2.4),('MAIN_GA',0.15),('MAIN_PA',1.05),('MAIN_3D',1.25),
 ('R_ACC_DEATH',0.08),('R_DISAB',0.12),('R_CANCER',1.0),('R_CANCER_MINOR',0.15),('R_CANCER_HIGH',0.2),('R_STROKE',0.5),('R_STROKE_ALL',0.9),('R_AMI',0.45),('R_HEART',0.7),('R_CRIT_ILL',1.3),
 ('R_HOSP_DIS',1.0),('R_HOSP_ACC',0.5),('R_HOSP_GEN',0.6),('R_SURG_1_5',1.0),('R_SURG_ACC',0.5),('R_SURG_CANCER',0.4),('R_CANCER_TREAT',0.6),('R_TARGET_THERAPY',0.4),('R_WAIVER',1.0),
 ('R_FRACTURE',1.0),('R_BURN',0.5),('R_ER',0.3),('R_LTC',0.6),('R_DEMENTIA',0.5),('R_CHILD_CANCER',0.6),('R_CHILD_HOSP',0.7),('R_NEWBORN',0.3),('R_DENTAL_CONS',1.6),('R_DENTAL_IMPL',2.4),
 ('R_MD_DIS_IN',0.6),('R_MD_ACC_IN',0.2),('R_MD_DIS_OUT',0.5),('R_MD_ACC_OUT',0.15),('R_MD_NONPAY_PT',0.4),('R_MD_NONPAY_INJ',0.2),('R_MD_NONPAY_MRI',0.15),
 ('R_PENSION_CONV',0.01),('R_FAMILY_INCOME',0.35),('R_SPOUSE_DEATH',0.5),('R_GROUP_MED',0.3);

-- 다이렉트 상품: 모집수수료가 없어 보험료가 낮고(보장성 20%, 저축성 3%), 비대면이라 가입한도도 낮다
CREATE TABLE gen.product_rate_factor AS
SELECT product_id, CASE WHEN product_code LIKE 'DR%' THEN CASE product_type WHEN '01' THEN 0.80 ELSE 0.97 END ELSE 1.00 END AS factor FROM product.product;
-- 상품마다 실제로 파는 기간 조합: 즉시연금은 일시납만, 세제적격 연금저축은 적립식만 있다
CREATE TABLE gen.term_sold AS
SELECT DISTINCT p.product_id, t.insurance_term, t.payment_term FROM product.product p JOIN gen.term_option t USING (product_category)
 WHERE CASE WHEN p.product_code = 'AN002' THEN t.payment_term = 0 WHEN p.product_name LIKE '%세제적격%' THEN t.payment_term > 0 ELSE true END;
CREATE TABLE gen.direct_limit (benefit_type text PRIMARY KEY, max_sa numeric);
INSERT INTO gen.direct_limit VALUES ('01', 500000000), ('02', 100000000), ('06', 300000000), ('07', 1500000);
-- 실손의료비는 고객이 가입금액을 고르지 않는다. 담보마다 연간 한도가 정해져 있다
CREATE TABLE gen.medical_limit (coverage_code text PRIMARY KEY, limit_sa numeric);
INSERT INTO gen.medical_limit VALUES ('MAIN_MD', 50000000), ('R_MD_ACC_IN', 50000000), ('R_MD_DIS_IN', 50000000), ('R_MD_DIS_OUT', 50000000), ('R_MD_ACC_OUT', 50000000),
 ('R_MD_NONPAY_PT', 3500000), ('R_MD_NONPAY_INJ', 2500000), ('R_MD_NONPAY_MRI', 3000000);

INSERT INTO product.product_coverage (product_version_id, coverage_id, is_mandatory, min_sum_assured, max_sum_assured, default_sum_assured, min_entry_age, max_entry_age, sort_order)
SELECT pv.product_version_id, c.coverage_id, pc.is_mandatory, COALESCE(ml.limit_sa, d.min_sa), COALESCE(ml.limit_sa, CASE WHEN p.product_code LIKE 'DR%' THEN LEAST(d.max_sa, dl.max_sa) ELSE d.max_sa END),
       COALESCE(ml.limit_sa, CASE WHEN p.product_code = 'DR005' THEN 300000 ELSE d.def_sa END),
       p.min_entry_age, p.max_entry_age,
       row_number() OVER (PARTITION BY pv.product_version_id ORDER BY pc.is_mandatory DESC, c.coverage_id)
FROM tmp_prod_cov pc
JOIN product.product p ON p.product_code = pc.product_code
JOIN product.product_version pv ON pv.product_id = p.product_id
JOIN product.coverage c ON c.coverage_code = pc.coverage_code
JOIN gen.sa_default d ON d.benefit_type = c.benefit_type AND d.benefit_basis = c.benefit_basis
LEFT JOIN gen.direct_limit dl ON dl.benefit_type = c.benefit_type
LEFT JOIN gen.medical_limit ml ON ml.coverage_code = c.coverage_code;

-- ============================================================================
-- 7. 보험료율 (상품버전 × 담보 × 성별 × 가입연령(0~75) × 보험기간/납입기간 옵션 × 흡연구분)
-- ============================================================================
INSERT INTO product.premium_rate (product_version_id, coverage_id, gender, entry_age, insurance_term, payment_term, smoker_class, rate_per_1000, effective_from)
SELECT pc.product_version_id, pc.coverage_id, g.gender, a.age, t.insurance_term, t.payment_term, s.smoker_class,
       round((CASE
          -- 저축(만기금 1,000원당 월보험료): 납입기간·보험기간 기반 단순 적립 공식
          WHEN c.benefit_type = '06' THEN CASE WHEN t.payment_term = 0 THEN 1000.0 / power(1.025, t.insurance_term)
                                              ELSE 1000.0 / (t.payment_term * 12 * (1 + 0.012 * t.insurance_term)) END
          -- 연금(월 연금액 1,000원당): 20년 지급 재원 기준
          WHEN c.benefit_type = '07' THEN CASE WHEN t.payment_term = 0 THEN 160000.0 ELSE 240000.0 / (t.payment_term * 12 * 1.3) END
          -- 보장성: 기본요율 × 연령 × 성별 × 보험기간 × 납입기간 × 흡연
          ELSE d.base_rate
              * (0.35 + d.age_slope * a.age + d.age_curve * a.age * a.age)
              * CASE WHEN c.benefit_type = '01' THEN CASE g.gender WHEN 'M' THEN 1.15 ELSE 0.90 END
                     WHEN c.benefit_type = '02' THEN CASE g.gender WHEN 'M' THEN 0.95 ELSE 1.10 END ELSE 1.0 END
              * (CASE t.insurance_term WHEN 999 THEN 1.0 WHEN 30 THEN 0.78 WHEN 20 THEN 0.62 WHEN 15 THEN 0.55 WHEN 10 THEN 0.45 WHEN 5 THEN CASE p.product_category WHEN '09' THEN 0.242 ELSE 0.35 END WHEN 1 THEN 0.10 ELSE 0.30 END)
              * CASE WHEN c.benefit_type = '01' AND t.insurance_term <> 999 THEN 0.30 ELSE 1.0 END   -- 정기(순수보장) 할인
              * CASE WHEN t.payment_term = 0 THEN 12 * LEAST(NULLIF(t.insurance_term, 999), 20) * 0.65
                     WHEN t.payment_term = 1 THEN 1.0
                     ELSE power(20.0 / t.payment_term, 0.85) END
              * CASE s.smoker_class WHEN 'S' THEN 1.35 ELSE 1.0 END
          END * cf.factor * rf.factor * COALESCE(50000000 / ml.limit_sa, 1) * (0.97 + random() * 0.06))::numeric, 4),
       pv.effective_from
FROM product.product_coverage pc
JOIN product.product_version pv ON pv.product_version_id = pc.product_version_id
JOIN product.product p ON p.product_id = pv.product_id
JOIN product.coverage c ON c.coverage_id = pc.coverage_id
JOIN gen.sa_default d ON d.benefit_type = c.benefit_type AND d.benefit_basis = c.benefit_basis
JOIN gen.cov_factor cf ON cf.coverage_code = c.coverage_code
JOIN gen.product_rate_factor rf ON rf.product_id = p.product_id
LEFT JOIN gen.medical_limit ml ON ml.coverage_code = c.coverage_code
JOIN gen.term_sold t ON t.product_id = p.product_id
CROSS JOIN (VALUES ('M'), ('F')) g(gender)
CROSS JOIN generate_series(0, 75) a(age)
CROSS JOIN LATERAL (SELECT unnest(CASE WHEN c.benefit_type IN ('01','02') AND p.product_category NOT IN ('08','11','09') THEN ARRAY['N','S'] ELSE ARRAY['A'] END) AS smoker_class) s
WHERE a.age BETWEEN p.min_entry_age AND p.max_entry_age;

-- 위험률표 (경험생명표 사망률, 암발생률, 입원률, 수술률: 성별 × 0~110세)
INSERT INTO product.risk_rate_table (table_code, gender, age, risk_type, rate_value, effective_from)
SELECT t.code, g.gender, a.age, t.rtype,
       round((CASE t.rtype
                WHEN '01' THEN LEAST(1.0, 0.000017 * exp(0.098 * a.age) * CASE g.gender WHEN 'M' THEN 1.5 ELSE 1.0 END)   -- 40세 남 0.13%, 80세 남 6.5% 수준
                WHEN '02' THEN 0.00010 * exp(0.060 * a.age) * CASE g.gender WHEN 'F' THEN 1.15 ELSE 1.0 END
                WHEN '03' THEN 0.02 + 0.0009 * a.age
                ELSE 0.01 + 0.0006 * a.age END)::numeric, 8),
       DATE '2024-01-01'
FROM (VALUES ('MT10','01'),('CA10','02'),('HP10','03'),('SG10','04')) t(code, rtype)
CROSS JOIN (VALUES ('M'),('F')) g(gender)
CROSS JOIN generate_series(0, 110) a(age);

-- 준비금계수 (상품버전 × 보험기간·납입기간 × 경과년도 1~40)
--   두 비율은 모두 '그때까지 낸 보험료' 대비이고, 해약환급률은 해약공제(사업비 미상각분)를 뺀 값이다.
--   · 실손·단체: 1년 단위 순수보장이라 환급금이 없다
--   · 기간이 정해진 보장성: 중간에 쌓였다가 만기에 0 이 된다
--   · 종신·100세 보장: 해마다 늘어난다. 저해지형(WL002)은 납입기간 동안 표준형의 절반이다
--   · 저축·연금·변액: 이자가 붙어 몇 해 지나면 낸 돈을 넘는다. 사업비가 적은 온라인 상품이 가장 빠르다
INSERT INTO product.reserve_factor (product_version_id, insurance_term, payment_term, policy_year, reserve_rate, surrender_rate)
SELECT pv.product_version_id, t.insurance_term, t.payment_term, y,
       round(GREATEST(0, r.reserve)::numeric, 6), round(GREATEST(0, LEAST(r.reserve, r.surrender))::numeric, 6)
FROM product.product_version pv
JOIN product.product p ON p.product_id = pv.product_id
JOIN gen.term_sold t ON t.product_id = p.product_id
CROSS JOIN generate_series(1, 40) y
CROSS JOIN LATERAL (SELECT GREATEST(0, 1 - y / 7.0) AS unamortized,                                            -- 해약공제는 7년에 걸쳐 없어진다
                           CASE WHEN t.payment_term = 0 THEN 1 ELSE LEAST(y, t.payment_term) / t.payment_term::numeric END AS paid,   -- 낸 비율
                           LEAST(1, y / t.insurance_term::numeric) AS elapsed) k
CROSS JOIN LATERAL (SELECT CASE WHEN t.payment_term = 0 THEN power(1.025, y)                                      -- 낸 돈 1 의 y년 뒤 가치(연 2.5%)
                                ELSE (power(1.025, LEAST(y, t.payment_term)) - 1) / (ln(1.025) * LEAST(y, t.payment_term)) * power(1.025, y - LEAST(y, t.payment_term)) END AS grown) g
CROSS JOIN LATERAL (
    SELECT CASE WHEN p.product_type = '03' THEN g.grown * 0.92
                WHEN p.product_type = '02' THEN g.grown * CASE left(p.product_code, 2) WHEN 'DR' THEN 0.99 WHEN 'BK' THEN 0.975 ELSE 0.965 END
                WHEN p.product_category = '09' THEN 0.05
                WHEN p.product_category = '11' THEN 0.10
                WHEN t.insurance_term < 999 THEN 0.75 * (k.paid - power(k.elapsed, 1.35)) / k.paid + 0.02
                ELSE LEAST(1.05, 0.45 + 0.018 * y) END AS reserve,
           CASE WHEN p.product_type = '03' THEN g.grown * 0.92 - 0.09 * k.unamortized
                WHEN p.product_type = '02' THEN CASE left(p.product_code, 2) WHEN 'DR' THEN g.grown * 0.99 - 0.012 * k.unamortized
                                                                            WHEN 'BK' THEN g.grown * 0.975 - 0.03 * k.unamortized
                                                                            ELSE g.grown * 0.965 - 0.065 * k.unamortized END
                WHEN p.product_category IN ('09','11') THEN 0
                WHEN t.insurance_term < 999 THEN (0.75 * (k.paid - power(k.elapsed, 1.35)) - 1.2 / t.payment_term * k.unamortized) / k.paid
                WHEN p.product_category = '01' THEN (-0.05 + 0.042 * y) * CASE WHEN p.product_code = 'WL002' AND y <= t.payment_term THEN 0.5 ELSE 1 END
                ELSE -0.05 + 0.032 * LEAST(y, 25) - 0.012 * GREATEST(0, y - 25) END AS surrender) r;

-- 인수심사 규칙
INSERT INTO product.underwriting_rule (rule_code, rule_name, product_id, coverage_id, rule_type, condition_json, action_code, priority, effective_from)
SELECT code, name, NULL, NULL, rtype, cond::jsonb, act, pri, DATE '2019-01-01' FROM (VALUES
 ('AGE_MAX_70','가입연령 70세 초과 거절','01','{"field":"entry_age","op":">","value":70}','04',10),
 ('AGE_CHILD_PARENT','15세 미만 피보험자 친권자 동의 확인','01','{"field":"entry_age","op":"<","value":15,"require":"guardian_consent"}','02',20),
 ('SA_DEATH_300M','사망보험금 3억 초과 언더라이터 심사','02','{"benefit_type":"01","field":"sum_assured","op":">","value":300000000}','02',30),
 ('SA_DEATH_500M','사망보험금 5억 초과 의무심사(건강진단)','02','{"benefit_type":"01","field":"sum_assured","op":">","value":500000000}','03',31),
 ('SA_DIAG_100M','진단보험금 1억 초과 언더라이터 심사','02','{"benefit_type":"02","field":"sum_assured","op":">","value":100000000}','02',32),
 ('SA_ACCUM_1B','누적 사망보험금 10억 초과 의무심사','06','{"benefit_type":"01","field":"accumulated_sum_assured","op":">","value":1000000000}','03',35),
 ('JOB_RISK_4','직업위험등급 4 언더라이터 심사','03','{"field":"job_risk_grade","op":">=","value":4}','02',40),
 ('JOB_RISK_5','직업위험등급 5 재해특약 거절','03','{"field":"job_risk_grade","op":"=","value":5,"coverage":"R_ACC_DEATH"}','04',41),
 ('BMI_HIGH','BMI 30 이상 할증 검토','04','{"field":"bmi", "min_age": 19,"op":">=","value":30,"loading_pct":25}','02',50),
 ('BMI_VERY_HIGH','BMI 35 이상 의무심사','04','{"field":"bmi", "min_age": 19,"op":">=","value":35}','03',51),
 ('BMI_LOW','BMI 17 미만 언더라이터 심사','04','{"field":"bmi", "min_age": 19,"op":"<","value":17}','02',52),
 ('DISC_Q01','3개월 내 진찰·투약 고지 시 심사','05','{"question":"Q01","answer":"Y"}','02',60),
 ('DISC_Q03','5년 내 입원·수술 고지 시 의무심사','05','{"question":"Q03","answer":"Y"}','03',61),
 ('DISC_Q04','5년 내 10대 질병 고지 시 의무심사','05','{"question":"Q04","answer":"Y"}','03',62),
 ('DISC_Q08','위험 취미(스카이다이빙 등) 재해특약 부담보','05','{"question":"Q08","answer":"Y","action_detail":"exclude_accident_riders"}','02',63),
 ('SMOKER_LOADING','흡연자 사망·진단 담보 흡연요율 적용','07','{"field":"smoker_yn","op":"=","value":"Y","rate_class":"S"}','01',70),
 ('AGE_SENIOR_SIMPLE','유병자 간편심사 상품 3·2·5 고지 완화','05','{"product":"SN001","questions":["Q01","Q03","Q04"],"simplified":true}','01',80),
 ('ELECTRONIC_AUTO','전자청약 + 표준체 + 사망 1억 이하 자동승인','02','{"electronic":true,"benefit_type":"01","field":"sum_assured","op":"<=","value":100000000}','01',90),
 ('GROUP_ANNUAL','단체보험 연 1회 일괄 갱신심사','01','{"product_category":"11","renewal":"annual"}','01',95),
 ('OVERSEAS_STAY','해외 장기체류(6개월 이상) 예정 시 심사','05','{"question":"Q10","answer":"Y","months":6}','02',96)
) v(code, name, rtype, cond, act, pri);

-- ============================================================================
-- 8. 재보험사 / 재보험특약 / 계정과목 / IFRS17 계약그룹 / 수수료율
-- ============================================================================
INSERT INTO reinsurance.reinsurer (reinsurer_code, reinsurer_name, country_code, credit_rating) VALUES
 ('RI001','코리안리재보험','KR','A'),('RI002','Munich Re','DE','AA'),('RI003','Swiss Re','CH','AA-'),('RI004','SCOR SE','FR','A+'),
 ('RI005','Hannover Rück','DE','AA-'),('RI006','RGA Reinsurance','US','AA-'),('RI007','Gen Re','US','AA+'),('RI008','Pacific Life Re','GB','AA-');

INSERT INTO reinsurance.treaty (treaty_code, reinsurer_id, treaty_name, treaty_type, covered_benefit_type, retention_amount, cession_rate, treaty_limit, effective_from, effective_to, treaty_status)
SELECT code, rid, name, ttype, btype, ret, rate, lim, ef, et, CASE WHEN et IS NULL OR et >= gen.as_of() THEN '01' ELSE '02' END FROM (VALUES
 ('TR-LIFE-QS-2019',1,'개인생명 사망 QS 특약 2019','01','01',300000000,0.5000,3000000000,DATE '2019-01-01',DATE '2021-12-31'),
 ('TR-LIFE-QS-2022',1,'개인생명 사망 QS 특약 2022','01','01',300000000,0.4000,3000000000,DATE '2022-01-01',NULL),
 ('TR-LIFE-SP-2019',2,'개인생명 사망 Surplus 특약','02','01',500000000,NULL,5000000000,DATE '2019-01-01',NULL),
 ('TR-CI-QS-2019',3,'CI·진단 QS 특약 2019','01','02',100000000,0.5000,1000000000,DATE '2019-01-01',DATE '2022-12-31'),
 ('TR-CI-QS-2023',3,'CI·진단 QS 특약 2023','01','02',100000000,0.4500,1000000000,DATE '2023-01-01',NULL),
 ('TR-CANCER-SP',6,'암진단 Surplus 특약','02','02',150000000,NULL,1000000000,DATE '2020-01-01',NULL),
 ('TR-DISAB-QS',4,'재해장해 QS 특약','01','05',100000000,0.5000,2000000000,DATE '2019-01-01',NULL),
 ('TR-CAT-XOL',5,'재난 XoL 특약(집적위험)','03','01',5000000000,NULL,50000000000,DATE '2019-01-01',NULL),
 ('TR-LTC-QS',7,'간병 QS 특약','01','10',30000000,0.6000,500000000,DATE '2019-01-01',NULL),
 ('TR-GROUP-QS',1,'단체보험 QS 특약','01','01',100000000,0.3000,2000000000,DATE '2019-01-01',NULL),
 ('TR-FAC-JUMBO',8,'고액계약 임의재보험(Jumbo)','04','01',1000000000,NULL,20000000000,DATE '2019-01-01',NULL),
 ('TR-MED-QS',2,'실손의료 QS 특약','01','08',30000000,0.3000,300000000,DATE '2021-07-01',NULL)
) v(code, rid, name, ttype, btype, ret, rate, lim, ef, et);

INSERT INTO accounting.gl_account (account_code, account_name, account_type, parent_account_code, ifrs17_category) VALUES
 ('1000','자산','01',NULL,NULL),('1100','현금및현금성자산','01','1000',NULL),('1110','보통예금','01','1100',NULL),('1200','금융자산','01','1000',NULL),
 ('1210','채권','01','1200',NULL),('1220','주식','01','1200',NULL),('1300','대출채권','01','1000',NULL),('1310','약관대출금','01','1300',NULL),('1320','약관대출미수이자','01','1300',NULL),
 ('1400','재보험자산','01','1000','재보험계약자산'),('1410','재보험미수금','01','1400','재보험계약자산'),('1500','미수보험료','01','1000','보험계약자산'),
 ('1600','기타자산','01','1000',NULL),('1610','선급비용','01','1600',NULL),('1620','미수금','01','1600',NULL),
 ('2000','부채','02',NULL,NULL),('2100','보험계약부채','02','2000','보험계약부채'),('2110','최선추정부채(BEL)','02','2100','보험계약부채'),('2120','위험조정(RA)','02','2100','보험계약부채'),
 ('2130','보험계약마진(CSM)','02','2100','보험계약부채'),('2140','지급준비금','02','2100','발생사고부채'),('2200','예수금','02','2000',NULL),('2300','미지급금','02','2000',NULL),
 ('2310','미지급수수료','02','2300',NULL),('2320','미지급보험금','02','2300',NULL),('2330','미지급재보험료','02','2300',NULL),('2400','선수보험료','02','2000',NULL),('2500','원천세예수금','02','2000',NULL),
 ('3000','자본','03',NULL,NULL),('3100','자본금','03','3000',NULL),('3200','이익잉여금','03','3000',NULL),('3300','기타포괄손익누계액','03','3000','보험금융손익(OCI)'),
 ('4000','수익','04',NULL,NULL),('4100','보험수익','04','4000','보험수익'),('4110','예상보험금·비용 해제','04','4100','보험수익'),('4120','CSM 상각','04','4100','보험수익'),('4130','RA 해제','04','4100','보험수익'),
 ('4200','투자수익','04','4000','투자수익'),('4210','이자수익','04','4200','투자수익'),('4220','약관대출이자수익','04','4200','투자수익'),('4300','재보험수익','04','4000','재보험수익'),('4310','출재수수료수익','04','4300','재보험수익'),
 ('5000','비용','05',NULL,NULL),('5100','보험서비스비용','05','5000','보험서비스비용'),('5110','발생보험금','05','5100','보험서비스비용'),('5120','보험계약부채 전입','05','5100','보험서비스비용'),
 ('5200','사업비','05','5000','보험서비스비용'),('5210','모집수수료','05','5200','보험취득현금흐름'),('5220','유지관리비','05','5200','보험서비스비용'),('5230','손해조사비','05','5200','보험서비스비용'),
 ('5300','재보험비용','05','5000','재보험비용'),('5310','출재보험료','05','5300','재보험비용'),('5400','보험금융비용','05','5000','보험금융손익'),('5410','보험계약부채 이자부담','05','5400','보험금융손익'),
 ('5500','환급금','05','5000','보험서비스비용'),('5510','해약환급금','05','5500','보험서비스비용'),('5520','보험료환급금','05','5500','보험서비스비용');

INSERT INTO accounting.ifrs17_contract_group (group_code, product_id, cohort_year, profitability_bucket, measurement_model, portfolio_code)
SELECT p.product_code || '-' || y || '-' || b, p.product_id, y, b,
       CASE WHEN p.product_type = '03' THEN 'VFA' WHEN p.product_category IN ('09','11') THEN 'PAA' ELSE 'GMM' END,
       'PF-' || p.product_category
FROM product.product p
CROSS JOIN generate_series(2019, 2026) y
CROSS JOIN LATERAL (SELECT unnest(CASE WHEN p.product_category IN ('09','11') THEN ARRAY['01','02'] ELSE ARRAY['01'] END) b) s
WHERE y >= extract(year FROM p.sales_start_date) AND (p.sales_end_date IS NULL OR y <= extract(year FROM p.sales_end_date));

-- 수수료율: 상품 × 채널 × (초년도 1차년 / 계속 2~3차년 / 유지율보너스 2차년 / 환수 1차년). 온라인(05)은 모집인이 없어 수수료율도 없다
INSERT INTO commission.commission_rate (product_id, channel_type, commission_type, policy_year, rate, effective_from)
SELECT p.product_id, ch, ct, py,
       round((CASE ct WHEN '01' THEN CASE WHEN p.product_type = '02' THEN 120 ELSE 700 END
                      WHEN '02' THEN CASE WHEN p.product_type = '02' THEN 15 ELSE 80 END
                      WHEN '03' THEN 50
                      ELSE 100 END
              * CASE ch WHEN '02' THEN 1.15 WHEN '03' THEN 0.35 WHEN '04' THEN 0.9 WHEN '06' THEN 0.5 ELSE 1.0 END)::numeric, 4),
       DATE '2019-01-01'
FROM product.product p
CROSS JOIN unnest(ARRAY['01','02','03','04','06']) ch
CROSS JOIN LATERAL (VALUES ('01', 1), ('02', 2), ('02', 3), ('03', 2), ('04', 1)) v(ct, py);

-- ============================================================================
-- 9. 배치작업 이력 (2024-01 ~ 기준일, 영업일 × 10개 배치)
-- ============================================================================
INSERT INTO common.batch_job_log (job_name, business_date, started_at, ended_at, job_status, processed_count, error_message)
SELECT j.name, d::date,
       d::date + j.start_time,
       d::date + j.start_time + make_interval(mins => 5 + floor(random() * 90)::int),
       CASE WHEN x.r < 0.985 THEN '01' ELSE '02' END,
       floor(random() * j.vol)::bigint,
       CASE WHEN x.r >= 0.985 THEN (ARRAY['duplicate key value violates unique constraint (재처리 완료)','canceling statement due to lock timeout (재처리 완료)','대외기관 응답 지연으로 중단 (재처리 완료)'])[1 + floor((x.r - 0.985) / 0.005)::int] END   -- 실패 건에만 오류 메시지
FROM generate_series(DATE '2024-01-01', gen.as_of(), interval '1 day') d
CROSS JOIN (VALUES ('BAT_PREMIUM_COLLECT_CMS', interval '02:00', 800000), ('BAT_LAPSE_PROCESS', interval '03:00', 20000),
                   ('BAT_COMMISSION_CALC', interval '04:00', 300000), ('BAT_CLAIM_PAYOUT', interval '10:30', 5000),
                   ('BAT_NOTICE_SEND', interval '08:00', 50000), ('BAT_REINSURANCE_CESSION', interval '05:00', 10000),
                   ('BAT_GL_POSTING', interval '22:00', 200000), ('BAT_RESERVE_CALC', interval '23:00', 1500000),
                   ('BAT_CUSTOMER_SYNC', interval '01:00', 30000), ('BAT_AUDIT_ARCHIVE', interval '00:30', 100000)) j(name, start_time, vol)
CROSS JOIN LATERAL (SELECT j.name AS k, d AS dt, random() AS r) x
WHERE extract(isodow FROM d) < 6;

-- ============================================================================
-- 10. 디지털채널 기준정보 (업무 파라미터 · 영업일 · 고지질문 · 상품공시문서 · 상품전시 · 공지 · FAQ)
-- ============================================================================
INSERT INTO common.business_parameter (param_code, effective_from, param_name, param_value, unit, description)
SELECT code, DATE '2019-01-01', name, val, unit, descr FROM (VALUES
 ('LOAN_LIMIT_RATE','약관대출 한도율',0.8,'배','해약환급금 대비 대출 가능 비율'),
 ('LOAN_SPREAD_RATE','약관대출 가산금리',2.0,'%p','상품 예정이율에 더해 대출이율을 정한다'),
 ('OVERDUE_RATE','연체이율',5.0,'%','미납보험료에 붙는 연 이율'),
 ('COOLING_OFF_DAYS','청약철회 기간(증권 수령 후)',15,'일','보험증권을 받은 날부터 계산'),
 ('COOLING_OFF_MAX_DAYS','청약철회 기간(청약 후)',30,'일','청약한 날부터 계산. 둘 중 먼저 오는 날까지 철회 가능'),
 ('REINSTATE_YEARS','부활 신청 가능 기간',3,'년','실효된 날부터 계산'),
 ('REINSTATE_UW_DAYS','부활 재심사 기준',90,'일','실효 후 이 기간이 지나면 심사자가 확인'),
 ('LAPSE_MONTHLY_MISSES','월납 실효 기준',2,'회','월납 계약이 실효되는 연속 미납 횟수'),
 ('LAPSE_OTHER_DAYS','월납 외 실효 기준',60,'일','3월납·6월납·연납 계약의 납입유예기간'),
 ('AUTO_CLAIM_LIMIT','보험금 자동지급 한도',300000,'원','이 금액 이하의 실손의료비는 심사자 없이 지급'),
 ('CLAIM_PAY_DAYS','보험금 지급기한',3,'영업일','서류를 접수한 날부터 계산'),
 ('QUOTE_KEEP_DAYS','설계 보관기간',30,'일','저장한 보험료 설계를 보관하는 기간'),
 ('DRAFT_KEEP_DAYS','청약서 임시저장 기간',7,'일','작성하던 청약서를 보관하는 기간'),
 ('LOGIN_MAX_FAIL','로그인 잠금 기준',5,'회','연속으로 틀리면 계정을 잠근다'),
 ('LOGIN_LOCK_MINUTES','로그인 잠금 시간',10,'분','잠긴 계정이 풀리는 시간')
) v(code, name, val, unit, descr);

-- 영업일: 생성 데이터는 기준일까지 마감된 상태다. 사이트는 그다음 날부터 영업한다
INSERT INTO common.business_day (business_date, day_status, opened_at, closed_at, closed_by)
SELECT d::date, '02', d + interval '6 hours', d + interval '23 hours 30 minutes', 'BAT_DAY_CLOSE'
FROM generate_series(DATE '2024-01-01'::timestamp, gen.as_of()::timestamp, interval '1 day') d
UNION ALL SELECT gen.as_of() + 1, '01', (gen.as_of() + 1)::timestamp + interval '6 hours', NULL, NULL;

INSERT INTO underwriting.disclosure_question (question_code, question_text, help_text, detail_prompt, answer_type, protection_yn, savings_yn, sort_order, use_yn) VALUES
 ('Q01','최근 3개월 이내에 의사에게 진찰이나 검사를 받고 질병 확정진단, 의심소견, 치료, 입원, 수술, 투약 중 하나라도 받은 적이 있나요?','감기처럼 가벼운 진료도 포함합니다. 기억이 확실하지 않으면 진료기록을 확인해 주세요.','병명, 치료 시기, 지금 상태를 적어 주세요','01','Y','N',1,'Y'),
 ('Q02','최근 1년 이내에 의사에게 진찰이나 검사를 받은 뒤 추가검사(재검사)를 받은 적이 있나요?','건강검진에서 이상 소견이 나와 다시 받은 검사를 말합니다.','검사 부위와 결과를 적어 주세요','01','Y','N',2,'Y'),
 ('Q03','최근 5년 이내에 입원하거나 수술을 받은 적이 있나요?','제왕절개와 당일 수술을 포함합니다.','입원·수술 이유와 시기, 완치 여부를 적어 주세요','01','Y','Y',3,'Y'),
 ('Q04','최근 5년 이내에 암, 백혈병, 고혈압, 협심증, 심근경색, 심장판막증, 간경화증, 뇌졸중, 당뇨병, 에이즈(HIV 보균) 중 하나라도 진단받거나 치료받은 적이 있나요?',NULL,'병명, 진단 시기, 치료 내용을 적어 주세요','01','Y','Y',4,'Y'),
 ('Q05','지금 정기적으로 먹는 약이 있나요?','혈압약, 당뇨약, 수면제 등을 말합니다. 영양제는 제외합니다.','약 이름이나 복용 이유, 기간을 적어 주세요','01','Y','N',5,'Y'),
 ('Q06','지금 담배를 피우거나 최근 1년 이내에 피운 적이 있나요?','전자담배를 포함합니다. 답변에 따라 흡연자 보험료를 적용합니다.','하루 평균 흡연량과 기간을 적어 주세요','01','Y','N',6,'Y'),
 ('Q07','일주일에 한 번 이상 술을 마시나요?',NULL,'한 번에 마시는 양과 횟수를 적어 주세요','01','Y','N',7,'Y'),
 ('Q08','위험한 취미나 업무를 하고 있나요?','스카이다이빙, 암벽등반, 스쿠버다이빙, 직업상 오토바이 운전 등을 말합니다.','어떤 활동을 얼마나 자주 하는지 적어 주세요','01','Y','Y',8,'Y'),
 ('Q09','장애가 있나요?','2018년 10월 고지의무 개편으로 더 이상 묻지 않습니다.',NULL,'01','N','N',9,'N'),
 ('Q10','앞으로 3개월 이내에 6개월 넘게 해외에 머물 계획이 있나요?','유학, 파견, 이민을 포함합니다.','나라와 기간, 목적을 적어 주세요','01','Y','Y',10,'Y'),
 ('Q11','키와 몸무게를 알려 주세요.','심사에 쓰는 체질량지수(BMI)를 계산합니다.',NULL,'02','Y','N',11,'Y');

INSERT INTO product.product_document (product_version_id, document_type, document_title, file_name, page_count, published_date, use_yn)
SELECT pv.product_version_id, c.code, p.product_name || ' ' || c.code_name || ' (' || pv.version_name || ')',
       p.product_code || '_v' || pv.version_no || '_' || c.code || '.pdf',
       CASE c.code WHEN '01' THEN 80 + p.product_id * 7 % 90 WHEN '02' THEN 12 WHEN '03' THEN 24 ELSE 8 + p.product_id % 6 END, pv.effective_from, 'Y'
FROM product.product_version pv
JOIN product.product p ON p.product_id = pv.product_id
JOIN common.code c ON c.code_group_id = 'PRODUCT_DOCUMENT_TYPE'
ORDER BY pv.product_version_id, c.code;

INSERT INTO digital.product_display (product_id, display_name, headline, summary, key_points, sort_order)
SELECT p.product_id, v.name, v.headline, v.summary, v.points, v.ord FROM (VALUES
 ('DR001','정기보험','일하는 동안만 든든하게','사망 보장이 꼭 필요한 기간만 골라 가입합니다. 평생 보장하는 종신보험보다 보험료 부담이 적습니다.',ARRAY['기간 중 사망하면 가입금액 전액 지급','10년·20년·30년 중 보장기간 선택','재해사망, 3대질병 진단 특약 추가'],1),
 ('DR002','암보험','진단받으면 한 번에','암으로 진단 확정되면 치료비와 생활비로 쓸 수 있는 진단비를 한 번에 지급합니다.',ARRAY['일반암 진단비 최대 1억 원','만기까지 오르지 않는 비갱신형 보험료','유사암, 고액암, 암수술 특약 추가'],2),
 ('DR003','건강보험','암·뇌출혈·심근경색을 하나로','세 가지 큰 병을 진단비 하나로 묶었습니다. 입원과 수술 비용은 필요한 만큼 더하세요.',ARRAY['3대질병 진단비 최초 1회 지급','뇌혈관·심장질환까지 넓히는 특약','입원일당과 수술비 추가'],3),
 ('MD001','실손의료비보험','병원에서 쓴 만큼','입원과 통원, 약 처방에 실제로 쓴 의료비를 한도 안에서 돌려받습니다.',ARRAY['질병·상해 입원과 통원 의료비','도수치료, 주사료, MRI 비급여 특약','30만 원 이하 청구는 자동 심사'],4),
 ('DR004','어린이보험','뛰고 넘어지며 크는 아이에게','부모가 직접 가입합니다. 큰 병의 진단비부터 골절과 응급실 비용까지 보장합니다.',ARRAY['태어난 날부터 15세까지 가입','소아암, 입원, 골절, 화상, 응급실 특약','최장 종신까지 보장'],5),
 ('DR007','치아보험','치과 갈 때 덜 망설이게','임플란트와 브릿지, 틀니 치료비를 치아 하나당 정해진 금액으로 지급합니다.',ARRAY['보철치료 연간 3개까지','레진·인레이·크라운 특약','임플란트 추가 특약'],6),
 ('DR005','연금저축보험','연말정산과 노후를 같이','낸 보험료에 대해 연말정산에서 세액공제를 받고, 모은 돈은 연금으로 받습니다.',ARRAY['연 600만 원까지 세액공제 대상','10년·20년 납입 또는 일시납','나이와 관계없이 같은 보험료'],7),
 ('DR006','저축보험','만기에 받을 돈부터 정하는','만기에 받을 금액을 먼저 정하고 매달 낼 보험료를 맞춥니다.',ARRAY['5년 또는 10년 만기','만기까지 유지하면 약속한 금액 지급','재해사망 특약 추가'],8)
) v(code, name, headline, summary, points, ord)
JOIN product.product p ON p.product_code = v.code;

INSERT INTO digital.notice (notice_category, title, content, published_date, pinned_yn) VALUES
 ('01','데모 사이트 이용 안내',E'클라우드브로생명은 업무 시연을 위해 만든 가상의 보험사입니다. 이 사이트에서는 실제 보험에 가입되지 않고, 본인인증과 결제는 모의로 처리됩니다.\n\n고객과 계약 정보는 모두 난수로 만든 데이터입니다. 실제 주민등록번호, 계좌번호, 카드번호는 입력하지 마세요.',DATE '2026-09-01','Y'),
 ('01','추석 연휴 고객센터 운영 안내','9월 24일(목)부터 26일(토)까지 상담 전화를 쉽니다. 보험금 청구와 보험료 납입은 연휴에도 홈페이지에서 이용할 수 있으며, 접수한 건은 28일(월)부터 차례로 처리합니다.',DATE '2026-09-14','N'),
 ('04','보험사를 사칭한 문자에 주의하세요','환급금을 지급한다며 링크를 보내거나 계좌 비밀번호를 묻는 문자가 늘고 있습니다. 저희는 문자나 전화로 비밀번호, 인증번호를 묻지 않습니다. 의심스러운 연락을 받으면 링크를 누르지 말고 고객센터로 알려 주세요.',DATE '2026-08-27','N'),
 ('02','30만 원 이하 실손의료비 자동 심사','실손의료비보험에 가입한 고객이 30만 원 이하로 청구하면 심사 조건을 확인한 뒤 자동으로 지급합니다. 서류가 부족하거나 확인이 필요한 건은 담당자가 살펴봅니다.',DATE '2026-08-03','N'),
 ('03','9월 정기점검 안내','9월 20일(일) 새벽 1시부터 5시까지 시스템을 점검합니다. 이 시간에는 로그인과 보험료 납입을 이용할 수 없습니다.',DATE '2026-09-10','N'),
 ('04','청약철회와 계약취소 안내','보험증권을 받은 날부터 15일, 청약한 날부터 30일 가운데 먼저 오는 날까지 이유와 관계없이 청약을 철회할 수 있습니다. 약관을 받지 못했거나 중요한 내용을 설명받지 못했다면 계약이 성립한 날부터 3개월 안에 취소할 수 있습니다.',DATE '2026-06-15','N'),
 ('02','다이렉트 어린이보험 가입 안내','부모가 로그인한 뒤 자녀 정보를 등록하면 온라인에서 어린이보험에 가입할 수 있습니다. 만 15세까지 가입할 수 있고, 14세 미만 자녀는 법정대리인이 동의해야 합니다.',DATE '2026-05-11','N'),
 ('01','연간 납입증명서 발급 안내','지난해 보험료 납입증명서를 마이페이지에서 발급받을 수 있습니다. 여러 계약이 있다면 계약마다 따로 발급됩니다.',DATE '2026-01-05','N');

INSERT INTO digital.faq (faq_category, question, answer, sort_order) VALUES
 ('07','온라인으로 가입하면 왜 보험료가 더 저렴한가요?','설계사를 거치지 않아 모집수수료가 들지 않습니다. 그만큼 사업비를 줄여 보장성 상품의 보험료를 낮췄습니다.',1),
 ('07','가입할 때 건강검진을 받아야 하나요?','대부분은 계약 전 알릴의무 답변만으로 바로 심사 결과가 나옵니다. 가입금액이 크거나 치료 이력이 있으면 심사자가 검토하고, 필요하면 건강진단을 요청합니다.',2),
 ('07','계약 전 알릴의무를 사실과 다르게 답하면 어떻게 되나요?','회사가 계약을 해지하거나 보험금을 지급하지 않을 수 있습니다. 기억이 확실하지 않은 치료 이력은 진료기록을 확인하고 답해 주세요.',3),
 ('07','가입하면 바로 보장이 시작되나요?','초회보험료를 낸 날부터 보장합니다. 다만 암 관련 담보는 90일, 치아 보철 담보는 180일의 면책기간이 지나야 보험금을 받을 수 있습니다. 담보별 면책기간은 상품 화면에서 확인하세요.',4),
 ('07','심사 중이라고 나옵니다. 얼마나 걸리나요?','답변 내용을 심사자가 확인하고 있습니다. 결과가 나오면 알림으로 알려 드리고, 마이페이지의 청약 내역에서 이어서 진행할 수 있습니다.',5),
 ('02','보험료를 깜빡하고 못 냈어요.','마이페이지에서 미납 보험료를 바로 낼 수 있습니다. 월납 계약은 두 번 연속으로 내지 않으면 계약의 효력이 멈춥니다.',6),
 ('02','자동이체 계좌나 날짜를 바꿀 수 있나요?','계약 상세 화면의 납입정보에서 계좌와 이체일을 바꿀 수 있습니다. 바꾼 내용은 다음 납입일부터 적용됩니다.',7),
 ('02','보험료 납입 내역은 어디서 보나요?','계약 상세 화면에서 회차별 납입일과 금액을 확인할 수 있습니다. 2024년 1월 이후 내역을 보여 드립니다.',8),
 ('03','보험금은 어떻게 청구하나요?','로그인한 뒤 보험금 청구에서 계약과 담보를 고르고, 사고 내용과 받을 계좌를 입력하세요. 진단서나 영수증은 사진이나 PDF로 올리면 됩니다.',9),
 ('03','보험금은 언제 받을 수 있나요?','서류를 접수한 날부터 3영업일 안에 지급하는 것이 원칙입니다. 사고 조사나 추가 서류가 필요하면 더 걸릴 수 있고, 이 경우 이유와 예상 일정을 알려 드립니다.',10),
 ('03','어떤 서류가 필요한가요?','청구서와 신분증은 공통입니다. 진단비는 진단서, 입원비는 입퇴원확인서, 수술비는 수술확인서, 실손의료비는 진료비 영수증이 필요합니다. 청구 화면에서 고른 담보에 맞춰 안내합니다.',11),
 ('03','오래전에 다친 것도 청구할 수 있나요?','보험금 청구권은 사고가 난 날부터 3년이 지나면 없어집니다. 기간이 지나기 전에 청구해 주세요.',12),
 ('04','수익자를 바꾸고 싶어요.','계약 상세 화면의 관계자 정보에서 사망보험금 수익자를 바꿀 수 있습니다. 피보험자가 계약자와 다르면 피보험자의 동의가 필요합니다.',13),
 ('05','가입을 취소하고 싶어요.','보험증권을 받은 날부터 15일, 청약한 날부터 30일 가운데 먼저 오는 날까지 청약을 철회할 수 있고, 낸 보험료를 모두 돌려드립니다.',14),
 ('05','해지하면 얼마를 돌려받나요?','계약 상세 화면에서 오늘 기준 해약환급금을 확인할 수 있습니다. 보험은 중간에 해지하면 낸 보험료보다 적게 받거나 받지 못할 수 있습니다.',15),
 ('05','효력이 멈춘 계약을 되살릴 수 있나요?','실효된 날부터 3년 안에 밀린 보험료와 연체이자를 내면 부활을 신청할 수 있습니다. 해약환급금을 이미 받은 계약은 되살릴 수 없습니다.',16),
 ('06','약관대출은 얼마까지 받을 수 있나요?','해약환급금의 80%에서 이미 받은 대출 잔액을 뺀 금액까지 받을 수 있습니다. 심사 없이 신청 즉시 등록된 계좌로 입금합니다.',17),
 ('06','대출 이자는 어떻게 내나요?','상환할 때 그동안 쌓인 이자를 먼저 받고 나머지를 원금에 씁니다. 언제든 일부 또는 전부를 갚을 수 있고 중도상환수수료는 없습니다.',18),
 ('09','주소나 전화번호가 바뀌었어요.','마이페이지의 내 정보에서 바꿀 수 있습니다. 한 번 바꾸면 가지고 있는 모든 계약에 적용됩니다.',19),
 ('10','연말정산용 납입증명서는 어디서 받나요?','계약 상세 화면의 증명서에서 연도를 골라 발급하세요. 화면에서 바로 인쇄하거나 PDF로 저장할 수 있습니다.',20),
 ('10','보험증권을 다시 받고 싶어요.','계약 상세 화면의 증명서에서 언제든 다시 발급할 수 있습니다.',21),
 ('01','설계사를 통해 가입한 계약도 볼 수 있나요?','네. 회원가입에서 기존 계약자를 선택하고 증권번호로 본인을 확인하면 모든 채널에서 가입한 계약을 볼 수 있습니다.',22),
 ('08','민원은 어떻게 접수하나요?','1:1 문의에서 불만·민원을 선택해 접수해 주세요. 담당자가 14일 안에 처리 결과를 알려 드립니다.',23);

ANALYZE common.code; ANALYZE common.region; ANALYZE sales.organization; ANALYZE sales.agent; ANALYZE common.app_user;
ANALYZE product.product; ANALYZE product.product_version; ANALYZE product.coverage; ANALYZE product.product_coverage; ANALYZE product.premium_rate;
ANALYZE product.reserve_factor; ANALYZE accounting.ifrs17_contract_group; ANALYZE commission.commission_rate; ANALYZE reinsurance.treaty;

\echo '03_reference_data 완료'
