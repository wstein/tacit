///|
let profile_key : String = "x-tacit-profile"

///|
let positional_key : String = "x-tacit-positional"

///|
fn is_reading_profile(node : Value) -> Bool {
  node.property(profile_key) is Some(_)
}

///|
fn registry_alias(value : Value) -> (String, Value)? {
  match value {
    List([Text(uri), target]) => Some((uri, target))
    _ => None
  }
}

///|
fn profile_location_key(location : SchemaLocation) -> String {
  location.resource + "#" + location.path
}

///|
fn profile_targets(
  context : SchemaContext,
  imported : SchemaLocation,
) -> Map[String, SchemaLocation] {
  let targets : Map[String, SchemaLocation] = {}
  let pending = [imported]
  while pending.pop() is Some(location) {
    let relative = location.path[imported.path.length():].to_owned()
    if targets.contains(relative) {
      continue
    }
    targets[relative] = location
    pending.append(schema_children(location))
    for target in inherited_references(context, location) {
      let prefix = imported.path
      if target.path == prefix || target.path.has_prefix(prefix + "/") {
        let path = target.path[prefix.length():].to_owned()
        if path != "" && follow_schema_pointer(imported, path) == target {
          pending.push(target)
        }
      }
    }
  }
  targets
}

///|
fn follow_schema_pointer(
  root : SchemaLocation,
  pointer : String,
) -> SchemaLocation {
  let mut location = root
  let segments = pointer.split("/").map(segment => segment.to_owned()).collect()
  for i in 1..<segments.length() {
    let key = segments[i]
      .replace_all(old="~1", new="/")
      .replace_all(old="~0", new="~")
    location = location.child(
      pointer_child(location.node, key),
      "/" + segments[i],
    )
  }
  location
}

///|
fn install_reading_profile(
  context : SchemaContext,
) -> SchemaContext raise TacitError {
  let root = context.root
  if !is_reading_profile(root.node) {
    return context
  }
  let allowed = [
    "$schema", "$id", "id", "$comment", "title", "description", "allOf", profile_key,
    "x-tacit-format",
  ]
  for pair in root.node.entries() {
    if !allowed.contains(pair.0) {
      raise SchemaDiagnostic(
        "/" + escape_pointer(pair.0),
        "a reading profile cannot add schema assertions",
      )
    }
  }
  let reading = match root.node.get(profile_key).entries() {
    [("reading", Object(_) as reading)] => reading
    _ =>
      raise SchemaDiagnostic(
        "/x-tacit-profile", "expected a reading overlay map",
      )
  }
  let reference = match root.node.get("allOf") {
    List([Object([("$ref", Text(reference))])]) if reference != "" => reference
    _ =>
      raise SchemaDiagnostic(
        "/allOf", "expected one reference to a schema resource root",
      )
  }
  if reference
    .split("#")
    .map(part => part.to_owned())
    .collect()
    .get(1)
    .unwrap_or("") !=
    "" {
    raise SchemaDiagnostic(
      "/allOf", "expected one reference to a schema resource root",
    )
  }
  let address = same_resource(resolve_uri(root.resource, reference))
  guard context.resources.get(address) is Some(imported) &&
    imported.node is Object(_) else {
    raise SchemaDiagnostic(
      "/allOf/0/$ref", "imported schema resource is missing",
    )
  }
  if is_reading_profile(imported.node) {
    raise SchemaDiagnostic("/allOf/0/$ref", "cannot import a reading profile")
  }
  if root.draft != imported.draft {
    raise SchemaDiagnostic(
      "/allOf/0/$ref", "profile and imported schema must use the same draft",
    )
  }

  let context = { ..context, dynamic_root: imported.resource, }
  let targets = profile_targets(context, imported)
  let overlays = []
  for pair in reading.entries() {
    let pointer = "/x-tacit-profile/reading/" + escape_pointer(pair.0)
    guard targets.get(pair.0) is Some(target) else {
      raise SchemaDiagnostic(
        pointer, "overlay pointer must select a schema object",
      )
    }
    let fields = match pair.1.entries() {
      [(keyword, fields)] if keyword == positional_key => fields
      _ => raise SchemaDiagnostic(pointer, "expected only x-tacit-positional")
    }
    if target.node.property(positional_key) is Some(existing) &&
      existing != fields {
      let declaration = target.path + "/" + positional_key
      raise SchemaDiagnostic(
        pointer,
        "conflicting positional declaration at " + declaration,
      )
    }
    context.overlays[profile_location_key(target)] = (
      fields,
      pointer + "/" + positional_key,
    )
    overlays.push(target)
  }
  for target in overlays {
    ignore(at_location(context, target).positions(1))
  }
  context
}

///|
fn check_profile_header(
  context : SchemaContext,
  reference : String,
) -> Unit raise TacitError {
  let selected = schema_reference(context, context.root, reference, false)
  let profile_selected = selected
    .map(location => is_reading_profile(location.node))
    .unwrap_or(false)
  if (is_reading_profile(context.root.node) || profile_selected) &&
    selected != Some(context.root) {
    raise SchemaDiagnostic(
      "/$schema", "header and supplied schema must select the same reading profile",
    )
  }
}

///|
fn position_annotation(
  context : SchemaContext,
  source : SchemaLocation,
) -> (Value, String)? {
  match context.overlays.get(profile_location_key(source)) {
    Some(annotation) => Some(annotation)
    None =>
      source.node
      .property(positional_key)
      .map(fields => (fields, source.path + "/" + positional_key))
  }
}

///|
fn check_position_conflicts(
  positions : Array[(Value, String)],
) -> Unit raise TacitError {
  if positions.get(0) is Some((fields, pointer)) {
    for pair in positions[1:] {
      if pair.0 != fields {
        raise SchemaDiagnostic(
          pair.1,
          "conflicting positional declaration at " + pointer,
        )
      }
    }
  }
}

///|
fn profile_positions(
  schema : Resolved,
  seen : Array[Array[SchemaLocation]],
) -> Array[(Value, String)] raise TacitError {
  if seen.contains(schema.sources) {
    return []
  }
  let visited = [..seen, schema.sources]
  let positions = schema.sources.filter_map(source => {
    position_annotation(schema.context, source)
  })
  for source in schema.sources {
    for keyword in ["anyOf", "oneOf"] {
      let branches = []
      for index, value in source.node.get(keyword).list() {
        let path = "/" + keyword + "/" + index.to_string()
        let child = at_location(schema.context, source.child(value, path))
        if child.allows("object") {
          branches.push(child)
        }
      }
      let declarations = []
      for branch in branches {
        declarations.append(profile_positions(branch, visited))
      }
      check_position_conflicts(declarations)
      if branches.length() == 1 {
        positions.append(declarations)
      }
    }
  }
  check_position_conflicts(positions)
  positions
}
