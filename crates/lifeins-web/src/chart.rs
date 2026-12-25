//! 직원 현황 화면의 차트. 서버에서 SVG 로 그리고, 자바스크립트는 풍선 도움말만 붙인다.
//!
//! 색은 CSS 클래스로 정한다: s1 은 강조 계열, ctx 는 비교용 회색.

use crate::view::comma;

pub struct Series {
    pub name: &'static str,
    pub class: &'static str,
    pub values: Vec<i64>,
}

/// 그림과, 같은 내용을 담은 표
#[derive(Clone)]
pub struct Chart {
    pub svg: String,
    /// (클래스, 이름). 계열이 하나면 비운다
    pub legend: Vec<(&'static str, &'static str)>,
    pub head: Vec<String>,
    pub rows: Vec<Vec<String>>,
}

fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

/// 축 눈금으로 쓰기 좋은 최댓값(1·2·2.5·5 단위)
fn nice_ceiling(max: i64) -> i64 {
    let max = max.max(4);
    let mut unit = 1;
    loop {
        for step in [4, 8, 10, 20] {
            if step * unit >= max {
                return step * unit;
            }
        }
        unit *= 10;
    }
}

const LEFT: f64 = 44.0;
const TOP: f64 = 12.0;
const PLOT: f64 = 176.0;

/// 달마다 쌓아 올린 막대. 첫 계열이 바닥에 놓인다
/// `w` 는 화면에 놓일 폭(px). 글자 크기가 다른 차트와 같아지도록 실제 폭에 맞춘다
pub fn stacked_columns(w: f64, labels: &[String], series: &[Series], unit: &str) -> Chart {
    let totals: Vec<i64> = (0..labels.len()).map(|i| series.iter().map(|s| s.values[i]).sum()).collect();
    let top = nice_ceiling(totals.iter().copied().max().unwrap_or(0));
    let y = |v: i64| TOP + PLOT * (1.0 - v as f64 / top as f64);
    let band = (w - LEFT - 4.0) / labels.len().max(1) as f64;
    let width = (band * 0.62).min(24.0);
    let mut svg = format!("<svg viewBox=\"0 0 {w} {}\" role=\"img\" class=\"chart\">", TOP + PLOT + 26.0);
    for q in 0..=4 {
        let v = top * q / 4;
        svg += &format!(
            "<line class=\"grid\" x1=\"{LEFT}\" x2=\"{w}\" y1=\"{0:.1}\" y2=\"{0:.1}\"/><text class=\"axis\" x=\"{1}\" y=\"{2:.1}\" text-anchor=\"end\">{3}</text>",
            y(v),
            LEFT - 8.0,
            y(v) + 4.0,
            comma(v)
        );
    }
    for (i, label) in labels.iter().enumerate() {
        let center = LEFT + band * (i as f64 + 0.5);
        let x = center - width / 2.0;
        let mut base = 0;
        let last = series.iter().rposition(|s| s.values[i] > 0);
        for (k, s) in series.iter().enumerate().filter(|(_, s)| s.values[i] > 0) {
            // 맞닿은 조각 사이는 2px 띄우고, 맨 위 조각만 모서리를 둥글린다
            let gap = if base > 0 { 2.0 } else { 0.0 };
            let (y0, y1) = (y(base) - gap, y(base + s.values[i]));
            let h = (y0 - y1).max(1.0);
            svg += &if last == Some(k) {
                let r = h.min(4.0);
                format!(
                    "<path class=\"{}\" d=\"M{x:.1} {y0:.1}v-{1:.1}q0-{r:.1} {r:.1}-{r:.1}h{2:.1}q{r:.1} 0 {r:.1} {r:.1}v{1:.1}z\"/>",
                    s.class,
                    h - r,
                    width - 2.0 * r
                )
            } else {
                format!("<rect class=\"{}\" x=\"{x:.1}\" y=\"{:.1}\" width=\"{width:.1}\" height=\"{h:.1}\"/>", s.class, y0 - h)
            };
            base += s.values[i];
        }
        let tip: Vec<String> = series.iter().map(|s| format!("{}{unit} {}", comma(s.values[i]), s.name)).collect();
        svg += &format!(
            "<text class=\"axis\" x=\"{center:.1}\" y=\"{:.1}\" text-anchor=\"middle\">{1}</text><rect class=\"hit\" tabindex=\"0\" x=\"{2:.1}\" y=\"{TOP}\" width=\"{band:.1}\" height=\"{PLOT}\" data-tip=\"{3}\" aria-label=\"{3}\"/>",
            TOP + PLOT + 18.0,
            escape(label),
            center - band / 2.0,
            escape(&format!("{label}|{}", tip.join("|")))
        );
    }
    svg += "</svg>";
    let mut head = vec!["달".to_string()];
    head.extend(series.iter().map(|s| format!("{}({unit})", s.name)));
    Chart {
        svg,
        legend: if series.len() > 1 { series.iter().map(|s| (s.class, s.name)).collect() } else { Vec::new() },
        head,
        rows: labels
            .iter()
            .enumerate()
            .map(|(i, l)| std::iter::once(l.clone()).chain(series.iter().map(|s| comma(s.values[i]))).collect())
            .collect(),
    }
}

pub struct Bar {
    pub label: String,
    pub value: i64,
    /// 풍선 도움말과 표에 덧붙이는 설명
    pub note: String,
    pub class: &'static str,
}

/// 가로 막대. 값은 막대 끝에 적는다. `mark` 는 (몇 번째 막대 앞에 기준선을 그을지, 기준선 이름)
pub fn bars(w: f64, list: &[Bar], head: [&str; 3], unit: &str, mark: Option<(usize, &str)>) -> Chart {
    const NAME: f64 = 128.0;
    const ROW: f64 = 34.0;
    let top = list.iter().map(|b| b.value).max().unwrap_or(0).max(1);
    let offset = if mark.is_some() { 20.0 } else { 4.0 };
    let height = offset + ROW * list.len() as f64 + 4.0;
    let mut svg = format!("<svg viewBox=\"0 0 {w} {height}\" role=\"img\" class=\"chart\">");
    for (i, b) in list.iter().enumerate() {
        let y = offset + ROW * i as f64;
        let length = ((w - NAME - 76.0) * b.value as f64 / top as f64).max(if b.value > 0 { 4.0 } else { 0.0 });
        svg += &format!(
            "<text class=\"name\" x=\"{}\" y=\"{:.1}\" text-anchor=\"end\">{}</text>",
            NAME - 12.0,
            y + ROW / 2.0 + 5.0,
            escape(&b.label)
        );
        if b.value > 0 {
            svg += &format!(
                "<path class=\"{}\" d=\"M{NAME} {:.1}h{:.1}q4 0 4 4v12q0 4-4 4h-{2:.1}z\"/>",
                b.class,
                y + 7.0,
                (length - 4.0).max(0.0)
            );
        }
        let tip = if b.note.is_empty() { String::new() } else { format!("|{}", b.note) };
        svg += &format!(
            "<text class=\"value\" x=\"{:.1}\" y=\"{:.1}\">{}{unit}</text><rect class=\"hit\" tabindex=\"0\" x=\"0\" y=\"{y:.1}\" width=\"{w}\" height=\"{ROW}\" data-tip=\"{3}\" aria-label=\"{3}\"/>",
            NAME + length + 8.0,
            y + ROW / 2.0 + 5.0,
            comma(b.value),
            escape(&format!("{}|{}{unit}{tip}", b.label, comma(b.value)))
        );
    }
    if let Some((before, name)) = mark {
        let y = offset + ROW * before as f64;
        svg += &format!(
            "<line class=\"limit\" x1=\"0\" x2=\"{w}\" y1=\"{y:.1}\" y2=\"{y:.1}\"/><text class=\"axis\" x=\"{w}\" y=\"{:.1}\" text-anchor=\"end\">{}</text>",
            y - 5.0,
            escape(name)
        );
    }
    svg += "</svg>";
    let with_note = list.iter().any(|b| !b.note.is_empty());
    Chart {
        svg,
        legend: Vec::new(),
        head: head.iter().take(if with_note { 3 } else { 2 }).map(ToString::to_string).collect(),
        rows: list
            .iter()
            .map(|b| {
                if with_note {
                    vec![b.label.clone(), format!("{}{unit}", comma(b.value)), b.note.clone()]
                } else {
                    vec![b.label.clone(), format!("{}{unit}", comma(b.value))]
                }
            })
            .collect(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn axis_ends_on_a_round_number() {
        assert_eq!([0, 4, 5, 9, 17, 80, 81, 230, 1300].map(nice_ceiling), [4, 4, 8, 10, 20, 80, 100, 400, 2000]);
    }

    #[test]
    fn labels_are_escaped() {
        let c = bars(540.0, &[Bar { label: "<b>".into(), value: 1, note: String::new(), class: "s1" }], ["a", "b", "c"], "건", None);
        assert!(c.svg.contains("&lt;b&gt;") && !c.svg.contains("<b>"));
    }

    #[test]
    fn table_repeats_every_value() {
        let c = stacked_columns(
            1100.0,
            &["8월".into(), "9월".into()],
            &[Series { name: "온라인", class: "s1", values: vec![3, 1200] }, Series { name: "그 밖", class: "ctx", values: vec![0, 5] }],
            "건",
        );
        assert_eq!(c.rows, [["8월", "3", "0"], ["9월", "1,200", "5"]]);
        assert_eq!(c.legend.len(), 2);
    }
}
