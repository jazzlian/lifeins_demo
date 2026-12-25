//! 보험료 계산. 보험료 = 가입금액(천 원) × 요율 × 납입주기 계수, 10원 단위 반올림, 담보마다 최소 100원

use std::collections::{BTreeMap, HashMap};

use anyhow::Result;
use chrono::{Months, NaiveDate};
use deadpool_postgres::GenericClient;
use serde::{Deserialize, Serialize};

use super::product::{Coverage, Product, RefundRate, Term, pension_start};
use crate::db::all;
use crate::row_struct;
use crate::view::{Opt, age_at, options};

/// 화면에서 넘어온 값(주소의 쿼리나 폼)
pub type Params = HashMap<String, String>;

/// 보험료를 정하는 조건 한 벌
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Plan {
    pub birth: NaiveDate,
    pub gender: String,
    pub smoker: bool,
    pub insurance_term: i16,
    pub payment_term: i16,
    pub frequency: String,
    /// 담보ID → 가입금액. 가입하지 않는 특약은 넣지 않는다
    pub sums: BTreeMap<i32, i64>,
}

impl Plan {
    pub fn term(&self) -> Term {
        Term { insurance: self.insurance_term, payment: self.payment_term }
    }
}

/// 처음 화면에 넣어 두는 가입금액. 특약은 고객이 직접 고르게 비워 두고, 묶어서 파는 상품만 채운다
fn suggested_sum(product: &Product, coverage: &Coverage) -> i64 {
    let include = coverage.is_mandatory || product.is_child() || (product.is_medical() && coverage.self_pay_rate == Some(20));
    if include { coverage.default_sum } else { 0 }
}

/// 화면 값을 조건으로 바꾼다. 빠졌거나 고를 수 없는 값은 기본값으로 되돌린다
pub fn plan_from(params: &Params, product: &Product, coverages: &[Coverage], terms: &[Term], birth: NaiveDate, gender: &str) -> Plan {
    let get = |k: &str| params.get(k).map(String::as_str);
    let term = get("term").and_then(Term::parse).filter(|t| terms.contains(t)).unwrap_or_else(|| super::product::default_term(terms));
    let frequency = match (term.payment, get("freq")) {
        (0, _) => "05",
        (_, Some("04")) => "04",
        _ => "01",
    };
    let sums = coverages
        .iter()
        .filter_map(|c| {
            let sum = get(&format!("sa_{}", c.coverage_id)).and_then(|v| v.parse::<i64>().ok());
            let sum = match sum {
                Some(0) if !c.is_mandatory => 0,
                Some(s) if (c.min_sum..=c.max_sum).contains(&s) => s,
                _ => suggested_sum(product, c),
            };
            (sum > 0).then_some((c.coverage_id, sum))
        })
        .collect();
    Plan {
        birth: get("birth").and_then(|b| b.parse().ok()).unwrap_or(birth),
        gender: get("gender").filter(|g| matches!(*g, "M" | "F")).unwrap_or(gender).to_string(),
        smoker: get("smoker") == Some("Y"),
        insurance_term: term.insurance,
        payment_term: term.payment,
        frequency: frequency.into(),
        sums,
    }
}

/// 납입주기 계수(백분율): 한 번에 여러 달 치를 내면 조금 깎아 준다
fn frequency_factor(frequency: &str) -> i128 {
    match frequency {
        "02" => 297,
        "03" => 588,
        "04" => 1164,
        _ => 100,
    }
}

/// 연환산에 쓰는 1년 납입 횟수. 일시납은 10%만 신계약으로 친다
pub fn annualized(premium: i64, frequency: &str) -> i64 {
    match frequency {
        "01" => premium * 12,
        "02" => premium * 4,
        "03" => premium * 2,
        "05" => premium / 10,
        _ => premium,
    }
}

/// `rate` 는 가입금액 1,000원당 요율에 1만을 곱한 정수(소수 넷째 자리까지)
pub fn premium(sum: i64, rate: i64, frequency: &str) -> i64 {
    // sum × rate × factor ÷ (1,000 × 10,000 × 100) 을 10원 단위로 반올림. 정수로만 계산해 DB 의 numeric 과 끝자리까지 같다
    let numerator = i128::from(sum) * i128::from(rate) * frequency_factor(frequency);
    let tens = (numerator + 5_000_000_000) / 10_000_000_000;
    i64::try_from(tens * 10).unwrap_or(i64::MAX).max(100)
}

/// 흡연 여부로 요율이 달라지는 담보인지에 따라 요율 구분을 고른다
fn smoker_class(product: &Product, coverage: &Coverage, smoker: bool) -> &'static str {
    let applies = matches!(coverage.benefit_type.as_str(), "01" | "02") && !matches!(product.product_category.as_str(), "08" | "09" | "11");
    match (applies, smoker) {
        (false, _) => "A",
        (true, true) => "S",
        (true, false) => "N",
    }
}

row_struct! {
    struct Rate {
        coverage_id: i32,
        smoker_class: String,
        rate: i64,
    }
}

#[derive(Clone)]
pub struct Line {
    pub coverage: Coverage,
    /// 0 이면 가입하지 않는 특약
    pub sum: i64,
    pub premium: i64,
    pub choices: Vec<Opt>,
}

impl Line {
    pub fn sum_text(&self) -> String {
        self.coverage.sum_text(self.sum)
    }
}

pub struct Quote {
    pub plan: Plan,
    category: String,
    pub age: i32,
    /// 연금보험이면 연금을 받기 시작하는 나이
    pub pension_age: Option<i32>,
    pub lines: Vec<Line>,
    pub total: i64,
    /// 가입할 수 없는 조건이면 이유. 이때 보험료는 0 이다
    pub problem: Option<String>,
}

impl Quote {
    pub fn main(&self) -> Option<&Line> {
        self.lines.iter().find(|l| l.coverage.is_main())
    }
    pub fn main_sum(&self) -> i64 {
        self.main().map_or(0, |l| l.sum)
    }
    pub fn chosen(&self) -> Vec<&Line> {
        self.lines.iter().filter(|l| l.sum > 0).collect()
    }
    pub fn frequency_text(&self) -> &'static str {
        frequency_text(&self.plan.frequency)
    }
    pub fn term_text(&self) -> String {
        self.plan.term().label(&self.category)
    }
}

pub fn frequency_text(code: &str) -> &'static str {
    match code {
        "01" => "매달",
        "02" => "3달마다",
        "03" => "6달마다",
        "04" => "1년마다",
        _ => "한 번",
    }
}

/// 조건에 맞는 요율을 찾아 담보별 보험료를 계산한다
pub async fn quote(c: &impl GenericClient, product: &Product, coverages: &[Coverage], plan: Plan, on: NaiveDate) -> Result<Quote> {
    let age = age_at(plan.birth, on);
    let problem = if plan.birth > on {
        Some("생년월일이 오늘보다 뒤입니다. 다시 확인해 주세요.".to_string())
    } else if !product.accepts(age) {
        let who = if product.is_child() { "자녀 나이가 " } else { "" };
        Some(format!(
            "{who}만 {}세부터 {}세까지 가입할 수 있습니다. 입력한 생년월일로는 만 {age}세입니다.",
            product.min_entry_age, product.max_entry_age
        ))
    } else {
        None
    };
    let rates: Vec<Rate> = if problem.is_some() {
        Vec::new()
    } else {
        all(
            c,
            "SELECT coverage_id, smoker_class::text AS smoker_class, (rate_per_1000 * 10000)::bigint AS rate FROM product.premium_rate \
              WHERE product_version_id = $1 AND gender = $2::text::char(1) AND entry_age = $3::int::smallint AND insurance_term = $4 AND payment_term = $5",
            &[&product.product_version_id, &plan.gender, &age, &plan.insurance_term, &plan.payment_term],
        )
        .await?
    };
    let lines: Vec<Line> = coverages
        .iter()
        .map(|cov| {
            let sum = plan.sums.get(&cov.coverage_id).copied().unwrap_or(0);
            let class = smoker_class(product, cov, plan.smoker);
            let rate = rates.iter().find(|r| r.coverage_id == cov.coverage_id && r.smoker_class == class);
            let mut choices = options(cov.sum_choices().into_iter().map(|s| (s.to_string(), cov.sum_text(s))), &sum.to_string());
            if !cov.is_mandatory {
                choices.insert(0, Opt { value: "0".into(), label: "가입 안 함".into(), selected: sum == 0 });
            }
            Line {
                coverage: cov.clone(),
                sum,
                premium: rate.filter(|_| sum > 0).map_or(0, |r| premium(sum, r.rate, &plan.frequency)),
                choices,
            }
        })
        .collect();
    let missing = problem.is_none() && lines.iter().any(|l| l.sum > 0 && l.premium == 0);
    let problem = if missing { Some("이 조건의 보험료가 없습니다. 보험기간을 바꿔 보세요.".into()) } else { problem };
    let total = if problem.is_some() { 0 } else { lines.iter().map(|l| l.premium).sum() };
    let pension_age = product.is_pension().then(|| {
        let paid_up = on.checked_add_months(Months::new(12 * u32::from(plan.payment_term.unsigned_abs()))).unwrap_or(on);
        age_at(plan.birth, pension_start(&product.product_name, plan.birth, paid_up))
    });
    Ok(Quote { plan, category: product.product_category.clone(), age, pension_age, lines, total, problem })
}

/// 해약환급금 예시 한 줄
pub struct Refund {
    pub label: String,
    pub paid: i64,
    pub refund: i64,
    pub percent: f64,
}

/// 언제 해지해도 돌려받는 돈이 없는 순수보장형인지
pub fn pure_protection(rows: &[Refund]) -> bool {
    !rows.is_empty() && rows.iter().all(|r| r.refund == 0)
}

pub fn refund_table(quote: &Quote, rates: &[RefundRate], savings: bool) -> Vec<Refund> {
    if quote.problem.is_some() || rates.is_empty() {
        return Vec::new();
    }
    let per_year = match quote.plan.frequency.as_str() {
        "01" => 12,
        "02" => 4,
        "03" => 2,
        "04" => 1,
        _ => 0,
    };
    let paid_by =
        |year: i16| if per_year == 0 { quote.total } else { quote.total * per_year * i64::from(year.min(quote.plan.payment_term)) };
    let row = |label: String, paid: i64, refund: i64| Refund { label, paid, refund, percent: refund as f64 / paid.max(1) as f64 * 100.0 };
    let mut out: Vec<Refund> = [1, 3, 5, 10, 15, 20, 30]
        .into_iter()
        .filter(|y| *y < quote.plan.insurance_term && quote.pension_age.is_none_or(|start| quote.age + i32::from(*y) < start))
        .filter_map(|y| {
            let rate = rates.iter().find(|r| r.policy_year == y)?;
            let paid = paid_by(y);
            Some(row(format!("{y}년"), paid, (paid as f64 * rate.surrender_rate).round() as i64))
        })
        .collect();
    if savings && quote.plan.insurance_term != 999 {
        let year = quote.plan.insurance_term;
        out.push(row(format!("{year}년(만기)"), paid_by(year), quote.main_sum()));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn premium_rounds_half_up_to_tens() {
        // 1억 원 × 0.3615 / 1000 = 36,150원
        assert_eq!(premium(100_000_000, 3615, "01"), 36_150);
        // 30,000원 × 5.15 = 154.5원 → 150원, 5원은 올린다
        assert_eq!(premium(30_000, 51_500, "01"), 150);
        assert_eq!(premium(10_000, 155_000, "01"), 160);
        // 담보마다 최소 100원
        assert_eq!(premium(10_000, 10_000, "01"), 100);
        // 연납은 12회의 97%
        assert_eq!(premium(100_000_000, 3615, "04"), 420_790);
    }

    #[test]
    fn annualized_by_frequency() {
        assert_eq!((annualized(100, "01"), annualized(100, "02"), annualized(100, "04"), annualized(100, "05")), (1200, 400, 100, 10));
    }
}
