//! 자동심사. 조건과 조치는 `product.underwriting_rule` 에 있고 여기서는 해석만 한다.

use std::collections::HashMap;

use anyhow::Result;
use chrono::NaiveDate;
use deadpool_postgres::GenericClient;
use serde_json::Value;

use crate::db::all;
use crate::row_struct;

row_struct! {
    pub struct Rule {
        pub rule_id: i32,
        pub rule_name: String,
        pub condition: Value,
        pub action: String,
    }
}

pub async fn rules(c: &impl GenericClient, product_id: i32, on: NaiveDate) -> Result<Vec<Rule>> {
    all(
        c,
        "SELECT rule_id, rule_name, condition_json AS condition, action_code AS action FROM product.underwriting_rule \
          WHERE use_yn = 'Y' AND (product_id IS NULL OR product_id = $1) AND effective_from <= $2 AND (effective_to IS NULL OR effective_to >= $2) \
          ORDER BY priority, rule_id",
        &[&product_id, &on],
    )
    .await
}

/// 심사 대상의 상태
#[derive(Default)]
pub struct Subject {
    pub product_code: String,
    pub entry_age: i32,
    pub smoker: bool,
    pub job_risk_grade: i16,
    pub bmi: Option<f64>,
    /// 이미 유지 중인 사망보장 합계
    pub death_in_force: i64,
    /// 청약한 담보: (담보코드, 급부유형, 가입금액)
    pub coverages: Vec<(String, String, i64)>,
    /// 알릴의무에 "예"라고 답한 질문
    pub disclosed: Vec<String>,
    /// 친권자가 계약자로서 동의했는지
    pub guardian_consent: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Verdict {
    Approve,
    Review,
    Decline,
}

#[derive(Debug)]
pub struct Outcome {
    pub verdict: Verdict,
    pub rule_ids: Vec<i32>,
    /// 자동 승낙하지 못한 이유(규칙 이름)
    pub reasons: Vec<String>,
}

pub fn evaluate(rules: &[Rule], s: &Subject) -> Outcome {
    let mut out = Outcome { verdict: Verdict::Approve, rule_ids: Vec::new(), reasons: Vec::new() };
    for rule in rules.iter().filter(|r| matches(&r.condition, s)) {
        let verdict = match rule.action.as_str() {
            "01" => continue,
            "04" => Verdict::Decline,
            _ => Verdict::Review,
        };
        out.verdict = out.verdict.max(verdict);
        out.rule_ids.push(rule.rule_id);
        out.reasons.push(rule.rule_name.clone());
    }
    out
}

/// 직업위험이나 나이 때문에 가입할 수 없는 특약의 담보코드
pub fn barred_coverages(rules: &[Rule], s: &Subject) -> Vec<String> {
    rules
        .iter()
        .filter(|r| r.action == "04" && r.condition.get("coverage").is_some() && matches(&r.condition, s))
        .filter_map(|r| r.condition["coverage"].as_str().map(Into::into))
        .collect()
}

fn matches(cond: &Value, s: &Subject) -> bool {
    let text = |key: &str| cond.get(key).and_then(Value::as_str);
    if text("product").is_some_and(|p| p != s.product_code) || cond.get("renewal").is_some() {
        return false;
    }
    if cond.get("min_age").and_then(Value::as_i64).is_some_and(|age| i64::from(s.entry_age) < age) {
        return false;
    }
    if text("coverage").is_some_and(|code| !s.coverages.iter().any(|c| c.0 == code)) {
        return false;
    }
    if text("require") == Some("guardian_consent") && s.guardian_consent {
        return false;
    }
    if let Some(question) = text("question") {
        return s.disclosed.iter().any(|q| q == question) == (text("answer") == Some("Y"));
    }
    let (Some(field), Some(op)) = (text("field"), text("op")) else { return false };
    if field == "smoker_yn" {
        return (text("value") == Some("Y")) == s.smoker;
    }
    let Some(value) = cond.get("value").and_then(Value::as_f64) else { return false };
    let compare = |x: f64| match op {
        ">" => x > value,
        ">=" => x >= value,
        "<" => x < value,
        "<=" => x <= value,
        "=" => (x - value).abs() < f64::EPSILON,
        _ => false,
    };
    // 급부유형을 지정한 규칙은 그 유형의 담보만 본다
    let benefit = text("benefit_type");
    let sums: Vec<i64> = s.coverages.iter().filter(|c| benefit.is_none_or(|b| b == c.1)).map(|c| c.2).collect();
    match field {
        "entry_age" => compare(f64::from(s.entry_age)),
        "job_risk_grade" => compare(f64::from(s.job_risk_grade)),
        "bmi" => s.bmi.is_some_and(compare),
        "sum_assured" => sums.iter().any(|sum| compare(*sum as f64)),
        "accumulated_sum_assured" => compare((s.death_in_force + sums.iter().sum::<i64>()) as f64),
        _ => false,
    }
}

/// 체질량지수. 소수 첫째 자리까지
pub fn bmi(height_cm: f64, weight_kg: f64) -> f64 {
    let m = height_cm / 100.0;
    (weight_kg / (m * m) * 10.0).round() / 10.0
}

row_struct! {
    /// 계약 전 알릴의무 질문
    pub struct Question {
        pub question_code: String,
        pub question_text: String,
        pub help_text: Option<String>,
        pub detail_prompt: Option<String>,
        pub answer_type: String,
    }
}

impl Question {
    pub fn is_measure(&self) -> bool {
        self.answer_type == "02"
    }
}

/// 상품에 맞는 질문. 어린이에게는 흡연·음주·위험 업무를 묻지 않는다
pub async fn questions(c: &impl GenericClient, savings: bool, child: bool) -> Result<Vec<Question>> {
    let mut list: Vec<Question> = all(
        c,
        "SELECT question_code, question_text, help_text, detail_prompt, answer_type FROM underwriting.disclosure_question \
          WHERE use_yn = 'Y' AND CASE WHEN $1 THEN savings_yn ELSE protection_yn END = 'Y' ORDER BY sort_order",
        &[&savings],
    )
    .await?;
    list.retain(|q| !child || !matches!(q.question_code.as_str(), "Q06" | "Q07" | "Q08"));
    Ok(list)
}

/// 알릴의무 답변 한 벌: 질문코드 → 자세한 내용("예"라고 답한 것만)
pub type Answers = HashMap<String, String>;

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    fn rule(id: i32, condition: Value, action: &str) -> Rule {
        Rule { rule_id: id, rule_name: format!("규칙{id}"), condition, action: action.into() }
    }

    fn sample() -> Vec<Rule> {
        vec![
            rule(1, json!({"op": ">", "field": "entry_age", "value": 70}), "04"),
            rule(2, json!({"op": "<", "field": "entry_age", "value": 15, "require": "guardian_consent"}), "02"),
            rule(3, json!({"op": ">", "field": "sum_assured", "value": 300000000, "benefit_type": "01"}), "02"),
            rule(4, json!({"op": ">", "field": "accumulated_sum_assured", "value": 1000000000, "benefit_type": "01"}), "03"),
            rule(5, json!({"op": "=", "field": "job_risk_grade", "value": 5, "coverage": "R_ACC_DEATH"}), "04"),
            rule(6, json!({"op": ">=", "field": "bmi", "value": 30, "loading_pct": 25}), "02"),
            rule(7, json!({"answer": "Y", "question": "Q04"}), "03"),
            rule(8, json!({"op": "=", "field": "smoker_yn", "value": "Y", "rate_class": "S"}), "01"),
            rule(9, json!({"product": "SN001", "questions": ["Q01"], "simplified": true}), "01"),
        ]
    }

    fn healthy() -> Subject {
        Subject {
            product_code: "DR001".into(),
            entry_age: 40,
            job_risk_grade: 1,
            bmi: Some(22.0),
            coverages: vec![("MAIN_TL".into(), "01".into(), 100_000_000)],
            ..Subject::default()
        }
    }

    #[test]
    fn healthy_applicant_is_approved() {
        let out = evaluate(&sample(), &healthy());
        assert_eq!((out.verdict, out.rule_ids.len()), (Verdict::Approve, 0));
    }

    #[test]
    fn strictest_action_wins() {
        let s = Subject { entry_age: 71, disclosed: vec!["Q04".into()], ..healthy() };
        let out = evaluate(&sample(), &s);
        assert_eq!((out.verdict, out.rule_ids), (Verdict::Decline, vec![1, 7]));
    }

    #[test]
    fn existing_death_cover_counts() {
        let s = Subject { death_in_force: 950_000_000, ..healthy() };
        assert_eq!(evaluate(&sample(), &s).rule_ids, [4]);
    }

    #[test]
    fn risky_job_bars_only_the_accident_rider() {
        let mut s = Subject { job_risk_grade: 5, ..healthy() };
        assert!(barred_coverages(&sample(), &s).is_empty());
        s.coverages.push(("R_ACC_DEATH".into(), "01".into(), 50_000_000));
        assert_eq!(barred_coverages(&sample(), &s), ["R_ACC_DEATH"]);
    }

    #[test]
    fn parent_consent_clears_the_child_rule() {
        let mut s = Subject { entry_age: 5, ..healthy() };
        assert_eq!(evaluate(&sample(), &s).verdict, Verdict::Review);
        s.guardian_consent = true;
        assert_eq!(evaluate(&sample(), &s).verdict, Verdict::Approve);
    }

    #[test]
    fn unknown_bmi_never_triggers() {
        assert_eq!(evaluate(&sample(), &Subject { bmi: None, ..healthy() }).verdict, Verdict::Approve);
        assert_eq!(evaluate(&sample(), &Subject { bmi: Some(bmi(170.0, 90.0)), ..healthy() }).rule_ids, [6]);
        assert_eq!(bmi(170.0, 65.0), 22.5);
        let adult_only = [rule(1, json!({"op": "<", "field": "bmi", "value": 17, "min_age": 19}), "02")];
        assert_eq!(evaluate(&adult_only, &Subject { entry_age: 4, bmi: Some(15.4), ..healthy() }).verdict, Verdict::Approve);
        assert_eq!(evaluate(&adult_only, &Subject { bmi: Some(15.4), ..healthy() }).verdict, Verdict::Review);
    }
}
