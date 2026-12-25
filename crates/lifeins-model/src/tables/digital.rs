//! digital — 디지털채널: 온라인회원, 본인인증, 보험료설계, 온라인청약, 전자서명, 문의, 알림, 콘텐츠

use crate::dsl::*;

pub fn tables() -> Vec<Table> {
    vec![
        table("digital", "online_account", "온라인회원")
            .desc("홈페이지·앱 로그인 계정. 고객 한 명이 계정 하나를 갖는다")
            .kind(Kind::Master)
            .rows(269_000)
            .cols([
                col("account_id", "bigint", "회원ID").pk().identity(),
                col("customer_id", "bigint", "고객ID").nn().unique().fk("customer.customer.customer_id"),
                col("login_id", "varchar(30)", "로그인ID").nn().unique().desc("소문자로 저장"),
                col("password_hash", "varchar(200)", "비밀번호해시").desc("Argon2id PHC 문자열. NULL 이면 비밀번호 로그인 불가(생성 데이터)"),
                col("account_status", "varchar(2)", "계정상태").nn().default("'01'").desc("01 정상, 02 잠금, 03 휴면, 04 탈퇴"),
                col("join_channel", "varchar(2)", "가입채널").nn().desc("01 PC웹, 02 모바일웹, 03 모바일앱"),
                col("joined_at", "timestamptz", "가입일시").nn(),
                col("last_login_at", "timestamptz", "최종로그인일시"),
                col("login_fail_count", "smallint", "연속로그인실패횟수").nn().default("0"),
                col("locked_until", "timestamptz", "잠금해제일시"),
                col("password_changed_at", "timestamptz", "비밀번호변경일시"),
                col("withdrawn_at", "timestamptz", "탈퇴일시"),
            ])
            .check("login_id = lower(login_id)"),
        table("digital", "login_history", "로그인이력")
            .desc("온라인회원 로그인 시도 결과 (월별 RANGE 파티션)")
            .kind(Kind::History)
            .rows(1_580_000)
            .partition(monthly("logged_in_at", WIN_RECENT))
            .cols([
                col("login_history_id", "bigint", "로그인이력ID").pk().seq(),
                col("account_id", "bigint", "회원ID").nn().reference("digital.online_account.account_id"),
                col("logged_in_at", "timestamptz", "로그인일시").nn(),
                col("login_method", "varchar(2)", "로그인방법").nn().desc("01 아이디·비밀번호, 02 간편비밀번호, 03 생체인증, 04 간편인증서, 05 체험 로그인"),
                col("access_channel", "varchar(2)", "접속채널").nn().desc("01 PC웹, 02 모바일웹, 03 모바일앱"),
                col("result_code", "varchar(2)", "결과코드").nn().desc("00 성공, 01 비밀번호 불일치, 02 계정 잠김"),
                col("client_ip", "inet", "클라이언트IP"),
            ])
            .index(index(["account_id", "logged_in_at"])),
        table("digital", "web_session", "웹세션")
            .desc("고객·직원 로그인 세션. 쿠키의 토큰은 저장하지 않고 해시만 보관한다")
            .kind(Kind::Transaction)
            .rows(0)
            .cols([
                col("token_hash", "varchar(64)", "토큰해시").pk().desc("SHA-256"),
                col("user_type", "varchar(2)", "이용자구분").nn().desc("01 고객, 02 직원"),
                col("account_id", "bigint", "회원ID").fk("digital.online_account.account_id"),
                col("user_id", "varchar(30)", "사용자ID").fk("common.app_user.user_id"),
                col("created_at", "timestamptz", "생성일시").nn().default("now()"),
                col("last_seen_at", "timestamptz", "최종이용일시").nn().default("now()"),
                col("expires_at", "timestamptz", "만료일시").nn(),
                col("client_ip", "inet", "클라이언트IP"),
            ])
            .index(index(["account_id"]))
            .index(index(["expires_at"]))
            .check("(user_type = '01' AND account_id IS NOT NULL) OR (user_type = '02' AND user_id IS NOT NULL)"),
        table("digital", "identity_verification", "본인인증이력")
            .desc("회원가입·청약·보험금청구 등에서 수행한 본인인증 결과")
            .kind(Kind::Transaction)
            .rows(387_000)
            .cols([
                col("verification_id", "bigint", "본인인증ID").pk().identity(),
                col("customer_id", "bigint", "고객ID").nn().fk("customer.customer.customer_id"),
                col("purpose_code", "varchar(2)", "인증목적").nn().desc("01 회원가입, 02 보험청약, 03 보험금청구, 04 계약변경, 05 대출·해지"),
                col("method_code", "varchar(2)", "인증수단").nn().desc("01 휴대폰, 02 공동인증서, 03 간편인증서"),
                col("result_code", "varchar(2)", "인증결과").nn().desc("01 성공, 02 실패"),
                col("verified_at", "timestamptz", "인증일시").nn(),
            ])
            .index(index(["customer_id", "verified_at"])),
        table("digital", "premium_quote", "보험료설계")
            .desc("보험료 계산 결과. 저장하거나 청약으로 이어진 설계를 추적한다(최근 12개월 보관)")
            .kind(Kind::Transaction)
            .rows(511_000)
            .cols([
                col("quote_id", "bigint", "설계ID").pk().identity(),
                col("customer_id", "bigint", "고객ID").fk("customer.customer.customer_id").desc("비회원 계산이면 NULL"),
                col("product_id", "integer", "상품ID").nn().fk("product.product.product_id"),
                col("product_version_id", "integer", "상품버전ID").nn().fk("product.product_version.product_version_id"),
                col("quoted_at", "timestamptz", "설계일시").nn(),
                col("access_channel", "varchar(2)", "접속채널").nn().desc("01 PC웹, 02 모바일웹, 03 모바일앱"),
                col("insured_birth_date", "date", "피보험자생년월일").nn(),
                col("gender", "char(1)", "성별").nn(),
                col("smoker_yn", "char(1)", "흡연여부").nn(),
                col("insurance_term", "smallint", "보험기간(년)").nn(),
                col("payment_term", "smallint", "납입기간(년)").nn(),
                col("payment_frequency", "varchar(2)", "납입주기").nn(),
                col("main_sum_assured", "numeric(15,0)", "주계약가입금액").nn(),
                col("total_premium", "numeric(15,0)", "합계보험료").nn(),
                col("quote_status", "varchar(2)", "설계상태").nn().desc("01 계산, 02 저장, 03 청약전환, 04 만료"),
                col("application_id", "bigint", "전환청약ID").fk("underwriting.application.application_id"),
            ])
            .index(index(["customer_id", "quoted_at"]))
            .index(index(["quoted_at"]))
            .index(index(["application_id"]).filter("application_id IS NOT NULL")),
        table("digital", "premium_quote_coverage", "보험료설계담보")
            .desc("설계에 담은 담보별 가입금액과 보험료")
            .kind(Kind::Transaction)
            .rows(1_100_000)
            .cols([
                col("quote_id", "bigint", "설계ID").pk().fk("digital.premium_quote.quote_id"),
                col("coverage_id", "integer", "담보ID").pk().fk("product.coverage.coverage_id"),
                col("sum_assured", "numeric(15,0)", "가입금액").nn(),
                col("premium", "numeric(12,0)", "보험료").nn(),
            ]),
        table("digital", "application_draft", "온라인청약진행")
            .desc("온라인 청약서 작성 단계와 임시저장 내용. 제출·만료되면 입력값을 지운다")
            .kind(Kind::Transaction)
            .rows(186_000)
            .cols([
                col("draft_id", "bigint", "청약진행ID").pk().identity(),
                col("draft_key", "uuid", "진행키").nn().unique().default("gen_random_uuid()").desc("주소에 쓰는 추측할 수 없는 값"),
                col("customer_id", "bigint", "고객ID").nn().fk("customer.customer.customer_id"),
                col("product_id", "integer", "상품ID").nn().fk("product.product.product_id"),
                col("quote_id", "bigint", "설계ID").fk("digital.premium_quote.quote_id"),
                col("application_id", "bigint", "청약ID").fk("underwriting.application.application_id"),
                col("current_step", "smallint", "진행단계").nn().desc("1 가입자정보, 2 계약전알릴의무, 3 약관·서명, 4 심사결과, 5 초회보험료, 6 가입완료"),
                col("draft_status", "varchar(2)", "진행상태").nn().desc("01 작성중, 02 제출완료, 03 중단"),
                col("access_channel", "varchar(2)", "접속채널").nn().desc("01 PC웹, 02 모바일웹, 03 모바일앱"),
                col("form_data", "jsonb", "입력값").desc("건강정보가 들어 있어 제출·중단 시 NULL 로 비운다"),
                col("started_at", "timestamptz", "시작일시").nn(),
                col("updated_at", "timestamptz", "수정일시").nn(),
                col("expires_at", "timestamptz", "만료일시").nn(),
            ])
            .index(index(["customer_id", "draft_status"]))
            .index(index(["application_id"]).filter("application_id IS NOT NULL"))
            .index(index(["started_at"])),
        table("digital", "electronic_signature", "전자서명")
            .desc("온라인 청약·보전·청구 서류의 전자서명 기록")
            .kind(Kind::Transaction)
            .rows(758_000)
            .cols([
                col("signature_id", "bigint", "전자서명ID").pk().identity(),
                col("customer_id", "bigint", "서명고객ID").nn().fk("customer.customer.customer_id"),
                col("document_type", "varchar(2)", "서명문서").nn().desc("01 청약서, 02 계약전알릴의무 확인, 03 상품설명서 확인, 04 약관 수령, 05 보전신청서, 06 보험금청구서, 07 대출약정서, 08 해지신청서"),
                col("target_type", "varchar(20)", "대상구분").nn().desc("APPLICATION, POLICY, CLAIM, LOAN"),
                col("target_id", "bigint", "대상ID").nn(),
                col("document_hash", "varchar(64)", "문서해시").nn().desc("서명 당시 문서 내용의 SHA-256"),
                col("signed_at", "timestamptz", "서명일시").nn(),
                col("client_ip", "inet", "클라이언트IP"),
            ])
            .index(index(["target_type", "target_id"]))
            .index(index(["customer_id"])),
        table("digital", "inquiry", "1:1문의")
            .desc("홈페이지·앱으로 접수한 고객 문의와 답변")
            .kind(Kind::Transaction)
            .rows(43_300)
            .cols([
                col("inquiry_id", "bigint", "문의ID").pk().identity(),
                col("customer_id", "bigint", "고객ID").nn().fk("customer.customer.customer_id"),
                col("policy_id", "bigint", "계약ID").fk("policy.policy.policy_id"),
                col("inquiry_category", "varchar(2)", "문의유형").nn().desc("공통코드 CONTACT_CATEGORY"),
                col("title", "varchar(100)", "제목").nn(),
                col("content", "varchar(2000)", "문의내용").nn(),
                col("inquiry_status", "varchar(2)", "처리상태").nn().desc("01 접수, 02 답변완료"),
                col("inquired_at", "timestamptz", "문의일시").nn(),
                col("answer", "varchar(2000)", "답변내용"),
                col("answered_by", "varchar(30)", "답변자ID").fk("common.app_user.user_id"),
                col("answered_at", "timestamptz", "답변일시"),
            ])
            .index(index(["customer_id", "inquired_at"]))
            .index(index(["inquired_at"]).filter("inquiry_status = '01'")),
        table("digital", "notification", "알림")
            .desc("회원에게 보낸 업무 알림(최근 90일 보관)")
            .kind(Kind::Transaction)
            .rows(894_000)
            .cols([
                col("notification_id", "bigint", "알림ID").pk().identity(),
                col("customer_id", "bigint", "고객ID").nn().fk("customer.customer.customer_id"),
                col("notification_type", "varchar(2)", "알림유형").nn().desc("01 청약, 02 납입, 03 보험금, 04 계약관리, 05 문의답변"),
                col("title", "varchar(100)", "제목").nn(),
                col("body", "varchar(500)", "내용").nn(),
                col("link_path", "varchar(200)", "연결화면"),
                col("sent_at", "timestamptz", "발송일시").nn(),
                col("read_at", "timestamptz", "확인일시"),
            ])
            .index(index(["customer_id", "sent_at"])),
        table("digital", "notice", "공지사항")
            .desc("홈페이지 공지")
            .kind(Kind::Reference)
            .rows(8)
            .cols([
                col("notice_id", "integer", "공지ID").pk().identity(),
                col("notice_category", "varchar(2)", "공지유형").nn().desc("01 안내, 02 상품, 03 시스템, 04 소비자보호"),
                col("title", "varchar(200)", "제목").nn(),
                col("content", "varchar(4000)", "내용").nn(),
                col("published_date", "date", "게시일").nn(),
                col("pinned_yn", "char(1)", "상단고정여부").nn().default("'N'"),
                col("use_yn", "char(1)", "게시여부").nn().default("'Y'"),
            ]),
        table("digital", "faq", "자주묻는질문")
            .desc("고객센터 FAQ")
            .kind(Kind::Reference)
            .rows(23)
            .cols([
                col("faq_id", "integer", "FAQ ID").pk().identity(),
                col("faq_category", "varchar(2)", "문의유형").nn().desc("공통코드 CONTACT_CATEGORY"),
                col("question", "varchar(200)", "질문").nn(),
                col("answer", "varchar(2000)", "답변").nn(),
                col("sort_order", "smallint", "정렬순서").nn(),
                col("use_yn", "char(1)", "게시여부").nn().default("'Y'"),
            ]),
        table("digital", "product_display", "온라인상품전시")
            .desc("온라인에서 가입할 수 있는 상품과 전시 문구")
            .kind(Kind::Reference)
            .rows(8)
            .cols([
                col("product_id", "integer", "상품ID").pk().fk("product.product.product_id"),
                col("display_name", "varchar(50)", "전시명").nn().desc("(무) 표기를 뺀 짧은 이름"),
                col("headline", "varchar(100)", "대표문구").nn(),
                col("summary", "varchar(300)", "요약설명").nn(),
                col("key_points", "text[]", "핵심보장").nn(),
                col("sort_order", "smallint", "정렬순서").nn(),
                col("use_yn", "char(1)", "전시여부").nn().default("'Y'"),
            ]),
    ]
}
