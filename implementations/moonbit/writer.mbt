///|
#derive(Eq)
pub(all) enum KeyColon {
  Bare
  Prefer
  Maps
}

///|
#derive(Eq)
pub(all) enum BooleanStyle {
  TrueFalse
  YesNo
  OnOff
}

///|
#derive(Eq)
pub(all) enum ListSeparator {
  Auto
  Space
  CommaSpace
}

///|
pub(all) struct WriteOptions {
  key_colon : KeyColon
  boolean_style : BooleanStyle
  list_separator : ListSeparator
  markers : Bool
  inline_lists : Bool
  inline_maps : Bool
  flat_brackets : Bool
  tables : Bool
  schema_ref : String?
}

///|
pub fn WriteOptions::default() -> WriteOptions {
  {
    key_colon: Bare,
    boolean_style: TrueFalse,
    list_separator: Auto,
    markers: false,
    inline_lists: false,
    inline_maps: false,
    flat_brackets: false,
    tables: false,
    schema_ref: None,
  }
}

///|
#derive(Eq)
priv enum Position {
  Line
  Member
  Cell
  Inline
  Bracket
  Assigned
}

///|
fn is_scalar(value : Value) -> Bool {
  !(value is List(_) || value is Object(_))
}

///|
fn quote_text(text : String) -> String {
  let quoted = Text(text).json()
  if !quoted.to_array().any(c => c.to_int() == 127) {
    return quoted
  }
  let output = StringBuilder::new()
  for char in quoted.to_array() {
    if char.to_int() == 127 {
      output.write_string("\\u007f")
    } else {
      output.write_char(char)
    }
  }
  output.to_string()
}

///|
fn header_like(text : String) -> Bool {
  text.has_prefix("$schema ") || text.has_prefix("$schema: ")
}

///|
fn boolean_alias_for(text : String, schema : Resolved) -> Bool {
  ["yes", "no", "on", "off"].contains(text) &&
  schema.allows("boolean") &&
  !schema.allows("string")
}

///|
fn json_shape(text : String) -> Bool {
  if is_number(text) || ["null", "true", "false"].contains(text) {
    return true
  }
  try {
    ignore(@json.parse(text))
    true
  } catch {
    _ => false
  }
}

///|
fn simple_word(text : String) -> Bool {
  text != "" &&
  !starts(text, '"') &&
  !is_open(text) &&
  !text.contains(" ") &&
  !text.to_array().any(control)
}

///|
fn needs_boundary_quote(text : String, only_unclosed : Bool) -> Bool {
  let chars = text.to_array()
  for i, char in chars {
    if opening(char) && (i == 0 || chars[i - 1] == ' ' || chars[i - 1] == '=') {
      if !only_unclosed {
        return true
      }
      let mut depth = 0
      let mut quoted = false
      let mut escaped = false
      for token in chars[i:] {
        if escaped {
          escaped = false
        } else if quoted && token == '\\' {
          escaped = true
        } else if token == '"' {
          quoted = !quoted
        } else if !quoted {
          if opening(token) {
            depth += 1
          }
          if closing(token) {
            depth -= 1
          }
          if depth == 0 {
            break
          }
        }
      }
      if depth != 0 {
        return true
      }
    }
  }
  false
}

///|
fn key_token(key : String) -> String {
  if ["", "-", "$schema"].contains(key) ||
    (key != ":" && key.has_suffix(":")) ||
    key
    .to_array()
    .get(0)
    .map(c => "#\"[{(".contains(c.to_string()))
    .unwrap_or(false) ||
    key.to_array().any(c => protected_space(c) || control(c) || c == '=') ||
    ["[\"", "{\"", "(\""].any(prefix => key.contains(prefix)) {
    quote_text(key)
  } else {
    key
  }
}

///|
fn bare_token(text : String) -> Bool {
  !text
  .to_array()
  .any(c => {
    protected_space(c) || control(c) || "[]{}()=,:\"".contains(c.to_string())
  })
}

///|
fn emit_scalar(
  value : Value,
  schema : Resolved,
  options : WriteOptions,
  position : Position,
) -> String {
  match value {
    Bool(flag) if !schema.allows("string") && position != Bracket =>
      match options.boolean_style {
        TrueFalse => value.json()
        YesNo => if flag { "yes" } else { "no" }
        OnOff => if flag { "on" } else { "off" }
      }
    Text(text) => {
      let container = schema.allows("array") || schema.allows("object")
      let quote = ["", "-"].contains(text) ||
        edge_space(text) ||
        text
        .to_array()
        .get(0)
        .map(c => "\"=#".contains(c.to_string()))
        .unwrap_or(false) ||
        text.contains(" #") ||
        text.to_array().any(control) ||
        !schema.allows("string") ||
        literal_for(text, schema) ||
        (is_open(text) && container) ||
        (position == Member && needs_boundary_quote(text, true)) ||
        (schema.allows("object") && packed_string(text)) ||
        (
          (position == Line || position == Cell || position == Inline) &&
          text.has_prefix("- ")
        ) ||
        (position == Line && header_like(text)) ||
        (
          position == Cell &&
          (text.contains("  ") || needs_boundary_quote(text, false))
        ) ||
        (position == Bracket && !bare_token(text)) ||
        (
          position == Assigned &&
          (
            text.contains(" ") ||
            text.contains("\"") ||
            needs_boundary_quote(text, false)
          )
        )
      if quote {
        quote_text(text)
      } else {
        text
      }
    }
    _ => value.json()
  }
}

///|
fn packed_string(text : String) -> Bool {
  try assignments(text, 1).length() > 1 catch {
    _ => false
  }
}

///|
fn leading_zero(text : String) -> Bool {
  let chars = text.to_array()
  let first = if starts(text, '-') { 1 } else { 0 }
  chars.get(first) == Some('0') &&
  chars.get(first + 1).map(is_digit).unwrap_or(false)
}

///|
fn bracket_form(
  value : Value,
  schema : Resolved,
  options : WriteOptions,
) -> String {
  match value {
    List(values) =>
      "[" +
      values.map(value => bracket_form(value, schema.item(), options)).join(" ") +
      "]"
    Object(entries) =>
      "{" +
      entries
      .map(pair => {
        let key = if bare_token(pair.0) {
          key_token(pair.0)
        } else {
          quote_text(pair.0)
        }
        key + ": " + bracket_form(pair.1, schema.nested(pair.0), options)
      })
      .join(", ") +
      "}"
    Text(text) if is_number(text) ||
      leading_zero(text) ||
      ["true", "false", "null"].contains(text) => quote_text(text)
    _ => emit_scalar(value, schema, options, Bracket)
  }
}

///|
fn flat_bracket(
  value : Value,
  schema : Resolved,
  options : WriteOptions,
) -> String? {
  if !options.flat_brackets {
    return None
  }
  match value {
    List(items) if !items.is_empty() && items.all(is_scalar) =>
      Some(
        "[" +
        items
        .map(item => emit_scalar(item, schema.item(), options, Bracket))
        .join(" ") +
        "]",
      )
    Object(entries) if !entries.is_empty() &&
      entries.all(pair => {
        is_scalar(pair.1) &&
        key_token(pair.0) == pair.0 &&
        !pair.0.contains(",") &&
        !pair.0.contains(":")
      }) =>
      Some(
        "{" +
        entries
        .map(pair => {
          pair.0 +
          ": " +
          emit_scalar(pair.1, schema.nested(pair.0), options, Bracket)
        })
        .join(", ") +
        "}",
      )
    _ => None
  }
}

///|
fn inline_form(
  value : Value,
  schema : Resolved,
  options : WriteOptions,
) -> String? {
  match value {
    List(items) if options.inline_lists &&
      schema.allows("array") &&
      !schema.allows("object") &&
      !schema.allows("string") &&
      !items.is_empty() &&
      items.all(is_scalar) &&
      !schema.item().allows("object") &&
      !schema.item().allows("array") => {
      let item_schema = schema.item()
      let words = items.map(item => {
        (item, emit_scalar(item, item_schema, options, Inline))
      })
      let comma_mode = items.length() > 1 &&
        (
          options.list_separator == CommaSpace ||
          (
            options.list_separator == Auto &&
            words.any(pair => {
              pair.0 is Text(text) &&
              pair.1 == text &&
              text.contains(" ") &&
              comma_word(text) &&
              !needs_boundary_quote(text, true)
            }) &&
            !items.any(item => item is Text(text) && text.contains(", "))
          )
        )
      let parts = words.map(pair => {
        let (item, token) = pair
        if item is Text(text) && token == text {
          let safe = if comma_mode {
            comma_word(text)
          } else {
            simple_word(text) && !text.has_prefix(",") && !text.has_suffix(",")
          }
          if safe && !needs_boundary_quote(text, true) {
            token
          } else {
            quote_text(text)
          }
        } else {
          token
        }
      })
      let joined = parts.join(if comma_mode { ", " } else { " " })
      if (parts.length() == 1 && starts(joined, '"')) ||
        literal_for(joined, schema) {
        None
      } else {
        Some(joined)
      }
    }
    Object(entries) if options.inline_maps &&
      !entries.is_empty() &&
      (!schema.allows("string") || entries.length() > 1) &&
      entries.all(pair => is_scalar(pair.1) && key_token(pair.0) == pair.0) => {
      let has_positions = try !schema.positions(1).is_empty() catch {
        _ => false
      }
      let shorthand = schema.keyword("x-tacit-schema-syntax") ==
        Text("subschema")
      let separate = !schema.allows("string") &&
        !(has_positions && !schema.has_property(entries[0].0)) &&
        !(shorthand && entries.any(pair => !schema.has_property(pair.0)))
      Some(
        entries
        .map(pair => {
          let result = emit_scalar(
            pair.1,
            schema.nested(pair.0),
            options,
            Assigned,
          )
          let token = if separate &&
            pair.1 is Text(text) &&
            text == result &&
            text.contains("=") {
            quote_text(text)
          } else {
            result
          }
          pair.0 + (if separate { " " } else { "=" }) + token
        })
        .join(" "),
      )
    }
    _ => None
  }
}

///|
fn comma_word(text : String) -> Bool {
  !edge_space(text) &&
  !text.has_prefix(",") &&
  !text.has_suffix(",") &&
  !text.contains(", ") &&
  !text.contains("\"") &&
  !text.to_array().any(control) &&
  !starts(text, '"') &&
  !is_open(text)
}

///|
fn text_block(value : Value, schema : Resolved) -> Array[String]? {
  if value is Text(text) &&
    schema.only("string") &&
    !edge_space(text) &&
    !text.to_array().any(c => control(c) && c != '\t' && c != '\n') {
    let lines = text.split("\n").map(line => line.to_owned()).collect()
    if lines.length() > 1 &&
      !starts(lines[0], '#') &&
      !starts(lines[lines.length() - 1], '#') &&
      lines.all(line => !line.has_suffix(" ")) {
      return Some(lines)
    }
  }
  None
}

///|
fn table_key(key : String) -> Bool {
  key_token(key) == key && !key.contains(":") && !key.contains("\"")
}

///|
fn table_rows(
  value : Value,
  schema : Resolved,
  indent : Int32,
  options : WriteOptions,
) -> Array[String]? {
  if !options.tables || !schema.only("array") || !schema.item().only("object") {
    return None
  }
  let rows = value.list()
  if rows.is_empty() {
    return None
  }
  let keys = rows[0].entries().map(pair => pair.0)
  if keys.length() < 2 || !keys.all(table_key) {
    return None
  }
  let lines = [pad(indent, keys.join("  "))]
  let item = schema.item()
  for row in rows {
    let entries = row.entries()
    if entries.map(pair => pair.0) != keys ||
      !entries.all(pair => is_scalar(pair.1)) {
      return None
    }
    let cells = entries.map(pair => {
      emit_scalar(pair.1, item.nested(pair.0), options, Cell)
    })
    if header_like(cells[0] + " ") && entries[0].1 is Text(text) {
      cells[0] = quote_text(text)
    }
    lines.push(pad(indent, cells.join("  ")))
  }
  Some(lines)
}

///|
fn write_member(
  key : String,
  value : Value,
  parent : Resolved,
  indent : Int32,
  options : WriteOptions,
) -> Array[String] {
  let schema = parent.nested(key)
  let colon = key != "$schema" &&
    (
      options.key_colon == Prefer ||
      (options.key_colon == Maps && !parent.has_property(key))
    )
  let spelling = if literal_for(key, parent) || boolean_alias_for(key, parent) {
    quote_text(key)
  } else {
    key_token(key)
  }
  let name = pad(indent, spelling + (if colon { ":" } else { "" }))
  if table_rows(value, schema, indent + 2, options) is Some(lines) {
    return [name, ..lines]
  }
  if !(options.markers && value is List(_) && schema.item().only("object")) &&
    flat_bracket(value, schema, options) is Some(text) {
    return [name + " " + text]
  }
  if inline_form(value, schema, options) is Some(text) {
    return [name + " " + text]
  }
  if text_block(value, schema) is Some(lines) {
    return [
      name,
      ..lines.map(line => if line == "" { "" } else { pad(indent + 2, line) }),
    ]
  }
  match value {
    Object(entries) if entries.is_empty() && schema.allows("object") => [name]
    List(items) if items.is_empty() &&
      schema.allows("array") &&
      !schema.allows("object") => [name]
    Text("") if schema.only("string") => [name]
    Object(entries) if !entries.is_empty() =>
      [name, ..write_block(value, schema, indent + 2, options)]
    List(items) if !items.is_empty() =>
      [name, ..write_block(value, schema, indent + 2, options)]
    _ => [name + " " + emit_scalar(value, schema, options, Member)]
  }
}

///|
fn write_marked(
  items : Array[Value],
  schema : Resolved,
  indent : Int32,
  options : WriteOptions,
) -> Array[String] {
  let out = []
  for item in items {
    match item {
      Object(entries) if !entries.is_empty() => {
        let lines = write_block(item, schema, indent + 2, options)
        if schema.allows("object") &&
          !schema.allows("string") &&
          !is_open(trim_spaces(lines[0])) {
          out.push(pad(indent, "- " + trim_spaces(lines[0])))
          out.append(lines[1:])
        } else {
          out.push(pad(indent, "-"))
          out.append(lines)
        }
      }
      List(items) if !items.is_empty() =>
        if flat_bracket(item, schema, options) is Some(text) {
          out.push(pad(indent, "- " + text))
        } else {
          out.push(pad(indent, "-"))
          out.append(write_block(item, schema, indent + 2, options))
        }
      List([]) if schema.allows("array") && !schema.allows("object") =>
        out.push(pad(indent, "-"))
      Text("") if schema.only("string") => out.push(pad(indent, "-"))
      _ =>
        out.push(pad(indent, "- " + emit_scalar(item, schema, options, Member)))
    }
  }
  out
}

///|
fn write_block(
  value : Value,
  schema : Resolved,
  indent : Int32,
  options : WriteOptions,
) -> Array[String] {
  if table_rows(value, schema, indent, options) is Some(lines) {
    return lines
  }
  if !(options.markers && value is List(_) && schema.item().only("object")) &&
    flat_bracket(value, schema, options) is Some(text) {
    return [pad(indent, text)]
  }
  match value {
    Object([]) => [pad(indent, "{}")]
    List([]) => [pad(indent, "[]")]
    Object(entries) => {
      let lines = []
      for pair in entries {
        lines.append(write_member(pair.0, pair.1, schema, indent, options))
      }
      lines
    }
    List(items) => {
      let item = schema.item()
      if !schema.allows("object") &&
        item.only("object") &&
        !options.markers &&
        items.all(value => value is Object(entries) && !entries.is_empty()) {
        let lines = []
        for index, value in items {
          if index > 0 {
            lines.push("")
          }
          lines.append(write_block(value, item, indent, options))
        }
        lines
      } else if !schema.allows("object") &&
        item.only("array") &&
        !item.item().allows("object") &&
        !item.item().allows("array") &&
        items.all(value => {
          value is List(row) && !row.is_empty() && row.all(is_scalar)
        }) {
        items.map(value => {
          let parts = value.list()
          let cells = parts.map(cell => {
            emit_scalar(cell, item.item(), options, Cell)
          })
          if header_like(cells[0] + " ") && parts[0] is Text(text) {
            cells[0] = quote_text(text)
          }
          pad(indent, cells.join("  "))
        })
      } else if !schema.allows("object") &&
        !item.only("object") &&
        items.all(is_scalar) {
        items.map(value => pad(indent, emit_scalar(value, item, options, Line)))
      } else {
        write_marked(items, item, indent, options)
      }
    }
    Text(text) if schema.allows("object") || schema.allows("array") =>
      [pad(indent, quote_text(text))]
    _ => [pad(indent, emit_scalar(value, schema, options, Line))]
  }
}

///|
fn validate_for_write(
  value : Value,
  schema : Resolved,
) -> Unit raise TacitError {
  ignore(schema.positions(1))
  if !(value is Text(_)) {
    ignore(check_value(value, schema, 1))
  }
  match value {
    Object(entries) => {
      let seen : Set[String] = Set::new()
      for pair in entries {
        if seen.contains(pair.0) {
          syntax(1, "duplicate key")
        }
        seen.add(pair.0)
        validate_for_write(pair.1, schema.nested(pair.0))
      }
    }
    List(items) =>
      for item in items {
        validate_for_write(item, schema.item())
      }
    Number(spelling) if !is_number(spelling) =>
      raise Diagnostic(Type, 1, None, "invalid number spelling")
    _ => ()
  }
}

///|
fn explicit_layout(
  value : Value,
  schema : Resolved,
  options : WriteOptions,
) -> Bool {
  table_rows(value, schema, 0, options) is Some(_) ||
  (value is List(_) && options.markers && schema.item().only("object")) ||
  flat_bracket(value, schema, options) is Some(_)
}

///|
fn ambiguous_root(lines : Array[String], schema : Resolved) -> Bool {
  if lines.length() == 1 {
    let line = lines[0]
    json_shape(line) || is_open(line) || boolean_alias_for(line, schema)
  } else {
    let joined = lines.join("\n")
    is_open(joined) && json_shape(joined)
  }
}

///|
/// Encode a value with the Tacit Core writer. Output always ends in LF.
pub fn encode(
  value : Value,
  schema~ : Value = Null,
  registry~ : Array[Value] = [],
  options~ : WriteOptions = WriteOptions::default(),
) -> Result[String, TacitError] {
  try {
    let schema = effective(schema_context(schema, registry), schema)
    validate_for_write(value, schema)
    let lines = write_block(value, schema, 0, options)
    let body = match value {
      Object([]) if schema.allows("object") => [""]
      Text(text) if json_shape(text) || header_like(text) => [quote_text(text)]
      Text(_) => text_block(value, schema).unwrap_or(lines)
      List(items) if !items.is_empty() &&
        !explicit_layout(value, schema, options) &&
        ambiguous_root(lines, schema) => [bracket_form(value, schema, options)]
      Object(entries) if !entries.is_empty() &&
        !explicit_layout(value, schema, options) &&
        ambiguous_root(lines, schema) => [bracket_form(value, schema, options)]
      _ => lines
    }
    let output = [
      ..write_header(schema, options),
      ..quote_root_array_opener(value, body),
    ]
    Ok(output.join("\n") + "\n")
  } catch {
    failure => Err(failure)
  }
}

///|
fn quote_root_array_opener(
  value : Value,
  lines : Array[String],
) -> Array[String] {
  if value is List(items) &&
    items.get(0) is Some(Text(first)) &&
    lines.get(0) == Some(first) &&
    is_open(first) {
    [quote_text(lines[0]), ..lines[1:]]
  } else {
    lines
  }
}

///|
fn write_header(schema : Resolved, options : WriteOptions) -> Array[String] {
  match options.schema_ref {
    Some(reference) if !schema.has_property("$schema") => {
      let key = if options.key_colon == Prefer { "$schema:" } else { "$schema" }
      let token = if reference == "" ||
        starts(reference, '"') ||
        starts(reference, '#') ||
        reference.to_array().any(c => protected_space(c) || control(c)) {
        quote_text(reference)
      } else {
        reference
      }
      [key + " " + token]
    }
    _ => []
  }
}
