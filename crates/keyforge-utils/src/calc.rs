#![forbid(unsafe_code)]
#![cfg_attr(
    not(test),
    deny(clippy::unwrap_used, clippy::expect_used, clippy::indexing_slicing)
)]

//! Inline offline calculator, unit converter, and time-zone converter triggered by trailing `=`.

/// Evaluate an inline expression ending with `=` (math, unit conversion, or time-zone conversion).
pub fn evaluate_inline(input: &str) -> Option<String> {
    let trimmed = input.trim();
    let expr = trimmed.strip_suffix('=')?.trim();
    if expr.is_empty() {
        return None;
    }
    if let Some(tz) = eval_timezone_conversion(expr) {
        return Some(tz);
    }
    if let Some(unit) = eval_unit_conversion(expr) {
        return Some(unit);
    }
    eval_arithmetic(expr).map(format_number)
}

fn format_number(val: f64) -> String {
    if !val.is_finite() {
        return String::new();
    }
    let rounded = (val * 10_000.0).round() / 10_000.0;
    if (rounded - rounded.round()).abs() < 1e-9 {
        format!("{}", rounded.round() as i64)
    } else {
        let s = format!("{rounded:.4}");
        s.trim_end_matches('0').trim_end_matches('.').to_string()
    }
}

fn tz_offset_minutes(zone: &str) -> Option<i32> {
    match zone.to_ascii_uppercase().as_str() {
        "UTC" | "GMT" => Some(0),
        "EST" => Some(-5 * 60),
        "EDT" => Some(-4 * 60),
        "CST" => Some(-6 * 60),
        "CDT" => Some(-5 * 60),
        "MST" => Some(-7 * 60),
        "MDT" => Some(-6 * 60),
        "PST" => Some(-8 * 60),
        "PDT" => Some(-7 * 60),
        "CET" => Some(60),
        "CEST" => Some(120),
        "JST" => Some(9 * 60),
        _ => None,
    }
}

/// Convert expressions like `3pm EST to MST` or `14:30 UTC to PST`.
fn eval_timezone_conversion(expr: &str) -> Option<String> {
    let parts: Vec<&str> = expr.split_whitespace().collect();
    if parts.len() != 4 {
        return None;
    }
    let time_tok = parts.first()?;
    let src_tz = parts.get(1)?;
    let connector = parts.get(2)?;
    let dst_tz = parts.get(3)?;
    if !connector.eq_ignore_ascii_case("to") && !connector.eq_ignore_ascii_case("in") {
        return None;
    }
    let src_off = tz_offset_minutes(src_tz)?;
    let dst_off = tz_offset_minutes(dst_tz)?;

    let lower = time_tok.to_ascii_lowercase();
    let (is_pm, is_am, core) = if let Some(s) = lower.strip_suffix("pm") {
        (true, false, s)
    } else if let Some(s) = lower.strip_suffix("am") {
        (false, true, s)
    } else {
        (false, false, lower.as_str())
    };

    let (mut hour, minute): (i32, i32) = if let Some((h, m)) = core.split_once(':') {
        (h.parse().ok()?, m.parse().ok()?)
    } else {
        (core.parse().ok()?, 0)
    };
    if !(0..=23).contains(&hour) || !(0..=59).contains(&minute) {
        return None;
    }
    if is_pm && hour < 12 {
        hour += 12;
    } else if is_am && hour == 12 {
        hour = 0;
    }

    let total_mins = (hour * 60 + minute + (dst_off - src_off)).rem_euclid(24 * 60);
    let out_h = total_mins / 60;
    let out_m = total_mins % 60;
    let dst_label = dst_tz.to_ascii_uppercase();
    if is_am || is_pm {
        let (h12, suffix) = match out_h {
            0 => (12, "am"),
            1..=11 => (out_h, "am"),
            12 => (12, "pm"),
            _ => (out_h - 12, "pm"),
        };
        if out_m == 0 {
            Some(format!("{h12}{suffix} {dst_label}"))
        } else {
            Some(format!("{h12}:{out_m:02}{suffix} {dst_label}"))
        }
    } else {
        Some(format!("{out_h:02}:{out_m:02} {dst_label}"))
    }
}

/// Convert expressions like `120 km to mi`, `72 f to c`, `100 lb to kg`.
fn eval_unit_conversion(expr: &str) -> Option<String> {
    let parts: Vec<&str> = expr.split_whitespace().collect();
    if parts.len() != 4 {
        return None;
    }
    let val: f64 = parts.first()?.parse().ok()?;
    let src = parts.get(1)?.to_ascii_lowercase();
    let conn = parts.get(2)?;
    let dst = parts.get(3)?.to_ascii_lowercase();
    if !conn.eq_ignore_ascii_case("to") && !conn.eq_ignore_ascii_case("in") {
        return None;
    }

    let converted = match (src.as_str(), dst.as_str()) {
        ("km", "mi") => Some(val * 0.621_371_192),
        ("mi", "km") => Some(val * 1.609_344),
        ("m", "ft") => Some(val * 3.280_839_895),
        ("ft", "m") => Some(val * 0.3048),
        ("cm", "in") => Some(val / 2.54),
        ("in", "cm") => Some(val * 2.54),
        ("ft", "cm") => Some(val * 30.48),
        ("kg", "lb") | ("kg", "lbs") => Some(val * 2.204_622_622),
        ("lb", "kg") | ("lbs", "kg") => Some(val * 0.453_592_37),
        ("oz", "g") => Some(val * 28.349_523_125),
        ("g", "oz") => Some(val / 28.349_523_125),
        ("f", "c") => Some((val - 32.0) * 5.0 / 9.0),
        ("c", "f") => Some(val * 9.0 / 5.0 + 32.0),
        ("gal", "l") => Some(val * 3.785_411_784),
        ("l", "gal") => Some(val / 3.785_411_784),
        _ => None,
    }?;
    Some(format!("{} {}", format_number(converted), dst))
}

#[derive(Debug, Clone, Copy)]
enum Token {
    Num(f64),
    Plus,
    Minus,
    Star,
    Slash,
    Caret,
    LParen,
    RParen,
}

fn tokenize_math(expr: &str) -> Option<Vec<Token>> {
    let mut tokens = Vec::new();
    let chars: Vec<char> = expr.chars().collect();
    let mut i = 0usize;
    let mut has_operator = false;

    while i < chars.len() {
        let ch = chars.get(i).copied()?;
        if ch.is_whitespace() {
            i += 1;
            continue;
        }
        if ch.is_ascii_digit() || ch == '.' {
            let start = i;
            while i < chars.len() {
                let c = chars.get(i).copied().unwrap_or(' ');
                if c.is_ascii_digit() || c == '.' {
                    i += 1;
                } else {
                    break;
                }
            }
            let slice: String = chars.get(start..i)?.iter().collect();
            let num: f64 = slice.parse().ok()?;
            tokens.push(Token::Num(num));
            continue;
        }
        let tok = match ch {
            '+' => {
                has_operator = true;
                Token::Plus
            }
            '-' => {
                has_operator = true;
                Token::Minus
            }
            '*' | 'x' | '×' => {
                has_operator = true;
                Token::Star
            }
            '/' | '÷' => {
                has_operator = true;
                Token::Slash
            }
            '^' => {
                has_operator = true;
                Token::Caret
            }
            '(' => Token::LParen,
            ')' => Token::RParen,
            _ => return None,
        };
        tokens.push(tok);
        i += 1;
    }

    if !has_operator {
        return None;
    }
    Some(tokens)
}

struct Parser<'a> {
    tokens: &'a [Token],
    pos: usize,
}

impl<'a> Parser<'a> {
    fn peek(&self) -> Option<Token> {
        self.tokens.get(self.pos).copied()
    }

    fn parse_expr(&mut self) -> Option<f64> {
        let mut lhs = self.parse_term()?;
        while let Some(tok) = self.peek() {
            match tok {
                Token::Plus => {
                    self.pos += 1;
                    lhs += self.parse_term()?;
                }
                Token::Minus => {
                    self.pos += 1;
                    lhs -= self.parse_term()?;
                }
                _ => break,
            }
        }
        Some(lhs)
    }

    fn parse_term(&mut self) -> Option<f64> {
        let mut lhs = self.parse_power()?;
        while let Some(tok) = self.peek() {
            match tok {
                Token::Star => {
                    self.pos += 1;
                    lhs *= self.parse_power()?;
                }
                Token::Slash => {
                    self.pos += 1;
                    let rhs = self.parse_power()?;
                    if rhs.abs() < 1e-12 {
                        return None;
                    }
                    lhs /= rhs;
                }
                _ => break,
            }
        }
        Some(lhs)
    }

    fn parse_power(&mut self) -> Option<f64> {
        let base = self.parse_unary()?;
        if matches!(self.peek(), Some(Token::Caret)) {
            self.pos += 1;
            let exp = self.parse_power()?;
            return Some(base.powf(exp));
        }
        Some(base)
    }

    fn parse_unary(&mut self) -> Option<f64> {
        if matches!(self.peek(), Some(Token::Minus)) {
            self.pos += 1;
            return Some(-self.parse_unary()?);
        }
        self.parse_primary()
    }

    fn parse_primary(&mut self) -> Option<f64> {
        match self.peek()? {
            Token::Num(n) => {
                self.pos += 1;
                Some(n)
            }
            Token::LParen => {
                self.pos += 1;
                let inner = self.parse_expr()?;
                if matches!(self.peek(), Some(Token::RParen)) {
                    self.pos += 1;
                    Some(inner)
                } else {
                    None
                }
            }
            _ => None,
        }
    }
}

fn eval_arithmetic(expr: &str) -> Option<f64> {
    let tokens = tokenize_math(expr)?;
    let mut parser = Parser {
        tokens: &tokens,
        pos: 0,
    };
    let val = parser.parse_expr()?;
    if parser.pos == tokens.len() && val.is_finite() {
        Some(val)
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn evaluates_math_units_and_timezones() {
        assert_eq!(evaluate_inline("48 * 1.08="), Some("51.84".into()));
        assert_eq!(evaluate_inline("(120 + 30) / 5="), Some("30".into()));
        assert_eq!(evaluate_inline("2^10="), Some("1024".into()));
        assert_eq!(evaluate_inline("120 km to mi="), Some("74.5645 mi".into()));
        assert_eq!(evaluate_inline("68 f to c="), Some("20 c".into()));
        assert_eq!(evaluate_inline("3pm EST to MST="), Some("1pm MST".into()));
        assert_eq!(
            evaluate_inline("14:30 UTC to PST="),
            Some("06:30 PST".into())
        );
        assert_eq!(evaluate_inline("1 / 0="), None);
        assert_eq!(evaluate_inline("42="), None);
    }
}
