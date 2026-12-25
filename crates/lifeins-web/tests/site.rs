//! 실제 데이터베이스에 대고 사이트를 돌려 보는 시험.
//!
//! `LIFEINS_TEST_DB` 에 시험용 데이터베이스 이름을 넣었을 때만 돌아간다. 접속 정보는 PGHOST 등을 따른다.
//! 계약과 청구를 실제로 만들고 영업일도 넘기므로, 지워도 되는 데이터베이스를 쓴다.
//!
//! ```text
//! lifeins build -s 0.02 -d lifeins_test --drop
//! LIFEINS_TEST_DB=lifeins_test cargo test -p lifeins-web --test site
//! ```

mod browser;

use std::sync::atomic::{AtomicU32, Ordering};

use axum::http::StatusCode;
use browser::{Browser, Fields, File, Page, Site, fields, site};
use lifeins_web::domain::{pricing, product};

const PASSWORD: &str = "test-cloud-2026";

/// 시험마다 겹치지 않는 아이디
fn new_login() -> String {
    static NEXT: AtomicU32 = AtomicU32::new(0);
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).expect("시각").as_millis() % 1_000_000_000;
    format!("t{now}{}", NEXT.fetch_add(1, Ordering::Relaxed))
}

async fn number(site: &Site, sql: &str, id: i64) -> i64 {
    site.db().await.query_one(&format!("SELECT ({sql})::bigint"), &[&id]).await.unwrap_or_else(|e| panic!("{sql}: {e}")).get(0)
}

async fn text(site: &Site, sql: &str, id: i64) -> String {
    site.db().await.query_one(&format!("SELECT ({sql})::text"), &[&id]).await.unwrap_or_else(|e| panic!("{sql}: {e}")).get(0)
}

/// 새 고객으로 가입하고 로그인된 브라우저를 돌려준다
async fn join(site: &Site, name: &str, birth: &str) -> (Browser, String, i64) {
    let mut b = site.browser();
    let login = new_login();
    let form = b.get("/join").await;
    let page = b
        .submit(
            &form,
            "/join",
            &[
                ("name", name),
                ("birth", birth),
                ("gender", "F"),
                ("mobile", "010-0123-4567"),
                ("email", "test@example.com"),
                ("address", "시험로 1"),
                ("region", &region(site).await),
                ("login_id", &login),
                ("password", PASSWORD),
                ("password2", PASSWORD),
                ("agree_terms", "Y"),
                ("agree_privacy", "Y"),
            ],
        )
        .await;
    assert!(b.cookies.contains_key("cb_session"), "가입 실패: {}", page.problem());
    let id = site
        .db()
        .await
        .query_one("SELECT customer_id FROM digital.online_account WHERE login_id = $1", &[&login])
        .await
        .expect("새 계정")
        .get(0);
    (b, login, id)
}

async fn region(site: &Site) -> String {
    site.db().await.query_one("SELECT region_code FROM common.region ORDER BY 1 LIMIT 1", &[]).await.expect("지역").get(0)
}

/// 설계에서 서명까지 마치고 심사 결과 화면을 돌려준다. 모든 질문에 '아니요'라고 답한다
async fn sign_up(b: &mut Browser, code: &str, signer: &str, design: &[(&str, &str)]) -> Page {
    let shop = b.get(&format!("/products/{code}")).await;
    let step1 = b.submit(&shop, &format!("/products/{code}/apply"), design).await;
    assert!(step1.path.starts_with("/apply/"), "{code} 설계가 넘어가지 않았습니다: {} {}", step1.path, step1.problem());
    let key = step1.path.trim_start_matches("/apply/").split('?').next().expect("청약서 열쇠").to_string();
    let step2 = b.submit(&step1, &format!("/apply/{key}/applicant"), &[("job", "J01")]).await;
    let mut answers = step2.form(&format!("/apply/{key}/disclosure"));
    for n in 1..=11 {
        let name = format!("Q{n:02}");
        if step2.body.contains(&format!("name=\"{name}\"")) {
            answers.insert(name, "N".into());
        }
    }
    if step2.body.contains("name=\"height\"") {
        answers.extend(fields(&[("height", "165"), ("weight", "58")]));
    }
    let step3 = b.post(&format!("/apply/{key}/disclosure"), &answers).await;
    let consent = [
        ("agree_privacy", "Y"),
        ("agree_health", "Y"),
        ("agree_share", "Y"),
        ("agree_edoc", "Y"),
        ("agree_read", "Y"),
        ("signature", signer),
    ];
    let decided = b.submit(&step3, &format!("/apply/{key}/sign"), &consent).await;
    assert!(decided.path.starts_with("/my/applications/"), "{code} 청약이 접수되지 않았습니다: {} {}", decided.path, decided.problem());
    decided
}

/// 승낙된 청약의 첫 보험료를 낸다
async fn pay_first(b: &mut Browser, decided: &Page) -> Page {
    let application = decided.id_after("/my/applications/");
    b.submit(decided, &format!("/my/applications/{application}/pay"), &[("method", "01"), ("bank", "004")]).await
}

/// 설계에서 첫 보험료까지 내고 새 계약번호를 돌려준다
async fn buy(b: &mut Browser, code: &str, signer: &str, design: &[(&str, &str)]) -> i64 {
    let decided = sign_up(b, code, signer, design).await;
    let paid = pay_first(b, &decided).await;
    let link = paid.link("/my/policies/").unwrap_or_else(|| panic!("{code} 첫 보험료를 내지 못했습니다: {}", paid.problem()));
    link.trim_start_matches("/my/policies/").parse().expect("계약번호")
}

// ---------------------------------------------------------------------------
// 화면과 보험료
// ---------------------------------------------------------------------------

#[tokio::test]
async fn every_public_page_opens() {
    let Some(site) = site(true).await else { return };
    let mut b = site.browser();
    let codes: Vec<String> = site
        .db()
        .await
        .query("SELECT p.product_code FROM digital.product_display d JOIN product.product p USING (product_id) WHERE d.use_yn = 'Y'", &[])
        .await
        .expect("상품")
        .iter()
        .map(|r| r.get(0))
        .collect();
    assert!(codes.len() >= 8);
    let mut paths: Vec<String> =
        ["/", "/products", "/disclosure", "/support", "/login", "/join", "/staff/login"].map(String::from).to_vec();
    paths.extend(codes.iter().flat_map(|c| [format!("/products/{c}"), format!("/disclosure/{c}")]));
    for path in &paths {
        let page = b.get(path).await;
        assert_eq!(page.status, StatusCode::OK, "{path}");
        assert!(page.body.contains("클라우드브로생명"), "{path}");
        let header = |name: &str| page.headers.get(name).and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
        assert!(header("content-security-policy").contains("frame-ancestors 'none'"), "{path}");
        assert_eq!((header("x-content-type-options").as_str(), header("cache-control").as_str()), ("nosniff", "no-store"), "{path}");
    }
    assert_eq!(b.get("/products/NOPE").await.status, StatusCode::NOT_FOUND);
    assert_eq!(b.get("/no-such-page").await.status, StatusCode::NOT_FOUND);
    // 엉뚱한 입력에도 서버 오류를 내지 않는다
    for bad in [
        "/products/DR001?birth=x&term=7-7&sa_3=-5&freq=99",
        "/products/DR001?birth=1850-01-01",
        "/products/DR004?birth=1990-01-01",
        "/products/DR001?sa_3=99999999999999999999",
        "/support?category=zz&page=-3",
    ] {
        let page = b.get(bad).await;
        assert!(page.status.is_success(), "{bad}: {}", page.status);
    }
}

/// 사이트의 보험료 계산이 데이터 생성기(SQL)가 만든 온라인 청약의 담보별 보험료와 1원까지 같은지 본다
#[tokio::test]
async fn premiums_match_the_generated_applications() {
    let Some(site) = site(true).await else { return };
    let c = site.db().await;
    let rows = c
        .query(
            "SELECT p.product_code, a.application_date, i.birth_date, COALESCE(i.gender::text, 'M') AS gender, COALESCE(i.smoker_yn, 'N') = 'Y' AS smoker, a.insurance_term, a.payment_term, a.payment_frequency, \
                    array_agg(ac.coverage_id ORDER BY ac.coverage_id) AS ids, array_agg(ac.sum_assured::bigint ORDER BY ac.coverage_id) AS sums, array_agg(ac.premium::bigint ORDER BY ac.coverage_id) AS premiums \
               FROM underwriting.application a JOIN product.product p USING (product_id) JOIN customer.customer i ON i.customer_id = a.insured_customer_id JOIN underwriting.application_coverage ac USING (application_id) \
              WHERE a.channel_type = '05' AND a.application_date <= DATE '2026-09-15' \
                AND NOT EXISTS (SELECT 1 FROM underwriting.application later WHERE later.insured_customer_id = a.insured_customer_id AND later.application_date > DATE '2026-09-15') \
              GROUP BY a.application_id, p.product_code, i.customer_id ORDER BY md5(a.application_id::text) LIMIT 600",
            &[],
        )
        .await
        .expect("온라인 청약");
    let mut seen = std::collections::BTreeSet::new();
    for r in &rows {
        let (code, on): (String, chrono::NaiveDate) = (r.get(0), r.get(1));
        let product = product::by_code(&c, &code, on).await.expect("상품").unwrap_or_else(|| panic!("{code} {on}"));
        let coverages = product::coverages(&c, product.product_version_id).await.expect("담보");
        let (ids, sums, premiums): (Vec<i32>, Vec<i64>, Vec<i64>) = (r.get(8), r.get(9), r.get(10));
        let plan = pricing::Plan {
            birth: r.get(2),
            gender: r.get(3),
            smoker: r.get(4),
            insurance_term: r.get(5),
            payment_term: r.get(6),
            frequency: r.get(7),
            sums: ids.iter().copied().zip(sums).collect(),
        };
        let quote = pricing::quote(&c, &product, &coverages, plan.clone(), on).await.expect("보험료");
        assert_eq!(quote.problem, None, "{code} {plan:?}");
        for (id, premium) in ids.iter().zip(&premiums) {
            let line = quote.lines.iter().find(|l| l.coverage.coverage_id == *id).expect("담보");
            assert_eq!(line.premium, *premium, "{code} {on} 담보 {id} {plan:?}");
        }
        assert_eq!(quote.total, premiums.iter().sum::<i64>());
        seen.insert(code);
    }
    assert!(rows.len() == 600 && seen.len() == 8, "표본 {}건, 상품 {seen:?}", rows.len());
}

// ---------------------------------------------------------------------------
// 고객 업무
// ---------------------------------------------------------------------------

#[tokio::test]
async fn a_customer_buys_borrows_claims_and_leaves() {
    let Some(site) = site(true).await else { return };
    let (mut b, login, customer) = join(&site, "시험하나", "1990-04-05").await;

    // 실손: 가입한 날 병원에 다녀와 소액을 청구하면 바로 지급된다. 10만원에서 20%(최소 1만원)를 뺀 8만원
    let medical = buy(&mut b, "MD001", "시험하나", &[("birth", "1990-04-05"), ("gender", "F")]).await;
    assert_eq!(text(&site, "SELECT policy_status FROM policy.policy WHERE policy_id = $1", medical).await, "01");
    let today: String = site.state.today().await.expect("영업일").to_string();
    let form = b.get(&format!("/my/claims/new?policy={medical}")).await;
    let outpatient = number(&site, "SELECT policy_coverage_id FROM policy.policy_coverage pc JOIN product.coverage c USING (coverage_id) WHERE pc.policy_id = $1 AND c.coverage_code = 'R_MD_DIS_OUT'", medical).await;
    let mut claim = form.form("/my/claims");
    claim.extend(fields(&[
        ("accident_date", &today),
        ("accident_type", "01"),
        ("hospital", "시험의원"),
        ("detail", "감기로 진료를 받았습니다."),
        (&format!("c_{outpatient}"), "100,000"),
    ]));
    let receipt = File { field: "file_03", name: "../../영수증<1>.exe.pdf", bytes: b"%PDF-1.4\nreceipt" };
    let done = b.upload("/my/claims", &claim, &[receipt]).await;
    assert!(done.flash().contains("바로 지급"), "{} {}", done.flash(), done.problem());
    let claim_id = done.id_after("/my/claims/");
    assert_eq!(number(&site, "SELECT paid_amount FROM claim.claim WHERE claim_id = $1", claim_id).await, 80_000);
    // 올린 서류는 이름에서 경로와 꺾쇠를 뺀 채 본인에게만 내려간다
    let file = b.get(&done.link(&format!("/my/claims/{claim_id}/documents/")).expect("서류 링크")).await;
    let disposition = file.headers["content-disposition"].to_str().expect("파일 이름").to_string();
    assert!(
        file.body.starts_with("%PDF")
            && disposition.starts_with("attachment;")
            && !disposition.contains("%2F")
            && !disposition.contains(".."),
        "{disposition}"
    );
    // 같은 실손보험을 하나 더 들 수 없다
    let shop = b.get("/products/MD001").await;
    let second = b.submit(&shop, "/products/MD001/apply", &[("birth", "1990-04-05"), ("gender", "F")]).await;
    let refused = if second.path.starts_with("/apply/") {
        let key = second.path[7..].split('?').next().unwrap().to_string();
        b.submit(&second, &format!("/apply/{key}/applicant"), &[("job", "J01")]).await
    } else {
        second
    };
    assert!(refused.body.contains("하나만"), "{} {}", refused.path, refused.problem());

    // 정기보험: 바로 철회하면 낸 보험료를 모두 돌려받는다
    let term = buy(&mut b, "DR001", "시험하나", &[("birth", "1990-04-05"), ("gender", "F"), ("freq", "04")]).await;
    let paid = number(&site, "SELECT accumulated_premium FROM policy.policy WHERE policy_id = $1", term).await;
    let page = b.get(&format!("/my/policies/{term}/cancel")).await;
    let left = b.submit(&page, &format!("/my/policies/{term}/cancel"), &[("agree", "Y")]).await;
    assert!(left.flash().contains("철회"), "{} {}", left.flash(), left.problem());
    assert_eq!(number(&site, "SELECT refund_amount FROM billing.premium_refund WHERE policy_id = $1", term).await, paid);
    assert_eq!(text(&site, "SELECT policy_status || cash_value FROM policy.policy WHERE policy_id = $1", term).await, "070");

    // 저축보험 일시납: 약관대출을 받고 갚는다
    let saving = buy(&mut b, "DR006", "시험하나", &[("birth", "1990-04-05"), ("gender", "F"), ("term", "10-0")]).await;
    let loan_path = format!("/my/policies/{saving}/loan");
    let page = b.get(&loan_path).await;
    let refused = b.submit(&page, &loan_path, &[("amount", "900000000"), ("agree", "Y")]).await;
    assert!(!refused.problem().is_empty(), "한도를 넘는 대출은 막아야 한다");
    let lent = b.submit(&page, &loan_path, &[("amount", "5000000"), ("agree", "Y")]).await;
    assert!(lent.flash().contains("대출금"), "{}", lent.problem());
    let loan = number(&site, "SELECT loan_id FROM policy.policy_loan WHERE policy_id = $1", saving).await;
    let page = b.get(&loan_path).await;
    let repaid = b.submit(&page, &format!("{loan_path}/{loan}"), &[("amount", "2000000")]).await;
    assert!(repaid.flash().contains("갚"), "{}", repaid.problem());
    assert_eq!(number(&site, "SELECT outstanding_balance FROM policy.policy_loan WHERE loan_id = $1", loan).await, 3_000_000);
    // 대출이 남은 채로는 철회할 수 없고, 다 갚으면 할 수 있다
    let cancel_path = format!("/my/policies/{saving}/cancel");
    let page = b.get(&cancel_path).await;
    let refused = b.submit(&page, &cancel_path, &[("agree", "Y")]).await;
    assert!(refused.problem().contains("약관대출"), "{} {}", refused.flash(), refused.problem());
    let page = b.get(&loan_path).await;
    b.submit(&page, &format!("{loan_path}/{loan}"), &[("amount", "3000000")]).await;
    let page = b.get(&cancel_path).await;
    let left = b.submit(&page, &cancel_path, &[("agree", "Y")]).await;
    assert!(left.flash().contains("철회"), "{} {}", left.flash(), left.problem());

    // 로그아웃하면 볼 수 없다
    b.post("/logout", &Fields::new()).await;
    assert!(b.get("/my").await.path.starts_with("/login"));
    let page = b.get("/login").await;
    let back = b.submit(&page, "/login", &[("login_id", &login), ("password", PASSWORD), ("next", "https://evil.example/")]).await;
    assert_eq!(back.path, "/my", "다른 사이트로 보내지 않는다");
    assert_eq!(number(&site, "SELECT count(*) FROM policy.policy WHERE policyholder_customer_id = $1", customer).await, 3);
}

/// 같은 일을 동시에 여러 번 요청해도 한 번만 처리된다
#[tokio::test]
async fn simultaneous_requests_are_processed_once() {
    let Some(site) = site(true).await else { return };
    let (mut b, _, customer) = join(&site, "시험동시", "1993-03-04").await;
    let person = [("birth", "1993-03-04"), ("gender", "F")];

    // 첫 보험료 내기를 네 번 겹쳐 보내도 계약과 결제는 하나다
    let decided = sign_up(&mut b, "DR001", "시험동시", &person).await;
    let mut tabs = [b.clone(), b.clone(), b.clone(), b.clone()];
    let [one, two, three, four] = &mut tabs;
    tokio::join!(pay_first(one, &decided), pay_first(two, &decided), pay_first(three, &decided), pay_first(four, &decided));
    let application = decided.id_after("/my/applications/");
    assert_eq!(number(&site, "SELECT count(*) FROM policy.policy WHERE application_id = $1", application).await, 1);
    assert_eq!(
        number(&site, "SELECT count(*) FROM billing.payment_transaction WHERE application_id = $1 AND txn_status = '01'", application)
            .await,
        1
    );

    // 실손 청약서를 두 장 써서 둘 다 승낙받아도 계약은 하나만 성립한다
    let first = sign_up(&mut b, "MD001", "시험동시", &person).await;
    let second = sign_up(&mut b, "MD001", "시험동시", &person).await;
    let mut other = b.clone();
    let (x, y) = tokio::join!(pay_first(&mut b, &first), pay_first(&mut other, &second));
    let refused = if x.problem().is_empty() { &y } else { &x };
    assert!(refused.problem().contains("이미 실손의료비보험"), "{} / {}", x.problem(), y.problem());
    let sql = "SELECT count(*) FROM policy.policy p JOIN product.product pr USING (product_id) WHERE p.insured_customer_id = $1 AND pr.product_category = '09'";
    assert_eq!(number(&site, sql, customer).await, 1);

    // 영업일 마감도 한 사람만 할 수 있다
    let mut admin = site.browser();
    admin.enter_as("ADMIN").await;
    let mut also = admin.clone();
    let page = admin.get("/staff/operations").await;
    let before = site.state.today().await.expect("영업일");
    let (x, y) =
        tokio::join!(admin.submit(&page, "/staff/operations", &[("days", "1")]), also.submit(&page, "/staff/operations", &[("days", "1")]));
    let closed = [&x, &y].iter().filter(|p| p.flash().contains("마감")).count();
    assert!(closed >= 1 && !x.status.is_server_error() && !y.status.is_server_error(), "{} {}", x.status, y.status);
    let days = number(
        &site,
        "SELECT count(*) FROM common.business_day WHERE day_status = '02' AND business_date > DATE '2026-09-15' AND $1::bigint >= 0",
        0,
    )
    .await;
    let opened = number(&site, "SELECT count(*) FROM common.business_day WHERE day_status = '01' AND $1::bigint >= 0", 0).await;
    assert!(site.state.today().await.expect("영업일") > before && opened == 1 && days >= closed as i64);
}

/// 저축보험을 해지하면 해약환급금에서 남은 약관대출을 뺀 금액을 받는다
#[tokio::test]
async fn surrender_pays_the_cash_value_minus_the_loan() {
    let Some(site) = site(true).await else { return };
    let mut b = site.browser();
    let personas = b.get("/login").await;
    let saver = personas
        .body
        .split("value=\"")
        .skip(1)
        .find(|p| p.contains("약관대출을 받거나"))
        .and_then(|p| p.split('"').next())
        .expect("저축보험 체험 고객")
        .to_string();
    let home = b.post("/login/demo", &fields(&[("customer_id", &saver)])).await;
    assert_eq!(home.path, "/my");
    let c = site.db().await;
    let policy: i64 = c
        .query_one(
            "SELECT p.policy_id FROM policy.policy p JOIN product.product pr USING (product_id) WHERE p.policyholder_customer_id = $1::text::bigint AND p.policy_status = '01' AND pr.product_category IN ('05','06') AND p.cash_value > 5000000 \
              ORDER BY p.policy_id DESC LIMIT 1",
            &[&saver],
        )
        .await
        .expect("저축성 계약")
        .get(0);
    let path = format!("/my/policies/{policy}/loan");
    let page = b.get(&path).await;
    // 이미 한도까지 빌린 계약이면 빌리는 폼이 없다. 그 대출로 이어서 본다
    if page.has_form(&path) {
        let lent = b
            .submit(
                &page,
                &path,
                &[("amount", "300000"), ("agree", "Y"), ("source", "other"), ("bank", "004"), ("account", "110-123-456789")],
            )
            .await;
        assert!(lent.flash().contains("대출금"), "{}", lent.problem());
    }
    let principal = number(
        &site,
        "SELECT sum(outstanding_balance) FROM policy.policy_loan WHERE policy_id = $1 AND loan_status IN ('01','03')",
        policy,
    )
    .await;
    let value = number(&site, "SELECT policy.fn_estimate_surrender_value($1)", policy).await;
    let page = b.get(&format!("/my/policies/{policy}/cancel")).await;
    let left = b
        .submit(
            &page,
            &format!("/my/policies/{policy}/cancel"),
            &[("agree", "Y"), ("reason", "01"), ("source", "other"), ("bank", "004"), ("account", "110-123-456789")],
        )
        .await;
    assert!(left.flash().contains("해지"), "{}", left.problem());
    let surrender = c.query_one("SELECT paid_amount::bigint, loan_offset_amount::bigint, (reserve_amount - surrender_charge)::bigint FROM policy.surrender WHERE policy_id = $1", &[&policy]).await.expect("해지");
    let (payout, offset, cash_value): (i64, i64, i64) = (surrender.get(0), surrender.get(1), surrender.get(2));
    assert_eq!((payout + offset, cash_value), (value, value));
    assert!(offset >= principal && offset < principal * 11 / 10, "원금 {principal} 에 이자를 더해 뺀다: {offset}");
    assert_eq!(text(&site, "SELECT policy_status || cash_value FROM policy.policy WHERE policy_id = $1", policy).await, "040");
    assert_eq!(
        number(&site, "SELECT count(*) FROM policy.policy_loan WHERE policy_id = $1 AND loan_status IN ('01','03')", policy).await,
        0
    );
}

/// 저축보험이 만기가 되면 만기보험금을 보내고, 남은 약관대출은 그 돈으로 갚는다
#[tokio::test]
async fn maturity_pays_the_benefit_and_settles_the_loan() {
    let Some(site) = site(true).await else { return };
    let (mut b, ..) = join(&site, "시험만기", "1991-06-07").await;
    let policy = buy(&mut b, "DR006", "시험만기", &[("birth", "1991-06-07"), ("gender", "F"), ("term", "5-0")]).await;
    let path = format!("/my/policies/{policy}/loan");
    let page = b.get(&path).await;
    assert!(b.submit(&page, &path, &[("amount", "4000000"), ("agree", "Y")]).await.flash().contains("대출금"));
    // 오늘이 만기인 계약으로 바꾸고 하루를 마감한다
    site.db()
        .await
        .execute("UPDATE policy.policy SET maturity_date = common.fn_business_date() WHERE policy_id = $1", &[&policy])
        .await
        .expect("만기일");
    let mut admin = site.browser();
    admin.enter_as("ADMIN").await;
    let page = admin.get("/staff/operations").await;
    assert!(admin.submit(&page, "/staff/operations", &[("days", "1")]).await.flash().contains("마감"));
    assert_eq!(text(&site, "SELECT policy_status || cash_value FROM policy.policy WHERE policy_id = $1", policy).await, "050");
    let benefit = number(&site, "SELECT main_sum_assured FROM policy.policy WHERE policy_id = $1", policy).await;
    assert_eq!(number(&site, "SELECT sum(net_amount) FROM claim.claim_payment WHERE policy_id = $1", policy).await, benefit);
    assert_eq!(
        text(&site, "SELECT loan_status || outstanding_balance || accrued_interest FROM policy.policy_loan WHERE policy_id = $1", policy)
            .await,
        "0200"
    );
    assert!(b.get("/my/notifications").await.body.contains("4,000,000원으로 약관대출"));
}

#[tokio::test]
async fn only_real_documents_are_accepted() {
    let Some(site) = site(true).await else { return };
    let (mut b, ..) = join(&site, "시험서류", "1985-02-03").await;
    let policy = buy(&mut b, "MD001", "시험서류", &[("birth", "1985-02-03"), ("gender", "F")]).await;
    let form = b.get(&format!("/my/claims/new?policy={policy}")).await;
    let coverage = number(&site, "SELECT min(policy_coverage_id) FROM policy.policy_coverage WHERE policy_id = $1", policy).await;
    let mut claim = form.form("/my/claims");
    claim.extend(fields(&[
        ("accident_date", &site.state.today().await.expect("영업일").to_string()),
        ("accident_type", "01"),
        ("detail", "입원했습니다."),
        (&format!("c_{coverage}"), "300000"),
    ]));
    let program = b.upload("/my/claims", &claim, &[File { field: "file_02", name: "진단서.pdf", bytes: b"MZ\x90\x00 program" }]).await;
    assert!(program.problem().contains("PDF, JPG, PNG") || program.body.contains("PDF, JPG, PNG 파일만"), "{}", program.status);
    let script = b.upload("/my/claims", &claim, &[File { field: "file_02", name: "a.png", bytes: b"<script>alert(1)</script>" }]).await;
    assert!(script.body.contains("PDF, JPG, PNG 파일만"));
    let mut big = b"%PDF-1.4\n".to_vec();
    big.resize(11 * 1024 * 1024, b'0');
    let large = b.upload("/my/claims", &claim, &[File { field: "file_02", name: "big.pdf", bytes: &big }]).await;
    assert!(large.body.contains("10MB"), "{}", large.status);
    let odd = b.upload("/my/claims", &claim, &[File { field: "file_99", name: "a.pdf", bytes: b"%PDF-1.4" }]).await;
    assert!(!odd.status.is_success() && !odd.status.is_server_error(), "{}", odd.status);
    assert_eq!(number(&site, "SELECT count(*) FROM claim.claim WHERE policy_id = $1", policy).await, 0);
}

// ---------------------------------------------------------------------------
// 보안
// ---------------------------------------------------------------------------

/// 주소의 번호를 바꿔 남의 계약·청구·증명서를 열거나 고칠 수 없다. 있는 번호인지도 알려 주지 않는다
#[tokio::test]
async fn customers_cannot_reach_each_others_records() {
    let Some(site) = site(true).await else { return };
    let (mut b, _, me) = join(&site, "시험남남", "1980-10-11").await;
    let c = site.db().await;
    let find = async |sql: &str| -> i64 { c.query_one(sql, &[&me]).await.unwrap_or_else(|e| panic!("{sql}: {e}")).get(0) };
    let policy = find("SELECT p.policy_id FROM policy.policy p JOIN digital.online_account a ON a.customer_id = p.policyholder_customer_id WHERE p.policy_status = '01' AND p.policyholder_customer_id <> $1 ORDER BY 1 LIMIT 1").await;
    let application = find("SELECT application_id FROM underwriting.application WHERE policyholder_customer_id <> $1 AND channel_type = '05' AND application_status = '02' ORDER BY 1 LIMIT 1").await;
    let claim = find(
        "SELECT claim_id FROM claim.claim JOIN claim.claim_document USING (claim_id) WHERE claimant_customer_id <> $1 ORDER BY 1 LIMIT 1",
    )
    .await;
    let document = c
        .query_one("SELECT min(document_id) FROM claim.claim_document WHERE claim_id = $1", &[&claim])
        .await
        .expect("서류")
        .get::<_, i64>(0);
    let certificate = find("SELECT certificate_id FROM policy.certificate_issue WHERE customer_id <> $1 ORDER BY 1 LIMIT 1").await;
    let inquiry = find("SELECT inquiry_id FROM digital.inquiry WHERE customer_id <> $1 ORDER BY 1 LIMIT 1").await;
    let notification = find("SELECT notification_id FROM digital.notification WHERE customer_id <> $1 ORDER BY 1 LIMIT 1").await;
    let loan = c
        .query_one("SELECT l.loan_id, l.policy_id FROM policy.policy_loan l WHERE l.loan_status = '01' ORDER BY 1 LIMIT 1", &[])
        .await
        .expect("대출");
    let (loan, loan_policy): (i64, i64) = (loan.get(0), loan.get(1));

    let reads = [
        format!("/my/policies/{policy}"),
        format!("/my/policies/{policy}/pay"),
        format!("/my/policies/{policy}/account"),
        format!("/my/policies/{policy}/beneficiary"),
        format!("/my/policies/{policy}/loan"),
        format!("/my/policies/{policy}/cancel"),
        format!("/my/policies/{policy}/reinstate"),
        format!("/my/policies/{policy}/certificates"),
        format!("/my/applications/{application}"),
        format!("/my/claims/{claim}"),
        format!("/my/claims/{claim}/documents/{document}"),
        format!("/my/claims/new?policy={policy}"),
        format!("/my/certificates/{certificate}"),
        format!("/my/inquiries/{inquiry}"),
        format!("/my/notifications/{notification}"),
        "/my/policies/999999999999".into(),
        "/apply/00000000000000000000000000000000".into(),
    ];
    for path in &reads {
        assert_eq!(b.get(path).await.status, StatusCode::NOT_FOUND, "{path}");
    }
    let before =
        text(&site, "SELECT policy_status || payment_method || cash_value || updated_at FROM policy.policy WHERE policy_id = $1", policy)
            .await;
    let anything = fields(&[
        ("agree", "Y"),
        ("amount", "500000"),
        ("method", "01"),
        ("bank", "004"),
        ("account", "110-123-456789"),
        ("day", "15"),
        ("source", "other"),
        ("reason", "01"),
        ("beneficiary", "heirs"),
        ("kind", "01"),
        ("until", "1"),
    ]);
    let writes = [
        format!("/my/policies/{policy}/pay"),
        format!("/my/policies/{policy}/account"),
        format!("/my/policies/{policy}/beneficiary"),
        format!("/my/policies/{policy}/loan"),
        format!("/my/policies/{loan_policy}/loan/{loan}"),
        format!("/my/policies/{policy}/cancel"),
        format!("/my/policies/{policy}/reinstate"),
        format!("/my/policies/{policy}/certificates"),
        format!("/my/applications/{application}/pay"),
        format!("/my/applications/{application}/withdraw"),
        format!("/my/claims/{claim}/cancel"),
    ];
    for path in &writes {
        assert_eq!(b.post(path, &anything).await.status, StatusCode::NOT_FOUND, "{path}");
    }
    let file = File { field: "file_10", name: "a.pdf", bytes: b"%PDF-1.4" };
    assert_eq!(b.upload(&format!("/my/claims/{claim}/documents"), &Fields::new(), &[file]).await.status, StatusCode::NOT_FOUND);
    assert_eq!(
        text(&site, "SELECT policy_status || payment_method || cash_value || updated_at FROM policy.policy WHERE policy_id = $1", policy)
            .await,
        before
    );

    // 로그인하지 않으면 로그인 화면으로, 고객은 직원 화면에 들어갈 수 없다
    let mut stranger = site.browser();
    for path in reads.iter().take(12).filter(|p| p.starts_with("/my")) {
        assert!(stranger.get(path).await.path.starts_with("/login?next="), "{path}");
    }
    for path in ["/staff", "/staff/customers", "/staff/operations"] {
        assert!(b.get(path).await.path.starts_with("/staff/login"), "{path}");
    }
}

#[tokio::test]
async fn staff_only_reach_their_own_duties() {
    let Some(site) = site(true).await else { return };
    let areas = [
        ("/staff/underwriting", "UNDERWRITER"),
        ("/staff/claims", "CLAIM_ADJUSTER"),
        ("/staff/inquiries", "CS_AGENT"),
        ("/staff/operations", "ADMIN"),
        ("/staff/access-log", "ADMIN"),
    ];
    let c = site.db().await;
    let claim: i64 = c.query_one("SELECT claim_id FROM claim.claim ORDER BY 1 DESC LIMIT 1", &[]).await.expect("청구").get(0);
    let application: i64 =
        c.query_one("SELECT application_id FROM underwriting.application ORDER BY 1 DESC LIMIT 1", &[]).await.expect("청약").get(0);
    let inquiry: i64 = c.query_one("SELECT inquiry_id FROM digital.inquiry ORDER BY 1 DESC LIMIT 1", &[]).await.expect("문의").get(0);
    let customer: i64 =
        c.query_one("SELECT policyholder_customer_id FROM policy.policy ORDER BY 1 LIMIT 1", &[]).await.expect("고객").get(0);
    let actions = [
        (format!("/staff/underwriting/{application}"), "UNDERWRITER"),
        (format!("/staff/reinstatements/{application}"), "UNDERWRITER"),
        (format!("/staff/claims/{claim}"), "CLAIM_ADJUSTER"),
        (format!("/staff/claims/{claim}/pay"), "CLAIM_ADJUSTER"),
        (format!("/staff/claims/{claim}/investigate"), "CLAIM_ADJUSTER"),
        (format!("/staff/inquiries/{inquiry}"), "CS_AGENT"),
        (format!("/staff/customers/{customer}/contacts"), "CS_AGENT"),
        ("/staff/operations".to_string(), "ADMIN"),
    ];
    for role in ["UNDERWRITER", "CLAIM_ADJUSTER", "CS_AGENT", "ADMIN"] {
        let mut b = site.browser();
        assert_eq!(b.enter_as(role).await.path, "/staff", "{role}");
        for (path, owner) in areas {
            let expected = if role == owner || role == "ADMIN" { StatusCode::OK } else { StatusCode::FORBIDDEN };
            assert_eq!(b.get(path).await.status, expected, "{role} {path}");
        }
        for (path, owner) in &actions {
            if role != *owner && role != "ADMIN" {
                assert_eq!(
                    b.post(path, &fields(&[("days", "1"), ("comment", "x"), ("decision", "01")])).await.status,
                    StatusCode::FORBIDDEN,
                    "{role} {path}"
                );
            }
        }
        // 고객 화면은 고객만 쓴다
        assert!(b.get("/my").await.path.starts_with("/login"), "{role}");
        // 고객 정보를 열면 접근기록이 남는다
        let sql = "SELECT count(*) FROM audit.personal_data_access_log WHERE customer_id = $1 AND menu_code LIKE 'WEB_%'";
        let before = number(&site, sql, customer).await;
        assert_eq!(b.get(&format!("/staff/customers/{customer}")).await.status, StatusCode::OK);
        assert_eq!(number(&site, sql, customer).await, before + 1, "{role}");
    }
    let mut b = site.browser();
    assert_eq!(b.enter_as("ACCOUNTANT").await.status, StatusCode::NOT_FOUND);
}

#[tokio::test]
async fn forged_requests_and_injected_text_do_nothing() {
    let Some(site) = site(true).await else { return };
    let (mut b, ..) = join(&site, "시험<b>", "1992-01-02").await;
    let form = "content-type";
    let body = || b"category=01&title=x&content=y".to_vec();
    let urlencoded = "application/x-www-form-urlencoded";
    for headers in [
        &[(form, urlencoded), ("sec-fetch-site", "cross-site")][..],
        &[(form, urlencoded), ("origin", "https://evil.example")][..],
        &[(form, urlencoded), ("origin", "null")][..],
    ] {
        assert_eq!(b.send("POST", "/my/inquiries", headers, body()).await.status, StatusCode::FORBIDDEN, "{headers:?}");
    }
    // 고객이 적은 태그는 글자 그대로 보인다. 직원 화면에서도 마찬가지다
    let page = b.get("/my/inquiries/new").await;
    let asked = b
        .submit(
            &page,
            "/my/inquiries",
            &[("category", "01"), ("title", "<script>alert(1)</script>"), ("content", "\"><img src=x onerror=alert(1)>")],
        )
        .await;
    let id = number(&site, "SELECT max(inquiry_id) FROM digital.inquiry WHERE inquiry_id > $1", 0).await;
    let mut agent = site.browser();
    agent.enter_as("CS_AGENT").await;
    for page in [
        asked,
        b.get(&format!("/my/inquiries/{id}")).await,
        agent.get("/staff/inquiries").await,
        agent.get(&format!("/staff/inquiries/{id}")).await,
    ] {
        assert_eq!(page.status, StatusCode::OK, "{}", page.path);
        assert!(!page.body.contains("<script>alert") && !page.body.contains("<img src=x"), "{}", page.path);
    }
    // 제어 문자나 지나치게 긴 글도 서버 오류로 이어지지 않는다
    for (title, content) in [("\0", "내용"), ("제목", "a\0b"), (&"가".repeat(5_000), "내용")] {
        let page = b.get("/my/inquiries/new").await;
        let page = b.submit(&page, "/my/inquiries", &[("category", "01"), ("title", title), ("content", content)]).await;
        assert_eq!(page.status, StatusCode::UNPROCESSABLE_ENTITY);
    }
    let long = "가".repeat(3_000);
    let page = b.get("/my/profile").await;
    assert_eq!(
        b.submit(&page, "/my/profile/contact", &[("address", &long), ("email", &format!("{long}@example.com"))]).await.status,
        StatusCode::UNPROCESSABLE_ENTITY
    );
    // SQL 조각을 넣어도 검색어일 뿐이다
    let mut agent = site.browser();
    agent.enter_as("ADMIN").await;
    for q in ["%27%3B%20DROP%20TABLE%20x%3B--", "%25", "%5C", "%00"] {
        for path in ["/staff/customers?q=", "/staff/claims?q=", "/staff/access-log?q="] {
            let page = agent.get(&format!("{path}{q}")).await;
            assert!(!page.status.is_server_error(), "{path}{q}: {}", page.status);
        }
    }
}

#[tokio::test]
async fn repeated_wrong_passwords_lock_the_account() {
    let Some(site) = site(true).await else { return };
    let (mut b, login, _) = join(&site, "시험잠금", "1975-07-08").await;
    b.post("/logout", &Fields::new()).await;
    let limit = number(&site, "SELECT common.fn_param('LOGIN_MAX_FAIL') + $1::bigint", 0).await;
    let attempt = |password: &'static str| fields(&[("login_id", &login), ("password", password), ("next", "/my")]);
    for _ in 0..limit {
        assert!(b.post("/login", &attempt("wrong-password-1")).await.problem().contains("맞지 않습니다"));
    }
    let locked = b.post("/login", &attempt(PASSWORD)).await;
    assert!(locked.problem().contains("잠긴 계정"), "{}", locked.problem());
    assert!(!b.cookies.contains_key("cb_session"));
    // 없는 아이디도 똑같이 답한다
    let unknown = b.post("/login", &fields(&[("login_id", "no-such-id"), ("password", "x")])).await;
    assert!(unknown.problem().contains("맞지 않습니다"));
}

/// 세션 쿠키는 스크립트가 읽을 수 없고, 로그아웃하면 훔친 쿠키도 쓸 수 없다
#[tokio::test]
async fn session_cookies_are_protected() {
    let Some(site) = site(true).await else { return };
    let mut b = site.browser();
    let form = [("content-type", "application/x-www-form-urlencoded")];
    let page = b.send("POST", "/staff/login/demo", &form, b"role=CS_AGENT".to_vec()).await;
    let cookie = page.headers["set-cookie"].to_str().expect("쿠키").to_string();
    assert!(cookie.contains("HttpOnly") && cookie.contains("SameSite=Lax") && cookie.contains("Path=/"), "{cookie}");
    let mut thief = b.clone();
    assert_eq!(thief.get("/staff").await.status, StatusCode::OK);
    b.post("/staff/logout", &Fields::new()).await;
    assert!(thief.get("/staff").await.path.starts_with("/staff/login"));
    // DB 에는 토큰이 아니라 해시만 남는다
    let token = cookie.split(['=', ';']).nth(1).expect("토큰").to_string();
    let known: i64 =
        site.db().await.query_one("SELECT count(*) FROM digital.web_session WHERE token_hash = $1", &[&token]).await.expect("세션").get(0);
    assert_eq!(known, 0);
}

/// 체험 로그인을 끄면 비밀번호 없는 길이 모두 닫힌다
#[tokio::test]
async fn demo_login_can_be_switched_off() {
    let Some(site) = site(false).await else { return };
    let mut b = site.browser();
    assert!(!b.get("/login").await.body.contains("/login/demo"));
    assert!(!b.get("/staff/login").await.body.contains("/staff/login/demo"));
    assert_eq!(b.enter_as("ADMIN").await.status, StatusCode::NOT_FOUND);
    assert_eq!(b.post("/login/demo", &fields(&[("customer_id", "1")])).await.status, StatusCode::NOT_FOUND);
    // 비밀번호를 정하지 않은 직원 계정은 어떤 비밀번호로도 열리지 않는다
    for password in ["", "admin", "password"] {
        let page = b.post("/staff/login", &fields(&[("user_id", "U00759"), ("password", password)])).await;
        assert!(page.path.starts_with("/staff/login") && !b.cookies.contains_key("cb_staff"), "{password}");
    }
}

// ---------------------------------------------------------------------------
// 직원 업무와 마감
// ---------------------------------------------------------------------------

/// 심사·지급·마감을 하고 나서도 업무 원장과 전표가 맞는지 본다
#[tokio::test]
async fn the_books_balance_after_a_week_of_work() {
    let Some(site) = site(true).await else { return };
    // 고객: 진단비를 청구한다
    let (mut b, ..) = join(&site, "시험마감", "1988-08-09").await;
    let policy = buy(&mut b, "DR003", "시험마감", &[("birth", "1988-08-09"), ("gender", "F")]).await;
    let coverage = number(&site, "SELECT min(policy_coverage_id) FROM policy.policy_coverage WHERE policy_id = $1", policy).await;
    let form = b.get(&format!("/my/claims/new?policy={policy}")).await;
    let mut claim = form.form("/my/claims");
    claim.extend(fields(&[
        ("accident_date", &site.state.today().await.expect("영업일").to_string()),
        ("accident_type", "01"),
        ("detail", "진단을 받았습니다."),
        (&format!("c_{coverage}"), "1"),
        ("sample", "Y"),
    ]));
    let filed = b.upload("/my/claims", &claim, &[]).await;
    assert!(filed.flash().contains("접수"), "{} {}", filed.flash(), filed.problem());
    let claim_id = filed.id_after("/my/claims/");

    // 보상심사자: 면책기간이라 전액을 줄 수 없다. 이유를 고르면 거절할 수 있다
    let mut adjuster = site.browser();
    adjuster.enter_as("CLAIM_ADJUSTER").await;
    let path = format!("/staff/claims/{claim_id}");
    let page = adjuster.get(&path).await;
    let line = page.form(&path).keys().find(|k| k.starts_with("a_")).expect("지급액 칸")[2..].to_string();
    let unexplained = adjuster.submit(&page, &path, &[(&format!("a_{line}"), "0"), ("comment", "면책기간입니다.")]).await;
    assert!(unexplained.problem().contains("이유"), "{}", unexplained.problem());
    let reason: String = site
        .db()
        .await
        .query_one("SELECT code FROM common.code WHERE code_group_id = 'REJECTION_REASON' ORDER BY sort_order LIMIT 1", &[])
        .await
        .expect("거절 이유")
        .get(0);
    let denied = adjuster
        .submit(&page, &path, &[(&format!("a_{line}"), "0"), (&format!("r_{line}"), &reason), ("comment", "면책기간입니다.")])
        .await;
    assert!(denied.flash().contains("저장"), "{}", denied.problem());
    assert_eq!(text(&site, "SELECT claim_status FROM claim.claim WHERE claim_id = $1", claim_id).await, "06");

    // 관리자: 한 주를 마감한다
    let before = site.state.today().await.expect("영업일");
    let mut admin = site.browser();
    admin.enter_as("ADMIN").await;
    let page = admin.get("/staff/operations").await;
    let closed: Page = admin.submit(&page, "/staff/operations", &[("days", "5")]).await;
    assert!(closed.flash().contains("마감"), "{}", closed.problem());
    let after = site.state.today().await.expect("영업일");
    assert_eq!((after - before).num_days(), 7, "5영업일은 주말을 건너뛰어 7일이다");

    let c = site.db().await;
    let checks = lifeins_build::verify::reconcile(&c).await.expect("대사");
    let bad: Vec<_> = checks.iter().filter(|c| c.ok == Some(false)).map(|c| format!("{}: {} = {}", c.group, c.item, c.value)).collect();
    assert!(checks.len() > 30 && bad.is_empty(), "{bad:#?}");
}
