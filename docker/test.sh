#!/bin/bash
# 일회용 데이터베이스를 작게 만들고 시험을 돌린다. compose.yaml 의 test 가 쓴다.
#   docker compose run --rm test                                          전체 시험
#   docker compose run --rm test -p lifeins-web --test site the_books     골라서 (cargo test 옵션 그대로)
set -euo pipefail

cargo build --locked
# lifeins build 는 실행한 폴더에 로그 파일을 남기는데 소스 폴더는 읽기 전용이다
(cd /tmp && "$CARGO_TARGET_DIR/debug/lifeins" build -s 0.02 -d "$LIFEINS_TEST_DB" --drop --no-verify)

[ $# -gt 0 ] || set -- --workspace
exec cargo test --locked "$@"
