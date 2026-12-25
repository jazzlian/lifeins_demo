//! 보험증권 양식에 넣는 값

use chrono::NaiveDate;

use crate::domain::policy::{CoverageRow, PartyRow, Policy};
use crate::domain::pricing::{Quote, frequency_text};
use crate::domain::product::Product;
use crate::view::{comma, term_label};

#[derive(Default)]
pub struct Paper {
    pub title: String,
    pub number: String,
    pub product: String,
    pub holder: String,
    pub insured: String,
    pub period: String,
    pub beneficiary: String,
    pub lines: Vec<(String, String)>,
    pub premium_label: String,
    pub premium: String,
    pub foot: String,
    /// 직인을 찍은 문서인지
    pub sealed: bool,
    /// 방금 찍힌 직인이면 찍는 움직임을 보여 준다
    pub pressed: bool,
}

pub fn gender_text(gender: &str) -> &'static str {
    match gender {
        "M" => "남성",
        "F" => "여성",
        _ => "",
    }
}

fn born(birth: NaiveDate, gender: &str) -> String {
    format!("{}생 {}", birth.format("%Y년 %-m월 %-d일"), gender_text(gender))
}

fn pay_label(frequency: &str, years: i16) -> String {
    if years == 0 {
        "한 번에 내는 보험료".into()
    } else {
        format!("{} 동안 {} 내는 보험료", term_label(years), frequency_text(frequency))
    }
}

impl Paper {
    /// 가입 전에 보여 주는 견본. 직인 자리는 비워 둔다
    pub fn sample(product: &Product, quote: &Quote, name: Option<&str>, today: NaiveDate) -> Self {
        let person = born(quote.plan.birth, &quote.plan.gender);
        let insured = match name.filter(|_| !product.is_child()) {
            Some(n) => format!("{n}, {person}"),
            None => person,
        };
        Paper {
            title: "보험증권 견본".into(),
            number: "견본: 아직 가입한 계약이 아닙니다".into(),
            product: product.product_name.clone(),
            holder: name.map_or_else(|| if product.is_child() { "부모님".into() } else { "피보험자와 같음".into() }, Into::into),
            insured,
            period: format!(
                "{}부터 {}",
                today.format("%Y년 %-m월 %-d일"),
                if quote.plan.insurance_term == 999 { "평생".into() } else { term_label(quote.plan.insurance_term) }
            ),
            beneficiary: String::new(),
            lines: quote.chosen().iter().map(|l| (l.coverage.coverage_name.clone(), l.sum_text())).collect(),
            premium_label: pay_label(&quote.plan.frequency, quote.plan.payment_term),
            premium: if quote.problem.is_some() { "–".into() } else { format!("{}원", comma(quote.total)) },
            foot: "가입 조건을 바꾸면 증권도 함께 바뀝니다.".into(),
            sealed: false,
            pressed: false,
        }
    }

    /// 성립한 계약의 증권
    pub fn issued(policy: &Policy, coverages: &[CoverageRow], parties: &[PartyRow], pressed: bool) -> Self {
        let beneficiary: Vec<String> = parties
            .iter()
            .filter(|p| matches!(p.party_role.as_str(), "04" | "05"))
            .map(|p| if p.relation == "06" { "법정상속인".into() } else { format!("{} {}%", p.name, p.share.unwrap_or(100.0)) })
            .collect();
        let end = policy.maturity_date.map_or_else(|| "평생".to_string(), |d| format!("{}까지", d.format("%Y년 %-m월 %-d일")));
        Paper {
            title: "보험증권".into(),
            number: format!("증권번호 {}", policy.policy_no),
            product: policy.product_name.clone(),
            holder: policy.holder_name.clone(),
            insured: format!("{}, {}", policy.insured_name, born(policy.insured_birth, &policy.insured_gender)),
            period: format!("{}부터 {end}", policy.effective_date.format("%Y년 %-m월 %-d일")),
            beneficiary: beneficiary.join(", "),
            lines: coverages.iter().map(|c| (c.coverage_name.clone(), c.sum_text())).collect(),
            premium_label: pay_label(&policy.frequency, policy.payment_term),
            premium: format!("{}원", comma(policy.premium)),
            foot: format!("{} 발행", policy.issue_date.format("%Y년 %-m월 %-d일")),
            sealed: true,
            pressed,
        }
    }
}
