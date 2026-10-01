-- ============================================================================
--  lifeins : 생명보험사 업무 테스트용 데모 데이터베이스
--  00. 데이터베이스 생성 (관리자 계정으로 postgres DB 에 접속하여 실행)
--
--  psql -h <host> -U postgres -d postgres -f 00_create_database.sql
--  * 기존 lifeins DB 를 삭제하고 새로 만들려면 아래 DROP 주석을 해제하세요.
-- ============================================================================
\set ON_ERROR_STOP on

-- DROP DATABASE IF EXISTS lifeins;

CREATE DATABASE lifeins
    WITH ENCODING 'UTF8'
         LC_COLLATE 'C'
         LC_CTYPE   'C'
         TEMPLATE template0;
COMMENT ON DATABASE lifeins IS '생명보험사 업무 테스트용 데모 데이터베이스 (고객·상품·청약·계약·수납·지급·수수료·재보험·회계·상담·감사)';

-- 한국 표준시 기본 적용 (파티션 경계·업무일자 계산 기준)
ALTER DATABASE lifeins SET timezone TO 'Asia/Seoul';

-- (선택) 애플리케이션/읽기전용 역할 예시 — 필요 시 주석 해제
-- DO $$ BEGIN
--   IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lifeins_app') THEN CREATE ROLE lifeins_app LOGIN PASSWORD 'change_me'; END IF;
--   IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'lifeins_readonly') THEN CREATE ROLE lifeins_readonly LOGIN PASSWORD 'change_me'; END IF;
-- END $$;
