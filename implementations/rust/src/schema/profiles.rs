//! Registry-only reading overlays. Targets are identified by their source
//! nodes, so every reference to an imported node sees the same overlay.

use std::collections::HashSet;
use std::{ptr, rc::Rc};

use crate::{Error, ErrorKind, Value};

use super::{Context, Effective, location, pointer, strict::children};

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

pub(crate) fn prepare<'a>(context: &Rc<Context<'a>>) -> Result<(), Error> {
    let root = context.root.node;
    if !is_profile(root) {
        return Ok(());
    }
    check_duplicates(context)?;
    let Some(profile) = install(
        root,
        |source, reference| {
            let scope = context.scope(source)?;
            context
                .resolve(&scope, reference, false)
                .map(|target| target.node)
        },
        |node| context.scope(node).and_then(|scope| scope.draft),
        |node| {
            context
                .scope(node)
                .and_then(|scope| location(scope.document, node))
        },
    )?
    else {
        return Ok(());
    };
    check_duplicates(context)?;
    if let Some(imported) = context.scope(profile.imported) {
        *context.dynamic_root.borrow_mut() = imported;
    }
    for (node, declaration) in &profile.positions {
        context.overlays.borrow_mut().insert(
            ptr::from_ref(*node),
            (declaration.value, declaration.pointer.clone()),
        );
    }
    for (node, _) in profile.positions {
        if let Some(scope) = context.scope(node) {
            Effective::from_scope(Rc::clone(context), scope).positions()?;
        }
    }
    Ok(())
}

pub(crate) fn check_header(context: &Context<'_>, reference: &str) -> Result<(), Error> {
    let selected = if reference
        .split_once('#')
        .is_some_and(|(_, fragment)| !fragment.is_empty())
    {
        None
    } else {
        context
            .resolve(&context.root, reference, false)
            .map(|scope| scope.node)
    };
    check_selection(context.root.node, selected)
}

fn check_duplicates(context: &Context<'_>) -> Result<(), Error> {
    if let Some(address) = context.duplicates.borrow().first() {
        return Err(diagnostic(
            "/allOf/0/$ref".into(),
            format!("duplicate schema resource ID {address}"),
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
    fn reading_profiles_match_the_shared_corpus() {
        let cases = Value::parse_json(include_str!(
            "../../../../conformance/draft-0.10/profiles.json"
        ))
        .unwrap();
        let Value::Array(cases) = cases else {
            panic!("expected an array of cases")
        };
        for fixture in cases {
            let Value::Object(fixture) = fixture else {
                panic!("expected a profile case")
            };
            let Some(Value::String(name)) = fixture.get("name") else {
                panic!("missing case name")
            };
            let Some(Value::String(input)) = fixture.get("input") else {
                panic!("{name}: missing input")
            };
            let schema = fixture.get("schema").unwrap();
            let Some(Value::Object(options)) = fixture.get("options") else {
                panic!("{name}: missing options")
            };
            let Some(Value::Array(registry)) = options.get("registry") else {
                panic!("{name}: missing registry")
            };
            let strict = options.get("strict") == Some(&Value::Bool(true));
            let actual = crate::reader::read(input, schema, registry, strict);
            if let Some(Value::Object(diagnostic)) = fixture.get("diagnostic") {
                let error = actual.expect_err(name);
                assert_eq!(error.kind, ErrorKind::Schema, "{name}");
                assert_eq!(
                    error.schema_pointer.map(Value::String).as_ref(),
                    diagnostic.get("schemaPointer"),
                    "{name}"
                );
                let Some(Value::String(hint)) = diagnostic.get("includes") else {
                    panic!("{name}: missing hint")
                };
                assert!(
                    error.detail.contains(hint),
                    "{name}: expected {hint:?}, got {:?}",
                    error.detail
                );
            } else {
                assert_eq!(
                    actual.as_ref().ok(),
                    fixture.get("value"),
                    "{name}: {actual:?}"
                );
            }
        }
    }

    #[test]
    fn ambiguous_object_alternatives_report_the_conflicting_declaration() {
        let schema = Value::parse_json(
            r#"{
            "allOf":[{"$ref":"urn:project"}],
            "x-tacit-profile":{"reading":{}}
        }"#,
        )
        .unwrap();
        let project = Value::parse_json(r#"{
            "$id":"urn:project",
            "anyOf":[
                {"type":"object","properties":{"x":{"type":"string"},"y":{"type":"string"}},"x-tacit-positional":["x","y"]},
                {"type":"object","properties":{"x":{"type":"string"},"y":{"type":"string"}},"x-tacit-positional":["y","x"]}
            ]
        }"#).unwrap();
        let error = crate::reader::read("(north south)", &schema, &[project], false).unwrap_err();
        assert_eq!(error.kind, ErrorKind::Schema);
        assert_eq!(
            error.schema_pointer.as_deref(),
            Some("/anyOf/1/x-tacit-positional")
        );
        assert!(
            error
                .detail
                .contains("conflicting positional declaration at /anyOf/0/x-tacit-positional")
        );
    }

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
