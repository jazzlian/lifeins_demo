//! 조회 결과를 psql 기본 서식(aligned)과 같은 모양의 표로 만든다.

use unicode_width::UnicodeWidthStr;

#[derive(Debug, Clone, Default)]
pub struct ResultTable {
    pub columns: Vec<String>,
    pub rows: Vec<Vec<Option<String>>>,
}

fn is_number(s: &str) -> bool {
    let body = s.strip_prefix('-').unwrap_or(s);
    body.starts_with(|c: char| c.is_ascii_digit()) && body.parse::<f64>().is_ok()
}

impl ResultTable {
    pub fn column(&self, name: &str) -> Option<usize> {
        self.columns.iter().position(|c| c == name)
    }

    pub fn render(&self) -> String {
        // 서버가 타입을 텍스트로만 돌려주므로, 값이 모두 숫자인 열을 오른쪽 정렬한다
        let numeric: Vec<bool> = (0..self.columns.len())
            .map(|i| {
                let mut values = self.rows.iter().filter_map(|r| r[i].as_deref()).peekable();
                values.peek().is_some() && values.all(is_number)
            })
            .collect();
        let width: Vec<usize> = (0..self.columns.len())
            .map(|i| {
                let cells = self.rows.iter().flat_map(|r| r[i].as_deref().unwrap_or("").split('\n')).map(UnicodeWidthStr::width);
                cells.chain([self.columns[i].width()]).max().unwrap_or(0)
            })
            .collect();
        let pad = |n: usize| " ".repeat(n);
        let mut out = String::new();

        let header: Vec<_> = self
            .columns
            .iter()
            .zip(&width)
            .map(|(name, w)| {
                let gap = w - name.width();
                format!(" {}{name}{} ", pad(gap / 2), pad(gap - gap / 2))
            })
            .collect();
        out += &(header.join("|") + "\n");
        out += &(width.iter().map(|w| "-".repeat(w + 2)).collect::<Vec<_>>().join("+") + "\n");

        for row in &self.rows {
            let cells: Vec<Vec<&str>> = row.iter().map(|v| v.as_deref().unwrap_or("").split('\n').collect()).collect();
            let height = cells.iter().map(Vec::len).max().unwrap_or(1);
            for h in 0..height {
                let line: Vec<_> = cells
                    .iter()
                    .enumerate()
                    .map(|(i, lines)| {
                        let text = lines.get(h).copied().unwrap_or("");
                        let gap = pad(width[i] - text.width());
                        // 줄바꿈이 있는 값은 psql 처럼 + 로 이어짐을 표시한다
                        let mark = if h + 1 < lines.len() { "+" } else { " " };
                        if numeric[i] { format!(" {gap}{text}{mark}") } else { format!(" {text}{gap}{mark}") }
                    })
                    .collect();
                out += line.join("|").trim_end();
                out.push('\n');
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn aligns_korean_and_numbers() {
        let t = ResultTable {
            columns: vec!["상태".into(), "n".into()],
            rows: vec![vec![Some("정상(유지)".into()), Some("12".into())], vec![None, Some("-3.5".into())]],
        };
        assert_eq!(t.render(), "    상태    |  n   \n------------+------\n 정상(유지) |   12\n            | -3.5\n");
    }
}
