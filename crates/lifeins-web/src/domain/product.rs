//! 온라인에서 파는 상품과 담보

use anyhow::Result;
use chrono::{Months, NaiveDate};
use deadpool_postgres::GenericClient;

use crate::db::{all, opt};
use crate::row_struct;
use crate::view::{Opt, korean_amount, options, term_label};

row_struct! {
    pub struct Product {
        pub product_id: i32,
        pub product_version_id: i32,
        pub product_code: String,
        pub product_name: String,
        pub display_name: String,
        pub headline: String,
        pub summary: String,
        pub key_points: Vec<String>,
        pub product_category: String,
        pub product_type: String,
        pub min_entry_age: i16,
        pub max_entry_age: i16,
        pub description: String,
        pub assumed_rate: f64,
        pub version_name: String,
        pub filing_no: String,
    }
}

impl Product {
    /// 저축·연금처럼 돈을 모으는 상품
    pub fn is_savings(&self) -> bool {
        self.product_type == "02"
    }
    /// 부모가 자녀를 피보험자로 가입하는 상품
    pub fn is_child(&self) -> bool {
        self.product_category == "08"
    }
    /// 담보마다 한도가 정해져 있어 가입금액을 고르지 않는 상품
    pub fn is_medical(&self) -> bool {
        self.product_category == "09"
    }
    pub fn is_pension(&self) -> bool {
        self.product_category == "05"
    }
    pub fn accepts(&self, age: i32) -> bool {
        (i32::from(self.min_entry_age)..=i32::from(self.max_entry_age)).contains(&age)
    }
}

const PRODUCT_SQL: &str = "SELECT p.product_id, v.product_version_id, p.product_code, p.product_name, d.display_name, d.headline, d.summary, d.key_points, \
        p.product_category, p.product_type, p.min_entry_age, p.max_entry_age, COALESCE(p.description, '') AS description, \
        COALESCE(v.assumed_interest_rate, 0)::float8 AS assumed_rate, COALESCE(v.version_name, '') AS version_name, COALESCE(v.filing_no, '') AS filing_no \
   FROM digital.product_display d \
   JOIN product.product p ON p.product_id = d.product_id AND p.product_status = '01' \
   JOIN LATERAL (SELECT * FROM product.product_version x WHERE x.product_id = p.product_id AND x.effective_from <= $1 \
                    AND COALESCE(x.effective_to, DATE '9999-12-31') >= $1 ORDER BY x.version_no DESC LIMIT 1) v ON true \
  WHERE d.use_yn = 'Y'";

pub async fn catalog(c: &impl GenericClient, today: NaiveDate) -> Result<Vec<Product>> {
    all(c, &format!("{PRODUCT_SQL} ORDER BY d.sort_order"), &[&today]).await
}

pub async fn by_code(c: &impl GenericClient, code: &str, today: NaiveDate) -> Result<Option<Product>> {
    opt(c, &format!("{PRODUCT_SQL} AND p.product_code = $2"), &[&today, &code]).await
}

row_struct! {
    pub struct Coverage {
        pub coverage_id: i32,
        pub coverage_code: String,
        pub coverage_name: String,
        pub coverage_type: String,
        pub benefit_type: String,
        pub benefit_basis: String,
        pub waiting_period_days: i32,
        pub max_payment_count: Option<i32>,
        pub renewal_cycle_years: Option<i16>,
        pub self_pay_rate: Option<i32>,
        pub self_pay_min: Option<i64>,
        pub description: String,
        pub is_mandatory: bool,
        pub min_sum: i64,
        pub max_sum: i64,
        pub default_sum: i64,
    }
}

impl Coverage {
    pub fn is_main(&self) -> bool {
        self.coverage_type == "01"
    }
    pub fn is_fixed(&self) -> bool {
        self.min_sum == self.max_sum
    }
    /// 가입금액 앞에 붙는 말. 입원일당은 하루 금액, 실손은 한도다
    pub fn sum_prefix(&self) -> &'static str {
        match (self.benefit_basis.as_str(), self.benefit_type.as_str()) {
            ("03", _) => "하루 ",
            ("02", _) => "연간 한도 ",
            (_, "07") => "매달 ",
            _ => "",
        }
    }
    pub fn sum_text(&self, sum: i64) -> String {
        format!("{}{}", self.sum_prefix(), korean_amount(sum))
    }
    /// 가입할 수 있는 금액의 범위
    pub fn range_text(&self) -> String {
        if self.is_fixed() {
            self.sum_text(self.min_sum)
        } else {
            format!("{}~{}", self.sum_text(self.min_sum), korean_amount(self.max_sum))
        }
    }
    /// 고를 수 있는 가입금액. 1·2·3·5 단위로 끊고 최소·최대·기본값을 꼭 넣는다
    pub fn sum_choices(&self) -> Vec<i64> {
        let mut sums = vec![self.min_sum, self.default_sum, self.max_sum];
        let mut unit = 1;
        while unit <= self.max_sum {
            sums.extend([1, 2, 3, 5].map(|n| n * unit).into_iter().filter(|s| (self.min_sum..=self.max_sum).contains(s)));
            unit *= 10;
        }
        sums.sort_unstable();
        sums.dedup();
        sums
    }
    /// 보장이 시작되는 때와 지급 횟수처럼, 가입 전에 꼭 알아야 할 조건
    pub fn conditions(&self) -> Vec<String> {
        let mut out = Vec::new();
        if self.waiting_period_days > 0 {
            out.push(format!("가입하고 {}일이 지난 뒤부터 보장", self.waiting_period_days));
        }
        // 설명에 이미 적힌 횟수 제한은 되풀이하지 않는다
        let said = |words: String| self.description.contains(&words);
        match (self.max_payment_count, self.benefit_basis.as_str()) {
            (Some(1), _) if !said("최초 1회".into()) => out.push("처음 한 번만 지급".into()),
            (Some(n), "03") if !said(format!("{n}일까지")) => out.push(format!("최대 {n}일까지 지급")),
            (Some(n), "02") if !said(format!("{n}회까지")) => out.push(format!("1년에 {n}회까지 지급")),
            (Some(n), "01") if n > 1 && !said(format!("{n}개")) => out.push(format!("1년에 {n}개까지 지급")),
            _ => {}
        }
        if let Some(rate) = self.self_pay_rate {
            let min = self.self_pay_min.filter(|m| *m > 0).map_or(String::new(), |m| format!(", 통원 1회 최소 {}", korean_amount(m)));
            out.push(format!("자기부담 {rate}%{min}"));
        }
        if let Some(years) = self.renewal_cycle_years.filter(|y| *y > 0) {
            out.push(format!("{years}년마다 갱신"));
        }
        out
    }
}

pub async fn coverages(c: &impl GenericClient, version_id: i32) -> Result<Vec<Coverage>> {
    all(
        c,
        "SELECT c.coverage_id, c.coverage_code, c.coverage_name, c.coverage_type, c.benefit_type, c.benefit_basis, c.waiting_period_days, c.max_payment_count, \
                CASE WHEN c.renewable_yn = 'Y' THEN c.renewal_cycle_years END AS renewal_cycle_years, c.self_pay_rate::int AS self_pay_rate, \
                c.self_pay_min::bigint AS self_pay_min, COALESCE(c.description, '') AS description, pc.is_mandatory, \
                pc.min_sum_assured::bigint AS min_sum, pc.max_sum_assured::bigint AS max_sum, pc.default_sum_assured::bigint AS default_sum \
           FROM product.product_coverage pc JOIN product.coverage c USING (coverage_id) \
          WHERE pc.product_version_id = $1 ORDER BY pc.sort_order",
        &[&version_id],
    )
    .await
}

/// 연금을 받기 시작하는 날: 납입을 마친 날. 세제적격 상품은 만 55세가 넘어야 받을 수 있다
pub fn pension_start(product_name: &str, birth: NaiveDate, paid_up: NaiveDate) -> NaiveDate {
    match birth.checked_add_months(Months::new(55 * 12)) {
        Some(earliest) if product_name.contains("세제적격") => paid_up.max(earliest),
        _ => paid_up,
    }
}

/// 보험기간과 납입기간의 조합
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Term {
    pub insurance: i16,
    pub payment: i16,
}

impl Term {
    pub fn key(self) -> String {
        format!("{}-{}", self.insurance, self.payment)
    }
    pub fn parse(s: &str) -> Option<Self> {
        let (a, b) = s.split_once('-')?;
        Some(Term { insurance: a.parse().ok()?, payment: b.parse().ok()? })
    }
    /// `category` 는 상품분류. 보장·만기·연금에 따라 말이 달라진다
    pub fn label(self, category: &str) -> String {
        let pay = if self.payment == 0 { "한 번에 내고".to_string() } else { format!("{} 동안 내고", term_label(self.payment)) };
        let years = if self.insurance == 999 { "평생".to_string() } else { term_label(self.insurance) };
        match category {
            "05" => format!("{pay} {years} 연금"),
            "06" => format!("{pay} {years} 만기"),
            _ => format!("{pay} {years} 보장"),
        }
    }
}

impl From<&tokio_postgres::Row> for Term {
    fn from(r: &tokio_postgres::Row) -> Self {
        Term { insurance: r.get(0), payment: r.get(1) }
    }
}

/// 주계약 요율이 있는 기간 조합
pub async fn terms(c: &impl GenericClient, version_id: i32, main_coverage_id: i32, age: i32) -> Result<Vec<Term>> {
    all(
        c,
        "SELECT DISTINCT insurance_term, payment_term FROM product.premium_rate \
          WHERE product_version_id = $1 AND coverage_id = $2 AND gender = 'M' AND entry_age = $3::int::smallint ORDER BY insurance_term, payment_term DESC",
        &[&version_id, &main_coverage_id, &age],
    )
    .await
}

pub fn term_options(terms: &[Term], current: Term, category: &str) -> Vec<Opt> {
    options(terms.iter().map(|t| (t.key(), t.label(category))), &current.key())
}

/// 처음 보여 줄 기간: 20년 납입을 우선하고, 없으면 첫 번째 조합
pub fn default_term(terms: &[Term]) -> Term {
    let prefer = [(20, 20), (30, 20), (10, 10), (999, 20), (5, 5)];
    prefer
        .iter()
        .map(|&(insurance, payment)| Term { insurance, payment })
        .find(|t| terms.contains(t))
        .or_else(|| terms.first().copied())
        .unwrap_or(Term { insurance: 20, payment: 20 })
}

row_struct! {
    /// 상품공시 문서
    pub struct Document {
        pub document_id: i32,
        pub document_type: String,
        pub type_name: String,
        pub document_title: String,
        pub page_count: Option<i32>,
        pub published_date: NaiveDate,
    }
}

pub async fn documents(c: &impl GenericClient, version_id: i32) -> Result<Vec<Document>> {
    all(
        c,
        "SELECT document_id, document_type, common.fn_code_name('PRODUCT_DOCUMENT_TYPE', document_type) AS type_name, document_title, page_count, published_date \
           FROM product.product_document WHERE product_version_id = $1 AND use_yn = 'Y' ORDER BY document_type",
        &[&version_id],
    )
    .await
}

row_struct! {
    /// 경과기간별 해약환급금 비율
    pub struct RefundRate {
        pub policy_year: i16,
        pub surrender_rate: f64,
    }
}

pub async fn refund_rates(c: &impl GenericClient, version_id: i32, term: Term) -> Result<Vec<RefundRate>> {
    all(
        c,
        "SELECT policy_year, surrender_rate::float8 AS surrender_rate FROM product.reserve_factor \
          WHERE product_version_id = $1 AND insurance_term = $2 AND payment_term = $3 ORDER BY policy_year",
        &[&version_id, &term.insurance, &term.payment],
    )
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    fn coverage(min: i64, max: i64, default: i64) -> Coverage {
        Coverage {
            coverage_id: 1,
            coverage_code: "X".into(),
            coverage_name: "담보".into(),
            coverage_type: "01".into(),
            benefit_type: "02".into(),
            benefit_basis: "01".into(),
            waiting_period_days: 90,
            max_payment_count: Some(1),
            renewal_cycle_years: None,
            self_pay_rate: None,
            self_pay_min: None,
            description: String::new(),
            is_mandatory: true,
            min_sum: min,
            max_sum: max,
            default_sum: default,
        }
    }

    #[test]
    fn sum_choices_are_round_numbers() {
        assert_eq!(
            coverage(10_000_000, 100_000_000, 30_000_000).sum_choices(),
            [10_000_000, 20_000_000, 30_000_000, 50_000_000, 100_000_000]
        );
        assert_eq!(coverage(500_000, 3_000_000, 1_000_000).sum_choices(), [500_000, 1_000_000, 2_000_000, 3_000_000]);
        assert_eq!(coverage(100_000, 1_500_000, 300_000).sum_choices(), [100_000, 200_000, 300_000, 500_000, 1_000_000, 1_500_000]);
        assert_eq!(coverage(50, 50, 50).sum_choices(), [50]);
    }

    #[test]
    fn term_text() {
        assert_eq!(Term { insurance: 999, payment: 20 }.label("04"), "20년 동안 내고 평생 보장");
        assert_eq!(Term { insurance: 999, payment: 10 }.label("05"), "10년 동안 내고 평생 연금");
        assert_eq!(Term { insurance: 10, payment: 0 }.label("06"), "한 번에 내고 10년 만기");
        assert_eq!(Term::parse("999-20"), Some(Term { insurance: 999, payment: 20 }));
        assert_eq!(Term::parse("999"), None);
    }

    #[test]
    fn conditions_in_plain_words() {
        assert_eq!(coverage(1, 1, 1).conditions(), ["가입하고 90일이 지난 뒤부터 보장", "처음 한 번만 지급"]);
    }
}
