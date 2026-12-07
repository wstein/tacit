use crate::parser::line::{Separator, cells};
use crate::render::*;
use crate::schema::{Context as SchemaContext, Effective, profiles, types::Types};
use crate::{EncodeOptions, Error, ErrorKind, KeyColon, ListSeparator, Value};
use std::rc::Rc;

pub(crate) fn write(
    value: &Value,
    schema: &Value,
    registry: &[Value],
    draft: Option<&str>,
    options: &EncodeOptions,
) -> Result<String, Error> {
    let context = Rc::new(SchemaContext::new(schema, registry, draft));
    profiles::prepare(&context)?;
    crate::schema::pattern::validate(&context)?;
    let root = context.root.clone();
    let schema = Effective::from_scope(context, root);
    validate(value, &schema)?;
    let writer = Writer { options };
    let mut body =
        if matches!(value, Value::Object(_) | Value::Array(_)) && implicit_empty(value, &schema) {
            Vec::new()
        } else {
            writer.block(value, &schema, 0)
        };
    if let Value::String(text) = value {
        if header(text) || Value::parse_json(text).is_ok() {
            body = vec![quote(text)];
        } else if text_block(text, &schema) {
            body = text.split('\n').map(str::to_owned).collect();
        }
    } else if nonempty(value)
        && writer.table(value, &schema, 0).is_none()
        && !writer.prefer_markers(&schema)
        && writer.flat(value, &schema).is_none()
        && match body.as_slice() {
            [line] => Value::parse_json(line).is_ok() || alias(line, &schema) || opens(line),
            _ => matches!(
                Value::parse_json(&body.join("\n")),
                Ok(Value::Object(_) | Value::Array(_))
            ),
        }
    {
        body = vec![writer.bracket(value, &schema, true)];
    }

    if let (Value::Array(items), Some(first_line)) = (value, body.first_mut()) {
        if let Some(Value::String(first_item)) = items.first() {
            if opens(first_item) && first_line == first_item {
                *first_line = quote(first_item);
            }
        }
    }

    if let Some(reference) = &options.schema_ref {
        if !schema.has_named_property("$schema") {
            let name = if options.key_colon == KeyColon::Prefer {
                "$schema:"
            } else {
                "$schema"
            };
            let reference = if key(reference) != *reference {
                quote(reference)
            } else {
                reference.clone()
            };
            body.insert(0, format!("{name} {reference}"));
        }
    }
    let mut result = body.join("\n");
    result.push('\n');
    Ok(result)
}

fn validate(value: &Value, schema: &Effective<'_>) -> Result<(), Error> {
    schema.positions()?;
    if !matches!(value, Value::String(_)) && !schema.types().allows(Types::for_value(value)) {
        return Err(Error {
            kind: ErrorKind::Type,
            line: 1,
            column: None,
            schema_pointer: None,
            detail: "value does not match the effective schema type".into(),
        });
    }
    match value {
        Value::Array(items) => {
            let item = schema.item();
            for value in items {
                validate(value, &item)?;
            }
        }
        Value::Object(object) => {
            for (key, value) in object.iter() {
                validate(value, &schema.property(key))?;
            }
        }
        _ => {}
    }
    Ok(())
}

fn line(indent: usize, text: &str) -> String {
    format!("{}{text}", " ".repeat(indent))
}

fn nonempty(value: &Value) -> bool {
    match value {
        Value::Array(items) => !items.is_empty(),
        Value::Object(object) => object.iter().len() != 0,
        _ => false,
    }
}

fn implicit_empty(value: &Value, schema: &Effective<'_>) -> bool {
    let types = schema.types();
    if types.allows(Types::OBJECT) {
        matches!(value, Value::Object(object) if object.iter().len() == 0)
    } else if types.allows(Types::ARRAY) {
        matches!(value, Value::Array(items) if items.is_empty())
    } else {
        types.allows(Types::STRING) && matches!(value, Value::String(text) if text.is_empty())
    }
}

fn compact_schema(schema: &Effective<'_>) -> bool {
    let types = schema.types();
    types.allows(Types::OBJECT) && !types.allows(Types::STRING)
}

struct Writer<'a> {
    options: &'a EncodeOptions,
}

impl Writer<'_> {
    fn token(&self, value: &Value, schema: &Effective<'_>, context: Context) -> String {
        token(value, schema, self.options, context)
    }

    fn prefer_markers(&self, schema: &Effective<'_>) -> bool {
        self.options.markers && schema.item().types() == Types::OBJECT
    }

    fn block(&self, value: &Value, schema: &Effective<'_>, indent: usize) -> Vec<String> {
        if let Some(lines) = self.table(value, schema, indent) {
            return lines;
        }
        if let Value::Array(items) = value {
            if !items.is_empty() && self.prefer_markers(schema) {
                return self.marked(items, &schema.item(), indent);
            }
        }
        if let Some(text) = self.flat(value, schema) {
            return vec![line(indent, &text)];
        }
        match value {
            Value::Object(object) if nonempty(value) => object
                .iter()
                .flat_map(|(name, value)| {
                    let colon = self.options.key_colon == KeyColon::Prefer
                        || self.options.key_colon == KeyColon::Maps
                            && !schema.has_named_property(name);
                    let mut head = if literal(name, schema) || alias(name, schema) {
                        quote(name)
                    } else {
                        key(name)
                    };
                    if colon && name != "$schema" {
                        head.push(':');
                    }
                    self.member(&head, value, &schema.property(name), indent)
                })
                .collect(),
            Value::Array(items) if !items.is_empty() => self.array(items, schema, indent),
            Value::String(text) if container(schema) => vec![line(indent, &quote(text))],
            _ => vec![line(indent, &self.token(value, schema, Context::Line))],
        }
    }

    fn array(&self, items: &[Value], schema: &Effective<'_>, indent: usize) -> Vec<String> {
        let item = schema.item();
        if !schema.types().allows(Types::OBJECT) {
            if item.types() == Types::OBJECT
                && items
                    .iter()
                    .all(|value| matches!(value, Value::Object(_)) && nonempty(value))
            {
                let mut lines = Vec::new();
                for (index, row) in items.iter().enumerate() {
                    if index != 0 {
                        lines.push(String::new());
                    }
                    lines.extend(self.block(row, &item, indent));
                }
                return lines;
            }
            if item.types() == Types::ARRAY
                && !container(&item.item())
                && items.iter().all(|value| matches!(value, Value::Array(row) if !row.is_empty() && row.iter().all(scalar)))
            {
                let cell = item.item();
                return items.iter().map(|value| {
                    let Value::Array(row) = value else { unreachable!() };
                    line(indent, &self.row(row.iter().map(|value| (value, cell.clone()))))
                }).collect();
            }
            if item.types() != Types::OBJECT && items.iter().all(scalar) {
                return items
                    .iter()
                    .map(|value| line(indent, &self.token(value, &item, Context::Line)))
                    .collect();
            }
        }
        self.marked(items, &item, indent)
    }

    fn member(
        &self,
        name: &str,
        value: &Value,
        field: &Effective<'_>,
        indent: usize,
    ) -> Vec<String> {
        let head = line(indent, name);
        let child_indent = indent + 2;
        if let Some(rows) = self.table(value, field, child_indent) {
            return prepend(head, rows);
        }
        if let Value::Array(items) = value {
            if !items.is_empty() && self.prefer_markers(field) {
                return prepend(head, self.marked(items, &field.item(), child_indent));
            }
        }
        if let Some(value) = self
            .flat(value, field)
            .or_else(|| self.inline(value, field))
        {
            return vec![format!("{head} {value}")];
        }
        if let Value::String(text) = value {
            if text_block(text, field) {
                let lines = text
                    .split('\n')
                    .map(|text| {
                        if text.is_empty() {
                            String::new()
                        } else {
                            line(child_indent, text)
                        }
                    })
                    .collect();
                return prepend(head, lines);
            }
        }
        if nonempty(value) {
            prepend(head, self.block(value, field, child_indent))
        } else if implicit_empty(value, field) {
            vec![head]
        } else {
            vec![format!(
                "{head} {}",
                self.token(value, field, Context::Value)
            )]
        }
    }

    fn marked(&self, values: &[Value], item: &Effective<'_>, indent: usize) -> Vec<String> {
        let mut lines = Vec::new();
        for value in values {
            if matches!(value, Value::Object(_)) && nonempty(value) {
                let mut members = self.block(value, item, indent + 2);
                let first = members[0].trim_start_matches(' ');
                if compact_schema(item)
                    && !(members.len() == 1
                        && first.starts_with('"')
                        && Value::parse_json(first).is_ok())
                {
                    members[0] = line(indent, &format!("- {first}"));
                } else {
                    lines.push(line(indent, "-"));
                }
                lines.extend(members);
            } else if let Some(text) = self.flat(value, item) {
                lines.push(line(indent, &format!("- {text}")));
            } else if nonempty(value) {
                lines.push(line(indent, "-"));
                lines.extend(self.block(value, item, indent + 2));
            } else if matches!(value, Value::Object(_)) {
                lines.push(line(indent, "- {}"));
            } else if implicit_empty(value, item) {
                lines.push(line(indent, "-"));
            } else {
                lines.push(line(
                    indent,
                    &format!("- {}", self.token(value, item, Context::Marker)),
                ));
            }
        }
        lines
    }

    fn bracket(&self, value: &Value, schema: &Effective<'_>, root: bool) -> String {
        match value {
            Value::Array(items) => {
                let item = schema.item();
                let parts: Vec<_> = items
                    .iter()
                    .map(|value| self.bracket(value, &item, root))
                    .collect();
                format!("[{}]", parts.join(" "))
            }
            Value::Object(object) => {
                let parts: Vec<_> = object
                    .iter()
                    .map(|(key, value)| {
                        format!(
                            "{}: {}",
                            bracket_key(key),
                            self.bracket(value, &schema.property(key), root)
                        )
                    })
                    .collect();
                format!("{{{}}}", parts.join(", "))
            }
            Value::String(text)
                if root && (Value::parse_json(text).is_ok() || leading_zero(text)) =>
            {
                quote(text)
            }
            _ => self.token(value, schema, Context::Bracket),
        }
    }

    fn flat(&self, value: &Value, schema: &Effective<'_>) -> Option<String> {
        let typed_scalar = |value: &Value, field: &Effective<'_>| {
            scalar(value) && field.types().allows(Types::for_value(value))
        };
        if !self.options.flat_brackets {
            return None;
        }
        let eligible = match value {
            Value::Array(items) => {
                !items.is_empty()
                    && items
                        .iter()
                        .all(|value| typed_scalar(value, &schema.item()))
            }
            Value::Object(object) => {
                object.iter().len() != 0
                    && object.iter().all(|(name, value)| {
                        key(name) == name
                            && bracket_key(name) == name
                            && typed_scalar(value, &schema.property(name))
                    })
            }
            _ => false,
        };
        eligible.then(|| self.bracket(value, schema, false))
    }

    fn inline(&self, value: &Value, schema: &Effective<'_>) -> Option<String> {
        let types = schema.types();
        if let Value::Array(items) = value {
            let item = schema.item();
            if self.options.inline_lists == Some(true)
                && !items.is_empty()
                && types.allows(Types::ARRAY)
                && !types.allows(Types::OBJECT.union(Types::STRING))
                && !container(&item)
                && items.iter().all(scalar)
            {
                let words: Vec<_> = items
                    .iter()
                    .map(|value| self.token(value, &item, Context::Inline))
                    .collect();
                let bare = |text: &str, word: &str| text == word && !open_bracket(word);
                let auto = items.iter().zip(&words).any(|(value, word)| {
                    matches!(value, Value::String(text) if bare(text, word) && word.contains(' ') && comma_word(word))
                }) && !items.iter().any(|value| matches!(value, Value::String(text) if text.contains(", ")));
                let comma = items.len() > 1
                    && (self.options.list_separator == ListSeparator::Comma
                        || self.options.list_separator == ListSeparator::Auto && auto);
                let parts = items
                    .iter()
                    .zip(words)
                    .map(|(value, word)| {
                        if let Value::String(text) = value {
                            let safe = if comma {
                                comma_word(&word)
                            } else {
                                simple_word(&word) && !comma_edge(&word)
                            };
                            if text == &word && !(safe && bare(text, &word)) {
                                return quote(text);
                            }
                        }
                        word
                    })
                    .collect::<Vec<_>>();
                let text = parts.join(if comma { ", " } else { " " });
                if comma || ((parts.len() > 1 || !text.starts_with('"')) && !literal(&text, schema))
                {
                    return Some(text);
                }
            }
        }
        if let Value::Object(object) = value {
            if self.options.inline_maps == Some(true)
                && types.allows(Types::OBJECT)
                && object.iter().len() != 0
                && (compact_schema(schema) || object.iter().len() > 1)
                && object
                    .iter()
                    .all(|(name, value)| key(name) == name && simple_word(name) && scalar(value))
            {
                let explicit = !compact_schema(schema)
                    || (schema.positions().ok().flatten().is_some()
                        && object
                            .iter()
                            .next()
                            .is_some_and(|(key, _)| !schema.has_named_property(key)))
                    || (schema.shorthand() == Some("subschema")
                        && object
                            .iter()
                            .any(|(key, _)| !schema.has_named_property(key)));
                return Some(
                    object
                        .iter()
                        .map(|(name, value)| {
                            let mut word =
                                self.token(value, &schema.property(name), Context::Inline);
                            if let Value::String(text) = value {
                                if *text == word
                                    && (!simple_word(&word)
                                        || open_bracket(&word)
                                        || !explicit && word.contains('='))
                                {
                                    word = quote(text);
                                }
                            }
                            format!("{name}{}{word}", if explicit { "=" } else { " " })
                        })
                        .collect::<Vec<_>>()
                        .join(" "),
                );
            }
        }
        None
    }

    fn table(&self, value: &Value, schema: &Effective<'_>, indent: usize) -> Option<Vec<String>> {
        let Value::Array(rows) = value else {
            return None;
        };
        let item = schema.item();
        if !self.options.tables || schema.types() != Types::ARRAY || item.types() != Types::OBJECT {
            return None;
        }
        let Value::Object(first) = rows.first()? else {
            return None;
        };
        let keys: Vec<_> = first.iter().map(|(name, _)| name).collect();
        let header = keys.join("  ");
        if keys.len() < 2
            || keys.iter().any(|name| key(name) != *name)
            || cells(&header, Separator::Cell) != keys
        {
            return None;
        }
        let mut lines = vec![line(indent, &header)];
        for row in rows {
            let Value::Object(row) = row else { return None };
            if !row.iter().map(|(key, _)| key).eq(keys.iter().copied())
                || !row.iter().all(|(_, value)| scalar(value))
            {
                return None;
            }
            lines.push(line(
                indent,
                &self.row(row.iter().map(|(name, value)| (value, item.property(name)))),
            ));
        }
        Some(lines)
    }

    fn row<'a, 'schema>(
        &self,
        values: impl Iterator<Item = (&'a Value, Effective<'schema>)>,
    ) -> String {
        values
            .enumerate()
            .map(|(index, (value, schema))| {
                let token = self.token(value, &schema, Context::Cell);
                if let Value::String(text) = value {
                    if index == 0 && header(&(token.clone() + " ")) {
                        return quote(text);
                    }
                }
                token
            })
            .collect::<Vec<_>>()
            .join("  ")
    }
}

fn prepend(head: String, tail: Vec<String>) -> Vec<String> {
    let mut lines = Vec::with_capacity(tail.len() + 1);
    lines.push(head);
    lines.extend(tail);
    lines
}

fn comma_edge(word: &str) -> bool {
    word.starts_with(',') || word.ends_with(',')
}

fn comma_word(word: &str) -> bool {
    !edge(word)
        && !comma_edge(word)
        && !word.contains(", ")
        && !word.contains('"')
        && simple_word(&word.replace(' ', ""))
}

fn leading_zero(word: &str) -> bool {
    let unsigned = word.strip_prefix('-').unwrap_or(word).as_bytes();
    matches!(unsigned, [b'0', b'0'..=b'9', ..])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn render(value: &str, schema: &str, options: EncodeOptions) -> String {
        let value = Value::parse_json(value).unwrap();
        let schema = Value::parse_json(schema).unwrap();
        let text = write(&value, &schema, &[], None, &options).unwrap();
        assert_eq!(
            crate::reader::read(&text, &schema, &[], false).unwrap(),
            value
        );
        text
    }

    #[test]
    fn text_blocks_quote_line_edge_tabs_and_keep_interior_tabs() {
        for source in [r#""x\n\tb""#, r#""x\n  \tb""#, r#""x\t\nb""#] {
            let text = render(source, r#"{"type":"string"}"#, EncodeOptions::default());
            assert_eq!(text, format!("{source}\n"));
            let text = render(
                &format!(r#"{{"note":{source}}}"#),
                r#"{"type":"object","properties":{"note":{"type":"string"}}}"#,
                EncodeOptions::default(),
            );
            assert_eq!(text, format!("note {source}\n"));
        }
        let text = render(
            r#""x\nb\tc""#,
            r#"{"type":"string"}"#,
            EncodeOptions::default(),
        );
        assert_eq!(text, "x\nb\tc\n");
    }

    #[test]
    fn tables_take_precedence_over_markers_and_use_two_spaces() {
        let text = render(
            r#"[{"name":"Berlin, Germany","score":1}]"#,
            r#"{"type":"array","items":{"type":"object"}}"#,
            EncodeOptions {
                tables: true,
                markers: true,
                ..EncodeOptions::default()
            },
        );
        assert_eq!(text, "name  score\nBerlin, Germany  1\n");
    }

    #[test]
    fn inline_list_chooses_commas_to_keep_multiword_values_bare() {
        let text = render(
            r#"{"tags":["admin","on call"]}"#,
            r#"{"type":"object","properties":{"tags":{"type":"array","items":{"type":"string"}}}}"#,
            EncodeOptions {
                inline_lists: Some(true),
                ..EncodeOptions::default()
            },
        );
        assert_eq!(text, "tags admin, on call\n");
    }
}
