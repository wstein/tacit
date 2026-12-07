//! A dependency-free, Boolean-only subset of ECMAScript schema patterns.

use std::{
    collections::{BTreeSet, HashSet},
    iter::Peekable,
    str::Chars,
};

use super::{Context, location, strict};
use crate::{Error, ErrorKind, Value};

const MAX_REPEAT: usize = 65_535;

type Positions = BTreeSet<usize>;
type Parsed<T> = Result<T, Failure>;

enum Failure {
    Invalid,
    Unsupported(&'static str),
}

use Failure::{Invalid, Unsupported};

#[derive(Debug)]
enum Expr {
    Sequence(Vec<Expr>),
    Alternatives(Vec<Expr>),
    Repeat(Box<Expr>, usize, Option<usize>),
    Character(Class),
    Start,
    End,
    WordBoundary(bool),
}

#[derive(Debug)]
enum Class {
    Range(char, char),
    Union(Vec<Class>),
    Not(Box<Class>),
    Digit,
    Word,
    Space,
    Dot,
}

fn word(ch: char) -> bool {
    ch.is_ascii_alphanumeric() || ch == '_'
}

impl Class {
    fn has(&self, ch: char) -> bool {
        match self {
            Self::Range(lo, hi) => *lo <= ch && ch <= *hi,
            Self::Union(items) => items.iter().any(|item| item.has(ch)),
            Self::Not(item) => !item.has(ch),
            Self::Digit => ch.is_ascii_digit(),
            Self::Word => word(ch),
            Self::Space => matches!(
                ch, '\t'..='\r' | ' ' | '\u{00a0}' | '\u{1680}' | '\u{2000}'..='\u{200a}'
                    | '\u{2028}' | '\u{2029}' | '\u{202f}' | '\u{205f}' | '\u{3000}' | '\u{feff}'
            ),
            Self::Dot => !matches!(ch, '\n' | '\r' | '\u{2028}' | '\u{2029}'),
        }
    }

    fn literal(ch: char) -> Self {
        Self::Range(ch, ch)
    }
}

impl Expr {
    fn advance(&self, text: &[char], mut positions: Positions) -> Positions {
        if positions.is_empty() {
            return positions;
        }
        match self {
            Self::Sequence(items) => {
                for item in items {
                    positions = item.advance(text, positions);
                }
                positions
            }
            Self::Alternatives(items) => items
                .iter()
                .flat_map(|item| item.advance(text, positions.clone()))
                .collect(),
            Self::Repeat(item, minimum, maximum) => {
                let mut result = Positions::new();
                for count in 0..=maximum.unwrap_or(usize::MAX) {
                    if count >= *minimum {
                        result.extend(positions.iter().copied());
                    }
                    if positions.is_empty() || maximum == &Some(count) {
                        break;
                    }
                    let next = item.advance(text, positions.clone());
                    // All transitions consume zero or more characters. A stable
                    // position set repeats unchanged through any remaining counts.
                    if next == positions {
                        result.extend(next);
                        break;
                    }
                    if count >= *minimum && next.is_subset(&result) {
                        break;
                    }
                    positions = next;
                }
                result
            }
            Self::Character(class) => positions
                .into_iter()
                .filter_map(|pos| text.get(pos).filter(|ch| class.has(**ch)).map(|_| pos + 1))
                .collect(),
            Self::Start => {
                positions.retain(|pos| *pos == 0);
                positions
            }
            Self::End => {
                positions.retain(|pos| *pos == text.len());
                positions
            }
            Self::WordBoundary(positive) => {
                positions.retain(|&pos| {
                    let before = pos.checked_sub(1).is_some_and(|index| word(text[index]));
                    let after = text.get(pos).copied().is_some_and(word);
                    (before != after) == *positive
                });
                positions
            }
        }
    }
}

struct Parser<'a> {
    chars: Peekable<Chars<'a>>,
    captures: usize,
    named: bool,
}

impl Parser<'_> {
    fn take(&mut self, ch: char) -> bool {
        self.chars.next_if_eq(&ch).is_some()
    }

    fn expression(&mut self, depth: usize) -> Parsed<Expr> {
        if depth > 64 {
            return Err(Unsupported("group nesting exceeds 64 levels"));
        }
        let mut branches = Vec::new();
        loop {
            let mut terms = Vec::new();
            while !matches!(self.chars.peek(), None | Some('|' | ')')) {
                terms.push(self.term(depth)?);
            }
            branches.push(Expr::Sequence(terms));
            if !self.take('|') {
                break;
            }
        }
        Ok(if branches.len() == 1 {
            branches.pop().unwrap()
        } else {
            Expr::Alternatives(branches)
        })
    }

    fn term(&mut self, depth: usize) -> Parsed<Expr> {
        let atom = match self.chars.next().unwrap() {
            '^' => Expr::Start,
            '$' => Expr::End,
            '.' => Expr::Character(Class::Dot),
            '[' => Expr::Character(self.class()?),
            '(' => {
                if self.take('?') && !self.take(':') {
                    return Err(match self.chars.peek() {
                        Some('=' | '!' | '<' | 'i' | 'm' | 's' | '-') => {
                            Unsupported("unsupported group extension")
                        }
                        _ => Invalid,
                    });
                }
                let group = self.expression(depth + 1)?;
                if !self.take(')') {
                    return Err(Invalid);
                }
                group
            }
            '\\' => match self.chars.peek() {
                Some('b' | 'B') => Expr::WordBoundary(self.chars.next() == Some('b')),
                _ => Expr::Character(self.escape(false)?),
            },
            '*' | '+' | '?' | '{' | '}' | ']' => return Err(Invalid),
            ch => Expr::Character(Class::literal(ch)),
        };
        let (minimum, maximum) = match self.chars.peek().copied() {
            Some('*' | '+' | '?') => match self.chars.next().unwrap() {
                '*' => (0, None),
                '+' => (1, None),
                _ => (0, Some(1)),
            },
            Some('{') => {
                self.chars.next();
                let minimum = self.count()?;
                let maximum = if self.take(',') {
                    if self.chars.peek() == Some(&'}') {
                        None
                    } else {
                        Some(self.count()?)
                    }
                } else {
                    Some(minimum)
                };
                if !self.take('}') || maximum.is_some_and(|max| max < minimum) {
                    return Err(Invalid);
                }
                if minimum > MAX_REPEAT || maximum.is_some_and(|max| max > MAX_REPEAT) {
                    return Err(Unsupported("repetition count exceeds 65,535"));
                }
                (minimum, maximum)
            }
            _ => return Ok(atom),
        };
        if matches!(atom, Expr::Start | Expr::End | Expr::WordBoundary(_)) {
            return Err(Invalid);
        }
        self.take('?'); // Eager and lazy matches have the same acceptance result.
        Ok(Expr::Repeat(Box::new(atom), minimum, maximum))
    }

    fn count(&mut self) -> Parsed<usize> {
        let mut value = self
            .chars
            .next_if(|ch| ch.is_ascii_digit())
            .ok_or(Invalid)?
            .to_digit(10)
            .unwrap() as usize;
        while let Some(digit) = self.chars.next_if(|ch| ch.is_ascii_digit()) {
            value = value
                .checked_mul(10)
                .and_then(|v| v.checked_add(digit.to_digit(10).unwrap() as usize))
                .ok_or(Unsupported("repetition count exceeds machine range"))?;
        }
        Ok(value)
    }

    fn class(&mut self) -> Parsed<Class> {
        let negative = self.take('^');
        let mut items = Vec::new();
        while !self.take(']') {
            let lo = self.class_char()?;
            if self.take('-') {
                if self.chars.peek() == Some(&']') {
                    items.extend([lo, Class::literal('-')]);
                    continue;
                }
                let hi = self.class_char()?;
                let (Class::Range(lo, _), Class::Range(hi, _)) = (lo, hi) else {
                    return Err(Invalid);
                };
                if lo > hi {
                    return Err(Invalid);
                }
                items.push(Class::Range(lo, hi));
            } else {
                items.push(lo);
            }
        }
        let union = Class::Union(items);
        Ok(if negative {
            Class::Not(Box::new(union))
        } else {
            union
        })
    }

    fn class_char(&mut self) -> Parsed<Class> {
        match self.chars.next() {
            Some('\\') => self.escape(true),
            Some(ch) => Ok(Class::literal(ch)),
            None => Err(Invalid),
        }
    }

    fn escape(&mut self, in_class: bool) -> Parsed<Class> {
        let Some(ch) = self.chars.next() else {
            return Err(Invalid);
        };
        let group = match ch.to_ascii_lowercase() {
            'd' => Some(Class::Digit),
            'w' => Some(Class::Word),
            's' => Some(Class::Space),
            _ => None,
        };
        if let Some(group) = group {
            return Ok(if ch.is_ascii_uppercase() {
                Class::Not(Box::new(group))
            } else {
                group
            });
        }
        let literal = match ch {
            't' => '\t',
            'n' => '\n',
            'r' => '\r',
            'f' => '\u{000c}',
            'v' => '\u{000b}',
            'b' if in_class => '\u{0008}',
            '0' if !self.chars.peek().is_some_and(char::is_ascii_digit) => '\0',
            'c' => {
                let letter = self
                    .chars
                    .next_if(char::is_ascii_alphabetic)
                    .ok_or(Invalid)?;
                char::from((letter as u8) & 31)
            }
            'x' | 'u' => self.hex_escape(ch)?,
            '1'..='9' if !in_class => {
                let mut reference = ch.to_digit(10).unwrap() as usize;
                while let Some(digit) = self.chars.next_if(char::is_ascii_digit) {
                    reference = reference
                        .saturating_mul(10)
                        .saturating_add(digit.to_digit(10).unwrap() as usize);
                }
                return Err(if reference <= self.captures {
                    Unsupported("backreferences are unsupported")
                } else {
                    Invalid
                });
            }
            'k' if !in_class && self.named && self.take('<') => {
                return Err(Unsupported("named backreferences are unsupported"));
            }
            'p' | 'P' if self.take('{') => {
                let mut parts = 0;
                let mut start = true;
                for ch in self.chars.by_ref() {
                    if ch == '}' && !start {
                        return Err(Unsupported("Unicode property escapes are unsupported"));
                    }
                    match ch {
                        'a'..='z' | 'A'..='Z' | '_' => start = false,
                        '0'..='9' if !start => {}
                        '=' if !start && parts == 0 => {
                            parts += 1;
                            start = true;
                        }
                        _ => return Err(Invalid),
                    }
                }
                return Err(Invalid);
            }
            '^' | '$' | '\\' | '.' | '*' | '+' | '?' | '(' | ')' | '[' | ']' | '{' | '}' | '|'
            | '/' => ch,
            '-' if in_class => ch,
            _ => return Err(Invalid),
        };
        Ok(Class::literal(literal))
    }

    fn hex_escape(&mut self, kind: char) -> Parsed<char> {
        let mut point = 0;
        if kind == 'u' && self.take('{') {
            let first = self
                .chars
                .next()
                .and_then(|ch| ch.to_digit(16))
                .ok_or(Invalid)?;
            point = first;
            while !self.take('}') {
                let digit = self
                    .chars
                    .next()
                    .and_then(|ch| ch.to_digit(16))
                    .ok_or(Invalid)?;
                point = point
                    .checked_mul(16)
                    .and_then(|value| value.checked_add(digit))
                    .ok_or(Invalid)?;
            }
        } else {
            for _ in 0..if kind == 'x' { 2 } else { 4 } {
                let digit = self
                    .chars
                    .next()
                    .and_then(|ch| ch.to_digit(16))
                    .ok_or(Invalid)?;
                point = point * 16 + digit;
            }
        }
        if point > 0x10ffff {
            return Err(Invalid);
        }
        char::from_u32(point).ok_or(Unsupported("surrogate code units are unsupported"))
    }
}

// A decimal escape is a backreference in Unicode mode only if that group
// exists. Count all groups first because forward references are legal.
fn capture_count(pattern: &str) -> (usize, bool) {
    let mut chars = pattern.chars().peekable();
    let mut in_class = false;
    let mut captures = 0;
    let mut named = false;
    while let Some(ch) = chars.next() {
        match ch {
            '\\' => {
                chars.next();
            }
            '[' if !in_class => in_class = true,
            ']' if in_class => in_class = false,
            '(' if !in_class => {
                if chars.next_if_eq(&'?').is_none() {
                    captures += 1;
                } else if chars.next_if_eq(&'<').is_some()
                    && !matches!(chars.peek(), Some('=' | '!'))
                {
                    captures += 1;
                    named = true;
                }
            }
            _ => {}
        }
    }
    (captures, named)
}

fn compile(pattern: &str) -> Parsed<Expr> {
    if pattern.chars().count() > 4096 {
        return Err(Unsupported("pattern exceeds 4096 characters"));
    }
    let (captures, named) = capture_count(pattern);
    let mut parser = Parser {
        chars: pattern.chars().peekable(),
        captures,
        named,
    };
    let expression = parser.expression(0)?;
    if parser.chars.next().is_some() {
        return Err(Invalid);
    }
    Ok(expression)
}

pub(super) fn matches(pattern: &str, value: &str) -> bool {
    let Ok(regex) = compile(pattern) else {
        return false;
    };
    let text: Vec<_> = value.chars().collect();
    !regex.advance(&text, (0..=text.len()).collect()).is_empty()
}

/// Reject unsupported schema key patterns before either codec can infer a
/// different data type. Follow both structural children and explicit targets.
pub(crate) fn validate(context: &Context<'_>) -> Result<(), Error> {
    let mut pending = context.roots.clone();
    let mut visited = HashSet::new();
    while let Some(scope) = pending.pop() {
        if !visited.insert(std::ptr::from_ref(scope.node)) {
            continue;
        }
        let Value::Object(schema) = scope.node else {
            continue;
        };
        if let Some(Value::Object(patterns)) = schema.get("patternProperties") {
            for (pattern, target) in patterns.iter() {
                let detail = match compile(pattern) {
                    Ok(_) => continue,
                    Err(Invalid) => format!("invalid patternProperties expression {pattern:?}"),
                    Err(Unsupported(detail)) => {
                        format!("unsupported patternProperties expression {pattern:?}: {detail}")
                    }
                };
                return Err(Error {
                    kind: ErrorKind::Schema,
                    line: 0,
                    column: None,
                    schema_pointer: location(scope.document, target),
                    detail,
                });
            }
        }
        for keyword in ["$ref", "$dynamicRef"] {
            if let Some(Value::String(reference)) = schema.get(keyword) {
                pending.extend(context.resolve(&scope, reference, keyword == "$dynamicRef"));
            }
        }
        pending.extend(
            strict::children(schema)
                .into_iter()
                .map(|child| scope.child(child)),
        );
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{DecodeOptions, EncodeOptions, Schema, SchemaOptions, decode, encode};

    #[test]
    fn matches_common_ecmascript_patterns() {
        for (pattern, value, expected) in [
            ("^flag_(one|two)$", "flag_one", true),
            ("^flag_(one|two)$", "flag_three", false),
            ("^a|b$", "xb", true),
            ("^a|b$", "xc", false),
            (r"^([a-z]+-)?\d{2,4}$", "tag-123", true),
            (r"^([a-z]+-)?\d{2,4}$", "tag-12345", false),
            (r"\bfoo\b", "a foo!", true),
            (r"\bfoo\b", "foobar", false),
            (r"^(?:a|b)*?c$", "ababc", true),
            (r"^a{2,}[^a-c]\s\w$", "aaz x", true),
            (r"^\x61\u00df$", "aß", true),
            (r"^x.$", "x\u{2028}", false),
            (r"^(?:){65535}$", "", true),
            ("a*", "", true),
        ] {
            assert_eq!(
                matches(pattern, value),
                expected,
                "{pattern:?} on {value:?}"
            );
        }
    }

    #[test]
    fn distinguishes_invalid_unicode_mode_syntax_from_unsupported_features() {
        for pattern in [
            r"^tag\!$",
            r"\-",
            r"[\!]",
            r"[\B]",
            r"\å",
            r"\y",
            r"\x",
            r"\xzz",
            r"\u",
            r"\u{110000}",
            r"\1",
            r"\k",
            r"[\1]",
            r"[\d-a]",
            "}",
            "]",
            "{",
            "a{b}",
            "a{}",
            "a{2,1}",
            "a**",
            "^?",
        ] {
            assert!(matches!(compile(pattern), Err(Invalid)), "{pattern:?}");
        }
        for (pattern, value) in [
            (r"[\-]", "-"),
            (r"[\b]", "\x08"),
            (r"\]", "]"),
            (r"\/", "/"),
            (r"[\/]", "/"),
            (r"\u{61}", "a"),
            (r"\cA", "\x01"),
            (r"[\cA]", "\x01"),
            ("[[]", "["),
        ] {
            assert!(matches(pattern, value), "{pattern:?}");
        }
        for pattern in [
            r"(a)\1",
            r"\p{Letter}",
            "a{65536,}",
            "a{999999999999999999999999}",
            "(?=x)",
        ] {
            assert!(
                matches!(compile(pattern), Err(Unsupported(_))),
                "{pattern:?}"
            );
        }
    }

    #[test]
    fn malformed_identity_escape_fails_with_a_schema_pointer() {
        let schema = Schema::from_value(
            Value::parse_json(
                r#"{"type":"object","patternProperties":{"^tag\\!$":{"type":"string"}}}"#,
            )
            .unwrap(),
            &SchemaOptions::default(),
        )
        .unwrap();
        let value = Value::parse_json(r#"{"tag!":true}"#).unwrap();
        for error in [
            decode("tag! true", &schema, &DecodeOptions::default()).unwrap_err(),
            encode(&value, &schema, &EncodeOptions::default()).unwrap_err(),
        ] {
            assert_eq!(error.kind, ErrorKind::Schema);
            assert_eq!(
                error.schema_pointer.as_deref(),
                Some(r"/patternProperties/^tag\!$")
            );
            assert!(
                error
                    .detail
                    .contains("invalid patternProperties expression")
            );
        }
    }

    #[test]
    fn schema_pattern_sets_the_type_through_both_codecs() {
        let schema = Schema::from_value(
            Value::parse_json(
                r#"{"type":"object","patternProperties":{"^flag_(one|two)$":{"type":"string"}}}"#,
            )
            .unwrap(),
            &SchemaOptions::default(),
        )
        .unwrap();
        let data = Value::parse_json(r#"{"flag_one":"true","flag_two":"false","flag_three":true}"#)
            .unwrap();
        let text = "flag_one true\nflag_two false\nflag_three true\n";
        assert_eq!(
            decode(text, &schema, &DecodeOptions::default()).unwrap(),
            data
        );
        assert_eq!(
            encode(&data, &schema, &EncodeOptions::default()).unwrap(),
            text
        );
    }

    #[test]
    fn unsupported_patterns_report_position_but_literal_data_does_not() {
        let root = Value::parse_json(r##"{"type":"object","properties":{"a":{"$ref":"#/target"}},"target":{"patternProperties":{"(?<=prefix/)x":{"type":"string"}}}}"##).unwrap();
        let schema = Schema::from_value(root, &SchemaOptions::default()).unwrap();
        let error = decode("a {}", &schema, &DecodeOptions::default()).unwrap_err();
        assert_eq!(error.kind, ErrorKind::Schema);
        assert_eq!(
            error.schema_pointer.as_deref(),
            Some("/target/patternProperties/(?<=prefix~1)x")
        );
        let error = encode(
            &Value::parse_json("{}").unwrap(),
            &schema,
            &EncodeOptions::default(),
        )
        .unwrap_err();
        assert_eq!(error.kind, ErrorKind::Schema);
        let schema = Schema::from_value(
            Value::parse_json(r#"{"type":"object","examples":[{"patternProperties":{"(?=x)":{"type":"string"}}}]}"#).unwrap(),
            &SchemaOptions::default(),
        ).unwrap();
        assert!(decode("a true", &schema, &DecodeOptions::default()).is_ok());
    }
}
