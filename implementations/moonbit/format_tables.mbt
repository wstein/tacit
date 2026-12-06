///|
fn alignment(rows : Array[Array[String]], indent : Int32) -> Array[String] {
  let sizes = rows.map(row => row.map(display_width))
  let widths = []
  for row in sizes {
    for index, width in row {
      if index == widths.length() {
        widths.push(width)
      } else {
        widths[index] = Int32::max(widths[index], width)
      }
    }
  }
  let lines = []
  for index, row in rows {
    let parts = []
    for col, cell in row {
      let tail = if col + 1 == row.length() {
        0
      } else {
        widths[col] - sizes[index][col]
      }
      parts.push(cell + String::make(tail, ' '))
    }
    lines.push(pad(indent, parts.join("  ")))
  }
  lines
}

///|
fn table_heading(keys : Array[String]) -> Bool {
  keys.length() > 1 && keys.all(table_key)
}

///|
fn table_prefix(entries : Array[(String, Value)]) -> Int32 {
  for i, pair in entries {
    if key_token(pair.0) != pair.0 ||
      pair.0.contains("\"") ||
      !is_scalar(pair.1) {
      return i
    }
  }
  entries.length()
}

///|
fn format_cell(
  key : String,
  value : Value,
  schema : Resolved,
  state : FormatState,
  nested : Bool,
) -> String {
  let token = emit_scalar(value, schema.nested(key), state.writer, Cell)
  if value is Text(text) &&
    token == text &&
    (
      (state.enabled("compact") && text.contains(" ")) ||
      (nested &&
        (
          text.contains(" ") ||
          text.contains("\"") ||
          needs_boundary_quote(text, false)
        ))
    ) {
    quote_text(text)
  } else {
    token
  }
}

///|
fn table_notes(
  keys : Array[String],
  item : Resolved,
  indent : Int32,
  state : FormatState,
) -> Array[String] {
  let lines = []
  if !state.enabled("comments") {
    return lines
  }
  for key in keys {
    let notes = []
    for setting in ["title", "description"] {
      if item.nested(key).keyword(setting) is Text(text) {
        let terms = []
        let mut start = 0
        let chars = text.to_array()
        for index, c in chars {
          if protected_space(c) {
            if index > start {
              terms.push(slice(chars, start, index))
            }
            start = index + 1
          }
        }
        if chars.length() > start {
          terms.push(slice(chars, start, chars.length()))
        }
        if !terms.is_empty() {
          notes.push(safe_comment(terms.join(" ")))
        }
      }
    }
    if !notes.is_empty() {
      lines.push(pad(indent, "# " + key + ": " + notes.join(" - ")))
    }
  }
  lines
}

///|
fn format_table(
  value : Value,
  schema : Resolved,
  indent : Int32,
  state : FormatState,
) -> Array[String]? raise TacitError {
  let layout = state.layout()
  let item = schema.item()
  if !(["table", "nested-table"].contains(layout) ||
    (layout == "auto" && state.writer.tables)) ||
    !schema.only("array") ||
    !item.only("object") {
    return None
  }
  let rows = value.list()
  if rows.is_empty() ||
    !rows.all(row => row is Object(entries) && !entries.is_empty()) {
    return None
  }
  let entries = rows.map(row => row.entries())
  for i in 0..<rows.length() {
    let row = state.descend(i.to_string())
    if ["named", "positional", "block"].contains(row.layout()) ||
      row.commented_children() {
      return None
    }
  }
  let full_keys = entries[0].map(pair => pair.0)
  if layout != "nested-table" &&
    table_heading(full_keys) &&
    entries.all(row => {
      row.map(pair => pair.0) == full_keys && row.all(pair => is_scalar(pair.1))
    }) {
    let cells = [
      full_keys,
      ..entries.map(row => {
        row.map(pair => format_cell(pair.0, pair.1, item, state, false))
      }),
    ]
    let lines = [
      ..table_notes(full_keys, item, indent, state),
      ..alignment(cells, indent),
    ]
    return if lines.all(line => state.fits(line)) { Some(lines) } else { None }
  }
  if layout == "auto" && state.writer.markers {
    return None
  }
  let widths = entries.map(table_prefix)
  let mut best = 0
  for i, size in widths {
    if size > widths[best] {
      best = i
    }
  }
  let keys = entries[best][0:widths[best]].iter().map(pair => pair.0).collect()
  if !table_heading(keys) {
    return None
  }
  let mut remainder = false
  for i, size in widths {
    if size < entries[i].length() {
      remainder = true
      break
    }
  }
  if !remainder {
    return None
  }
  let cells = [keys]
  for i, row in entries {
    let prefix = row[0:widths[i]]
    if prefix.is_empty() {
      return None
    }
    let tokens = []
    for index, pair in prefix {
      if pair.0 != keys[index] {
        return None
      }
      tokens.push(format_cell(pair.0, pair.1, item, state, true))
    }
    cells.push(tokens)
  }
  let aligned = alignment(cells, indent)
  let lines = table_notes(keys, item, indent, state)
  lines.push(aligned[0])
  for i, row in entries {
    let child = state.descend(i.to_string())
    let child = if i > 0 { scope_without_notes(child) } else { child }
    if i > 0 {
      lines.push("")
    }
    lines.push(aligned[i + 1])
    lines.append(
      format_fields(row[widths[i]:].to_owned(), item, indent + 2, child),
    )
  }
  if lines.all(line => state.fits(line)) {
    Some(lines)
  } else {
    None
  }
}
