-- ============================================================================
--  lifeins : 생명보험사 업무 테스트용 데모 데이터베이스
--  99. 전체 삭제 (주의: 모든 데이터 삭제)
--  (자동 생성: tools/gen_ddl.py — 수정은 tools/model.py 에서)
--  대상: PostgreSQL 16/17 (EPAS 호환)
-- ============================================================================
\set ON_ERROR_STOP on
SET client_min_messages = warning;
SET timezone TO 'Asia/Seoul';


DROP SCHEMA IF EXISTS gen CASCADE;
DROP SCHEMA IF EXISTS audit CASCADE;
DROP SCHEMA IF EXISTS service CASCADE;
DROP SCHEMA IF EXISTS accounting CASCADE;
DROP SCHEMA IF EXISTS reinsurance CASCADE;
DROP SCHEMA IF EXISTS commission CASCADE;
DROP SCHEMA IF EXISTS claim CASCADE;
DROP SCHEMA IF EXISTS billing CASCADE;
DROP SCHEMA IF EXISTS policy CASCADE;
DROP SCHEMA IF EXISTS underwriting CASCADE;
DROP SCHEMA IF EXISTS sales CASCADE;
DROP SCHEMA IF EXISTS product CASCADE;
DROP SCHEMA IF EXISTS customer CASCADE;
DROP SCHEMA IF EXISTS common CASCADE;
