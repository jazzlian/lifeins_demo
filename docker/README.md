# 컨테이너로 띄우고 시험하기

Rust 와 PostgreSQL 을 설치하지 않고 Docker 만으로 데이터를 만들고, 사이트를 띄우고, 통합 시험까지 돌립니다.

## 1. 띄우기

[Docker Desktop](https://docs.docker.com/desktop/setup/install/windows-install/) 이나 Docker Engine 이 필요합니다(Engine 29.10, Compose 5.8 에서 시험했습니다). 디스크는 이미지와 빌드 캐시, 데이터(SF 0.1)까지 10GB 쯤 비워 두세요.

```powershell
cd lifeins_demo
docker compose up -d --build
```

처음에는 이미지를 빌드하고 데이터를 만드느라 몇 분 걸립니다. 진행 상황은 다른 창에서 `docker compose logs -f seed` 로 볼 수 있습니다. 두 번째부터는 데이터가 남아 있어 몇 초면 뜹니다.

- 고객 화면: <http://127.0.0.1:8080/>
- 직원 화면: <http://127.0.0.1:8080/staff>
- 데이터베이스: `127.0.0.1:15432`, 데이터베이스 `lifeins`, 사용자 `postgres`, 비밀번호 `lifeins` (DataGrip, DBeaver, psql 에서 접속)

## 2. 구성

| 서비스 | 하는 일 |
|---|---|
| `db` | PostgreSQL 18 공식 이미지. 데이터는 볼륨에 남습니다 |
| `seed` | 데이터가 없을 때만 `lifeins build` 를 실행하고 끝납니다. 도중에 멈췄으면 지우고 다시 만듭니다 |
| `web` | 사이트. 셸이 없는 distroless 이미지에서 관리자 권한 없이 돌고, 루트 파일시스템은 읽기 전용입니다 |
| `test`, `test-db` | 통합 시험과 일회용 데이터베이스. 시험을 실행할 때만 뜹니다 |

`db` 가 준비되면 `seed` 가, `seed` 가 끝나면 `web` 이 시작합니다.

## 3. 자주 쓰는 명령

| 하고 싶은 일 | 명령 |
|---|---|
| 상태와 로그 보기 | `docker compose ps -a`, `docker compose logs -f web` |
| 통합 시험 | `docker compose run --rm test` |
| 원장 대사 | `docker compose exec web lifeins verify --reconcile-only` |
| 샘플 쿼리 | `docker compose exec web lifeins query 06-06` |
| 직원 비밀번호 정하기 | `docker compose exec web lifeins staff-password U00741` |
| 끄기(데이터는 남음) | `docker compose down` |
| **데이터까지 지우고 처음 상태로** | `docker compose down -v` 뒤에 `docker compose up -d` |

`down -v` 는 데이터베이스와 올린 청구 서류를 지웁니다. 되돌릴 수 없습니다.

## 4. 통합 시험

`docker compose run --rm test` 는 메모리에 일회용 데이터베이스(SF 0.02)를 만들고 `cargo test --workspace` 를 돌립니다. 띄워 둔 사이트의 데이터는 건드리지 않습니다. 처음에는 컴파일하느라 몇 분 걸립니다. 뒤에 `cargo test` 옵션을 붙이면 골라서 돌릴 수 있습니다.

```powershell
docker compose run --rm test -p lifeins-web --test site the_books
docker compose stop test-db      # 다 돌린 뒤 끄면 메모리 1GB 쯤이 풀립니다
```

## 5. 코드를 고치면서 보기

`.env` 에 `LIFEINS_PROFILE=dev` 를 적고 실행합니다. 끝낼 때는 Ctrl+C 를 누릅니다.

```powershell
docker compose watch
```

`crates/` 아래 파일을 저장할 때마다 이미지를 다시 빌드해 사이트를 바꿔 끼웁니다. 2코어 Linux 에서 고친 화면이 8초쯤 뒤에 보였습니다. 기본값인 `release` 는 배포용 최적화 때문에 같은 일에 2분쯤 걸립니다.

WSL 안에 설치한 Docker Engine 으로 `/mnt/d` 의 소스를 쓰면 저장한 것을 알아채지 못합니다. 그때는 고친 뒤 `docker compose up -d --build` 를 실행하세요.

`sql/` 을 고쳤으면 데이터를 다시 만들어야 합니다. `docker compose down -v` 뒤에 `docker compose up -d --build` 를 실행하세요.

## 6. 설정

`.env` 에 적습니다. `lifeins` 를 직접 실행할 때 쓰는 `PGHOST`, `PGPASSWORD`, `LIFEINS_LISTEN` 은 컨테이너에 영향을 주지 않습니다.

| 변수 | 기본값 | 뜻 |
|---|---|---|
| `LIFEINS_SCALE` | `0.1` | 데이터 규모. 이미 만든 데이터에는 적용되지 않으므로 바꾼 뒤 `down -v` 로 지우고 다시 띄웁니다 |
| `LIFEINS_PG_VERSION` | `18` | PostgreSQL 주 버전(16~19). 버전마다 볼륨이 따로 있어 오가며 시험할 수 있습니다 |
| `LIFEINS_WEB_PORT` | `8080` | 사이트 포트 |
| `LIFEINS_DB_PORT` | `15432` | 데이터베이스 포트 |
| `LIFEINS_DB_PASSWORD` | `lifeins` | 데이터베이스를 처음 만들 때 정해집니다. 나중에 바꾸려면 `down -v` 가 필요합니다 |
| `LIFEINS_DEMO_LOGIN` | `true` | 비밀번호 없는 체험 로그인 |
| `LIFEINS_PROFILE` | `release` | `dev` 로 두면 고친 뒤 다시 빌드하는 시간이 짧아집니다 |

사이트와 데이터베이스 포트는 이 컴퓨터에서만 열립니다. 다른 컴퓨터에서도 열려면 `compose.yaml` 의 `web` 포트에서 `127.0.0.1:` 을 지우고, 체험 로그인을 끄세요.

## 7. 문제가 생기면

| 증상 | 확인할 것 |
|---|---|
| `port is already allocated` | 그 포트를 다른 프로그램이 쓰고 있습니다. `LIFEINS_WEB_PORT` 나 `LIFEINS_DB_PORT` 를 바꾸세요 |
| `seed` 가 실패해 `web` 이 안 뜸 | `docker compose logs seed` 에 원인이 나옵니다. 고친 뒤 `docker compose up -d` 를 다시 실행하면 데이터를 처음부터 다시 만듭니다 |
| 로그인 실패(사용자 postgres) | 데이터베이스를 만든 뒤 `LIFEINS_DB_PASSWORD` 를 바꾼 경우입니다 |
| `web` 에서 셸이 안 열림 | 셸이 없는 이미지입니다. Docker Desktop 이라면 `docker debug lifeins_demo-web-1` 로 들여다볼 수 있습니다 |
