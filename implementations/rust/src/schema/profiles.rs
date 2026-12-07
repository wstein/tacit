//! Registry-only reading overlays. Targets are identified by their source
//! nodes, so every reference to an imported node sees the same overlay.

use std::collections::HashSet;
use std::ptr;

use crate::{Error, ErrorKind, Value};

use super::{location, pointer, strict::children};

pub(super) struct Declaration<'a> {
    pub(super) value: &'a Value,
    pub(super) pointer: String,
}

pub(super) struct Profile<'a> {
    pub(super) imported: &'a Value,
    pub(super) positions: Vec<(&'a Value, Declaration<'a>)>,
}

pub(crate) fn is_profile(node: &Value) -> bool {
    matches!(node, Value::Object(object) if object.get("x-tacit-profile").is_some())
}

pub(super) fn check_selection(supplied: &Value, selected: Option<&Value>) -> Result<(), Error> {
    if (is_profile(supplied) || selected.is_some_and(is_profile))
        && !selected.is_some_and(|node| ptr::eq(supplied, node))
    {
        return Err(diagnostic(
            "/$schema".into(),
            "header and supplied schema must select the same reading profile",
        ));
    }
    Ok(())
}

pub(super) fn install<'a, D: Eq>(
    root: &'a Value,
    resolve: impl Fn(&'a Value, &str) -> Option<&'a Value>,
    draft: impl Fn(&'a Value) -> D,
    schema_location: impl Fn(&'a Value) -> Option<String>,
) -> Result<Option<Profile<'a>>, Error> {
    let Value::Object(object) = root else {
        return Ok(None);
    };
    let Some(annotation) = object.get("x-tacit-profile") else {
        return Ok(None);
    };
    for (key, _) in object.iter() {
        if ![
            "$schema",
            "$id",
            "id",
            "$comment",
            "title",
            "description",
            "allOf",
            "x-tacit-profile",
            "x-tacit-format",
        ]
        .contains(&key)
        {
            return Err(diagnostic(
                segment(key),
                "a reading profile cannot add schema assertions",
            ));
        }
    }
    let reading = match annotation {
        Value::Object(annotation) if annotation.iter().count() == 1 => annotation.get("reading"),
        _ => None,
    };
    let Some(Value::Object(reading)) = reading else {
        return Err(diagnostic(
            "/x-tacit-profile".into(),
            "expected a reading overlay map",
        ));
    };
    let branch = match object.get("allOf") {
        Some(Value::Array(branches)) if branches.len() == 1 => match &branches[0] {
            Value::Object(branch) if branch.iter().count() == 1 => branch.get("$ref"),
            _ => None,
        },
        _ => None,
    };
    let Some(Value::String(reference)) = branch.filter(|entry| {
        matches!(entry, Value::String(reference) if !reference.is_empty() && reference.split_once('#').is_none_or(|(_, fragment)| fragment.is_empty()))
    }) else {
        return Err(diagnostic(
            "/allOf".into(),
            "expected one reference to a schema resource root",
        ));
    };
    let import_error = |detail| diagnostic("/allOf/0/$ref".into(), detail);
    let Some(imported @ Value::Object(_)) = resolve(root, reference) else {
        return Err(import_error("imported schema resource is missing"));
    };
    if is_profile(imported) {
        return Err(import_error("cannot import a reading profile"));
    }
    if draft(root) != draft(imported) {
        return Err(import_error(
            "profile and imported schema must use the same draft",
        ));
    }

    let targets = targets(imported, &resolve);
    let mut positions = Vec::new();
    for (path, overlay) in reading.iter() {
        let pointer_prefix = format!("/x-tacit-profile/reading{}", segment(path));
        let Some(target @ Value::Object(schema)) =
            pointer(imported, path).filter(|target| targets.contains(&ptr::from_ref(*target)))
        else {
            return Err(diagnostic(
                pointer_prefix,
                "overlay pointer must select a schema object",
            ));
        };
        let value = match overlay {
            Value::Object(overlay) if overlay.iter().count() == 1 => {
                overlay.get("x-tacit-positional")
            }
            _ => None,
        };
        let Some(value) = value else {
            return Err(diagnostic(
                pointer_prefix,
                "expected only x-tacit-positional",
            ));
        };
        if schema
            .get("x-tacit-positional")
            .is_some_and(|existing| existing != value)
        {
            let at = schema_location(target)
                .or_else(|| location(imported, target))
                .unwrap_or_default();
            return Err(diagnostic(
                pointer_prefix,
                format!("conflicting positional declaration at {at}/x-tacit-positional"),
            ));
        }
        positions.push((
            target,
            Declaration {
                value,
                pointer: pointer_prefix + "/x-tacit-positional",
            },
        ));
    }
    Ok(Some(Profile {
        imported,
        positions,
    }))
}

fn targets<'a>(
    imported: &'a Value,
    resolve: &impl Fn(&'a Value, &str) -> Option<&'a Value>,
) -> HashSet<*const Value> {
    let mut pending = vec![imported];
    let mut visited = HashSet::new();
    while let Some(node) = pending.pop() {
        let Value::Object(object) = node else {
            continue;
        };
        if !visited.insert(ptr::from_ref(node)) {
            continue;
        }
        pending.extend(children(object));
        for keyword in ["$ref", "$dynamicRef"] {
            if let Some(Value::String(reference)) = object.get(keyword) {
                if let Some(target) = resolve(node, reference) {
                    if location(imported, target).is_some() {
                        pending.push(target);
                    }
                }
            }
        }
    }
    visited
}

fn segment(key: &str) -> String {
    format!("/{}", key.replace('~', "~0").replace('/', "~1"))
}

pub(super) fn diagnostic(pointer: String, detail: impl Into<String>) -> Error {
    Error {
        kind: ErrorKind::Schema,
        line: 0,
        column: None,
        schema_pointer: Some(pointer),
        detail: detail.into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_schema_nodes_and_referenced_targets_can_receive_an_overlay() {
        let project = Value::parse_json(
            r##"{
          "properties":{"part":{"$ref":"#/components/active"},"optional":false},
          "components":{"active":{},"unused":{}}
        }"##,
        )
        .unwrap();
        let profile = |path| {
            Value::parse_json(&format!(
            r#"{{"allOf":[{{"$ref":"urn:project"}}],"x-tacit-profile":{{"reading":{{"{path}":{{"x-tacit-positional":["x","y"]}}}}}}}}"#
        )).unwrap()
        };
        let resolve = |_: &Value, reference: &str| match reference {
            "urn:project" => Some(&project),
            "#/components/active" => pointer(&project, "/components/active"),
            _ => None,
        };
        let active = profile("/components/active");
        let applied = install(&active, resolve, |_| None::<u8>, |_| None)
            .unwrap()
            .unwrap();
        assert_eq!(
            applied.positions[0].1.pointer,
            "/x-tacit-profile/reading/~1components~1active/x-tacit-positional"
        );
        let unused = profile("/components/unused");
        let error = install(&unused, resolve, |_| None::<u8>, |_| None)
            .err()
            .unwrap();
        assert_eq!(
            error.schema_pointer.as_deref(),
            Some("/x-tacit-profile/reading/~1components~1unused")
        );
    }
}
