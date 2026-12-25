#!/bin/bash
# 데이터베이스에 데이터가 없을 때만 lifeins build 를 실행한다. compose.yaml 의 seed 가 쓴다.
#   완성된 데이터가 있으면  그대로 두고 끝낸다
#   만들다 만 상태이면      지우고 다시 만든다
#   데이터베이스가 없으면   새로 만든다
set -euo pipefail

# lifeins build 는 작업용 gen 스키마를 처음에 만들고 맨 끝에 지운다. gen 이 남아 있으면 도중에 멈춘 것이다
cat > /tmp/state.sql <<'SQL'
SELECT CASE WHEN to_regclass('digital.online_account') IS NOT NULL AND to_regnamespace('gen') IS NULL
            THEN 'complete' ELSE 'partial' END AS state;
SQL

# 상태를 확인하지 못했으면(데이터베이스가 없거나 접속 실패) --drop 없이 실행한다. 있는 데이터를 실수로 지우지 않는다
drop=()
case "$(lifeins query /tmp/state.sql 2>/dev/null || true)" in
    *complete*)
        echo "데이터가 이미 있어 구축을 건너뜁니다. 규모를 바꾸거나 처음부터 만들려면 docker compose down -v 로 지우고 다시 띄우세요."
        exit 0
        ;;
    *partial*)
        echo "만들다 만 데이터베이스를 지우고 다시 만듭니다."
        drop=(--drop)
        ;;
esac
exec lifeins build -s "${LIFEINS_SCALE:-0.1}" "${drop[@]}"
