-- ============================================================================
--  lifeins : 생명보험사 업무 테스트용 데모 데이터베이스
--  03. 기준정보 (공통코드, 행정구역, 상품/담보/요율, 조직/모집인, 사용자, 재보험, 계정과목)
--  대상: PostgreSQL 16/17 (EPAS 호환)
-- ============================================================================
\set ON_ERROR_STOP on
\if :{?sf}
\else
\set sf 1
\endif
SET client_min_messages = warning;
SET timezone TO 'Asia/Seoul';
SET max_parallel_workers_per_gather = 0;   -- 재현 가능한 난수 생성을 위해 병렬 비활성화
SET work_mem = '256MB';
SELECT setseed(0.2026);

-- ============================================================================
-- 0. 생성 헬퍼 (schema gen)
-- ============================================================================
CREATE OR REPLACE FUNCTION gen.as_of() RETURNS date LANGUAGE sql IMMUTABLE AS $$ SELECT DATE '2026-09-15' $$;
COMMENT ON FUNCTION gen.as_of() IS '데모 데이터 기준일(오늘)';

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

CREATE OR REPLACE FUNCTION gen.phone() RETURNS text LANGUAGE sql VOLATILE AS
$$ SELECT '010-' || lpad(floor(random() * 9000 + 1000)::text, 4, '0') || '-' || lpad(floor(random() * 10000)::text, 4, '0') $$;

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
INSERT INTO gen.hospital SELECT unnest(string_to_array('서울대학교병원,세브란스병원,삼성서울병원,서울아산병원,서울성모병원,분당서울대학교병원,고려대학교안암병원,한양대학교병원,경희대학교병원,중앙대학교병원,이대목동병원,강북삼성병원,건국대학교병원,아주대학교병원,인하대학교병원,가천대길병원,부산대학교병원,동아대학교병원,경북대학교병원,계명대학교동산병원,전남대학교병원,조선대학교병원,충남대학교병원,충북대학교병원,전북대학교병원,원주세브란스기독병원,강릉아산병원,울산대학교병원,경상국립대학교병원,제주대학교병원,국립암센터,한마음의원,밝은눈안과의원,연세정형외과의원,행복내과의원,서울척병원,바른세상병원,나은병원,굿모닝병원,미소치과의원,사랑니치과의원,튼튼정형외과의원,평화요양병원,효도요양병원', ','));

-- 진단코드(KCD) : 청구유형과 연계
CREATE TABLE gen.diagnosis (code text, name text, claim_type text, accident_type text);
INSERT INTO gen.diagnosis VALUES
 ('C16.9','위암','02','01'),('C18.9','결장암','02','01'),('C22.0','간세포암','02','01'),('C34.9','폐암','02','01'),
 ('C50.9','유방암','02','01'),('C61','전립선암','02','01'),('C73','갑상선암','02','01'),('C91.0','급성림프모구백혈병','02','01'),
 ('D05.1','유방 상피내암','02','01'),('I21.9','급성심근경색증','02','01'),('I63.9','뇌경색증','02','01'),('I61.9','뇌내출혈','02','01'),
 ('I20.0','불안정협심증','03','01'),('E11.9','2형당뇨병','04','01'),('J18.9','폐렴','04','01'),('K35.8','급성충수염','03','01'),
 ('K80.2','담낭결석','03','01'),('N20.0','신장결석','03','01'),('M51.2','추간판탈출증','03','01'),('H25.9','노년백내장','03','01'),
 ('J45.9','천식','04','01'),('I10','본태성고혈압','04','01'),('K29.7','위염','04','01'),('A09.9','감염성위장염','04','01'),
 ('S72.0','대퇴골경부골절','03','02'),('S82.3','경골원위부골절','03','02'),('S52.5','요골원위부골절','04','02'),('S06.0','뇌진탕','04','02'),
 ('S42.2','상완골상단골절','03','02'),('T22.2','팔 2도화상','04','02'),('S93.4','발목염좌','04','02'),('S32.0','요추골절','04','03'),
 ('S02.9','두개골골절','03','03'),('S27.3','폐손상','04','03'),('F03','치매','02','01'),('G30.9','알츠하이머병','02','01');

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
 ('09',15,15,8),('09',5,5,2),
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
 ('USER_ROLE','사용자역할',NULL),('USER_STATUS','사용자상태',NULL),('JOB_STATUS','배치실행상태',NULL);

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
 ('DISCLOSURE_QUESTION','Q01','최근 3개월 내 의사 진찰·검사·투약','Consult/medication in last 3 months',1,NULL),('DISCLOSURE_QUESTION','Q02','최근 1년 내 추가검사(재검사)','Re-examination in last year',2,NULL),('DISCLOSURE_QUESTION','Q03','최근 5년 내 입원·수술','Hospitalization/surgery in 5 years',3,NULL),('DISCLOSURE_QUESTION','Q04','최근 5년 내 10대 질병 진단','Major disease in 5 years',4,NULL),('DISCLOSURE_QUESTION','Q05','현재 복용 중인 약물','Current medication',5,NULL),('DISCLOSURE_QUESTION','Q06','흡연 여부','Smoking',6,NULL),('DISCLOSURE_QUESTION','Q07','음주 습관','Drinking',7,NULL),('DISCLOSURE_QUESTION','Q08','위험 직업·취미','Hazardous occupation/hobby',8,NULL),('DISCLOSURE_QUESTION','Q09','장애 여부','Disability',9,NULL),('DISCLOSURE_QUESTION','Q10','해외 체류 계획','Overseas stay plan',10,NULL),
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
 ('RECEIPT_CHANNEL','01','모바일앱','Mobile app',1,NULL),('RECEIPT_CHANNEL','02','콜센터','Call center',2,NULL),('RECEIPT_CHANNEL','03','방문','Visit',3,NULL),('RECEIPT_CHANNEL','04','팩스/우편','Fax/Mail',4,NULL),('RECEIPT_CHANNEL','05','설계사','Agent',5,NULL),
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
 ('CONTACT_CHANNEL','01','콜센터 인바운드','Inbound call',1,NULL),('CONTACT_CHANNEL','02','콜센터 아웃바운드','Outbound call',2,NULL),('CONTACT_CHANNEL','03','챗봇','Chatbot',3,NULL),('CONTACT_CHANNEL','04','채팅상담','Live chat',4,NULL),('CONTACT_CHANNEL','05','방문(고객플라자)','Walk-in',5,NULL),('CONTACT_CHANNEL','06','모바일앱','Mobile app',6,NULL),('CONTACT_CHANNEL','07','이메일','Email',7,NULL),('CONTACT_CHANNEL','08','설계사','Agent',8,NULL),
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
 ('JOB_STATUS','01','성공','Success',1,NULL),('JOB_STATUS','02','실패','Failed',2,NULL),('JOB_STATUS','03','실행중','Running',3,NULL)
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
VALUES (1, 'HQ000', 'EDB생명 본사', '01', NULL, '01', '11680', DATE '1990-03-01', '01');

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
                            WHEN '05' THEN '다이렉트' || g || '파트'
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
CREATE TEMP TABLE tmp_branch_pool AS
SELECT org_id, channel_type, row_number() OVER (ORDER BY org_id) AS idx FROM sales.organization WHERE org_level = '04';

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
       'agent' || g || '@edblife.co.kr',
       CASE WHEN b.channel_type = '02' THEN (ARRAY['지에이코리아','글로벌금융판매','인카금융서비스','에이플러스에셋','피플라이프','한국보험금융','메가','리치앤코','굿리치','KGA에셋'])[1 + floor(random()*10)::int] END,
       CASE WHEN g > 50 AND random() < 0.3 THEN gen.rint(1, g - 1) END
FROM generate_series(1, GREATEST(300, (20000 * :sf)::int)) g
CROSS JOIN LATERAL (SELECT g AS k, CASE WHEN random() < 0.62 THEN 'F' ELSE 'M' END AS gnd,
                           gen.rdate(DATE '2003-01-01', gen.as_of() - 30) AS appt,
                           (ARRAY['01','01','01','01','01','01','01','01','01','01','01','01','01','01','01','02','03','03','03','03'])[1 + floor(random()*20)::int] AS st,
                           1 + floor(random() * (SELECT count(*) FROM tmp_branch_pool))::int AS bidx) x
JOIN tmp_branch_pool b ON b.idx = x.bidx
JOIN gen.name_pool np ON np.id = 1 + (g % 20000);
SELECT setval(pg_get_serial_sequence('sales.agent', 'agent_id'), (SELECT max(agent_id) FROM sales.agent));

INSERT INTO sales.agent_assignment_history (agent_id, org_id, from_date, to_date, reason_code)
SELECT agent_id, org_id, appointment_date, NULL, '01' FROM sales.agent;
INSERT INTO sales.agent_assignment_history (agent_id, org_id, from_date, to_date, reason_code)
SELECT a.agent_id, b.org_id, gen.rdate(a.appointment_date + 365, gen.as_of()), NULL, (ARRAY['02','03','03','04'])[1 + floor(random()*4)::int]
FROM sales.agent a
CROSS JOIN LATERAL (SELECT a.agent_id AS k, 1 + floor(random() * (SELECT count(*) FROM tmp_branch_pool))::int AS bidx, random() AS r) x
JOIN tmp_branch_pool b ON b.idx = x.bidx
WHERE a.appointment_date + 365 < gen.as_of() AND x.r < 0.5;
UPDATE sales.agent_assignment_history h SET to_date = n.from_date - 1
FROM (SELECT agent_id, min(from_date) AS from_date FROM sales.agent_assignment_history WHERE reason_code <> '01' GROUP BY agent_id) n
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
       'user' || g || '@edblife.co.kr',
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
SELECT id, code, name, cat, typ, part, renew, s, e, CASE WHEN e IS NULL THEN '01' ELSE '02' END, mina, maxa, '(데모) ' || name FROM (VALUES
 (1,'WL001','(무)EDB 평생든든 종신보험','01','01','N','N',DATE '2016-04-01',NULL,15,70),
 (2,'WL002','(무)EDB 알찬 종신보험(저해지환급형)','01','01','N','N',DATE '2019-04-01',NULL,15,65),
 (3,'WL003','(무)EDB 프리미어 종신보험','01','01','N','N',DATE '2014-01-01',DATE '2022-03-31',20,65),
 (4,'TL001','(무)EDB 정기보험','02','01','N','N',DATE '2017-01-01',NULL,20,60),
 (5,'TL002','(무)EDB 가족사랑 정기보험','02','01','N','N',DATE '2020-07-01',NULL,20,60),
 (6,'CI001','(무)EDB CI보험','03','01','N','N',DATE '2015-01-01',NULL,15,65),
 (7,'HL001','(무)EDB 건강보험(갱신형)','03','01','N','Y',DATE '2018-01-01',NULL,15,70),
 (8,'HL002','(무)EDB 3대질병 보장보험','03','01','N','N',DATE '2021-04-01',NULL,15,70),
 (9,'CA001','(무)EDB 암보험','04','01','N','N',DATE '2016-01-01',NULL,15,70),
 (10,'CA002','(무)EDB 실속 암보험(비갱신형)','04','01','N','N',DATE '2022-01-01',NULL,15,65),
 (11,'AN001','(무)EDB 연금저축보험(세제적격)','05','02','N','N',DATE '2015-01-01',NULL,15,65),
 (12,'AN002','(무)EDB 즉시연금보험','05','02','N','N',DATE '2017-01-01',NULL,45,80),
 (13,'AN003','(무)EDB 변액연금보험','07','03','N','N',DATE '2018-04-01',NULL,15,65),
 (14,'SV001','(무)EDB 저축보험','06','02','N','N',DATE '2016-01-01',NULL,15,75),
 (15,'SV002','(무)EDB 교육보험','06','02','N','N',DATE '2019-01-01',NULL,0,15),
 (16,'VL001','(무)EDB 변액유니버셜 종신보험','07','03','N','N',DATE '2016-07-01',NULL,15,65),
 (17,'VL002','(무)EDB 변액적립보험','07','03','N','N',DATE '2020-01-01',NULL,15,70),
 (18,'CH001','(무)EDB 어린이보험(태아형)','08','01','N','N',DATE '2017-01-01',NULL,0,15),
 (19,'CH002','(무)EDB 자녀사랑 어린이보험','08','01','N','N',DATE '2021-01-01',NULL,0,15),
 (20,'MD001','(무)EDB 실손의료비보험(4세대)','09','01','N','Y',DATE '2021-07-01',NULL,0,70),
 (21,'DT001','(무)EDB 치아보험','10','01','N','N',DATE '2018-01-01',NULL,15,65),
 (22,'LT001','(무)EDB 간병보험(LTC)','10','01','N','N',DATE '2019-01-01',NULL,30,75),
 (23,'SN001','(무)EDB 시니어 건강보험(간편심사)','03','01','N','N',DATE '2020-01-01',NULL,40,80),
 (24,'SN002','(무)EDB 실버 정기보험','02','01','N','N',DATE '2018-01-01',NULL,50,75),
 (25,'GR001','(무)EDB 단체정기보험','11','01','N','Y',DATE '2010-01-01',NULL,15,70),
 (26,'GR002','(무)EDB 단체상해보험','11','01','N','Y',DATE '2010-01-01',NULL,15,70),
 (27,'DR001','(무)EDB 다이렉트 정기보험','02','01','N','N',DATE '2018-06-01',NULL,20,60),
 (28,'DR002','(무)EDB 다이렉트 암보험','04','01','N','N',DATE '2019-06-01',NULL,20,65),
 (29,'BK001','(무)EDB 방카 저축보험','06','02','N','N',DATE '2016-01-01',NULL,15,75),
 (30,'BK002','(무)EDB 방카 연금보험','05','02','N','N',DATE '2016-01-01',NULL,15,70),
 (31,'PA001','(유)EDB 배당 종신보험','01','01','Y','N',DATE '2012-01-01',DATE '2020-12-31',20,65)
) v(id, code, name, cat, typ, part, renew, s, e, mina, maxa);
SELECT setval(pg_get_serial_sequence('product.product', 'product_id'), 31);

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
INSERT INTO product.coverage (coverage_code, coverage_name, coverage_type, benefit_type, benefit_basis, waiting_period_days, max_payment_count, renewable_yn, renewal_cycle_years, description)
SELECT code, name, ctype, btype, basis, wp, mpc, renew, CASE WHEN renew = 'Y' THEN 1 END, name || ' (데모)' FROM (VALUES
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
 ('R_SPOUSE_DEATH','배우자 정기사망특약','02','01','01',0,1,'N'),('R_GROUP_MED','단체 실손의료비특약','02','08','02',0,NULL,'Y')
) v(code, name, ctype, btype, basis, wp, mpc, renew);

-- 상품별 주계약 + 허용 특약 (텍스트 매핑 → product_coverage)
CREATE TEMP TABLE tmp_prod_cov (product_code text, coverage_code text, is_mandatory boolean);
INSERT INTO tmp_prod_cov
SELECT p, unnest(string_to_array(m, ',')), true FROM (VALUES
 ('WL001','MAIN_WL'),('WL002','MAIN_WL_LS'),('WL003','MAIN_WL'),('TL001','MAIN_TL'),('TL002','MAIN_TL'),('CI001','MAIN_CI'),('HL001','MAIN_HL'),('HL002','MAIN_HL'),
 ('CA001','MAIN_CA'),('CA002','MAIN_CA'),('AN001','MAIN_AN'),('AN002','MAIN_AN_IM'),('AN003','MAIN_AN'),('SV001','MAIN_SV'),('SV002','MAIN_ED'),('VL001','MAIN_VL'),
 ('VL002','MAIN_VLA'),('CH001','MAIN_CH'),('CH002','MAIN_CH'),('MD001','MAIN_MD'),('DT001','MAIN_DT'),('LT001','MAIN_LT'),('SN001','MAIN_SN'),('SN002','MAIN_TL'),
 ('GR001','MAIN_GR'),('GR002','MAIN_GA'),('DR001','MAIN_TL'),('DR002','MAIN_CA'),('BK001','MAIN_SV'),('BK002','MAIN_AN'),('PA001','MAIN_PA')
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
 ('BK001','R_ACC_DEATH'),('BK002','R_ACC_DEATH,R_WAIVER'),('PA001','R_ACC_DEATH,R_DISAB,R_CANCER,R_HOSP_DIS,R_WAIVER')
) v(p, r);

-- 급부유형별 기본/최소/최대 가입금액 (일당형은 1일 금액, 연금은 월 연금액)
CREATE TABLE gen.sa_default (benefit_type text, benefit_basis text, min_sa numeric, def_sa numeric, max_sa numeric, base_rate numeric, age_slope numeric, age_curve numeric);
INSERT INTO gen.sa_default VALUES
 ('01','01', 10000000, 100000000, 1000000000, 1.00, 0.020, 0.00060),   -- 사망(정액)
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
 ('MAIN_VL',1.1),('MAIN_VLA',1.0),('MAIN_CH',0.6),('MAIN_MD',1.0),('MAIN_DT',1.0),('MAIN_LT',1.0),('MAIN_SN',1.6),('MAIN_GR',0.6),('MAIN_GA',0.15),('MAIN_PA',1.05),
 ('R_ACC_DEATH',0.08),('R_DISAB',0.12),('R_CANCER',1.0),('R_CANCER_MINOR',0.15),('R_CANCER_HIGH',0.2),('R_STROKE',0.5),('R_STROKE_ALL',0.9),('R_AMI',0.45),('R_HEART',0.7),('R_CRIT_ILL',1.3),
 ('R_HOSP_DIS',1.0),('R_HOSP_ACC',0.5),('R_HOSP_GEN',0.6),('R_SURG_1_5',1.0),('R_SURG_ACC',0.5),('R_SURG_CANCER',0.4),('R_CANCER_TREAT',0.6),('R_TARGET_THERAPY',0.4),('R_WAIVER',1.0),
 ('R_FRACTURE',1.0),('R_BURN',0.5),('R_ER',0.3),('R_LTC',0.6),('R_DEMENTIA',0.5),('R_CHILD_CANCER',0.3),('R_CHILD_HOSP',0.7),('R_NEWBORN',0.3),('R_DENTAL_CONS',0.8),('R_DENTAL_IMPL',1.2),
 ('R_MD_DIS_IN',0.6),('R_MD_ACC_IN',0.2),('R_MD_DIS_OUT',0.5),('R_MD_ACC_OUT',0.15),('R_MD_NONPAY_PT',0.4),('R_MD_NONPAY_INJ',0.2),('R_MD_NONPAY_MRI',0.15),
 ('R_PENSION_CONV',0.01),('R_FAMILY_INCOME',0.35),('R_SPOUSE_DEATH',0.5),('R_GROUP_MED',0.3);

INSERT INTO product.product_coverage (product_version_id, coverage_id, is_mandatory, min_sum_assured, max_sum_assured, default_sum_assured, min_entry_age, max_entry_age, sort_order)
SELECT pv.product_version_id, c.coverage_id, pc.is_mandatory, d.min_sa, d.max_sa,
       CASE WHEN p.product_category IN ('08') AND d.benefit_type = '02' THEN d.def_sa / 3 ELSE d.def_sa END,
       p.min_entry_age, p.max_entry_age,
       row_number() OVER (PARTITION BY pv.product_version_id ORDER BY pc.is_mandatory DESC, c.coverage_id)
FROM tmp_prod_cov pc
JOIN product.product p ON p.product_code = pc.product_code
JOIN product.product_version pv ON pv.product_id = p.product_id
JOIN product.coverage c ON c.coverage_code = pc.coverage_code
JOIN gen.sa_default d ON d.benefit_type = c.benefit_type AND d.benefit_basis = c.benefit_basis;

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
              * (CASE t.insurance_term WHEN 999 THEN 1.0 WHEN 30 THEN 0.78 WHEN 20 THEN 0.62 WHEN 15 THEN 0.55 WHEN 10 THEN 0.45 WHEN 5 THEN 0.35 WHEN 1 THEN 0.10 ELSE 0.30 END)
              * CASE WHEN c.benefit_type = '01' AND t.insurance_term <> 999 THEN 0.30 ELSE 1.0 END   -- 정기(순수보장) 할인
              * CASE WHEN t.payment_term = 0 THEN 12 * LEAST(NULLIF(t.insurance_term, 999), 20) * 0.65
                     WHEN t.payment_term = 1 THEN 1.0
                     ELSE power(20.0 / t.payment_term, 0.85) END
              * CASE s.smoker_class WHEN 'S' THEN 1.35 ELSE 1.0 END
          END * cf.factor * (0.97 + random() * 0.06))::numeric, 4),
       pv.effective_from
FROM product.product_coverage pc
JOIN product.product_version pv ON pv.product_version_id = pc.product_version_id
JOIN product.product p ON p.product_id = pv.product_id
JOIN product.coverage c ON c.coverage_id = pc.coverage_id
JOIN gen.sa_default d ON d.benefit_type = c.benefit_type AND d.benefit_basis = c.benefit_basis
JOIN gen.cov_factor cf ON cf.coverage_code = c.coverage_code
CROSS JOIN (SELECT DISTINCT product_category, insurance_term, payment_term FROM gen.term_option) t
CROSS JOIN (VALUES ('M'), ('F')) g(gender)
CROSS JOIN generate_series(0, 75) a(age)
CROSS JOIN LATERAL (SELECT unnest(CASE WHEN c.benefit_type IN ('01','02') AND p.product_category NOT IN ('08','11','09') THEN ARRAY['N','S'] ELSE ARRAY['A'] END) AS smoker_class) s
WHERE t.product_category = p.product_category
  AND a.age BETWEEN p.min_entry_age AND p.max_entry_age;

-- 위험률표 (경험생명표 사망률, 암발생률, 입원률, 수술률: 성별 × 0~110세)
INSERT INTO product.risk_rate_table (table_code, gender, age, risk_type, rate_value, effective_from)
SELECT t.code, g.gender, a.age, t.rtype,
       round((CASE t.rtype
                WHEN '01' THEN 0.00025 * exp(0.085 * a.age) * CASE g.gender WHEN 'M' THEN 1.4 ELSE 1.0 END
                WHEN '02' THEN 0.00010 * exp(0.060 * a.age) * CASE g.gender WHEN 'F' THEN 1.15 ELSE 1.0 END
                WHEN '03' THEN 0.02 + 0.0009 * a.age
                ELSE 0.01 + 0.0006 * a.age END)::numeric, 8),
       DATE '2024-01-01'
FROM (VALUES ('MT10','01'),('CA10','02'),('HP10','03'),('SG10','04')) t(code, rtype)
CROSS JOIN (VALUES ('M'),('F')) g(gender)
CROSS JOIN generate_series(0, 110) a(age);

-- 준비금계수 (상품버전 × 납입기간 × 경과년도 1~40)
INSERT INTO product.reserve_factor (product_version_id, payment_term, policy_year, reserve_rate, surrender_rate)
SELECT pv.product_version_id, pt, y,
       round(LEAST(1.05, CASE WHEN p.product_type = '02' THEN 0.90 + 0.004 * y ELSE 0.45 + 0.018 * y END)::numeric, 6),
       round(LEAST(0.99, CASE WHEN p.product_type = '02' THEN 0.85 + 0.004 * y
                              WHEN p.product_code = 'WL002' THEN GREATEST(0, -0.10 + 0.05 * y)
                              ELSE GREATEST(0, -0.05 + 0.042 * y) END)::numeric, 6)
FROM product.product_version pv
JOIN product.product p ON p.product_id = pv.product_id
CROSS JOIN unnest(ARRAY[0,1,5,10,15,20,30]) pt
CROSS JOIN generate_series(1, 40) y;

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
 ('BMI_HIGH','BMI 30 이상 할증 검토','04','{"field":"bmi","op":">=","value":30,"loading_pct":25}','02',50),
 ('BMI_VERY_HIGH','BMI 35 이상 의무심사','04','{"field":"bmi","op":">=","value":35}','03',51),
 ('BMI_LOW','BMI 17 미만 언더라이터 심사','04','{"field":"bmi","op":"<","value":17}','02',52),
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
 ('TR-MED-QS',2,'실손의료 QS 특약','01','08',50000000,0.3000,300000000,DATE '2021-07-01',NULL)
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

-- 수수료율: 상품 × 채널 × (초년도 1차년 / 계속 2~3차년 / 유지율보너스 2차년 / 환수 1차년)
INSERT INTO commission.commission_rate (product_id, channel_type, commission_type, policy_year, rate, effective_from)
SELECT p.product_id, ch, ct, py,
       round((CASE ct WHEN '01' THEN CASE WHEN p.product_type = '02' THEN 120 ELSE 700 END
                      WHEN '02' THEN CASE WHEN p.product_type = '02' THEN 15 ELSE 80 END
                      WHEN '03' THEN 50
                      ELSE 100 END
              * CASE ch WHEN '02' THEN 1.15 WHEN '03' THEN 0.35 WHEN '04' THEN 0.9 WHEN '05' THEN 0.2 WHEN '06' THEN 0.5 ELSE 1.0 END)::numeric, 4),
       DATE '2019-01-01'
FROM product.product p
CROSS JOIN unnest(ARRAY['01','02','03','04','05','06']) ch
CROSS JOIN LATERAL (VALUES ('01', 1), ('02', 2), ('02', 3), ('03', 2), ('04', 1)) v(ct, py);

-- ============================================================================
-- 9. 배치작업 이력 (2024-01 ~ 기준일, 영업일 × 10개 배치)
-- ============================================================================
INSERT INTO common.batch_job_log (job_name, business_date, started_at, ended_at, job_status, processed_count, error_message)
SELECT j.name, d::date,
       d::date + j.start_time,
       d::date + j.start_time + make_interval(mins => 5 + floor(random() * 90)::int),
       CASE WHEN random() < 0.985 THEN '01' ELSE '02' END,
       floor(random() * j.vol)::bigint,
       CASE WHEN random() < 0.015 THEN 'ORA-00001 대체: duplicate key value violates unique constraint (재처리 완료)' END
FROM generate_series(DATE '2024-01-01', gen.as_of(), interval '1 day') d
CROSS JOIN (VALUES ('BAT_PREMIUM_COLLECT_CMS', interval '02:00', 800000), ('BAT_LAPSE_PROCESS', interval '03:00', 20000),
                   ('BAT_COMMISSION_CALC', interval '04:00', 300000), ('BAT_CLAIM_PAYOUT', interval '10:30', 5000),
                   ('BAT_NOTICE_SEND', interval '08:00', 50000), ('BAT_REINSURANCE_CESSION', interval '05:00', 10000),
                   ('BAT_GL_POSTING', interval '22:00', 200000), ('BAT_RESERVE_CALC', interval '23:00', 1500000),
                   ('BAT_CUSTOMER_SYNC', interval '01:00', 30000), ('BAT_AUDIT_ARCHIVE', interval '00:30', 100000)) j(name, start_time, vol)
WHERE extract(isodow FROM d) < 6;

ANALYZE common.code; ANALYZE common.region; ANALYZE sales.organization; ANALYZE sales.agent; ANALYZE common.app_user;
ANALYZE product.product; ANALYZE product.product_version; ANALYZE product.coverage; ANALYZE product.product_coverage; ANALYZE product.premium_rate;
ANALYZE product.reserve_factor; ANALYZE accounting.ifrs17_contract_group; ANALYZE commission.commission_rate; ANALYZE reinsurance.treaty;

\echo '03_reference_data 완료'
