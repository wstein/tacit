use crate::generated::syntax::{SCHEMA_ANNOTATIONS, SCHEMA_FORMS};
use crate::{Error, ErrorKind, Object, Value};

use super::{Scope, location};

/// Enumerate schemas and never descend through literal data keywords.
pub(super) fn children(object: &Object) -> Vec<&Value> {
    let mut schemas = Vec::new();
    for keyword in [
        "$defs",
        "definitions",
        "properties",
        "patternProperties",
        "dependentSchemas",
        "dependencies",
    ] {
        if let Some(Value::Object(entries)) = object.get(keyword) {
            schemas.extend(
                entries
                    .iter()
                    .map(|(_, value)| value)
                    .filter(|value| matches!(value, Value::Object(_) | Value::Bool(_))),
            );
        }
    }
    for keyword in [
        "additionalItems",
        "additionalProperties",
        "unevaluatedItems",
        "unevaluatedProperties",
        "contains",
        "if",
        "then",
        "else",
        "not",
        "propertyNames",
        "contentSchema",
    ] {
        if let Some(schema @ (Value::Object(_) | Value::Bool(_))) = object.get(keyword) {
            schemas.push(schema);
        }
    }
    for keyword in [
        "allOf",
        "anyOf",
        "oneOf",
        "prefixItems",
        "items",
        "type",
        "disallow",
        "extends",
    ] {
        match object.get(keyword) {
            Some(Value::Array(entries)) => schemas.extend(
                entries
                    .iter()
                    .filter(|value| matches!(value, Value::Object(_) | Value::Bool(_))),
            ),
            Some(schema @ (Value::Object(_) | Value::Bool(_)))
                if matches!(keyword, "items" | "extends" | "type" | "disallow") =>
            {
                schemas.push(schema);
            }
            _ => {}
        }
    }
    schemas
}

pub(super) fn anchor<'a>(resource: &'a Value, name: &str) -> Option<&'a Value> {
    let mut pending = vec![resource];
    let mut result = None;
    while let Some(node) = pending.pop() {
        let Value::Object(object) = node else {
            continue;
        };
        let modern = ["$anchor", "$dynamicAnchor"].into_iter().any(
            |keyword| matches!(object.get(keyword), Some(Value::String(value)) if value == name),
        );
        let legacy = matches!(object.get("$id"), Some(Value::String(value)) if value.strip_prefix('#') == Some(name));
        if modern || legacy {
            if result.is_some() {
                return None;
            }
            result = Some(node);
        }
        pending.extend(children(object));
    }
    result
}

pub(crate) fn validate(root: &Value, registry: &[Value]) -> Result<(), Error> {
    let mut pending: Vec<_> = registry.iter().rev().map(Scope::root).collect();
    pending.push(Scope::root(root));
    let mut visited = std::collections::HashSet::new();
    while let Some(scope) = pending.pop() {
        if !visited.insert(std::ptr::from_ref(scope.node)) {
            continue;
        }
        let Value::Object(schema) = scope.node else {
            continue;
        };
        for (keyword, value) in schema.iter() {
            if keyword.starts_with("x-tacit-") && !SCHEMA_ANNOTATIONS.contains(&keyword) {
                return Err(diagnostic(
                    scope,
                    value,
                    format!("unknown Tacit annotation {keyword:?}"),
                ));
            }
            if keyword == "x-tacit-schema-syntax"
                && !matches!(value, Value::String(name) if SCHEMA_FORMS.contains(&name.as_str()))
            {
                return Err(diagnostic(
                    scope,
                    value,
                    "unknown Tacit schema shorthand".into(),
                ));
            }
            if matches!(keyword, "$ref" | "$dynamicRef") {
                if let Value::String(reference) = value {
                    match scope.resolve(reference, registry) {
                        Some(target)
                            if matches!(target.node, Value::Object(_) | Value::Bool(_)) =>
                        {
                            pending.push(target)
                        }
                        _ if reference.starts_with('#') => {
                            return Err(diagnostic(
                                scope,
                                value,
                                format!("unresolved local schema reference {reference:?}"),
                            ));
                        }
                        _ => {}
                    }
                }
            }
        }
        pending.extend(
            children(schema)
                .into_iter()
                .rev()
                .map(|node| scope.child(node)),
        );
    }
    Ok(())
}

fn diagnostic(scope: Scope<'_>, value: &Value, detail: String) -> Error {
    Error {
        kind: ErrorKind::Schema,
        line: 0,
        column: None,
        schema_pointer: location(scope.resource, value),
        detail,
    }
}
