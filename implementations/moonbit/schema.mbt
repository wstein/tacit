///|
#derive(Eq)
priv struct SchemaLocation {
  node : Value
  resource : String
  path : String
  draft : Int32
}

///|
priv struct SchemaContext {
  root : SchemaLocation
  resources : Map[String, SchemaLocation]
  anchors : Map[String, SchemaLocation]
  dynamic_root : String
  overlays : Map[String, (Value, String)]
  patterns : Map[String, @string.Regex]
}

///|
priv struct Resolved {
  context : SchemaContext
  sources : Array[SchemaLocation]
}

///|
fn escape_pointer(segment : String) -> String {
  segment.replace_all(old="~", new="~0").replace_all(old="/", new="~1")
}

///|
fn draft_version(version : String, default_version : Int32) -> Int32 {
  if version.contains("draft-03") {
    3
  } else if version.contains("draft-04") {
    4
  } else if version.contains("draft-06") {
    6
  } else if version.contains("draft-07") {
    7
  } else if version.contains("2019-09") {
    2019
  } else if version.contains("2020-12") {
    2020
  } else {
    default_version
  }
}

///|
fn same_resource(uri : String) -> String {
  uri.split("#").next().map(piece => piece.to_owned()).unwrap_or("")
}

///|
fn SchemaLocation::child(
  self : SchemaLocation,
  node : Value,
  path : String,
) -> SchemaLocation {
  let draft = draft_version(
    node.get("$schema").text().unwrap_or(""),
    self.draft,
  )
  let id_keyword = if draft >= 3 && draft <= 4 { "id" } else { "$id" }
  let resource = match node.get(id_keyword).text() {
    Some(id) if !(draft > 0 && draft <= 7 && node.get("$ref") is Text(_)) &&
      !id.has_prefix("#") => same_resource(resolve_uri(self.resource, id))
    _ => self.resource
  }
  { node, resource, path: self.path + path, draft, }
}

///|
fn schema_children(location : SchemaLocation) -> Array[SchemaLocation] {
  let children = []
  for
    keyword in [
      "properties", "patternProperties", "definitions", "$defs", "dependentSchemas",
      "dependencies",
    ] {
    for pair in location.node.get(keyword).entries() {
      if pair.1 is Object(_) {
        children.push(
          location.child(pair.1, "/" + keyword + "/" + escape_pointer(pair.0)),
        )
      }
    }
  }
  for
    keyword in [
      "allOf", "anyOf", "oneOf", "items", "prefixItems", "additionalProperties",
      "additionalItems", "not", "if", "then", "else", "contains", "propertyNames",
      "unevaluatedItems", "unevaluatedProperties", "contentSchema",
    ] {
    match location.node.get(keyword) {
      Object(_) as node => children.push(location.child(node, "/" + keyword))
      List(items) =>
        for index, value in items {
          if value is Object(_) {
            children.push(
              location.child(value, "/" + keyword + "/" + index.to_string()),
            )
          }
        }
      _ => ()
    }
  }
  children
}

///|
fn register_resource(
  context : SchemaContext,
  address : String,
  location : SchemaLocation,
) -> Unit raise TacitError {
  if is_reading_profile(context.root.node) &&
    context.resources.get(address) is Some(previous) {
    if previous.node != location.node {
      raise SchemaDiagnostic(
        "/allOf/0/$ref",
        "duplicate schema resource ID " + address,
      )
    }
  } else {
    context.resources[address] = location
  }
}

///|
fn index_resources(
  context : SchemaContext,
  location : SchemaLocation,
  parent_resource : String,
  top : Bool,
) -> Unit raise TacitError {
  let base = location.resource
  if top || base != parent_resource {
    register_resource(context, base, location)
  }
  for keyword in ["$anchor", "$dynamicAnchor"] {
    if location.node.get(keyword).text() is Some(name) {
      context.anchors[base + "#" + name] = location
    }
  }
  let legacy_id = if location.draft >= 3 && location.draft <= 4 {
    "id"
  } else {
    "$id"
  }
  if location.draft > 0 &&
    location.draft <= 7 &&
    location.node.get(legacy_id).text() is Some(id) &&
    id.has_prefix("#") {
    context.anchors[base + id] = location
  }
  for child in schema_children(location) {
    index_resources(context, child, base, false)
  }
}

///|
fn schema_context(
  root : Value,
  registry : Array[Value],
  draft~ : String = "",
) -> SchemaContext raise TacitError {
  let base = "tacit-internal://schema/root"
  let mut retrieval = base
  for entry in registry {
    if registry_alias(entry) is Some((uri, target)) && target == root {
      retrieval = same_resource(resolve_uri(base, uri))
      break
    }
  }
  let initial = SchemaLocation::{
    node: Null,
    resource: retrieval,
    path: "",
    draft: draft_version(draft, 0),
  }
  let root = initial.child(root, "")
  let context = SchemaContext::{
    root,
    resources: {},
    anchors: {},
    dynamic_root: root.resource,
    overlays: {},
    patterns: {},
  }
  index_resources(context, root, "", true)
  register_resource(context, retrieval, root)
  let deferred = []
  for index, entry in registry {
    match registry_alias(entry) {
      Some((name, Text(uri))) => deferred.push((name, uri))
      Some((name, document)) => {
        let address = same_resource(resolve_uri(root.resource, name))
        let located = if document == root.node {
          root
        } else {
          { ..initial, resource: address, }.child(document, "")
        }
        if located != root {
          index_resources(context, located, "", true)
        }
        register_resource(
          context,
          address,
          context.resources.get(located.resource).unwrap_or(located),
        )
      }
      None => {
        let start = {
          ..initial,
          resource: "tacit-internal://schema/registry/" + index.to_string(),
        }
        index_resources(context, start.child(entry, ""), "", true)
      }
    }
  }
  for pair in deferred {
    let source = same_resource(resolve_uri(root.resource, pair.1))
    if context.resources.get(source) is Some(location) {
      let name = same_resource(resolve_uri(root.resource, pair.0))
      register_resource(context, name, location)
    }
  }
  index_explicit_schema_targets(context)
  let context = install_reading_profile(context)
  prepare_schema_patterns(context)
  context
}

///|
fn pointer_child(node : Value, key : String) -> Value {
  if node is List(entries) {
    for index, value in entries {
      if index.to_string() == key {
        return value
      }
    }
    Null
  } else {
    node.get(key)
  }
}

///|
fn pointer_locations(
  root : SchemaLocation,
  fragment : String,
) -> Array[SchemaLocation] {
  let mut current = root
  let locations = []
  let segments = fragment.split("/").map(piece => piece.to_owned()).collect()
  for i in 1..<segments.length() {
    let key = segments[i]
      .replace_all(old="~1", new="/")
      .replace_all(old="~0", new="~")
    current = current.child(pointer_child(current.node, key), "/" + segments[i])
    locations.push(current)
  }
  locations
}

///|
fn schema_reference(
  context : SchemaContext,
  from : SchemaLocation,
  reference : String,
  dynamic : Bool,
) -> SchemaLocation? {
  let address = resolve_uri(from.resource, reference)
  let (uri, encoded) = split_uri_part(address, '#')
  let fragment = match encoded {
    Some(value) => {
      guard decode_uri_fragment(value) is Some(decoded) else { return None }
      Some(decoded)
    }
    None => None
  }
  match fragment {
    Some(fragment) if fragment.has_prefix("/") => {
      guard context.resources.get(uri) is Some(root) else { return None }
      let target = pointer_locations(root, fragment).last().unwrap_or(root)
      if target.node is Object(_) || target.node is Bool(_) {
        Some(target)
      } else {
        None
      }
    }
    Some(fragment) if fragment != "" => {
      let target = context.anchors.get(uri + "#" + fragment)
      if dynamic &&
        target is Some(selected) &&
        selected.node.get("$dynamicAnchor") == Text(fragment) &&
        context.anchors.get(context.dynamic_root + "#" + fragment)
        is Some(outer) &&
        outer.node.get("$dynamicAnchor") == Text(fragment) {
        Some(outer)
      } else {
        target
      }
    }
    _ => context.resources.get(uri)
  }
}

///|
fn inherited_references(
  context : SchemaContext,
  source : SchemaLocation,
) -> Array[SchemaLocation] {
  let targets = []
  for keyword in ["$ref", "$dynamicRef"] {
    if source.node.get(keyword).text() is Some(reference) &&
      schema_reference(context, source, reference, keyword == "$dynamicRef")
      is Some(target) {
      targets.push(target)
    }
  }
  targets
}

///|
fn schema_sources(
  context : SchemaContext,
  source : SchemaLocation,
  seen : Array[SchemaLocation],
) -> Array[SchemaLocation] {
  if !(source.node is Object(_)) ||
    seen.any(item => {
      item.resource == source.resource && item.path == source.path
    }) {
    return []
  }
  let visited = seen.copy()
  visited.push(source)
  let reference = source.node.get("$ref")
  let legacy = source.draft > 0 && source.draft <= 7 && reference is Text(_)
  if source.draft == 0 &&
    reference is Text(_) &&
    source.node.get("$id") is Text(_) {
    return []
  }
  let result = if !legacy {
    [source]
  } else if context.overlays.contains(profile_location_key(source)) {
    [{ ..source, node: Object([]), }]
  } else {
    []
  }
  for target in inherited_references(context, source) {
    result.append(schema_sources(context, target, visited))
  }
  if !legacy {
    for index, branch in source.node.get("allOf").list() {
      result.append(
        schema_sources(
          context,
          source.child(branch, "/allOf/" + index.to_string()),
          visited,
        ),
      )
    }
  }
  result
}

///|
fn at_location(context : SchemaContext, location : SchemaLocation) -> Resolved {
  { context, sources: schema_sources(context, location, []), }
}

///|
fn effective(context : SchemaContext, node : Value) -> Resolved {
  at_location(context, {
    ..context.root,
    node,
    path: if context.root.node == node {
      context.root.path
    } else {
      "<untyped>"
    },
  })
}

///|
fn Resolved::keyword(self : Resolved, keyword : String) -> Value {
  for source in self.sources {
    if source.node.property(keyword) is Some(value) {
      if keyword != "x-tacit-schema-syntax" || schema_shorthand(value) {
        return value
      }
    }
  }
  Null
}

///|
fn schema_shorthand(value : Value) -> Bool {
  schema_forms.contains(value.text().unwrap_or(""))
}

///|
fn check_schema(
  context : SchemaContext,
  source : SchemaLocation,
  visited : Set[String],
) -> Unit raise TacitError {
  let key = source.resource + "#" + source.path
  if visited.contains(key) {
    return
  }
  visited.add(key)
  for pair in source.node.entries() {
    if pair.0.has_prefix("x-tacit-") &&
      pair.0 != profile_key &&
      !schema_annotations.contains(pair.0) {
      raise SchemaDiagnostic(
        source.path + "/" + escape_pointer(pair.0),
        "unknown Tacit annotation",
      )
    }
    if pair.0 == "x-tacit-schema-syntax" && !schema_shorthand(pair.1) {
      raise SchemaDiagnostic(
        source.path + "/x-tacit-schema-syntax",
        "expected a recognized Tacit schema shorthand",
      )
    }
  }
  for child in schema_children(source) {
    check_schema(context, child, visited)
  }
  for keyword in ["$ref", "$dynamicRef"] {
    if source.node.get(keyword).text() is Some(reference) {
      let target = schema_reference(
        context,
        source,
        reference,
        keyword == "$dynamicRef",
      )
      if reference.has_prefix("#") &&
        !(target is Some(location) &&
        (location.node is Object(_) || location.node is Bool(_))) {
        raise SchemaDiagnostic(
          source.path + "/" + escape_pointer(keyword),
          "unresolved local schema reference " + Text(reference).json(),
        )
      }
      if target is Some(location) {
        check_schema(context, location, visited)
      }
    }
  }
}

///|
// A JSON Pointer may identify a schema below an extension keyword. Such
// targets do not appear in the ordinary schema-children traversal.
fn index_explicit_schema_targets(
  context : SchemaContext,
) -> Unit raise TacitError {
  let pending = context.resources.values().collect()
  let visited : Set[String] = Set::new()
  while pending.pop() is Some(source) {
    let identity = source.resource + "#" + source.path
    if visited.contains(identity) {
      continue
    }
    visited.add(identity)
    pending.append(schema_children(source))
    for keyword in ["$ref", "$dynamicRef"] {
      if source.node.get(keyword).text() is Some(reference) &&
        schema_reference(context, source, reference, keyword == "$dynamicRef")
        is Some(target) {
        let identity = target.resource + "#" + target.path
        if !visited.contains(identity) {
          index_pointer_resources(context, source, reference)
          pending.push(target)
        }
      }
    }
  }
}

///|
fn index_pointer_resources(
  context : SchemaContext,
  source : SchemaLocation,
  reference : String,
) -> Unit raise TacitError {
  let (uri, encoded) = split_uri_part(
    resolve_uri(source.resource, reference),
    '#',
  )
  guard encoded is Some(encoded) &&
    decode_uri_fragment(encoded) is Some(fragment) &&
    fragment.has_prefix("/") &&
    context.resources.get(uri) is Some(root) else {
    return
  }
  let mut prior = root.resource
  for location in pointer_locations(root, fragment) {
    if location.resource != prior {
      index_resources(context, location, prior, false)
      prior = location.resource
    }
  }
  // An explicitly referenced schema can declare anchors even when it shares
  // its containing resource's ID.
  if schema_reference(context, source, reference, false) is Some(target) {
    index_resources(context, target, target.resource, false)
  }
}

///|
fn prepare_schema_patterns(context : SchemaContext) -> Unit raise TacitError {
  let pending = context.resources.values().collect()
  let visited : Set[String] = Set::new()
  while pending.pop() is Some(source) {
    let identity = source.resource + "#" + source.path
    if visited.contains(identity) {
      continue
    }
    visited.add(identity)
    for pair in source.node.get("patternProperties").entries() {
      if !context.patterns.contains(pair.0) {
        let pointer = source.path +
          "/patternProperties/" +
          escape_pointer(pair.0)
        context.patterns[pair.0] = compile_schema_pattern(pair.0, pointer)
      }
    }
    pending.append(schema_children(source))
    for keyword in ["$ref", "$dynamicRef"] {
      if source.node.get(keyword).text() is Some(reference) &&
        schema_reference(context, source, reference, keyword == "$dynamicRef")
        is Some(target) {
        pending.push(target)
      }
    }
  }
}

///|
fn check_schema_context(context : SchemaContext) -> Unit raise TacitError {
  let visited : Set[String] = Set::new()
  for value in context.resources.values().collect() {
    check_schema(context, value, visited)
  }
}

///|
fn declared_types(node : Value) -> Array[String] {
  match node.get("type") {
    Text(kind) => if kind == "any" { [] } else { [kind] }
    List(kinds) => kinds.filter_map(k => k.text())
    _ =>
      if node.property("const") is Some(value) {
        [value_type(value)]
      } else {
        node.get("enum").list().map(value_type)
      }
  }
}

///|
fn Resolved::allows(self : Resolved, kind : String) -> Bool {
  self.allows_type(kind, [])
}

///|
fn Resolved::allows_type(
  self : Resolved,
  kind : String,
  active : Array[SchemaLocation],
) -> Bool {
  for source in self.sources {
    if active.any(location => {
        location.resource == source.resource && location.path == source.path
      }) {
      continue
    }
    let types = declared_types(source.node)
    if !types.is_empty() &&
      !types.contains(kind) &&
      !(kind == "integer" && types.contains("number")) {
      return false
    }
    for keyword in ["anyOf", "oneOf"] {
      let branches = source.node.get(keyword).list()
      if !branches.is_empty() {
        let mut allowed = false
        let branch_path = [..active, source]
        for index, branch in branches {
          let fragment = source.child(
            branch,
            "/" + keyword + "/" + index.to_string(),
          )
          if at_location(self.context, fragment).allows_type(kind, branch_path) {
            allowed = true
            break
          }
        }
        if !allowed {
          return false
        }
      }
    }
  }
  true
}

///|
fn Resolved::only(self : Resolved, kind : String) -> Bool {
  self.allows(kind) &&
  ["null", "boolean", "integer", "number", "string", "array", "object"].all(other => {
    other == kind ||
    (kind == "number" && other == "integer") ||
    !self.allows(other)
  })
}

///|
fn Resolved::unique_shape(
  self : Resolved,
  kind : String,
) -> Array[SchemaLocation] {
  let result = []
  for source in self.sources {
    for option in ["anyOf", "oneOf"] {
      let matching = []
      for index, branch in source.node.get(option).list() {
        let location = source.child(
          branch,
          "/" + option + "/" + index.to_string(),
        )
        let candidate = at_location(self.context, location)
        if candidate.allows(kind) {
          matching.push(candidate)
        }
      }
      if matching.length() == 1 {
        result.append(matching[0].sources)
      }
    }
  }
  result
}

///|
fn Resolved::nested(self : Resolved, key : String) -> Resolved {
  let sources = []
  let object_sources = self.sources.copy()
  object_sources.append(self.unique_shape("object"))
  for source in object_sources {
    if source.node.get("properties").property(key) is Some(value) {
      sources.append(
        schema_sources(
          self.context,
          source.child(value, "/properties/" + escape_pointer(key)),
          [],
        ),
      )
    }
  }
  if sources.is_empty() {
    for source in object_sources {
      for pair in source.node.get("patternProperties").entries() {
        if self.context.patterns.get(pair.0) is Some(pattern) &&
          pattern.execute(key[:]) is Some(_) {
          let path = "/patternProperties/" + escape_pointer(pair.0)
          return at_location(self.context, source.child(pair.1, path))
        }
      }
    }
  }
  if sources.is_empty() {
    for source in object_sources {
      if source.node.property("additionalProperties") is Some(value) {
        sources.append(
          schema_sources(
            self.context,
            source.child(value, "/additionalProperties"),
            [],
          ),
        )
      }
    }
  }
  { context: self.context, sources, }
}

///|
fn Resolved::has_property(self : Resolved, key : String) -> Bool {
  self.sources.any(source => {
    source.node.get("properties").property(key) is Some(_)
  }) ||
  self
  .unique_shape("object")
  .any(source => source.node.get("properties").property(key) is Some(_))
}

///|
fn Resolved::item(self : Resolved) -> Resolved {
  let sources = []
  let arrays = self.sources.copy()
  arrays.append(self.unique_shape("array"))
  if arrays.any(source => source.node.property("prefixItems") is Some(_)) {
    return { context: self.context, sources: [], }
  }
  for source in arrays {
    if source.node.property("items") is Some(value) {
      sources.append(
        schema_sources(self.context, source.child(value, "/items"), []),
      )
    }
  }
  { context: self.context, sources, }
}

///|
fn Resolved::positions(
  self : Resolved,
  _line : Int32,
) -> Array[String] raise TacitError {
  let positions = if is_reading_profile(self.context.root.node) {
    profile_positions(self, [])
  } else {
    self.sources.filter_map(source => position_annotation(self.context, source))
  }
  if positions.get(0) is Some((annotation, path)) {
    let names = annotation.list().filter_map(value => value.text())
    let distinct : Set[String] = Set::from_array(names)
    if names.length() < 2 || names.length() != annotation.list().length() {
      raise SchemaDiagnostic(
        path, "expected an array of at least two property names",
      )
    }
    if distinct.length() != names.length() {
      raise SchemaDiagnostic(path, "property names must be distinct")
    }
    if !self.only("object") {
      raise SchemaDiagnostic(path, "effective schema must allow only object")
    }
    for name in names {
      if !self.has_property(name) {
        raise SchemaDiagnostic(path, "unknown property " + Text(name).json())
      }
      if self.nested(name).allows("object") || self.nested(name).allows("array") {
        raise SchemaDiagnostic(
          path,
          "property " + Text(name).json() + " must disallow containers",
        )
      }
    }
    return names
  }
  []
}

///|
fn check_value(
  value : Value,
  schema : Resolved,
  line : Int32,
) -> Value raise TacitError {
  let kind = value_type(value)
  if !schema.allows(kind) {
    raise Diagnostic(Type, line, None, "unexpected " + kind + " value")
  }
  value
}

///|
fn scalar(
  token : String,
  schema : Resolved,
  line : Int32,
  bracketed : Bool,
) -> Value raise TacitError {
  if starts(token, '"') {
    let value = Text(unquote(token, line))
    return if bracketed { check_value(value, schema, line) } else { value }
  }
  let value = match token {
    "true" => if schema.allows("boolean") { Bool(true) } else { Text(token) }
    "false" => if schema.allows("boolean") { Bool(false) } else { Text(token) }
    "yes" | "on" =>
      if schema.allows("boolean") && !schema.allows("string") {
        Bool(true)
      } else {
        Text(token)
      }
    "no" | "off" =>
      if schema.allows("boolean") && !schema.allows("string") {
        Bool(false)
      } else {
        Text(token)
      }
    "null" => if schema.allows("null") { Null } else { Text(token) }
    _ =>
      if is_number(token) &&
        (
          schema.allows("number") ||
          (schema.allows("integer") && integral_number(token))
        ) {
        Number(token)
      } else {
        Text(token)
      }
  }
  check_value(value, schema, line)
}

///|
fn literal_for(text : String, schema : Resolved) -> Bool {
  (is_number(text) && schema.allows("integer")) ||
  (text == "null" && schema.allows("null")) ||
  ((text == "true" || text == "false") && schema.allows("boolean"))
}
