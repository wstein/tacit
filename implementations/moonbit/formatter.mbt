///|
fn format_notes(
  schema : Resolved,
  indent : Int32,
  state : FormatState,
) -> Array[String] {
  let notes = []
  if !state.enabled("comments") {
    return notes
  }
  for keyword in ["title", "description"] {
    if schema.keyword(keyword) is Text(text) {
      let text = text
        .replace_all(old="\r\n", new="\n")
        .replace_all(old="\r", new="\n")
        .trim()
        .to_owned()
      if text == "" {
        continue
      }
      for line in text.split("\n") {
        let line = safe_comment(line.trim_end().to_owned())
        notes.push(pad(indent, if line == "" { "#" } else { "# " + line }))
      }
    }
  }
  notes
}

///|
fn format_key(key : String, schema : Resolved, state : FormatState) -> String {
  if key == "$schema" &&
    state.path == "" &&
    state.enabled("compact") &&
    schema.has_property(key) {
    return key
  }
  let token = if literal_for(key, schema) || boolean_alias_for(key, schema) {
    quote_text(key)
  } else {
    key_token(key)
  }
  let add_colon = key != "$schema" &&
    (
      state.writer.key_colon == Prefer ||
      (state.writer.key_colon == Maps && !schema.has_property(key))
    )
  token + (if add_colon { ":" } else { "" })
}

///|
fn format_inline(
  value : Value,
  schema : Resolved,
  head : String,
  state : FormatState,
) -> String? {
  let layout = state.layout()
  if (layout != "auto" && layout != "inline") || state.commented_children() {
    return None
  }
  match value {
    List(_) if layout == "inline" ||
      state.settings
      .get("inlineLists")
      .unwrap_or(Bool(state.enabled("compact"))) ==
      Bool(true) => {
      let options = { ..state.writer, inline_lists: true, }
      for separator in [options.list_separator, Space] {
        if inline_form(value, schema, { ..options, list_separator: separator, })
          is Some(text) &&
          state.list_fits(head + text) {
          return Some(text)
        }
      }
      None
    }
    Object(entries) if !entries.is_empty() &&
      (
        layout == "inline" ||
        state.settings
        .get("inlineMaps")
        .unwrap_or(Bool(state.enabled("compact"))) ==
        Bool(true)
      ) &&
      (
        state.configured_text("packing") != "records" ||
        layout == "inline" ||
        state.enabled("inlineMaps")
      ) &&
      (!schema.allows("string") || entries.length() > 1) &&
      entries.all(pair => {
        is_scalar(pair.1) &&
        format_notes(schema.nested(pair.0), 0, state).is_empty()
      }) => {
      let positional = try !schema.positions(1).is_empty() catch {
        _ => false
      }
      let shorthand = schema.keyword("x-tacit-schema-syntax") ==
        Text("subschema")
      let explicit = state.configured_text("assignmentSeparator") == "equals" ||
        (state.enabled("compact") && !state.configured) ||
        schema.allows("string") ||
        (positional && !schema.has_property(entries[0].0)) ||
        entries.any(pair => {
          key_token(pair.0) != pair.0 ||
          (shorthand && !schema.has_property(pair.0))
        })
      let text = entries
        .map(pair => {
          let (key, value) = pair
          let token = emit_scalar(
            value,
            schema.nested(key),
            state.writer,
            Assigned,
          )
          let token = if !explicit &&
            value is Text(text) &&
            token == text &&
            text.contains("=") {
            quote_text(text)
          } else {
            token
          }
          key_token(key) + (if explicit { "=" } else { " " }) + token
        })
        .join(" ")
      if state.fits(head + text) {
        Some(text)
      } else {
        None
      }
    }
    _ => None
  }
}

///|
fn format_nested_bracket(value : Value, separator : String) -> String {
  match value {
    List(items) =>
      "[" +
      items.map(item => format_nested_bracket(item, separator)).join(separator) +
      "]"
    Object(entries) =>
      "{" +
      entries
      .map(pair => {
        let key = if pair.0 != "" && !starts(pair.0, '#') && bare_token(pair.0) {
          pair.0
        } else {
          quote_text(pair.0)
        }
        key + ": " + format_nested_bracket(pair.1, separator)
      })
      .join(", ") +
      "}"
    Text(text) if text != "" &&
      !starts(text, '#') &&
      bare_token(text) &&
      !is_number(text) &&
      !leading_zero(text) &&
      !["true", "false", "null"].contains(text) => text
    Text(text) => quote_text(text)
    _ => value.json()
  }
}

///|
fn positional_prefix(
  value : Value,
  schema : Resolved,
  state : FormatState,
) -> Array[String] raise TacitError {
  if !(value is Object(_)) {
    return []
  }
  let entries = value.entries()
  let scoped = state.local_format(schema)
  let mode = state.layout()
  let fallback = scoped
    .get("positional")
    .unwrap_or(Bool(state.enabled("positional")))
  if ["named", "block"].contains(mode) ||
    !state.explicit_positional.unwrap_or(
      mode == "positional" || fallback == Bool(true),
    ) {
    return []
  }
  let fields = schema.positions(1)
  if fields.is_empty() || fields.length() > entries.length() {
    return []
  }
  for i, key in fields {
    if entries[i].0 != key ||
      !is_scalar(entries[i].1) ||
      !format_notes(schema.nested(key), 0, state).is_empty() ||
      state.descend(key).comment_before() {
      return []
    }
  }
  fields
}

///|
fn positional_descendant(
  value : Value,
  schema : Resolved,
  state : FormatState,
) -> Bool raise TacitError {
  match value {
    Object(entries) =>
      for pair in entries {
        let nested = schema.nested(pair.0)
        let child = state.descend(pair.0)
        if !positional_prefix(pair.1, nested, child).is_empty() ||
          positional_descendant(pair.1, nested, child) {
          return true
        }
      }
    List(items) =>
      for index, item in items {
        if positional_descendant(
            item,
            schema.item(),
            state.descend(index.to_string()),
          ) {
          return true
        }
      }
    _ => ()
  }
  false
}

///|
fn typed_bracket_eligible(value : Value, schema : Resolved) -> Bool {
  if !schema.allows(value_type(value)) {
    return false
  }
  match value {
    Object(entries) =>
      entries.all(pair => typed_bracket_eligible(pair.1, schema.nested(pair.0)))
    List(items) => {
      let item = schema.item()
      items.all(value => typed_bracket_eligible(value, item))
    }
    _ => true
  }
}

///|
fn format_bracket(
  value : Value,
  schema : Resolved,
  head : String,
  state : FormatState,
) -> String? raise TacitError {
  let nested = state.configured_text("inlineContainers") == "bracketed" &&
    !state.enabled("comments") &&
    (value is List(_) || value is Object(_)) &&
    typed_bracket_eligible(value, schema)
  if state.source_comments ||
    !(state.writer.flat_brackets || nested) ||
    state.block_current ||
    !["auto", "inline"].contains(state.layout()) ||
    state.has_descendant_layout(["auto", "inline"]) ||
    positional_descendant(value, schema, state) {
    return None
  }
  let token = if nested {
    Some(
      format_nested_bracket(
        value,
        if state.writer.list_separator == CommaSpace {
          ", "
        } else {
          " "
        },
      ),
    )
  } else {
    flat_bracket(value, schema, state.writer)
  }
  token.filter(text => {
    (head + text).to_array().length().to_int64() <=
    state.line_width.unwrap_or(100L)
  })
}

///|
fn positional_collision(text : String, schema : Resolved) -> Bool {
  let first = text.split(" ").next().map(word => word.to_owned()).unwrap_or("")
  schema.has_property(remove_suffix_colon(first))
}

///|
fn remove_suffix_colon(text : String) -> String {
  let chars = text.to_array()
  if chars.last() == Some(':') {
    slice(chars, 0, chars.length() - 1)
  } else {
    text
  }
}

///|
fn positional_token(
  value : Value,
  token : String,
  comma : Bool,
  collision : Bool,
) -> String {
  if value is Text(text) &&
    token == text &&
    (
      collision ||
      token.contains("=") ||
      needs_boundary_quote(token, false) ||
      token.has_prefix(",") ||
      token.has_suffix(",") ||
      (comma && (token.contains(", ") || token.contains("\""))) ||
      (!comma && token.contains(" "))
    ) {
    quote_text(text)
  } else {
    token
  }
}

///|
fn format_positional(
  value : Value,
  schema : Resolved,
  indent : Int32,
  head : String,
  state : FormatState,
) -> Array[String]? raise TacitError {
  let fields = positional_prefix(value, schema, state)
  if fields.is_empty() {
    return None
  }
  let entries = value.entries()
  let space_tokens = []
  let comma_tokens = []
  let mut saves_quotes = false
  let mut embedded_separator = false
  for i, key in fields {
    let v = entries[i].1
    let token = emit_scalar(v, schema.nested(key), state.writer, Member)
    let collision = i == 0 && schema.has_property(remove_suffix_colon(token))
    let words = positional_token(v, token, false, collision)
    let phrases = positional_token(
      v,
      token,
      true,
      collision || (i == 0 && positional_collision(token + ",", schema)),
    )
    if v is Text(text) {
      saves_quotes = saves_quotes ||
        (text.contains(" ") && phrases == text && words != text)
      embedded_separator = embedded_separator || text.contains(", ")
    }
    space_tokens.push(words)
    comma_tokens.push(phrases)
  }
  let comma = comma_tokens.join(", ")
  let separator = state
    .local_format(schema)
    .get("positionalSeparator")
    .unwrap_or(Text(state.configured_text("positionalSeparator")))
  let preferred = separator == Text("comma") ||
    (separator == Text("auto") && saves_quotes && !embedded_separator)
  let token = if preferred && state.fits(head + comma) {
    comma
  } else {
    space_tokens.join(" ")
  }
  if positional_collision(token, schema) || !state.fits(head + token) {
    return None
  }
  Some(
    [
      head + token,
      ..format_fields(
        entries[fields.length():].to_owned(),
        schema,
        indent + 2,
        state,
      ),
    ],
  )
}

///|
fn schema_type_words(value : Value, multiple_only : Bool) -> String? {
  if !multiple_only &&
    value is Text(type_name) &&
    schema_types.contains(type_name) {
    return Some(type_name)
  }
  let members = value.list()
  if members.length() < 2 {
    return None
  }
  let words = members.filter_map(item => item.text())
  if words.length() != members.length() ||
    !words.all(word => schema_types.contains(word)) {
    return None
  }
  Some(
    words
    .map(word => if word == "null" { quote_text(word) } else { word })
    .join(" "),
  )
}

///|
fn schema_enum_words(
  value : Value,
  schema : Resolved,
  state : FormatState,
) -> String? {
  let members = value.list()
  if members.is_empty() || !members.all(is_scalar) {
    return None
  }
  let untyped = effective(schema.context, Null)
  Some(
    members
    .map(item => emit_scalar(item, untyped, state.writer, Assigned))
    .join(" "),
  )
}

///|
fn format_shorthand(
  value : Value,
  schema : Resolved,
  indent : Int32,
  head : String,
  state : FormatState,
) -> Array[String]? raise TacitError {
  if !state.enabled("compact") ||
    state.layout() == "block" ||
    state.commented_children() {
    return None
  }
  match schema.keyword("x-tacit-schema-syntax") {
    Text("subschema") => {
      let entries = value.entries()
      guard entries.get(0) is Some((key, initial)) &&
        ["type", "enum"].contains(key) else {
        return None
      }
      if !format_notes(schema.nested(key), 0, state).is_empty() ||
        state.descend(key).layout() == "block" ||
        state.descend(key).commented_children() {
        return None
      }
      let token = if key == "type" {
        schema_type_words(initial, false)
      } else {
        schema_enum_words(initial, schema, state).map(words => "enum " + words)
      }
      guard token is Some(words) && state.fits(head + words) else {
        return None
      }
      let rest = entries[1:].to_owned()
      if key == "type" &&
        state.configured_text("schemaKeywordPacking") == "inline" &&
        rest.all(pair => {
          pair.0 != "type" &&
          key_token(pair.0) == pair.0 &&
          is_scalar(pair.1) &&
          format_notes(schema.nested(pair.0), 0, state).is_empty()
        }) {
        let packed = head +
          words +
          rest
          .map(pair => {
            " " +
            pair.0 +
            "=" +
            emit_scalar(pair.1, schema.nested(pair.0), state.writer, Assigned)
          })
          .join("")
        if state.fits(packed) {
          return Some([packed])
        }
      }
      Some([head + words, ..format_fields(rest, schema, indent + 2, state)])
    }
    Text("type") =>
      schema_type_words(value, true)
      .filter(token => state.fits(head + token))
      .map(token => [head + token])
    Text("enum") =>
      schema_enum_words(value, schema, state)
      .filter(token => state.fits(head + token))
      .map(token => [head + token])
    _ => None
  }
}

///|
fn format_markers(schema : Resolved, state : FormatState) -> Bool {
  let mode = state.layout()
  schema.item().only("object") &&
  (
    mode == "markers" ||
    (
      !["block", "groups", "table", "nested-table"].contains(mode) &&
      state.writer.markers
    )
  )
}

///|
fn explicit_empty(state : FormatState) -> Bool {
  match state.settings.get("emptyCollections") {
    Some(Text("explicit")) => true
    Some(Text("implicit-when-safe")) => false
    _ => state.enabled("compact") || state.configured
  }
}

///|
fn write_format_member(
  key : String,
  value : Value,
  parent : Resolved,
  indent : Int32,
  state : FormatState,
) -> Array[String] raise TacitError {
  let schema = parent.nested(key)
  let name = pad(indent, format_key(key, parent, state))
  let state = state.descend(key)
  let head = name + " "
  if format_shorthand(value, schema, indent, head, state) is Some(lines) {
    return lines
  }
  if format_positional(value, schema, indent, head, state) is Some(lines) {
    return lines
  }
  if format_table(value, schema, indent + 2, state) is Some(lines) {
    return [name, ..lines]
  }
  if !(value is List(items) &&
    !items.is_empty() &&
    format_markers(schema, state)) &&
    format_bracket(value, schema, head, state) is Some(text) {
    return [head + text]
  }
  if format_inline(value, schema, head, state) is Some(text) {
    return [head + text]
  }
  if text_block(value, schema) is Some(lines) {
    return [
      name,
      ..lines.map(line => if line == "" { "" } else { pad(indent + 2, line) }),
    ]
  }
  match value {
    Object(entries) if !entries.is_empty() => {
      let nested = write_format(value, schema, indent + 2, {
        ..state,
        block_current: true,
      })
      let first = trim_spaces(nested[0])
      if state.enabled("compact") &&
        state.settings.get("inlineMaps") != Some(Bool(false)) &&
        state.layout() != "block" &&
        !state.commented_children() &&
        nested.length() > 1 &&
        packed_string(first) &&
        state.fits(head + first) {
        [head + first, ..nested[1:]]
      } else {
        [name, ..nested]
      }
    }
    List(items) if !items.is_empty() =>
      [
        name,
        ..write_format(value, schema, indent + 2, {
          ..state,
          block_current: true,
        }),
      ]
    Object([]) if schema.allows("object") && !explicit_empty(state) => [name]
    List([]) if schema.allows("array") &&
      !schema.allows("object") &&
      !explicit_empty(state) => [name]
    Text("") if schema.only("string") => [name]
    _ => [head + emit_scalar(value, schema, state.writer, Member)]
  }
}

///|
fn flush_packed(
  out : Array[String],
  pending : Array[(String, Array[String])],
  indent : Int32,
) -> Unit {
  if pending.length() == 1 {
    out.append(pending[0].1)
  } else if !pending.is_empty() {
    out.push(pad(indent, pending.map(field => field.0).join(" ")))
  }
  pending.clear()
}

///|
fn format_fields(
  entries : Array[(String, Value)],
  schema : Resolved,
  indent : Int32,
  state : FormatState,
) -> Array[String] raise TacitError {
  let out = []
  let pending = []
  let pack = (
      state.enabled("compact") || (state.record && state.enabled("inlineMaps"))
    ) &&
    !["block", "named", "positional"].contains(state.layout()) &&
    (state.configured_text("packing") != "records" || state.record)
  let mut width = indent.to_int64()
  for pair in entries {
    let (key, value) = pair
    let field = schema.nested(key)
    let notes = format_notes(field, indent, state)
    let ordinary = [
      ..notes,
      ..write_format_member(key, value, schema, indent, state),
    ]
    if pack &&
      notes.is_empty() &&
      key_token(key) == key &&
      is_scalar(value) &&
      !state.descend(key).comment_before() {
      let token = key + "=" + emit_scalar(value, field, state.writer, Assigned)
      let size = token.to_array().length().to_int64()
      let next = width + size + (if pending.is_empty() { 0L } else { 1L })
      if !pending.is_empty() &&
        next > state.line_width.unwrap_or(9007199254740991L) {
        flush_packed(out, pending, indent)
        width = indent.to_int64() + size
      } else {
        width = next
      }
      pending.push((token, ordinary))
    } else {
      flush_packed(out, pending, indent)
      out.append(ordinary)
      width = indent.to_int64()
    }
  }
  flush_packed(out, pending, indent)
  out
}

///|
fn marked_schema_ref(
  value : Value,
  schema : Resolved,
  indent : Int32,
  state : FormatState,
) -> String? {
  if value is Object([("$ref", Text(reference))]) &&
    state.enabled("compact") &&
    schema.keyword("x-tacit-schema-syntax") == Text("subschema") &&
    state.layout() != "block" &&
    !state.commented_children() &&
    simple_word(reference) &&
    !starts(reference, '#') &&
    !reference.has_suffix(":") &&
    !reference.contains("=") &&
    (
      reference.contains("#") ||
      reference.contains("/") ||
      reference.contains(":")
    ) &&
    format_notes(schema.nested("$ref"), 0, state).is_empty() {
    let line = pad(indent, "- " + reference)
    if state.fits(line) {
      return Some(line)
    }
  }
  None
}

///|
fn format_marked(
  items : Array[Value],
  schema : Resolved,
  indent : Int32,
  state : FormatState,
) -> Array[String] raise TacitError {
  let out = []
  for index, item in items {
    let child = state.descend(index.to_string())
    match item {
      Object(entries) if !entries.is_empty() => {
        let child = { ..child, record: true, }
        if marked_schema_ref(item, schema, indent, child) is Some(reference) {
          out.push(reference)
          continue
        }
        let lines = write_format(item, schema, indent + 2, child)
        let mut first = 0
        while first < lines.length() && starts(trim_spaces(lines[first]), '#') {
          first += 1
        }
        let text = trim_spaces(lines[first])
        if schema.allows("object") &&
          !schema.allows("string") &&
          !(lines.length() == first + 1 && starts(text, '"') && json_shape(text)) {
          out.append(lines[0:first])
          out.push(pad(indent, "- " + text))
          out.append(lines[first + 1:])
        } else {
          out.push(pad(indent, "-"))
          out.append(lines)
        }
      }
      _ =>
        if format_bracket(item, schema, pad(indent, "- "), child) is Some(token) {
          out.push(pad(indent, "- " + token))
        } else if item is List(values) && !values.is_empty() {
          out.push(pad(indent, "-"))
          out.append(write_format(item, schema, indent + 2, child))
        } else if (
            item == List([]) &&
            schema.allows("array") &&
            !schema.allows("object")
          ) ||
          (item == Text("") && schema.only("string")) {
          out.push(pad(indent, "-"))
        } else {
          out.push(
            pad(indent, "- " + emit_scalar(item, schema, state.writer, Member)),
          )
        }
    }
  }
  out
}

///|
fn scope_without_notes(state : FormatState) -> FormatState {
  let settings = state.settings.copy()
  settings["comments"] = Bool(false)
  { ..state, settings, }
}

///|
fn wrap_format_words(
  words : Array[String],
  indent : Int32,
  width : Int64,
) -> Array[String] {
  let lines = []
  let mut pending = []
  let mut used = indent.to_int64()
  for token in words {
    let size = display_width(token).to_int64()
    let next = used + size + (if pending.is_empty() { 0L } else { 1L })
    if !pending.is_empty() && next > width {
      lines.push(pad(indent, pending.join(" ")))
      pending = [token]
      used = indent.to_int64() + size
    } else {
      pending.push(token)
      used = next
    }
  }
  if !pending.is_empty() {
    lines.push(pad(indent, pending.join(" ")))
  }
  lines
}

///|
fn write_format(
  value : Value,
  schema : Resolved,
  indent : Int32,
  state : FormatState,
) -> Array[String] raise TacitError {
  if format_table(value, schema, indent, state) is Some(lines) {
    return lines
  }
  if !(value is List(_) && format_markers(schema, state)) &&
    format_bracket(value, schema, pad(indent, ""), state) is Some(token) {
    return [pad(indent, token)]
  }
  match value {
    Object(entries) if !entries.is_empty() =>
      format_fields(entries, schema, indent, state)
    List(items) if !items.is_empty() => {
      let item = schema.item()
      if format_markers(schema, state) {
        return format_marked(items, item, indent, state)
      }
      if !schema.allows("object") &&
        item.only("object") &&
        items.all(v => v is Object(entries) && !entries.is_empty()) {
        let out = []
        for index, value in items {
          let row = { ..state.descend(index.to_string()), record: true, }
          let row = if index > 0 { scope_without_notes(row) } else { row }
          let fields = write_format(value, item, indent, row)
          if index > 0 {
            out.push("")
          }
          out.push(fields[0])
          let packed = packed_string(trim_spaces(fields[0]))
          for line in fields[1:] {
            out.push(if packed && line != "" { "  " + line } else { line })
          }
        }
        out
      } else if !schema.allows("object") &&
        !item.only("object") &&
        items.all(is_scalar) {
        let words = items.map(value => {
          emit_scalar(value, item, state.writer, Line)
        })
        if state.list_width is Some(width) &&
          !state.commented_children() &&
          !item.allows("string") &&
          !item.allows("object") &&
          !item.allows("array") &&
          words.all(simple_word) {
          wrap_format_words(words, indent, width)
        } else {
          words.map(word => pad(indent, word))
        }
      } else if !schema.allows("object") &&
        item.only("array") &&
        !item.item().allows("object") &&
        !item.item().allows("array") &&
        items.all(value => {
          value is List(row) && !row.is_empty() && row.all(is_scalar)
        }) {
        let rows = items.map(value => {
          let parts = value.list()
          let cells = parts.map(cell => {
            format_cell(cell, item.item(), state, false)
          })
          if header_like(cells[0] + " ") && parts[0] is Text(text) {
            cells[0] = quote_text(text)
          }
          cells
        })
        let lines = alignment(rows, indent)
        if lines.all(line => state.fits(line)) {
          lines
        } else {
          format_marked(items, item, indent, state)
        }
      } else {
        format_marked(items, item, indent, state)
      }
    }
    _ =>
      write_block(value, schema, indent, {
        ..state.writer,
        tables: false,
        markers: false,
        flat_brackets: false,
      })
  }
}

///|
fn validate_format_tree(
  value : Value,
  schema : Resolved,
  state : FormatState,
) -> Unit raise TacitError {
  ignore(state.local_format(schema))
  match value {
    Object(entries) =>
      for pair in entries {
        validate_format_tree(
          pair.1,
          schema.nested(pair.0),
          state.descend(pair.0),
        )
      }
    List(items) =>
      for i, item in items {
        validate_format_tree(item, schema.item(), state.descend(i.to_string()))
      }
    _ => ()
  }
}

///|
/// Encode with the full formatter. Sidecar options override schema defaults,
/// and explicit overrides take precedence over both.
pub fn format_encode(
  value : Value,
  schema~ : Value = Null,
  registry~ : Array[Value] = [],
  draft~ : String = "",
  options~ : FormatOptions = FormatOptions::default(),
) -> Result[String, TacitError] {
  Ok(format_encoded(value, schema, registry, draft, options, Set::new(), false)) catch {
    failure => Err(failure)
  }
}

///|
fn format_encoded(
  value : Value,
  schema : Value,
  registry : Array[Value],
  draft : String,
  options : FormatOptions,
  comment_boundaries : Set[String],
  source_comments : Bool,
) -> String raise TacitError {
  let state = {
    ..format_state(schema, value, options),
    comment_boundaries,
    source_comments,
  }
  let resolved = effective(schema_context(schema, registry, draft~), schema)
  validate_for_write(value, resolved)
  validate_format_tree(value, resolved, state)
  let lines = write_format(value, resolved, 0, state)
  let selected = format_table(value, resolved, 0, state) is Some(_) ||
    format_bracket(value, resolved, "", state) is Some(_)
  let body = match value {
    Object([]) if resolved.allows("object") && !explicit_empty(state) => [""]
    Text(text) if json_shape(text) || header_like(text) => [quote_text(text)]
    Text(_) => text_block(value, resolved).unwrap_or(lines)
    List(items) if !items.is_empty() &&
      !selected &&
      ambiguous_root(lines, resolved) =>
      [bracket_form(value, resolved, state.writer)]
    Object(entries) if !entries.is_empty() &&
      !selected &&
      ambiguous_root(lines, resolved) =>
      [bracket_form(value, resolved, state.writer)]
    _ => lines
  }
  [
    ..write_header(resolved, state.writer),
    ..format_notes(resolved, 0, state),
    ..quote_root_array_opener(value, body),
  ].join("\n") +
  "\n"
}

///|
fn safe_comment(text : String) -> String {
  let out = StringBuilder::new()
  let hex = "0123456789abcdef".to_array()
  for char in text.iter() {
    if control(char) && char != '\t' {
      let code = char.to_int()
      out.write_string("\\u00")
      out.write_char(hex[code / 16])
      out.write_char(hex[code % 16])
    } else {
      out.write_char(char)
    }
  }
  out.to_string()
}

///|
fn FormatState::list_fits(self : FormatState, text : String) -> Bool {
  self.list_width
  .map(width => display_width(text).to_int64() <= width)
  .unwrap_or(true) &&
  self.fits(text)
}
