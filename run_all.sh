#!/usr/bin/env bash
# ============================================================================
#  lifeins 데모 DB 일괄 구축 스크립트
#
#  사용법:
#    ./run_all.sh [-h host] [-p port] [-U user] [-d dbname] [-s scale_factor] [-m reserve_months] [--no-create] [--drop]
#
#  예)  ./run_all.sh -h localhost -U postgres -s 1        # 약 10GB
#       ./run_all.sh -s 0.1                               # 약 1GB (기능 테스트용)
#       ./run_all.sh -s 3                                 # 약 30GB
#       PGPASSWORD=xxx ./run_all.sh -h db.example.com -U postgres
#       Windows 에서는 Git Bash 또는 WSL 에서 실행 (cmd/PowerShell 은 README 2-2 참고)
#
#  옵션:
#    -s   scale factor (기본 1). 1 = 고객 58만 / 계약 약 81만 / 수납이력 약 1,100만 → 약 10GB
#    -m   책임준비금 월말 스냅샷 개월 수 (기본 6)
#    --no-create   데이터베이스를 새로 만들지 않고 기존 DB 에 적재
#    --drop        기존 lifeins DB 를 삭제 후 재생성
# ============================================================================
set -euo pipefail
cd "$(dirname "$0")/sql"
export PGCLIENTENCODING=UTF8   # 스크립트가 UTF-8 이므로 고정한다(한글 Windows 의 psql 은 기본값이 UHC)

HOST="${PGHOST:-localhost}"; PORT="${PGPORT:-5432}"; USER="${PGUSER:-postgres}"; DB="lifeins"; SF="1"; RM="6"; CREATE=1; DROP=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h) HOST="$2"; shift 2;; -p) PORT="$2"; shift 2;; -U) USER="$2"; shift 2;; -d) DB="$2"; shift 2;;
    -s) SF="$2"; shift 2;; -m) RM="$2"; shift 2;; --no-create) CREATE=0; shift;; --drop) DROP=1; shift;;
    *) echo "알 수 없는 옵션: $1"; exit 1;;
  esac
done
PSQL="psql -h $HOST -p $PORT -U $USER -v ON_ERROR_STOP=1 -X -q"
LOG="../build_$(date +%Y%m%d_%H%M%S).log"
echo "== lifeins 구축 시작: host=$HOST port=$PORT user=$USER db=$DB sf=$SF reserve_months=$RM  (로그: $LOG)"
START=$(date +%s)

step() {  # step <설명> <psql 인자...>
  local desc="$1"; shift
  local t0=$(date +%s)
  echo "-- [$(date +%H:%M:%S)] $desc"
  $PSQL "$@" >> "$LOG" 2>&1 || { echo "!! 실패: $desc (로그 확인: $LOG)"; tail -20 "$LOG"; exit 1; }
  echo "   완료 ($(( $(date +%s) - t0 ))초)"
}

if [[ $DROP -eq 1 ]]; then
  step "기존 DB 삭제" -d postgres -c "DROP DATABASE IF EXISTS $DB"
fi
if [[ $CREATE -eq 1 ]]; then
  if [[ "$DB" == "lifeins" ]]; then
    step "00. 데이터베이스 생성" -d postgres -f 00_create_database.sql
  else
    step "00. 데이터베이스 생성 ($DB)" -d postgres -c "CREATE DATABASE $DB ENCODING 'UTF8' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0" -c "ALTER DATABASE $DB SET timezone TO 'Asia/Seoul'"
  fi
fi
step "01. 스키마/테이블 생성"            -d "$DB" -f 01_schema.sql
step "02. 파티션 생성"                   -d "$DB" -f 02_partitions.sql
step "03. 기준정보 적재"                 -d "$DB" -v sf="$SF" -f 03_reference_data.sql
step "04. 대량 업무 데이터 생성 (sf=$SF)" -d "$DB" -v sf="$SF" -v reserve_months="$RM" -f 04_generate_data.sql
step "05. 제약조건/인덱스 생성"          -d "$DB" -f 05_constraints_indexes.sql
step "06. 뷰/함수/트리거 생성"           -d "$DB" -f 06_views_functions.sql
step "08. 생성 헬퍼 스키마(gen) 정리"    -d "$DB" -c "DROP SCHEMA IF EXISTS gen CASCADE"
step "09. 향후 3개월 파티션 준비"        -d "$DB" -c "SELECT * FROM common.fn_ensure_future_partitions(3)"   # 데이터 파티션은 2026-12 까지. 실행일 기준 앞으로 3개월분을 미리 만든다
echo "-- [$(date +%H:%M:%S)] 07. 검증 리포트"
psql -h "$HOST" -p "$PORT" -U "$USER" -d "$DB" -X -f 07_verify.sql | tee -a "$LOG"
echo "== 완료: 총 $(( ($(date +%s) - START) / 60 ))분 $(( ($(date +%s) - START) % 60 ))초"
