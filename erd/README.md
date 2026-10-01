# ERD 산출물

| 파일 | 내용 |
|---|---|
| `00_conceptual_overview.*` | 주제영역(13개 도메인) 개요 — 도메인 간 참조 관계 수 |
| `10_logical_erd_full.*` | 논리 ERD 전체 (한글 엔터티/속성, 까마귀발 표기, 도메인별 클러스터) |
| `20_physical_erd_full.*` | 물리 ERD 전체 (테이블/컬럼/데이터타입/PK/FK/파티션) |
| `logical/NN_<schema>.*` | 도메인별 논리 ERD (점선 박스 = 외부 도메인 참조 엔터티) |
| `physical/NN_<schema>.*` | 도메인별 물리 ERD |

- 형식: `.svg`(확대/툴팁 지원, 권장), `.png`, `.pdf`, `.dot`(Graphviz 소스)
- 표기: **PK** 기본키, **FK** 외래키 제약, **fk** 논리 참조(대량 이력 파티션 테이블은 성능을 위해 FK 제약 미생성), 회색 속성 = NULL 허용, `ID` = IDENTITY, `SEQ` = 시퀀스 기본값, `GEN` = 생성 컬럼
- 관계선: 부모(1) 쪽 `||`, 자식(다) 쪽 까마귀발(`|<` 필수, `o<` 선택), 점선 = 논리 참조
- 재생성: `python3 tools/gen_erd.py` (graphviz, Noto Sans CJK 폰트 필요)
