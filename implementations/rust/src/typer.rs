//! Scalar interpretation after the syntax layer selects a token.

use crate::schema::types::Types;
use crate::{Error, ErrorKind, Value};

pub(crate) fn bare(token: &str, types: Types, line: u32) -> Result<Value, Error> {
    match token {
        "null" if types.allows(Types::NULL) => return Ok(Value::Null),
        "true" if types.allows(Types::BOOLEAN) => return Ok(Value::Bool(true)),
        "false" if types.allows(Types::BOOLEAN) => return Ok(Value::Bool(false)),
        "yes" | "on" if types.allows(Types::BOOLEAN) && !types.allows(Types::STRING) => {
            return Ok(Value::Bool(true));
        }
        "no" | "off" if types.allows(Types::BOOLEAN) && !types.allows(Types::STRING) => {
            return Ok(Value::Bool(false));
        }
        _ => {}
    }
    if types.allows(Types::NUMBER) && matches!(token.as_bytes().first(), Some(b'-' | b'0'..=b'9')) {
        let parsed = Value::parse_json(token).ok().filter(|value| {
            matches!(value, Value::Number(_)) && types.allows(Types::for_value(value))
        });
        if let Some(value) = parsed {
            return Ok(value);
        }
    }
    if types.allows(Types::STRING) {
        return Ok(Value::String(token.into()));
    }
    Err(Error {
        kind: ErrorKind::Type,
        line,
        column: None,
        schema_pointer: None,
        detail: format!("{token:?} does not match schema type"),
    })
}

/// Interpret a parsed bracket tree using the effective shape at each node.
pub(crate) fn bracketed(
    tree: crate::parser::bracketed::Tree<'_>,
    schema: &crate::schema::Effective<'_>,
    line: u32,
) -> Result<Value, Error> {
    use crate::{Object, parser::bracketed::Tree};
    let types = schema.types();
    let positions = schema.positions()?;
    let value = match tree {
        Tree::Bare(text) => return bare(&text, types, line),
        Tree::Quoted(text) => Value::String(text),
        Tree::List(values) => {
            let item = schema.item();
            Value::Array(
                values
                    .into_iter()
                    .map(|tree| bracketed(tree, &item, line))
                    .collect::<Result<_, _>>()?,
            )
        }
        Tree::Map(entries) => {
            let mut object = Object::default();
            for (key, tree) in entries {
                let value = bracketed(tree, &schema.property(&key), line)?;
                object
                    .insert_unique(key, value)
                    .map_err(|(key, _)| syntax(line, format!("duplicate property {key:?}")))?;
            }
            Value::Object(object)
        }
        Tree::Arguments(entries) => {
            let positions = positions.unwrap_or_default();
            let mut next = 0;
            let mut object = Object::default();
            for (key, tree) in entries {
                let key = match key {
                    Some(key) => key,
                    None if positions.is_empty() => {
                        return Err(syntax(
                            line,
                            "positional arguments require x-tacit-positional".into(),
                        ));
                    }
                    None => {
                        let name = positions
                            .get(next)
                            .ok_or_else(|| syntax(line, "too many positional arguments".into()))?;
                        next += 1;
                        (*name).to_owned()
                    }
                };
                let value = bracketed(tree, &schema.property(&key), line)?;
                object
                    .insert_unique(key, value)
                    .map_err(|(key, _)| syntax(line, format!("duplicate property {key:?}")))?;
            }
            Value::Object(object)
        }
    };
    if types.allows(Types::for_value(&value)) {
        Ok(value)
    } else {
        Err(Error {
            kind: ErrorKind::Type,
            line,
            column: None,
            schema_pointer: None,
            detail: format!("{} does not match schema type", value.to_json()),
        })
    }
}

fn syntax(line: u32, detail: String) -> Error {
    Error {
        kind: ErrorKind::Syntax,
        line,
        column: None,
        schema_pointer: None,
        detail,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::schema::{Scope, effective_types};

    #[test]
    fn interprets_exact_numbers_and_aliases() {
        for (schema, token, expected) in [
            (r#"{"type":"string"}"#, "null", r#""null""#),
            (r#"{"type":"boolean"}"#, "yes", "true"),
            (r#"{"type":["boolean","string"]}"#, "yes", r#""yes""#),
            (r#"{"type":"integer"}"#, "1.00e2", "1.00e2"),
            (r#"{"type":["integer","string"]}"#, "1.5", r#""1.5""#),
            (r#"{"type":["integer","string"]}"#, "01234", r#""01234""#),
        ] {
            let schema = Value::parse_json(schema).unwrap();
            let types = effective_types(Scope::root(&schema), &[]);
            assert_eq!(bare(token, types, 1).unwrap().to_json(), expected);
        }
        assert_eq!(bare("1.5", Types::INTEGER, 3).unwrap_err().line, 3);
    }

    #[test]
    fn resolves_and_composes_local_and_registry_types() {
        let registry =
            [
                Value::parse_json(r#"{"$id":"urn:number","$defs":{"n":{"type":"number"}}}"#)
                    .unwrap(),
            ];
        let root = Value::parse_json(
            r##"{
          "$defs":{"whole":{"type":"integer"}},
          "allOf":[{"$ref":"urn:number#/$defs/n"},{"$ref":"#/$defs/whole"}],
          "anyOf":[{"type":"number"},{"type":"string"}]
        }"##,
        )
        .unwrap();
        let types = effective_types(Scope::root(&root), &registry);
        assert!(types.allows(Types::INTEGER));
        assert!(bare("1.5", types, 1).is_err());
        assert_eq!(bare("1e2", types, 1).unwrap().to_json(), "1e2");
    }

    #[test]
    fn types_a_bracket_tree_with_referenced_properties_and_items() {
        let root = Value::parse_json(
            r##"{
          "$defs":{"whole":{"type":"integer"}},
          "type":"object",
          "properties":{
            "x":{"type":"array","items":{"$ref":"#/$defs/whole"}},
            "note":{"type":"string"},
            "tag":{"type":"boolean"}
          }
        }"##,
        )
        .unwrap();
        let schema = crate::schema::Effective::root(&root, &[]);
        let tree =
            crate::parser::bracketed::parse(r#"{x: [1 2.0], note: null, tag: yes}"#).unwrap();
        let value = bracketed(tree, &schema, 1).unwrap();
        assert_eq!(value.to_json(), r#"{"x":[1,2.0],"note":"null","tag":true}"#);
        let invalid = crate::parser::bracketed::parse(r#"{x: [1.5]}"#).unwrap();
        assert_eq!(
            bracketed(invalid, &schema, 1).unwrap_err().kind,
            ErrorKind::Type
        );
    }

    #[test]
    fn binds_positionals_before_named_properties() {
        let root = Value::parse_json(
            r#"{
            "type":"object",
            "x-tacit-positional":["zip","city"],
            "properties":{"zip":{"type":"string"},"city":{"type":"string"}}
        }"#,
        )
        .unwrap();
        let schema = crate::schema::Effective::root(&root, &[]);
        let valid = crate::parser::bracketed::parse("(10115 Berlin active=true)").unwrap();
        assert_eq!(
            bracketed(valid, &schema, 1).unwrap().to_json(),
            r#"{"zip":"10115","city":"Berlin","active":true}"#
        );
        let duplicate = crate::parser::bracketed::parse("(10115 zip=99999)").unwrap();
        assert_eq!(
            bracketed(duplicate, &schema, 1).unwrap_err().kind,
            ErrorKind::Syntax
        );
    }
}
