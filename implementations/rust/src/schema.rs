//! Schema resource and pointer primitives for the typer.

use crate::Value;

/// Decode a URI fragment before splitting it into JSON Pointer segments.
/// Unescape JSON Pointer after splitting, so escaped slashes stay in keys.
pub(crate) fn fragment_pointer<'a>(resource: &'a Value, fragment: &str) -> Option<&'a Value> {
    let decoded = decode_fragment(fragment)?;
    pointer(resource, &decoded)
}

fn decode_fragment(fragment: &str) -> Option<String> {
    let mut source = fragment.bytes();
    let mut decoded = Vec::with_capacity(fragment.len());
    while let Some(byte) = source.next() {
        if byte == b'%' {
            let high = (source.next()? as char).to_digit(16)?;
            let low = (source.next()? as char).to_digit(16)?;
            decoded.push((high * 16 + low) as u8);
        } else {
            decoded.push(byte);
        }
    }
    String::from_utf8(decoded).ok()
}

pub(crate) fn pointer<'a>(resource: &'a Value, path: &str) -> Option<&'a Value> {
    if path.is_empty() {
        return Some(resource);
    }
    let mut current = resource;
    for segment in path.strip_prefix('/')?.split('/') {
        let mut name = String::new();
        let mut chars = segment.chars();
        while let Some(ch) = chars.next() {
            if ch == '~' {
                name.push(match chars.next()? {
                    '0' => '~',
                    '1' => '/',
                    _ => return None,
                });
            } else {
                name.push(ch);
            }
        }
        current = match current {
            Value::Object(object) => object.get(&name)?,
            Value::Array(values) => {
                if name.is_empty()
                    || (name.len() > 1 && name.starts_with('0'))
                    || !name.bytes().all(|byte| byte.is_ascii_digit())
                {
                    return None;
                }
                values.get(name.parse::<usize>().ok()?)?
            }
            _ => return None,
        };
    }
    Some(current)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_fragments_without_conflating_slash_escapes() {
        let schema =
            Value::parse_json(r#"{"props":{"a/b":1,"a":{"b":2},"a~1":3,"é":4},"items":[0,1]}"#)
                .unwrap();
        for (reference, expected) in [
            ("/props/a~1b", "1"),
            ("/props/a%2Fb", "2"),
            ("/props/a~01", "3"),
            ("/props/%C3%A9", "4"),
            ("/items/1", "1"),
        ] {
            assert_eq!(
                fragment_pointer(&schema, reference).unwrap().to_json(),
                expected
            );
        }
        for reference in [
            "/items/01",
            "/items/+1",
            "/items/-",
            "/props/%FF",
            "/props/%ZZ",
            "/props/~2",
            "anchor",
        ] {
            assert_eq!(fragment_pointer(&schema, reference), None, "{reference}");
        }
        assert_eq!(fragment_pointer(&schema, ""), Some(&schema));
    }
}

pub(crate) mod strict;
pub(crate) mod types;
mod uri;

/// A resource-scoped reference. Registry resources are supplied by the
/// application and no resolution step performs I/O.
#[derive(Clone, Copy)]
pub(crate) struct Scope<'a> {
    pub(crate) resource: &'a Value,
    pub(crate) node: &'a Value,
}

impl<'a> Scope<'a> {
    pub(crate) fn root(resource: &'a Value) -> Self {
        Self {
            resource,
            node: resource,
        }
    }

    pub(crate) fn child(self, node: &'a Value) -> Self {
        Self { node, ..self }
    }

    pub(crate) fn resolve(self, reference: &str, registry: &'a [Value]) -> Option<Self> {
        let (id, fragment) = reference.split_once('#').unwrap_or((reference, ""));
        let resolved = uri::resolve(identifier(self.resource), id);
        let resource = if id.is_empty() || identifier(self.resource) == Some(resolved.as_str()) {
            self.resource
        } else {
            let mut candidates = registry
                .iter()
                .filter(|value| identifier(value) == Some(resolved.as_str()));
            let result = candidates.next()?;
            if candidates.next().is_some() {
                return None;
            }
            result
        };
        let decoded = decode_fragment(fragment)?;
        let node = if decoded.is_empty() || decoded.starts_with('/') {
            fragment_pointer(resource, fragment)?
        } else {
            strict::anchor(resource, &decoded)?
        };
        Some(Self { resource, node })
    }
}

fn identifier(value: &Value) -> Option<&str> {
    let Value::Object(object) = value else {
        return None;
    };
    match object.get("$id").or_else(|| object.get("id")) {
        Some(Value::String(id)) => Some(id),
        _ => None,
    }
}

/// Compute the effective type set for local pointers, registry root IDs, and
/// composition. Resource boundaries and draft dispatch are a separate layer.
pub(crate) fn effective_types(scope: Scope<'_>, registry: &[Value]) -> types::Types {
    fn visit(scope: Scope<'_>, registry: &[Value], active: &mut Vec<*const Value>) -> types::Types {
        use types::Types;
        let address = std::ptr::from_ref(scope.node);
        if active.contains(&address) {
            return Types::ANY;
        }
        active.push(address);
        let mut result = Types::from_node(scope.node);
        if let Value::Object(object) = scope.node {
            for keyword in ["$ref", "$dynamicRef"] {
                if let Some(Value::String(reference)) = object.get(keyword) {
                    if let Some(target) = scope.resolve(reference, registry) {
                        result = result.intersect(visit(target, registry, active));
                    }
                }
            }
            if let Some(Value::Array(children)) = object.get("allOf") {
                for child in children {
                    result = result.intersect(visit(scope.child(child), registry, active));
                }
            }
            for keyword in ["anyOf", "oneOf"] {
                if let Some(Value::Array(children)) = object.get(keyword) {
                    if !children.is_empty() {
                        let union = children.iter().fold(Types::NONE, |union, child| {
                            union.union(visit(scope.child(child), registry, active))
                        });
                        result = result.intersect(union);
                    }
                }
            }
        }
        active.pop();
        result.or_untyped()
    }

    visit(scope, registry, &mut Vec::new())
}

/// The schema constraints applicable at a selected input location.
#[derive(Clone)]
pub(crate) struct Effective<'a> {
    nodes: Vec<Scope<'a>>,
    registry: &'a [Value],
}

enum Child<'a> {
    Property(&'a str),
    Item,
}

impl<'a> Effective<'a> {
    pub(crate) fn root(schema: &'a Value, registry: &'a [Value]) -> Self {
        Self {
            nodes: vec![Scope::root(schema)],
            registry,
        }
    }

    pub(crate) fn types(&self) -> types::Types {
        self.nodes
            .iter()
            .fold(types::Types::ANY, |types, node| {
                types.intersect(effective_types(*node, self.registry))
            })
            .or_untyped()
    }

    pub(crate) fn property(&self, name: &str) -> Self {
        self.child(Child::Property(name), types::Types::OBJECT)
    }

    pub(crate) fn item(&self) -> Self {
        self.child(Child::Item, types::Types::ARRAY)
    }

    fn child(&self, child: Child<'_>, ty: types::Types) -> Self {
        let mut result = Vec::new();
        let mut additional = Vec::new();
        let mut suppress_items = false;
        for node in self.lineage(ty) {
            let Value::Object(object) = node.node else {
                continue;
            };
            match child {
                Child::Property(name) => {
                    let direct = match object.get("properties") {
                        Some(Value::Object(properties)) => properties.get(name),
                        _ => None,
                    };
                    if let Some(target) = direct {
                        result.push(node.child(target));
                    }
                    if let Some(target @ Value::Object(_)) = object.get("additionalProperties") {
                        additional.push(node.child(target));
                    }
                }
                Child::Item => {
                    suppress_items |= object.get("prefixItems").is_some();
                    if let Some(target @ Value::Object(_)) = object.get("items") {
                        result.push(node.child(target));
                    }
                }
            }
        }
        if suppress_items {
            result.clear();
        }
        if matches!(child, Child::Property(_)) && result.is_empty() {
            result = additional;
        }
        Self {
            nodes: result,
            registry: self.registry,
        }
    }

    pub(crate) fn shorthand(&self) -> Option<&'a str> {
        self.lineage(types::Types::OBJECT)
            .into_iter()
            .find_map(|scope| {
                let Value::Object(object) = scope.node else {
                    return None;
                };
                let Value::String(name) = object.get("x-tacit-schema-syntax")? else {
                    return None;
                };
                crate::generated::syntax::SCHEMA_FORMS
                    .contains(&name.as_str())
                    .then_some(name.as_str())
            })
    }

    pub(crate) fn has_named_property(&self, name: &str) -> bool {
        self.lineage(types::Types::OBJECT).into_iter().any(|scope| {
            let Value::Object(object) = scope.node else { return false };
            matches!(object.get("properties"), Some(Value::Object(properties)) if properties.get(name).is_some())
        })
    }

    pub(crate) fn positions(&self) -> Result<Option<Vec<&'a str>>, crate::Error> {
        let mut positions = None;
        for scope in self.lineage(types::Types::OBJECT) {
            let Value::Object(object) = scope.node else {
                continue;
            };
            let Some(declaration) = object.get("x-tacit-positional") else {
                continue;
            };
            let invalid = |detail: &str| crate::Error {
                kind: crate::ErrorKind::Schema,
                line: 0,
                column: None,
                schema_pointer: Some(location(scope.resource, declaration).unwrap_or_default()),
                detail: detail.into(),
            };
            if self.types() != types::Types::OBJECT {
                return Err(invalid("positional schema must allow only object"));
            }
            let Value::Array(values) = declaration else {
                return Err(invalid(
                    "positional declaration requires at least two property names",
                ));
            };
            let fields = values
                .iter()
                .map(|value| match value {
                    Value::String(name) => Some(name.as_str()),
                    _ => None,
                })
                .collect::<Option<Vec<_>>>()
                .filter(|fields| fields.len() >= 2)
                .ok_or_else(|| {
                    invalid("positional declaration requires at least two property names")
                })?;
            let mut seen = std::collections::HashSet::new();
            for name in &fields {
                if !seen.insert(*name) {
                    return Err(invalid("positional property names must be distinct"));
                }
                if !self.has_named_property(name) {
                    return Err(invalid(&format!("unknown property {name:?}")));
                }
                if self
                    .property(name)
                    .types()
                    .allows(types::Types::OBJECT.union(types::Types::ARRAY))
                {
                    return Err(invalid("positional properties must disallow containers"));
                }
            }
            if positions.as_ref().is_some_and(|prior| *prior != fields) {
                return Err(invalid("conflicting positional declarations"));
            }
            positions = Some(fields);
        }
        Ok(positions)
    }

    fn lineage(&self, ty: types::Types) -> Vec<Scope<'a>> {
        let mut pending = self.nodes.clone();
        let mut result = Vec::new();
        let mut visited = std::collections::HashSet::new();
        while let Some(scope) = pending.pop() {
            if !visited.insert(std::ptr::from_ref(scope.node)) {
                continue;
            }
            result.push(scope);
            let Value::Object(object) = scope.node else {
                continue;
            };
            for keyword in ["$ref", "$dynamicRef"] {
                if let Some(Value::String(reference)) = object.get(keyword) {
                    if let Some(target) = scope.resolve(reference, self.registry) {
                        pending.push(target);
                    }
                }
            }
            if let Some(Value::Array(children)) = object.get("allOf") {
                pending.extend(children.iter().rev().map(|child| scope.child(child)));
            }
            for keyword in ["anyOf", "oneOf"] {
                if let Some(Value::Array(children)) = object.get(keyword) {
                    let mut eligible = children
                        .iter()
                        .map(|node| scope.child(node))
                        .filter(|scope| effective_types(*scope, self.registry).allows(ty));
                    if let Some(first) = eligible.next() {
                        if eligible.next().is_none() {
                            pending.push(first);
                        }
                    }
                }
            }
        }
        result
    }
}

fn location(root: &Value, target: &Value) -> Option<String> {
    fn find(node: &Value, target: &Value, path: &mut String) -> bool {
        if std::ptr::eq(node, target) {
            return true;
        }
        let start = path.len();
        match node {
            Value::Object(object) => {
                for (key, child) in object.iter() {
                    path.push('/');
                    path.push_str(&key.replace('~', "~0").replace('/', "~1"));
                    if find(child, target, path) {
                        return true;
                    }
                    path.truncate(start);
                }
            }
            Value::Array(array) => {
                for (index, child) in array.iter().enumerate() {
                    path.push('/');
                    path.push_str(&index.to_string());
                    if find(child, target, path) {
                        return true;
                    }
                    path.truncate(start);
                }
            }
            _ => {}
        }
        false
    }
    let mut path = String::new();
    find(root, target, &mut path).then_some(path)
}
