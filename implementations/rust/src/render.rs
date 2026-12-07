use crate::generated::syntax::{bom, bracket_delimiter, control, white_space};
use crate::schema::{Effective, types::Types};
use crate::{BooleanStyle, EncodeOptions, Value};

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Context {
    Line,
    Value,
    Marker,
    Cell,
    Inline,
    Bracket,
}

pub(crate) fn quote(text: &str) -> String {
    let mut out = String::new();
    crate::json::write_string(&mut out, text);
    out.replace('\u{7f}', "\\u007f")
}

pub(crate) fn edge(text: &str) -> bool {
    let space = |c| white_space(c) || bom(c);
    text.starts_with(space) || text.ends_with(space)
}

pub(crate) fn opens(text: &str) -> bool {
    text.starts_with(['[', '{', '('])
}

pub(crate) fn header(text: &str) -> bool {
    text.starts_with("$schema ") || text.starts_with("$schema: ")
}

pub(crate) fn container(schema: &Effective<'_>) -> bool {
    schema.types().allows(Types::ARRAY.union(Types::OBJECT))
}

pub(crate) fn scalar(value: &Value) -> bool {
    !matches!(value, Value::Array(_) | Value::Object(_))
}

pub(crate) fn literal(text: &str, schema: &Effective<'_>) -> bool {
    let types = schema.types();
    matches!(Value::parse_json(text), Ok(Value::Number(_))) && types.allows(Types::NUMBER)
        || matches!(text, "true" | "false") && types.allows(Types::BOOLEAN)
        || text == "null" && types.allows(Types::NULL)
}

pub(crate) fn alias(text: &str, schema: &Effective<'_>) -> bool {
    let types = schema.types();
    matches!(text, "yes" | "no" | "on" | "off")
        && types.allows(Types::BOOLEAN)
        && !types.allows(Types::STRING)
}

fn bracket_boundary(text: &str) -> impl Iterator<Item = &str> {
    text.char_indices().filter_map(|(index, ch)| {
        (matches!(ch, '[' | '{' | '(')
            && (index == 0 || matches!(text.as_bytes()[index - 1], b' ' | b'=')))
        .then_some(&text[index..])
    })
}

pub(crate) fn open_bracket(text: &str) -> bool {
    bracket_boundary(text).any(|suffix| {
        let tokens = crate::parser::line::cells(suffix, crate::parser::line::Separator::Word);
        tokens
            .first()
            .is_none_or(|token| !token.ends_with([']', '}', ')']))
    })
}

fn packed_assignment(text: &str) -> bool {
    use crate::parser::line::{Separator, assignment, cells};
    let mut words = cells(text, Separator::Word).into_iter();
    words.next().is_some_and(|word| assignment(word).is_some())
        && words.next().is_some_and(|word| assignment(word).is_some())
        && words.all(|word| assignment(word).is_some())
}

pub(crate) fn token(
    value: &Value,
    schema: &Effective<'_>,
    options: &EncodeOptions,
    context: Context,
) -> String {
    if let Value::Bool(value) = value {
        if context != Context::Bracket && !schema.types().allows(Types::STRING) {
            match (options.boolean_style, value) {
                (BooleanStyle::YesNo, true) => return "yes".into(),
                (BooleanStyle::YesNo, false) => return "no".into(),
                (BooleanStyle::OnOff, true) => return "on".into(),
                (BooleanStyle::OnOff, false) => return "off".into(),
                _ => {}
            }
        }
    }
    let Value::String(text) = value else {
        return value.to_json();
    };
    let quote_value = text.is_empty()
        || text == "-"
        || text.starts_with("- ")
        || edge(text)
        || text.starts_with(['"', '=', '#'])
        || text.contains(" #")
        || (container(schema) && opens(text))
        || (context == Context::Value && open_bracket(text))
        || text.chars().any(control)
        || !schema.types().allows(Types::STRING)
        || literal(text, schema)
        || (context == Context::Line && header(text))
        || (schema.types().allows(Types::OBJECT) && packed_assignment(text))
        || (context == Context::Cell
            && (text.contains("  ") || bracket_boundary(text).next().is_some()))
        || (context == Context::Bracket
            && text.chars().any(|c| {
                white_space(c)
                    || bom(c)
                    || bracket_delimiter(c)
                    || matches!(c, '=' | ',' | ':' | '"')
            }));
    if quote_value {
        quote(text)
    } else {
        text.clone()
    }
}

pub(crate) fn simple_word(text: &str) -> bool {
    !(text.is_empty()
        || opens(text)
        || text.starts_with('"')
        || text.contains(' ')
        || text.chars().any(control))
}

pub(crate) fn key(text: &str) -> String {
    if matches!(text, "" | "-" | "$schema")
        || text.starts_with(['#', '"', '[', '{', '('])
        || (text != ":" && text.ends_with(':'))
        || text
            .chars()
            .any(|c| white_space(c) || bom(c) || control(c) || c == '=')
    {
        quote(text)
    } else {
        text.into()
    }
}

pub(crate) fn bracket_key(text: &str) -> String {
    if text
        .chars()
        .any(|c| bracket_delimiter(c) || matches!(c, ',' | ':' | '"'))
    {
        quote(text)
    } else {
        key(text)
    }
}

pub(crate) fn text_block(text: &str, schema: &Effective<'_>) -> bool {
    schema.types() == Types::STRING
        && text.contains('\n')
        && !edge(text)
        && !text.starts_with('#')
        && !text.rsplit('\n').next().unwrap_or("").starts_with('#')
        && text.split('\n').all(|line| {
            !line.ends_with([' ', '\t']) && !line.trim_start_matches(' ').starts_with('\t')
        })
        && !text
            .chars()
            .any(|c| control(c) && !matches!(c, '\t' | '\n'))
}
