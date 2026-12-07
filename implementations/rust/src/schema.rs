//! Schema resource and pointer primitives for the typer.

use crate::Value;

/// Decode a URI fragment before splitting it into JSON Pointer segments.
/// Unescape JSON Pointer after splitting, so escaped slashes stay in keys.
#[cfg(test)]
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

pub(crate) mod pattern;
pub(crate) mod profiles;
pub(crate) mod strict;
pub(crate) mod types;
mod uri;

use std::{cell::RefCell, collections::HashMap, ptr, rc::Rc};

/// A schema node with its physical document, effective resource and draft.
#[derive(Clone)]
pub(crate) struct Scope<'a> {
    pub(crate) document: &'a Value,
    pub(crate) resource: &'a Value,
    pub(crate) node: &'a Value,
    pub(crate) base: String,
    pub(crate) draft: Option<u16>,
}

impl<'a> Scope<'a> {
    fn root(document: &'a Value, base: String, draft: Option<u16>) -> Self {
        Self {
            document,
            resource: document,
            node: &Value::Null,
            base,
            draft,
        }
        .child(document)
    }

    pub(crate) fn child(&self, node: &'a Value) -> Self {
        let draft = draft_version(text(node, "$schema")).or(self.draft);
        let id = if draft.is_some_and(|draft| draft <= 4) {
            "id"
        } else {
            "$id"
        };
        let legacy_ref = draft.is_some_and(|draft| draft <= 7) && text(node, "$ref").is_some();
        let scoped = text(node, id).filter(|id| !legacy_ref && !id.starts_with('#'));
        let base = scoped.map_or_else(
            || self.base.clone(),
            |id| {
                uri::resolve(
                    Some(&self.base),
                    id.split_once('#').map_or(id, |(base, _)| base),
                )
            },
        );
        Self {
            document: self.document,
            resource: scoped.map_or(self.resource, |_| node),
            node,
            base,
            draft,
        }
    }

    fn legacy_ref(&self) -> bool {
        self.draft.is_some_and(|draft| draft <= 7) && text(self.node, "$ref").is_some()
    }

    fn ambiguous_reference(&self) -> bool {
        self.draft.is_none()
            && text(self.node, "$id").is_some()
            && text(self.node, "$ref").is_some()
    }
}

fn text<'a>(node: &'a Value, keyword: &str) -> Option<&'a str> {
    let Value::Object(object) = node else {
        return None;
    };
    match object.get(keyword) {
        Some(Value::String(value)) => Some(value),
        _ => None,
    }
}

fn draft_version(version: Option<&str>) -> Option<u16> {
    let version = version?;
    for (name, number) in [
        ("draft-03", 3),
        ("draft-04", 4),
        ("draft-06", 6),
        ("draft-07", 7),
        ("draft-3", 3),
        ("draft-4", 4),
        ("draft-6", 6),
        ("draft-7", 7),
        ("2019-09", 2019),
        ("2020-12", 2020),
    ] {
        if version.contains(name) {
            return Some(number);
        }
    }
    None
}

#[derive(Default)]
struct Index<'a> {
    resources: HashMap<String, Scope<'a>>,
    anchors: HashMap<(String, String), Scope<'a>>,
    dynamic: HashMap<(String, String), Scope<'a>>,
    scopes: HashMap<*const Value, Scope<'a>>,
}

/// Resources and anchors live in one decode's context. Explicit pointer
/// targets become indexed schema locations when first selected.
pub(crate) struct Context<'a> {
    pub(crate) root: Scope<'a>,
    pub(crate) roots: Vec<Scope<'a>>,
    pub(crate) dynamic_root: RefCell<Scope<'a>>,
    pub(crate) duplicates: RefCell<Vec<String>>,
    pub(crate) overlays: RefCell<HashMap<*const Value, (&'a Value, String)>>,
    index: RefCell<Index<'a>>,
}

impl<'a> Context<'a> {
    pub(crate) fn new(root: &'a Value, registry: &'a [Value], draft: Option<&str>) -> Self {
        let draft = draft_version(draft);
        let root = Scope::root(root, "tacit-internal://schema/root".into(), draft);
        let mut roots = vec![root.clone()];
        let mut aliases = Vec::new();
        let mut direct = Vec::new();
        for (index, entry) in registry.iter().enumerate() {
            match entry {
                Value::Array(values) => match values.as_slice() {
                    [Value::String(alias), Value::String(target)] => {
                        aliases.push((alias, target));
                    }
                    [Value::String(alias), node] => {
                        let address = uri::resolve(Some(&root.base), alias);
                        let scope = Scope::root(node, address.clone(), draft);
                        direct.push((address, scope.clone()));
                        roots.push(scope);
                    }
                    _ => {}
                },
                node => roots.push(Scope::root(
                    node,
                    format!("tacit-internal://schema/registry/{index}"),
                    draft,
                )),
            }
        }
        let context = Self {
            root: root.clone(),
            roots,
            dynamic_root: RefCell::new(root),
            duplicates: RefCell::new(Vec::new()),
            overlays: RefCell::new(HashMap::new()),
            index: RefCell::new(Index::default()),
        };
        for scope in &context.roots {
            context.index(scope.clone());
        }
        for (address, scope) in direct {
            context.register(address, scope);
        }
        for (alias, target) in aliases {
            if let Some(scope) = context.resource(&uri::resolve(Some(&context.root.base), target)) {
                context.register(uri::resolve(Some(&context.root.base), alias), scope);
            }
        }
        context.discover_pointer_targets();
        context
    }

    fn discover_pointer_targets(&self) {
        let mut visited = std::collections::HashSet::new();
        loop {
            let scopes: Vec<_> = self.index.borrow().scopes.values().cloned().collect();
            let mut pointers = Vec::new();
            for scope in &scopes {
                for keyword in ["$ref", "$dynamicRef"] {
                    let key = (ptr::from_ref(scope.node), keyword);
                    if visited.contains(&key) {
                        continue;
                    }
                    let Some(reference) = text(scope.node, keyword) else {
                        continue;
                    };
                    let Some((id, fragment)) = reference.split_once('#') else {
                        continue;
                    };
                    let Some(fragment) = decode_fragment(fragment) else {
                        continue;
                    };
                    if !fragment.starts_with('/') {
                        continue;
                    }
                    let Some(resource) = self.resource(&uri::resolve(Some(&scope.base), id)) else {
                        continue;
                    };
                    let mut depth = 1;
                    let mut deferred = false;
                    for (end, _) in fragment.match_indices('/').skip(1) {
                        depth += 1;
                        if let Some(ancestor) = pointer(resource.node, &fragment[..end]) {
                            if self.scope(ancestor).is_none()
                                && (ptr::eq(resource.child(ancestor).resource, ancestor)
                                    || text(ancestor, "$schema").is_some())
                            {
                                deferred = true;
                            }
                        }
                    }
                    pointers.push(((deferred, depth, &scope.base, reference), key, scope));
                }
            }
            if pointers.is_empty() {
                break;
            }
            // Discover ready targets first. An unresolved candidate resource
            // ancestor may be selected by a later link in a reference chain.
            pointers.sort_by_key(|(priority, ..)| *priority);
            let has_ready = !pointers[0].0.0;
            for ((deferred, _, _, reference), key, scope) in pointers {
                if deferred && has_ready {
                    break;
                }
                visited.insert(key);
                self.resolve(scope, reference, false);
                if deferred {
                    break;
                }
            }
        }
    }

    fn register(&self, address: String, scope: Scope<'a>) {
        use std::collections::hash_map::Entry;
        match self.index.borrow_mut().resources.entry(address) {
            Entry::Vacant(slot) => {
                slot.insert(scope);
            }
            Entry::Occupied(slot) if slot.get().node != scope.node => {
                self.duplicates.borrow_mut().push(slot.key().clone());
            }
            Entry::Occupied(_) => {}
        }
    }

    fn index(&self, scope: Scope<'a>) {
        let mut index = self.index.borrow_mut();
        if index.scopes.contains_key(&ptr::from_ref(scope.node)) {
            return;
        }
        index
            .scopes
            .insert(ptr::from_ref(scope.node), scope.clone());
        if !scope.legacy_ref() {
            for keyword in ["$anchor", "$dynamicAnchor"] {
                if let Some(name) = text(scope.node, keyword) {
                    let key = (scope.base.clone(), name.to_owned());
                    index
                        .anchors
                        .entry(key.clone())
                        .or_insert_with(|| scope.clone());
                    if keyword == "$dynamicAnchor" {
                        index.dynamic.entry(key).or_insert_with(|| scope.clone());
                    }
                }
            }
            if scope.draft.is_some_and(|draft| draft <= 7) {
                let keyword = if scope.draft.is_some_and(|draft| draft <= 4) {
                    "id"
                } else {
                    "$id"
                };
                if let Some(name) = text(scope.node, keyword).and_then(|id| id.strip_prefix('#')) {
                    index
                        .anchors
                        .entry((scope.base.clone(), name.to_owned()))
                        .or_insert_with(|| scope.clone());
                }
            }
        }
        drop(index);
        if ptr::eq(scope.node, scope.resource) {
            self.register(scope.base.clone(), scope.clone());
        }
        if let Value::Object(object) = scope.node {
            for child in strict::children(object) {
                self.index(scope.child(child));
            }
        }
    }

    pub(crate) fn resource(&self, address: &str) -> Option<Scope<'a>> {
        self.index.borrow().resources.get(address).cloned()
    }

    pub(crate) fn scope(&self, node: &Value) -> Option<Scope<'a>> {
        self.index
            .borrow()
            .scopes
            .get(&ptr::from_ref(node))
            .cloned()
    }

    pub(crate) fn resolve(
        &self,
        source: &Scope<'a>,
        reference: &str,
        dynamic: bool,
    ) -> Option<Scope<'a>> {
        let (id, fragment) = reference.split_once('#').unwrap_or((reference, ""));
        let resource = self.resource(&uri::resolve(Some(&source.base), id))?;
        let decoded = decode_fragment(fragment)?;
        if decoded.is_empty() {
            return Some(resource);
        }
        if decoded.starts_with('/') {
            let node = pointer(resource.node, &decoded)?;
            if let Some(scope) = self.scope(node) {
                return Some(scope);
            }
            // Inherit the nearest schema context along the path. Intermediate
            // maps outside schema keywords may be literal dictionaries.
            let container = resource.node;
            let mut parent = resource;
            for (end, _) in decoded.match_indices('/').skip(1) {
                if let Some(scope) =
                    pointer(container, &decoded[..end]).and_then(|ancestor| self.scope(ancestor))
                {
                    parent = scope;
                }
            }
            let target = parent.child(node);
            self.index(target.clone());
            return Some(target);
        }
        let index = self.index.borrow();
        let target = index.anchors.get(&(resource.base, decoded.clone()))?;
        if dynamic && text(target.node, "$dynamicAnchor") == Some(decoded.as_str()) {
            let outer = (self.dynamic_root.borrow().base.clone(), decoded);
            if let Some(root_target) = index.dynamic.get(&outer) {
                return Some(root_target.clone());
            }
        }
        Some(target.clone())
    }
}

/// Compute effective types in the selected document's reference context.
fn effective_types<'a>(scope: &Scope<'a>, context: &Context<'a>) -> types::Types {
    fn visit<'a>(
        scope: &Scope<'a>,
        context: &Context<'a>,
        active: &mut Vec<*const Value>,
    ) -> types::Types {
        use types::Types;
        let address = ptr::from_ref(scope.node);
        if active.contains(&address) || scope.ambiguous_reference() {
            return Types::ANY;
        }
        active.push(address);
        let mut result = if scope.legacy_ref() {
            Types::ANY
        } else {
            Types::from_node(scope.node)
        };
        if let Value::Object(object) = scope.node {
            for keyword in ["$ref", "$dynamicRef"] {
                if let Some(Value::String(reference)) = object.get(keyword) {
                    if let Some(target) =
                        context.resolve(scope, reference, keyword == "$dynamicRef")
                    {
                        result = result.intersect(visit(&target, context, active));
                    }
                }
                if scope.legacy_ref() {
                    break;
                }
            }
            if !scope.legacy_ref() {
                if let Some(Value::Array(children)) = object.get("allOf") {
                    for child in children {
                        result = result.intersect(visit(&scope.child(child), context, active));
                    }
                }
                for keyword in ["anyOf", "oneOf"] {
                    if let Some(Value::Array(children)) = object.get(keyword) {
                        if !children.is_empty() {
                            let union = children.iter().fold(Types::NONE, |union, child| {
                                union.union(visit(&scope.child(child), context, active))
                            });
                            result = result.intersect(union);
                        }
                    }
                }
            }
        }
        active.pop();
        result.or_untyped()
    }

    visit(scope, context, &mut Vec::new())
}

/// The schema constraints applicable at a selected input location.
#[derive(Clone)]
pub(crate) struct Effective<'a> {
    nodes: Vec<Scope<'a>>,
    context: Rc<Context<'a>>,
}

enum Child<'a> {
    Property(&'a str),
    Item,
}

impl<'a> Effective<'a> {
    pub(crate) fn root(schema: &'a Value, registry: &'a [Value]) -> Self {
        let context = Rc::new(Context::new(schema, registry, None));
        let root = context.root.clone();
        Self::from_scope(context, root)
    }

    pub(crate) fn from_scope(context: Rc<Context<'a>>, scope: Scope<'a>) -> Self {
        Self {
            nodes: vec![scope],
            context,
        }
    }

    pub(crate) fn types(&self) -> types::Types {
        self.nodes
            .iter()
            .fold(types::Types::ANY, |types, node| {
                types.intersect(effective_types(node, &self.context))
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
        let mut patterns = Vec::new();
        let mut selected_pattern: Option<&str> = None;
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
                    if let Some(Value::Object(fields)) = object.get("patternProperties") {
                        for (expression, target) in fields.iter() {
                            if selected_pattern == Some(expression)
                                || (selected_pattern.is_none()
                                    && pattern::matches(expression, name))
                            {
                                selected_pattern = Some(expression);
                                patterns.push(node.child(target));
                            }
                        }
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
            result = if patterns.is_empty() {
                additional
            } else {
                patterns
            };
        }
        Self {
            nodes: result,
            context: Rc::clone(&self.context),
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

    fn position_declaration(&self, scope: &Scope<'a>) -> Option<(&'a Value, String)> {
        let overlay = self
            .context
            .overlays
            .borrow()
            .get(&ptr::from_ref(scope.node))
            .cloned();
        overlay.or_else(|| {
            if scope.legacy_ref() {
                return None;
            }
            let Value::Object(object) = scope.node else {
                return None;
            };
            let declaration = object.get("x-tacit-positional")?;
            Some((
                declaration,
                location(scope.document, declaration).unwrap_or_default(),
            ))
        })
    }

    pub(crate) fn positions(&self) -> Result<Option<Vec<&'a str>>, crate::Error> {
        if profiles::is_profile(self.context.root.node) {
            let alternative_scopes = self.lineage_with_alternatives(types::Types::OBJECT, true);
            let mut declarations = alternative_scopes
                .iter()
                .filter_map(|scope| self.position_declaration(scope));
            if let Some((first, first_path)) = declarations.next() {
                if let Some((_, conflict_path)) = declarations.find(|(value, _)| *value != first) {
                    return Err(profiles::diagnostic(
                        conflict_path,
                        format!("conflicting positional declaration at {first_path}"),
                    ));
                }
            }
        }
        let mut positions = None;
        for scope in self.lineage(types::Types::OBJECT) {
            let Some((declaration, declaration_path)) = self.position_declaration(&scope) else {
                continue;
            };
            let invalid = |detail: &str| crate::Error {
                kind: crate::ErrorKind::Schema,
                line: 0,
                column: None,
                schema_pointer: Some(declaration_path.clone()),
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
        self.lineage_with_alternatives(ty, false)
    }

    fn lineage_with_alternatives(
        &self,
        ty: types::Types,
        include_ambiguous: bool,
    ) -> Vec<Scope<'a>> {
        let mut pending = self.nodes.iter().rev().cloned().collect::<Vec<_>>();
        let mut result = Vec::new();
        let mut visited = std::collections::HashSet::new();
        while let Some(scope) = pending.pop() {
            if !visited.insert(ptr::from_ref(scope.node)) || scope.ambiguous_reference() {
                continue;
            }
            let Value::Object(object) = scope.node else {
                continue;
            };
            if scope.legacy_ref() {
                if let Some(target) = text(scope.node, "$ref")
                    .and_then(|reference| self.context.resolve(&scope, reference, false))
                {
                    pending.push(target);
                }
                if self
                    .context
                    .overlays
                    .borrow()
                    .contains_key(&ptr::from_ref(scope.node))
                {
                    result.push(scope);
                }
                continue;
            }

            for keyword in ["oneOf", "anyOf"] {
                if let Some(Value::Array(children)) = object.get(keyword) {
                    let mut eligible = children
                        .iter()
                        .map(|node| scope.child(node))
                        .filter(|scope| effective_types(scope, &self.context).allows(ty));
                    if include_ambiguous {
                        let branches = eligible.collect::<Vec<_>>();
                        pending.extend(branches.into_iter().rev());
                    } else if let Some(first) = eligible.next() {
                        if eligible.next().is_none() {
                            pending.push(first);
                        }
                    }
                }
            }
            if let Some(Value::Array(children)) = object.get("allOf") {
                pending.extend(children.iter().rev().map(|child| scope.child(child)));
            }
            for keyword in ["$dynamicRef", "$ref"] {
                if let Some(reference) = text(scope.node, keyword) {
                    if let Some(target) =
                        self.context
                            .resolve(&scope, reference, keyword == "$dynamicRef")
                    {
                        pending.push(target);
                    }
                }
            }
            result.push(scope);
        }
        result
    }
}

pub(crate) fn location(root: &Value, target: &Value) -> Option<String> {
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
