# syntax=docker/dockerfile:1

# 클라우드브로생명 컨테이너 이미지. 평소에는 compose.yaml 이 알아서 빌드한다.
#   docker build -t lifeins .                      사이트와 명령줄 도구 (기본)
#   docker build -t lifeins-seed --target seed .   데이터 구축용

# ---------------------------------------------------------------------------
# 컴파일 환경. compose.yaml 의 시험(test)도 이 단계를 쓴다
# ---------------------------------------------------------------------------
FROM rust:1.100-slim-trixie AS toolchain
WORKDIR /src

# ---------------------------------------------------------------------------
# 실행 파일 빌드
# ---------------------------------------------------------------------------
FROM toolchain AS build
# 실행 이미지에는 셸도 curl 도 없으므로, 사이트가 응답하는지 확인할 작은 프로그램을 함께 넣는다
COPY docker/healthcheck.rs .
RUN mkdir -p /out/bin && rustc --edition 2024 -C opt-level=s -C strip=symbols -o /out/bin/healthcheck healthcheck.rs

COPY Cargo.toml Cargo.lock ./
COPY crates crates
COPY sql sql
COPY queries queries
# release 는 배포용으로 최적화한다. dev 는 실행이 조금 느린 대신 코드를 고친 뒤 몇 초면 다시 빌드된다
ARG PROFILE=release
# 내려받은 크레이트와 컴파일 결과를 빌드 캐시에 남겨, 다음 빌드에서는 바뀐 부분만 컴파일한다
RUN --mount=type=cache,id=lifeins-registry,target=/usr/local/cargo/registry,sharing=locked \
    --mount=type=cache,id=lifeins-target,target=/src/target,sharing=locked \
    CARGO_PROFILE_DEV_STRIP=debuginfo \
    cargo install --locked --path crates/lifeins --profile "$PROFILE" --root /out --no-track

# ---------------------------------------------------------------------------
# 데이터 구축용. 데이터가 없을 때만 lifeins build 를 실행하는 스크립트가 들어 있다
# ---------------------------------------------------------------------------
FROM debian:trixie-slim AS seed
COPY --from=build /out/bin/lifeins /usr/local/bin/
COPY --chmod=755 docker/seed.sh /usr/local/bin/seed
USER nobody
WORKDIR /tmp
STOPSIGNAL SIGINT
ENTRYPOINT ["seed"]

# ---------------------------------------------------------------------------
# 실행 이미지. SQL·템플릿·글꼴이 실행 파일 안에 있어서 이 파일들만 있으면 된다
# ---------------------------------------------------------------------------
FROM gcr.io/distroless/cc-debian13:nonroot AS runtime
LABEL org.opencontainers.image.title="lifeins" \
      org.opencontainers.image.source="https://github.com/jazzlian/lifeins_demo" \
      org.opencontainers.image.licenses="BSD-3-Clause"
COPY --from=build /out/bin/ /usr/local/bin/
ENV TZ=Asia/Seoul \
    LIFEINS_LISTEN=0.0.0.0:8080 \
    LIFEINS_UPLOAD_DIR=/data/uploads
WORKDIR /data
EXPOSE 8080
# 사이트는 Ctrl+C(SIGINT)를 받아야 하던 요청을 마치고 끝난다. docker stop 이 보내는 신호를 여기에 맞춘다
STOPSIGNAL SIGINT
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --start-interval=1s CMD ["healthcheck"]
ENTRYPOINT ["lifeins"]
CMD ["serve"]
