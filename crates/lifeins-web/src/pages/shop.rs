//! 첫 화면, 상품 목록, 상품별 설계, 상품공시실

use askama::Template;
use axum::extract::{Path, Query, State};
use axum::response::{IntoResponse, Redirect};
use axum::{Form, Router, routing};
use chrono::{Datelike, NaiveDate};
use deadpool_postgres::GenericClient;

use super::paper::{Paper, gender_text};
use super::support::{Faq, Notice, faqs, notices};
use crate::AppState;
use crate::auth::{Access, Customer};
use crate::domain::application;
use crate::domain::pricing::{Params, Quote, Refund, plan_from, pure_protection, quote, refund_table};
use crate::domain::product::{self, Document, Product};
use crate::error::{AppError, AppResult};
use crate::view::{Opt, Ui, Visit, encode_query, filters, korean_amount, options, render};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/", routing::get(home))
        .route("/products", routing::get(list))
        .route("/products/{code}", routing::get(detail))
        .route("/products/{code}/save", routing::post(save))
        .route("/products/{code}/apply", routing::post(apply))
        .route("/disclosure", routing::get(disclosure))
        .route("/disclosure/{code}", routing::get(summary))
}

fn genders(current: &str) -> Vec<Opt> {
    options([("F", "여성"), ("M", "남성")], current)
}

/// 화면에서 고른 사람. 로그인했으면 본인, 아니면 1990년생 여성을 예로 보여 준다
fn person(params: &Params, me: Option<&Customer>, today: NaiveDate) -> (NaiveDate, String) {
    let birth = params.get("birth").and_then(|b| b.parse().ok()).filter(|b| *b <= today);
    let birth = birth.or(me.and_then(|m| m.birth_date)).unwrap_or(NaiveDate::from_ymd_opt(1990, 1, 1).expect("고정 날짜"));
    let gender = params.get("gender").filter(|g| matches!(g.as_str(), "M" | "F")).cloned();
    (birth, gender.or(me.and_then(|m| m.gender.clone())).unwrap_or_else(|| "F".into()))
}

fn child_birth(today: NaiveDate) -> NaiveDate {
    NaiveDate::from_ymd_opt(today.year() - 5, 3, 1).expect("고정 날짜")
}

/// 화면 값으로 계산한 설계. 상품·담보·기간 목록을 함께 읽는다
struct Design {
    product: Product,
    terms: Vec<product::Term>,
    quote: Quote,
}

async fn design(
    c: &impl GenericClient,
    product: Product,
    params: &Params,
    birth: NaiveDate,
    gender: &str,
    today: NaiveDate,
) -> anyhow::Result<Design> {
    let coverages = product::coverages(c, product.product_version_id).await?;
    let main = coverages.iter().find(|c| c.is_main()).map_or(0, |c| c.coverage_id);
    let terms = product::terms(c, product.product_version_id, main, i32::from(product.min_entry_age)).await?;
    let plan = plan_from(params, &product, &coverages, &terms, birth, gender);
    let quote = quote(c, &product, &coverages, plan, today).await?;
    Ok(Design { product, terms, quote })
}

struct PriceRow {
    name: String,
    headline: String,
    sum: String,
    term: String,
    premium: i64,
    note: String,
    link: String,
}

async fn price_rows(
    c: &impl GenericClient,
    products: Vec<Product>,
    birth: NaiveDate,
    gender: &str,
    today: NaiveDate,
) -> anyhow::Result<Vec<PriceRow>> {
    let mut rows = Vec::new();
    for p in products {
        let birth = if p.is_child() { child_birth(today) } else { birth };
        let d = design(c, p, &Params::new(), birth, gender, today).await?;
        let sum = d.quote.main().map_or(String::new(), |l| l.coverage.sum_text(l.sum));
        rows.push(PriceRow {
            name: d.product.display_name.clone(),
            headline: d.product.headline.clone(),
            sum,
            term: d.quote.term_text(),
            premium: d.quote.total,
            note: format!("만 {}~{}세 가입", d.product.min_entry_age, d.product.max_entry_age),
            link: format!("/products/{}?birth={birth}&gender={gender}", d.product.product_code),
        });
    }
    Ok(rows)
}

fn price_title(birth: NaiveDate, gender: &str, today: NaiveDate) -> String {
    format!("만 {}세 {}의 한 달 보험료", crate::view::age_at(birth, today), gender_text(gender))
}

#[derive(Template)]
#[template(path = "home.html")]
struct Home {
    ui: Ui,
    birth: NaiveDate,
    genders: Vec<Opt>,
    picks: Vec<Opt>,
    doc: Paper,
    problem: Option<String>,
    design_link: String,
    price_title: String,
    prices: Vec<PriceRow>,
    notices: Vec<Notice>,
    faqs: Vec<Faq>,
}

async fn home(State(state): State<AppState>, Visit(ui): Visit, Query(params): Query<Params>) -> AppResult {
    let c = state.pool.get().await?;
    let today = ui.today;
    let (birth, gender) = person(&params, ui.customer.as_ref(), today);
    let catalog = product::catalog(&c, today).await?;
    let code = params.get("product").filter(|code| catalog.iter().any(|p| &p.product_code == *code));
    let code = code.cloned().unwrap_or_else(|| catalog.first().map_or(String::new(), |p| p.product_code.clone()));
    let picks = options(catalog.iter().map(|p| (&p.product_code, &p.display_name)), &code);
    let picked = catalog.iter().find(|p| p.product_code == code).cloned().ok_or(AppError::NotFound)?;
    let d = design(&c, picked, &Params::new(), birth, &gender, today).await?;
    render(Home {
        doc: Paper::sample(&d.product, &d.quote, ui.customer.as_ref().map(|m| m.customer_name.as_str()), today),
        problem: d.quote.problem.clone(),
        design_link: format!("/products/{code}?birth={birth}&gender={gender}"),
        price_title: price_title(birth, &gender, today),
        prices: price_rows(&c, catalog, birth, &gender, today).await?,
        notices: notices(&c, 5).await?,
        faqs: faqs(&c, Some("07"), 5).await?,
        genders: genders(&gender),
        birth,
        picks,
        ui,
    })
}

#[derive(Template)]
#[template(path = "products.html")]
struct List {
    ui: Ui,
    birth: NaiveDate,
    genders: Vec<Opt>,
    price_title: String,
    prices: Vec<PriceRow>,
}

async fn list(State(state): State<AppState>, Visit(ui): Visit, Query(params): Query<Params>) -> AppResult {
    let c = state.pool.get().await?;
    let (birth, gender) = person(&params, ui.customer.as_ref(), ui.today);
    let prices = price_rows(&c, product::catalog(&c, ui.today).await?, birth, &gender, ui.today).await?;
    render(List {
        price_title: price_title(birth, &gender, ui.today), genders: genders(&gender), birth, prices, ui: ui.titled("보험상품")
    })
}

#[derive(Template)]
#[template(path = "product.html")]
struct Detail {
    ui: Ui,
    product: Product,
    quote: Quote,
    genders: Vec<Opt>,
    smokers: Vec<Opt>,
    terms: Vec<Opt>,
    frequencies: Vec<Opt>,
    outcome: Option<String>,
    cautions: Vec<String>,
    refunds: Vec<Refund>,
    no_refund: bool,
    assumed_rate: String,
}

/// 저축·연금 상품이 돌려주는 돈을 한 문장으로
fn outcome(product: &Product, quote: &Quote) -> Option<String> {
    if quote.problem.is_some() || !product.is_savings() {
        return None;
    }
    let sum = korean_amount(quote.main_sum());
    Some(if let Some(start) = quote.pension_age {
        format!("납입을 마치고 만 {start}세부터 매달 {sum}씩 평생 받습니다.")
    } else {
        let times = match quote.plan.frequency.as_str() {
            "01" => 12 * i64::from(quote.plan.payment_term),
            "04" => i64::from(quote.plan.payment_term),
            _ => 1,
        };
        let main = quote.main().map_or(0, |l| l.premium);
        format!("만기에 {sum}을 받습니다. 주계약에 내는 돈은 모두 {}원입니다.", crate::view::comma(main * times))
    })
}

fn cautions(product: &Product, quote: &Quote) -> Vec<String> {
    let mut out = vec![
        "증권을 받은 날부터 15일과 청약한 날부터 30일 가운데 먼저 오는 날까지는 이유 없이 청약을 철회하고, 낸 보험료를 모두 돌려받을 수 있습니다.".to_string(),
        "알릴의무 질문에 사실과 다르게 답하면 보험금을 받지 못하거나 계약이 해지될 수 있습니다.".to_string(),
    ];
    if let Some(days) = quote.lines.iter().map(|l| l.coverage.waiting_period_days).max().filter(|d| *d > 0) {
        out.push(format!("가입하고 {days}일이 지나야 보장이 시작되는 담보가 있습니다. 담보마다 적힌 조건을 확인해 주세요."));
    }
    if quote.lines.iter().any(|l| l.coverage.renewal_cycle_years.is_some_and(|y| y > 0)) {
        out.push("해마다 보험료를 다시 계산하는 갱신형입니다. 나이가 들거나 전체 가입자의 의료비가 늘면 보험료가 오를 수 있습니다.".into());
    }
    if product.is_medical() {
        out.push("실손의료비보험은 한 사람이 하나만 가입할 수 있습니다. 이미 가입한 보험이 있으면 새로 가입할 수 없습니다.".into());
        out.push(format!(
            "보장은 {}까지입니다. 그 뒤에는 그때 파는 실손의료비보험으로 다시 가입해야 하며, 보장 내용이 달라질 수 있습니다.",
            crate::view::term_label(quote.plan.insurance_term)
        ));
    }
    if product.is_pension() {
        out.push("연금으로 받지 않고 중간에 해지하면, 그동안 공제받은 세금을 다시 낼 수 있습니다.".into());
    }
    out.push("중간에 해지하면 돌려받는 금액이 낸 보험료보다 적거나 없을 수 있습니다.".into());
    out
}

async fn detail(State(state): State<AppState>, Visit(ui): Visit, Path(code): Path<String>, Query(params): Query<Params>) -> AppResult {
    let c = state.pool.get().await?;
    let product = product::by_code(&c, &code, ui.today).await?.ok_or(AppError::NotFound)?;
    let (birth, gender) = person(&params, ui.customer.as_ref(), ui.today);
    // 어린이보험은 로그인한 부모의 생년월일이 아니라 자녀 나이로 시작한다
    let birth = if product.is_child() && !params.contains_key("birth") { child_birth(ui.today) } else { birth };
    let d = design(&c, product, &params, birth, &gender, ui.today).await?;
    let rates = product::refund_rates(&c, d.product.product_version_id, d.quote.plan.term()).await?;
    let refunds = refund_table(&d.quote, &rates, d.product.is_savings());
    let plan = &d.quote.plan;
    render(Detail {
        genders: options(
            [("F", if d.product.is_child() { "여자아이" } else { "여성" }), ("M", if d.product.is_child() { "남자아이" } else { "남성" })],
            &plan.gender,
        ),
        smokers: options([("N", "안 피움"), ("Y", "피움")], if plan.smoker { "Y" } else { "N" }),
        terms: product::term_options(&d.terms, plan.term(), &d.product.product_category),
        frequencies: options([("01", "매달"), ("04", "1년마다")], &plan.frequency),
        outcome: outcome(&d.product, &d.quote),
        cautions: cautions(&d.product, &d.quote),
        no_refund: pure_protection(&refunds),
        refunds,
        assumed_rate: format!("{:.2}", d.product.assumed_rate * 100.0),
        ui: ui.titled(d.product.display_name.clone()),
        product: d.product,
        quote: d.quote,
    })
}

/// 로그인하지 않았으면 로그인하고 같은 설계로 돌아오게 한다
fn back_to_design(code: &str, params: &Params) -> AppError {
    let mut pairs: Vec<_> = params.iter().map(|(k, v)| format!("{}={}", encode_query(k), encode_query(v))).collect();
    pairs.sort();
    AppError::Login { staff: false, next: format!("/products/{code}?{}", pairs.join("&")) }
}

async fn save(
    State(state): State<AppState>,
    Visit(ui): Visit,
    Access(access): Access,
    Path(code): Path<String>,
    Form(params): Form<Params>,
) -> AppResult {
    let Some(me) = &ui.customer else { return Err(back_to_design(&code, &params)) };
    let c = state.pool.get().await?;
    let product = product::by_code(&c, &code, ui.today).await?.ok_or(AppError::NotFound)?;
    let (birth, gender) = person(&params, Some(me), ui.today);
    let d = design(&c, product, &params, birth, &gender, ui.today).await?;
    if let Some(problem) = d.quote.problem {
        return Err(AppError::Rule(problem));
    }
    application::save_quote(&c, Some(me.customer_id), &d.product, &d.quote, access, "02").await?;
    Ok(Redirect::to("/my/applications?done=quote").into_response())
}

async fn apply(
    State(state): State<AppState>,
    Visit(ui): Visit,
    Access(access): Access,
    Path(code): Path<String>,
    Form(params): Form<Params>,
) -> AppResult {
    let Some(me) = &ui.customer else { return Err(back_to_design(&code, &params)) };
    let mut c = state.pool.get().await?;
    let product = product::by_code(&c, &code, ui.today).await?.ok_or(AppError::NotFound)?;
    let (birth, gender) = person(&params, Some(me), ui.today);
    let d = design(&c, product, &params, birth, &gender, ui.today).await?;
    if let Some(problem) = d.quote.problem {
        return Err(AppError::Rule(problem));
    }
    let tx = crate::db::begin(&mut c, crate::db::SELF_SERVICE).await?;
    let key = application::start_draft(&tx, me.customer_id, &d.product, &d.quote, access).await?;
    tx.commit().await?;
    Ok(Redirect::to(&format!("/apply/{key}")).into_response())
}

// ---------------------------------------------------------------------------
// 상품공시실
// ---------------------------------------------------------------------------

struct Shelf {
    product: Product,
    documents: Vec<Document>,
}

#[derive(Template)]
#[template(path = "disclosure.html")]
struct Disclosure {
    ui: Ui,
    shelves: Vec<Shelf>,
}

async fn disclosure(State(state): State<AppState>, Visit(ui): Visit) -> AppResult {
    let c = state.pool.get().await?;
    let mut shelves = Vec::new();
    for product in product::catalog(&c, ui.today).await? {
        shelves.push(Shelf { documents: product::documents(&c, product.product_version_id).await?, product });
    }
    render(Disclosure { shelves, ui: ui.titled("상품공시실") })
}

struct AgeRow {
    age: i32,
    male: i64,
    female: i64,
}

#[derive(Template)]
#[template(path = "summary.html")]
struct Summary {
    ui: Ui,
    product: Product,
    coverages: Vec<product::Coverage>,
    ages: Vec<AgeRow>,
    basis: String,
    refunds: Vec<Refund>,
    no_refund: bool,
    documents: Vec<Document>,
    assumed_rate: String,
}

/// 상품요약서. 공시 문서 파일 대신 지금 판매 중인 버전의 데이터로 만든다
async fn summary(State(state): State<AppState>, Visit(ui): Visit, Path(code): Path<String>) -> AppResult {
    let c = state.pool.get().await?;
    let product = product::by_code(&c, &code, ui.today).await?.ok_or(AppError::NotFound)?;
    let coverages = product::coverages(&c, product.product_version_id).await?;
    let step = if product.is_child() { 5 } else { 10 };
    let mut ages = Vec::new();
    let mut sample = None;
    for age in (i32::from(product.min_entry_age)..=i32::from(product.max_entry_age)).step_by(step) {
        let birth = NaiveDate::from_ymd_opt(ui.today.year() - age - 1, 12, 31).expect("고정 날짜").min(ui.today);
        let female = design(&c, product.clone(), &Params::new(), birth, "F", ui.today).await?;
        let male = design(&c, product.clone(), &Params::new(), birth, "M", ui.today).await?;
        ages.push(AgeRow { age: female.quote.age, male: male.quote.total, female: female.quote.total });
        if sample.is_none() || age <= 40 {
            sample = Some(female);
        }
    }
    let sample = sample.ok_or(AppError::NotFound)?;
    let rates = product::refund_rates(&c, product.product_version_id, sample.quote.plan.term()).await?;
    let refunds = refund_table(&sample.quote, &rates, product.is_savings());
    let lines: Vec<String> = sample.quote.chosen().iter().map(|l| format!("{} {}", l.coverage.coverage_name, l.sum_text())).collect();
    render(Summary {
        basis: format!("{}, {}, {} 납입", lines.join(", "), sample.quote.term_text(), sample.quote.frequency_text()),
        no_refund: pure_protection(&refunds),
        refunds,
        documents: product::documents(&c, product.product_version_id).await?,
        assumed_rate: format!("{:.2}", product.assumed_rate * 100.0),
        ui: ui.titled(format!("{} 상품요약서", product.display_name)),
        ages,
        coverages,
        product,
    })
}
