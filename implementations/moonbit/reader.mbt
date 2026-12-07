///|
priv struct Reader {
  lines : Array[SourceLine]
  trace : ReadTrace?
}

///|
fn trivia(line : SourceLine) -> Bool {
  trim_spaces(line.body) == "" || starts(line.body, '#')
}

///|
fn Reader::next(self : Reader, first : Int32, last : Int32) -> Int32 {
  let mut i = first
  while i < last && trivia(self.lines[i]) {
    i += 1
  }
  i
}

///|
fn Reader::children(
  self : Reader,
  first : Int32,
  last : Int32,
  indent : Int32,
) -> Int32 {
  let mut i = first
  while i < last && (trivia(self.lines[i]) || self.lines[i].indent > indent) {
    i += 1
  }
  i
}

///|
fn Reader::fold(
  self : Reader,
  text : String,
  index : Int32,
  last : Int32,
  root~ : Bool = false,
) -> (String, Int32) raise TacitError {
  let line = self.lines[index]
  let stack = []
  if !pending_brackets(text, stack, line.number) {
    if root &&
      self.next(index + 1, last) < last &&
      bracket_at(text.to_array(), 0, line.number) is None {
      syntax(line.number, "invalid or unclosed multiline container")
    }
    return (text, index + 1)
  }
  if stack.is_empty() {
    return (text, index + 1)
  }
  let parts = [text]
  for i in (index + 1)..<last {
    let next = self.lines[i]
    if trivia(next) {
      continue
    }
    let body = structural(next)
    if next.indent <= line.indent &&
      !body.to_array().get(0).map(closing).unwrap_or(false) {
      break
    }
    if stack.length() == 1 &&
      parts.length() == 1 &&
      next.indent == line.indent &&
      body.has_prefix(stack[0].to_string() + " ") &&
      !body.contains("=") {
      break
    }
    if !pending_brackets(body, stack, line.number) {
      break
    }
    parts.push(body)
    if stack.is_empty() {
      if self.trace is Some(trace) {
        for j in (index + 1)..<(i + 1) {
          trace.owners[self.lines[j].number] = line.number
        }
      }
      return (parts.join("\n"), i + 1)
    }
  }
  if root && bracket_at(text.to_array(), 0, line.number) is None {
    syntax(line.number, "invalid or unclosed multiline container")
  }
  // A failed continuation is tentative until the typer selects a value form.
  (text, index + 1)
}

///|
fn bracket_at(
  chars : Array[Char],
  start : Int32,
  line : Int32,
) -> Int32? raise TacitError {
  let stack = [matching(chars[start])]
  let mut i = start + 1
  while i < chars.length() {
    let c = chars[i]
    if c == '"' {
      i = quote_end(chars, i, line)
      continue
    }
    if opening(c) {
      stack.push(matching(c))
    }
    if closing(c) {
      if stack.last() != Some(c) {
        return None
      }
      ignore(stack.pop())
      if stack.is_empty() {
        return Some(i + 1)
      }
    }
    i += 1
  }
  None
}

///|
fn words(
  text : String,
  separator : Char,
  min_spaces : Int32,
  line : Int32,
  positional~ : Bool = false,
) -> Array[String] raise TacitError {
  let chars = text.to_array()
  let out = []
  let mut i = 0
  let mut start = 0
  while i < chars.length() {
    let c = chars[i]
    if c == '"' &&
      (
        i == start ||
        chars[i - 1] == ' ' ||
        chars[i - 1] == '=' ||
        opening(chars[i - 1])
      ) {
      i = quote_end(chars, i, line)
      continue
    }
    if opening(c) &&
      (separator != ',' || positional) &&
      (i == start || chars[i - 1] == '=' || (positional && chars[i - 1] == ' ')) {
      if bracket_at(chars, i, line) is Some(end) {
        i = end
        continue
      }
    }
    if c == separator {
      let mut next = i + 1
      while next < chars.length() && chars[next] == ' ' {
        next += 1
      }
      let separates = if separator == ' ' {
        next - i >= min_spaces
      } else {
        next > i + 1 || next == chars.length()
      }
      if separates {
        let piece = slice(chars, start, i)
        if piece != "" || separator != ' ' {
          out.push(piece)
        }
        start = if separator == ' ' {
          next
        } else {
          Int32::min(i + 2, chars.length())
        }
      }
      i = next
    } else {
      i += 1
    }
  }
  let tail = slice(chars, start, chars.length())
  if tail != "" || separator != ' ' {
    out.push(tail)
  }
  out
}

///|
fn key_value(text : String, line : Int32) -> (String, String) raise TacitError {
  let chars = text.to_array()
  if chars.is_empty() {
    raise Diagnostic(Syntax, line, None, "expected a key")
  }
  let mut end = if chars[0] == '"' { quote_end(chars, 0, line) } else { 0 }
  if end == 0 {
    while end < chars.length() &&
          chars[end] != ' ' &&
          !(end > 0 &&
          chars[end] == ':' &&
          (chars.get(end + 1) == Some(' ') || end + 1 == chars.length())) {
      end += 1
    }
  }
  let key = if chars[0] == '"' {
    unquote(slice(chars, 0, end), line)
  } else {
    slice(chars, 0, end)
  }
  if chars.get(end) == Some(':') {
    end += 1
  }
  if key.contains("=") && chars[0] != '"' {
    syntax(line, "quote object keys containing =")
  }
  if end < chars.length() && chars[end] != ' ' {
    syntax(line, "expected space after key")
  }
  let value = trim_spaces(slice(chars, end, chars.length()))
  (key, value)
}

///|
fn assignment(
  token : String,
  line : Int32,
) -> (String, String)? raise TacitError {
  let chars = token.to_array()
  let mut i = 0
  while i < chars.length() && chars[i] != '=' {
    if i == 0 && chars[i] == '"' {
      i = quote_end(chars, i, line)
      if chars.get(i) != Some('=') {
        return None
      }
    } else {
      i += 1
    }
  }
  if i == 0 || i == chars.length() {
    return None
  }
  let spelling = slice(chars, 0, i)
  if !starts(spelling, '"') && spelling.to_array().any(protected_space) {
    return None
  }
  if is_open(spelling) {
    return None
  }
  if i + 1 == chars.length() {
    return None
  }
  Some(
    (
      if starts(spelling, '"') {
        unquote(spelling, line)
      } else {
        spelling
      },
      slice(chars, i + 1, chars.length()),
    ),
  )
}

///|
fn assignments(
  text : String,
  line : Int32,
) -> Array[(String, String)] raise TacitError {
  let pairs = []
  for token in words(text, ' ', 1, line) {
    match assignment(token, line) {
      Some(pair) => pairs.push(pair)
      None => return []
    }
  }
  pairs
}

///|
fn empty_value(schema : Resolved, line : Int32) -> Value raise TacitError {
  if schema.allows("object") {
    Object([])
  } else if schema.allows("array") {
    List([])
  } else if schema.allows("string") {
    Text("")
  } else {
    raise Diagnostic(Syntax, line, None, "missing value")
  }
}

///|
fn comma_tokens(
  text : String,
  line : Int32,
  positional~ : Bool = false,
) -> Array[String] raise TacitError {
  words(text, ',', 1, line, positional~)
}

///|
fn inline_tokens(
  text : String,
  line : Int32,
  positional~ : Bool = false,
) -> Array[String] raise TacitError {
  let comma = comma_tokens(text, line, positional~)
  let tokens = if comma.length() > 1 {
    comma
  } else {
    words(text, ' ', 1, line)
  }
  for token in tokens {
    if starts(token, '"') {
      ignore(unquote(token, line))
    } else if token == "" ||
      token.has_prefix(",") ||
      token.has_suffix(",") ||
      is_open(token) ||
      (
        comma.length() > 1 &&
        (token.contains("\"") || token.contains(", ") || edge_space(token))
      ) {
      syntax(line, "invalid bare inline list item")
    }
  }
  tokens
}

///|
fn scalar_list(
  text : String,
  schema : Resolved,
  line : Int32,
) -> Value raise TacitError {
  let items = []
  for token in inline_tokens(text, line) {
    items.push(inline_value(token, schema, line))
  }
  List(items)
}

///|
fn type_names(tokens : Array[String], line : Int32) -> Value? raise TacitError {
  if tokens.is_empty() || (tokens.length() == 1 && starts(tokens[0], '"')) {
    return None
  }
  let names = []
  for token in tokens {
    let name = if starts(token, '"') { unquote(token, line) } else { token }
    if !schema_types.contains(name) {
      return None
    }
    names.push(Text(name))
  }
  Some(if names.length() == 1 { names[0] } else { List(names) })
}

///|
fn schema_head(
  text : String,
  schema : Resolved,
  line : Int32,
) -> Value? raise TacitError {
  if text.has_prefix("enum ") {
    let chars = text.to_array()
    return Some(
      Object([
        (
          "enum",
          scalar_list(
            trim_spaces(slice(chars, 5, chars.length())),
            effective(schema.context, Null),
            line,
          ),
        ),
      ]),
    )
  }
  let chars = text.to_array()
  let text = if text.has_prefix("type ") {
    slice(chars, 5, chars.length())
  } else {
    text
  }
  let tokens = words(text, ' ', 1, line)
  let mut first_assignment = tokens.length()
  for i, token in tokens {
    if assignment(token, line) is Some(_) {
      first_assignment = i
      break
    }
  }
  let prefix = tokens[0:first_assignment].to_owned()
  let names = type_names(prefix, line)
  let head = if names is Some(value) {
    Some(("type", value))
  } else if prefix.length() == 1 &&
    !starts(prefix[0], '"') &&
    !is_open(prefix[0]) &&
    (
      prefix[0].contains("#") ||
      prefix[0].contains("/") ||
      prefix[0].contains(":")
    ) {
    Some(("$ref", Text(prefix[0])))
  } else {
    None
  }
  if head is Some(pair) {
    let named = assignments(
      tokens[first_assignment:].to_owned().join(" "),
      line,
    )
    if first_assignment < tokens.length() && named.is_empty() {
      syntax(line, "invalid named schema assignment")
    }
    if named.any(entry => entry.0 == pair.0) {
      syntax(line, "duplicate schema keyword")
    }
    return Some(Object([pair, ..named_atom(named, schema, line).entries()]))
  }
  if first_assignment == 1 && first_assignment < tokens.length() {
    syntax(line, "invalid JSON Schema type")
  }
  None
}

///|
fn named_atom(
  pairs : Array[(String, String)],
  schema : Resolved,
  line : Int32,
) -> Value raise TacitError {
  let entries = []
  let seen : Set[String] = Set::new()
  for pair in pairs {
    if seen.contains(pair.0) {
      syntax(line, "duplicate key " + pair.0)
    }
    seen.add(pair.0)
    let field = schema.nested(pair.0)
    let hint = if field.keyword("x-tacit-schema-syntax") == Text("subschema") &&
      !is_open(pair.1) &&
      !literal_for(pair.1, field) {
      schema_head(pair.1, field, line)
    } else {
      None
    }
    let value = if hint is Some(value) {
      value
    } else {
      inline_value(pair.1, field, line)
    }
    entries.push((pair.0, value))
  }
  Object(entries)
}

///|
fn bare_record_pairs(
  text : String,
  schema : Resolved,
  line : Int32,
) -> Array[(String, String)] raise TacitError {
  if starts(text, '"') || words(text, ' ', 2, line).length() > 1 {
    return []
  }
  let tokens = words(text, ' ', 1, line)
  if tokens.length() < 4 || tokens.length() % 2 != 0 {
    return []
  }
  let (first, _) = key_value(tokens[0], line)
  let slot = schema.nested(first)
  if !schema.has_property(first) ||
    slot.allows("string") ||
    slot.allows("object") ||
    slot.allows("array") {
    return []
  }
  let pairs = []
  for i in 0..<(tokens.length() / 2) {
    let token = tokens[2 * i]
    if starts(token, '"') || token.contains("=") {
      return []
    }
    let (key, _) = key_value(token, line)
    if !schema.has_property(key) {
      return []
    }
    pairs.push((key, tokens[2 * i + 1]))
  }
  pairs
}

///|
fn object_atom(
  text : String,
  schema : Resolved,
  line : Int32,
) -> Value raise TacitError {
  if schema.keyword("x-tacit-schema-syntax") == Text("subschema") {
    if schema_head(text, schema, line) is Some(value) {
      return value
    }
  }
  let packed = assignments(text, line)
  if !packed.is_empty() {
    return named_atom(packed, schema, line)
  }
  let tokens = words(text, ' ', 1, line)
  let positions = schema.positions(line)
  let first = tokens.get(0).unwrap_or("")
  if tokens.is_empty() {
    return empty_value(schema, line)
  }
  if !positions.is_empty() && !schema.has_property(first) {
    let comma = comma_tokens(text, line, positional=true)
    let selected = if comma.length() > 1 {
      inline_tokens(text, line, positional=true)
    } else {
      tokens
    }
    let pairs = []
    let mut named = false
    for index, token in selected {
      if comma.length() > 1 && !starts(token, '"') && token.contains("=") {
        syntax(line, "comma positional values cannot use named assignments")
      }
      if assignment(token, line) is Some(pair) {
        if comma.length() > 1 {
          syntax(line, "comma positional values cannot use named assignments")
        }
        named = true
        pairs.push(pair)
      } else {
        if is_open(token) {
          syntax(line, "quote a positional string starting with a bracket")
        }
        if named || (!starts(token, '"') && token.contains("=")) {
          syntax(line, "positional value after a named value")
        }
        if positions.get(index) is Some(name) {
          pairs.push((name, token))
        } else {
          syntax(line, "too many positional arguments")
        }
      }
    }
    return named_atom(pairs, schema, line)
  }
  if tokens.length() <= 1 {
    return inline_value(text, schema, line)
  }
  if tokens.length() % 2 != 0 {
    syntax(line, "expected key and value pairs")
  }
  let pairs = []
  for i in 0..<(tokens.length() / 2) {
    let token = tokens[2 * i]
    let key = if starts(token, '"') {
      unquote(token, line)
    } else {
      if token.to_array().any(protected_space) || token.contains("=") {
        syntax(line, "invalid inline map pair")
      }
      if token != ":" && token.has_suffix(":") {
        slice(token.to_array(), 0, token.to_array().length() - 1)
      } else {
        token
      }
    }
    let payload = tokens[2 * i + 1]
    if !starts(payload, '"') && payload.contains("=") {
      syntax(line, "quote values containing =")
    }
    if schema.keyword("x-tacit-schema-syntax") == Text("subschema") &&
      !schema.has_property(key) {
      syntax(line, "unknown schema keyword")
    }
    pairs.push((key, payload))
  }
  named_atom(pairs, schema, line)
}

///|
// Select a keyed value's form before typing it. Explicit containers and
// scalars take precedence over schema shorthand, scalar lists, and maps.
fn member_atom(
  text : String,
  schema : Resolved,
  line : Int32,
) -> Value raise TacitError {
  let quoted = starts(text, '"') &&
    ({
      let chars = text.to_array()
      quote_end(chars, 0, line) == chars.length()
    })
  if is_open(text) || quoted || literal_for(text, schema) {
    let value = inline_value(text, schema, line) catch {
      failure =>
        if schema.allows("array") &&
          !schema.allows("object") &&
          !schema.allows("string") &&
          !is_open(text) &&
          !quoted {
          return scalar_list(text, schema.item(), line)
        } else {
          raise failure
        }
    }
    return value
  }
  let shorthand = schema.keyword("x-tacit-schema-syntax")
  if shorthand == Text("type") &&
    type_names(words(text, ' ', 1, line), line) is Some(value) {
    return value
  }
  if shorthand == Text("enum") {
    return scalar_list(text, effective(schema.context, Null), line)
  }
  if shorthand == Text("subschema") &&
    schema_head(text, schema, line) is Some(value) {
    return value
  }
  if schema.allows("array") &&
    !schema.allows("string") &&
    !schema.allows("object") &&
    !schema.item().allows("array") &&
    !schema.item().allows("object") {
    return scalar_list(text, schema.item(), line)
  }
  if schema.allows("object") {
    let packed = assignments(text, line)
    if packed.length() > 1 || (!schema.allows("string") && !packed.is_empty()) {
      return named_atom(packed, schema, line)
    }
    if !schema.allows("string") {
      if starts(text, '=') {
        syntax(line, "remove the spaces around `=` or use `: `")
      }
      return object_atom(text, schema, line)
    }
  }
  inline_value(text, schema, line)
}

///|
fn Reader::text_block(
  self : Reader,
  first : Int32,
  last : Int32,
) -> Value raise TacitError {
  let mut end = last
  while end > first && trivia(self.lines[end - 1]) {
    end -= 1
  }
  let indent = self.lines[first].indent
  let out = []
  for i in first..<end {
    if starts(self.lines[i].body, '#') && self.lines[i].indent < indent {
      continue
    }
    let chars = self.lines[i].raw.to_array()
    if raw_control(chars, self.lines[i].number, true) is Some(error) {
      raise error
    }
    if self.trace is Some(trace) {
      trace.literal.add(self.lines[i].number)
    }
    let mut finish = chars.length()
    while finish > 0 && chars[finish - 1] == ' ' {
      finish -= 1
    }
    if finish > 0 && self.lines[i].indent < indent {
      syntax(self.lines[i].number, "text block dedented")
    }
    out.push(slice(chars, Int32::min(indent, finish), finish))
  }
  Text(out.join("\n"))
}

///|
fn Reader::read_member(
  self : Reader,
  text : String,
  schema : Resolved,
  first : Int32,
  last : Int32,
  line : Int32,
  path~ : String = "",
) -> Value raise TacitError {
  trace_anchor(self.trace, "value", path, line)
  ignore(schema.positions(line))
  let child = self.next(first, last)
  if text == "" {
    if child == last {
      return empty_value(schema, line)
    }
    if schema.allows("string") &&
      !schema.allows("object") &&
      !schema.allows("array") {
      let parent_indent = self.lines[first - 1].indent
      let mut start = first
      while start < child {
        if starts(self.lines[start].body, '#') &&
          self.lines[start].indent > parent_indent {
          break
        }
        start += 1
      }
      return self.text_block(start, last)
    }
    if !schema.allows("object") && !schema.allows("array") {
      syntax(line, "block not allowed for this schema")
    }
    return self.block(schema, child, last, path~)
  }
  let value = member_atom(text, schema, line)
  if child == last {
    return value
  }
  if value is Object(entries) && !is_open(text) {
    return self.object(schema, child, last, entries, record=true, path~)
  }
  raise Diagnostic(Syntax, line, None, "value and indented block")
}

///|
fn Reader::object(
  self : Reader,
  schema : Resolved,
  first : Int32,
  last : Int32,
  initial : Array[(String, Value)],
  record~ : Bool = false,
  path~ : String = "",
) -> Value raise TacitError {
  let result = initial.copy()
  let seen : Set[String] = Set::new()
  for pair in result {
    seen.add(pair.0)
  }
  let indent = self.lines[first].indent
  let mut i = first
  while i < last {
    let line = self.lines[i]
    if line.indent != indent {
      syntax(line.number, "inconsistent indentation")
    }
    let (body, inline_comment) = structural_parts(line)
    if marker(body) {
      syntax(line.number, "list item in object")
    }
    let (key, _) = if starts(body, '"') && body.contains("=") {
      ("", "")
    } else {
      key_value(body, line.number) catch {
        _ => ("", "")
      }
    }
    let field = schema.nested(key)
    let (body, next) = if field.allows("array") ||
      field.allows("object") ||
      body.contains("=") {
      self.fold(body, i, last)
    } else {
      (body, i + 1)
    }
    let stop = self.children(next, last, indent)
    let packed = assignments(body, line.number)
    if packed.is_empty() {
      let (key, text) = key_value(body, line.number)
      let slot = schema.nested(key)
      if text == "" &&
        inline_comment &&
        !slot.allows("object") &&
        !slot.allows("array") &&
        self.next(next, stop) == stop {
        let hint = if slot.allows("string") {
          "value starts a comment; quote it"
        } else {
          "missing value; # starts a comment"
        }
        syntax(line.number, hint)
      }
      if starts(text, '=') {
        syntax(line.number, "remove the spaces around `=` or use `: `")
      }
      let bare = bare_record_pairs(body, schema, line.number)
      if !bare.is_empty() {
        let pairs = named_atom(bare, schema, line.number).entries()
        let child = self.next(next, stop)
        if child < stop && !record {
          syntax(line.number, "value and indented block")
        }
        for pair in pairs {
          trace_anchor(
            self.trace,
            "value",
            trace_child(path, pair.0),
            line.number,
          )
          if seen.contains(pair.0) {
            syntax(line.number, "duplicate key " + pair.0)
          }
          seen.add(pair.0)
          result.push(pair)
        }
        if child < stop {
          let count = result.length()
          let continued = self
            .object(schema, child, stop, result, path~)
            .entries()
          for index in count..<continued.length() {
            let pair = continued[index]
            seen.add(pair.0)
            result.push(pair)
          }
        }
        i = self.next(stop, last)
        continue
      }
      if seen.contains(key) {
        syntax(line.number, "duplicate key " + key)
      }
      seen.add(key)
      result.push(
        (
          key,
          self.read_member(
            text,
            schema.nested(key),
            next,
            stop,
            line.number,
            path=trace_child(path, key),
          ),
        ),
      )
    } else {
      let head = named_atom(packed, schema, line.number).entries()
      for pair in head {
        trace_anchor(
          self.trace,
          "value",
          trace_child(path, pair.0),
          line.number,
        )
      }
      let child = self.next(next, stop)
      if child < stop && !record {
        syntax(line.number, "value and indented block")
      }
      for pair in head {
        if seen.contains(pair.0) {
          syntax(line.number, "duplicate key " + pair.0)
        }
        seen.add(pair.0)
        result.push(pair)
      }
      if child < stop {
        let count = result.length()
        let continued = self
          .object(schema, child, stop, result, path~)
          .entries()
        for index in count..<continued.length() {
          let pair = continued[index]
          seen.add(pair.0)
          result.push(pair)
        }
      }
    }
    i = self.next(stop, last)
  }
  Object(result)
}

///|
fn marker(text : String) -> Bool {
  text == "-" || text.has_prefix("- ")
}

///|
fn Reader::array(
  self : Reader,
  schema : Resolved,
  first : Int32,
  last : Int32,
  marked : Bool,
  path~ : String = "",
) -> Value raise TacitError {
  let indent = self.lines[first].indent
  let item = schema.item()
  let result = []
  let mut i = first
  while i < last {
    let line = self.lines[i]
    let (body, inline_comment) = structural_parts(line)
    let foldable = marked ||
      (!item.only("array") && (item.allows("array") || item.allows("object"))) ||
      (
        item.only("array") &&
        (item.item().allows("array") || item.item().allows("object"))
      )
    let (body, next) = if foldable &&
      (item.allows("array") || item.allows("object")) {
      self.fold(body, i, last)
    } else {
      (body, i + 1)
    }
    if line.indent != indent || marker(body) != marked {
      syntax(line.number, "inconsistent list indentation or marker")
    }
    let stop = self.children(next, last, indent)
    if !marked &&
      (item.only("array") || (!item.allows("array") && !item.allows("object"))) {
      let child = self.next(next, stop)
      if child < stop {
        syntax(self.lines[child].number, "inconsistent indentation")
      }
    }
    let row_path = trace_child(path, result.length().to_string())
    trace_anchor(self.trace, "value", row_path, line.number)
    if marked {
      let chars = body.to_array()
      let payload = trim_spaces(slice(chars, 1, chars.length()))
      let child = self.next(next, stop)
      let subschema = item.keyword("x-tacit-schema-syntax") == Text("subschema")
      let quoted = starts(payload, '"') &&
        quote_end(payload.to_array(), 0, line.number) ==
        payload.to_array().length()
      if payload == "" {
        result.push(
          self.read_member("", item, next, stop, line.number, path=row_path),
        )
      } else if !quoted &&
        !literal_for(payload, item) &&
        !is_open(payload) &&
        (subschema || (item.allows("object") && !item.allows("string"))) {
        let packed = assignments(payload, line.number)
        let prefix = words(payload, ' ', 1, line.number)[0]
        let shortcut = if subschema &&
          packed.is_empty() &&
          !starts(prefix, '"') &&
          !prefix.has_suffix(":") &&
          (
            schema_types.contains(prefix) ||
            prefix.contains("#") ||
            prefix.contains("/") ||
            prefix.contains(":")
          ) {
          match schema_head(payload, item, line.number) {
            Some(value) => Some(value)
            None =>
              raise Diagnostic(
                Syntax,
                line.number,
                None,
                "invalid marked subschema shorthand",
              )
          }
        } else {
          None
        }
        if shortcut is Some(value) {
          result.push(
            if child == stop {
              value
            } else {
              self.object(
                item,
                child,
                stop,
                value.entries(),
                record=true,
                path=row_path,
              )
            },
          )
        } else {
          if subschema && packed.is_empty() {
            let (key, token) = key_value(payload, line.number)
            if token == "" && !item.has_property(key) {
              syntax(line.number, "unknown schema keyword")
            }
          }
          let marked_head = SourceLine::{
            number: line.number,
            indent: indent + 2,
            body: payload,
            raw: pad(indent + 2, payload),
            inline_comment,
          }
          let record_lines = [marked_head, ..self.lines[next:stop]]
          result.push(
            Reader::{ lines: record_lines, trace: self.trace, }.object(
              item,
              0,
              record_lines.length(),
              [],
              record=true,
              path=row_path,
            ),
          )
        }
      } else {
        if child < stop {
          syntax(line.number, "value and indented block")
        }
        result.push(inline_value(payload, item, line.number))
      }
    } else if item.only("array") {
      let row = []
      for cell in words(body, ' ', 2, line.number) {
        row.push(inline_value(cell, item.item(), line.number))
      }
      result.push(List(row))
    } else if !item.allows("string") &&
      !item.allows("array") &&
      !item.allows("object") &&
      !is_open(body) {
      for token in words(body, ' ', 1, line.number) {
        trace_anchor(
          self.trace,
          "value",
          trace_child(path, result.length().to_string()),
          line.number,
        )
        result.push(inline_value(token, item, line.number))
      }
    } else {
      result.push(
        self.read_member(body, item, next, stop, line.number, path=row_path),
      )
    }
    i = self.next(stop, last)
  }
  List(result)
}

///|
fn Reader::records(
  self : Reader,
  schema : Resolved,
  first : Int32,
  last : Int32,
  path~ : String = "",
) -> Value raise TacitError {
  let heading = self.lines[first]
  let columns = words(structural(heading), ' ', 2, heading.number)
  let indent = heading.indent
  let result = []
  if columns.length() >= 2 &&
    !columns[0].to_array().any(c => protected_space(c) || c == '=' || c == '"') &&
    columns
    .get(1)
    .map(token => !token.to_array().get(0).map(protected_space).unwrap_or(true))
    .unwrap_or(false) {
    trace_anchor(self.trace, "table", path, heading.number)
    let keys = []
    let seen : Set[String] = Set::new()
    for col in columns {
      let key = if starts(col, '"') {
        unquote(col, heading.number)
      } else {
        if col.contains("=") {
          syntax(heading.number, "quote object keys containing =")
        }
        col
      }
      if seen.contains(key) {
        syntax(heading.number, "duplicate table column")
      }
      seen.add(key)
      keys.push(key)
    }
    let mut nested = false
    for i in (first + 1)..<last {
      if !trivia(self.lines[i]) && self.lines[i].indent > indent {
        nested = true
        break
      }
    }
    let mut i = self.next(first + 1, last)
    while i < last {
      let line = self.lines[i]
      let stop = self.children(i + 1, last, indent)
      let child = self.next(i + 1, stop)
      let source = structural(line)
      let cells = words(source, ' ', if nested { 1 } else { 2 }, line.number)
      if cells.length() > keys.length() ||
        (!nested && cells.length() != keys.length()) ||
        line.indent != indent {
        syntax(line.number, "incorrect table row")
      }
      let pairs = []
      for index, cell in cells {
        pairs.push((keys[index], cell))
      }
      let row_path = trace_child(path, result.length().to_string())
      trace_anchor(self.trace, "value", row_path, line.number)
      for pair in pairs {
        trace_anchor(
          self.trace,
          "value",
          trace_child(row_path, pair.0),
          line.number,
        )
      }
      let head = named_atom(pairs, schema, line.number)
      result.push(
        if child == stop {
          head
        } else {
          self.object(
            schema,
            child,
            stop,
            head.entries(),
            record=true,
            path=row_path,
          )
        },
      )
      i = self.next(stop, last)
    }
  } else {
    let mut start = first
    let mut i = first
    let mut seen : Set[String] = Set::new()
    while i < last {
      let line = self.lines[i]
      if line.indent != indent {
        syntax(line.number, "inconsistent indentation")
      }
      let text = structural(line)
      let explicit = assignments(text, line.number)
      let packed = if explicit.is_empty() {
        bare_record_pairs(text, schema, line.number)
      } else {
        explicit
      }
      let names = if packed.is_empty() {
        [key_value(structural(line), line.number).0]
      } else {
        packed.map(pair => pair.0)
      }
      let mut previous = i - 1
      while previous >= start && starts(self.lines[previous].body, '#') {
        previous -= 1
      }
      let blank = previous >= start &&
        trim_spaces(self.lines[previous].body) == ""
      if i > start && (blank || names.any(name => seen.contains(name))) {
        let row_path = trace_child(path, result.length().to_string())
        trace_anchor(self.trace, "value", row_path, self.lines[start].number)
        result.push(
          self.object(schema, start, i, [], record=true, path=row_path),
        )
        start = i
        seen = Set::new()
      }
      for name in names {
        seen.add(name)
      }
      i = self.next(self.children(i + 1, last, indent), last)
    }
    let row_path = trace_child(path, result.length().to_string())
    trace_anchor(self.trace, "value", row_path, self.lines[start].number)
    result.push(
      self.object(schema, start, last, [], record=true, path=row_path),
    )
  }
  List(result)
}

///|
// After resolving the schema, select an array, record, object, or text
// block from its permitted shapes and the first structural line.
fn Reader::block(
  self : Reader,
  schema : Resolved,
  first : Int32,
  last : Int32,
  path~ : String = "",
) -> Value raise TacitError {
  let line = self.lines[first]
  let body = structural(line)
  if schema.allows("array") && (marker(body) || !schema.allows("object")) {
    if schema.item().only("object") && !marker(body) {
      return self.records(schema.item(), first, last, path~)
    }
    return self.array(schema, first, last, marker(body), path~)
  }
  if schema.allows("object") {
    return self.object(schema, first, last, [], path~)
  }
  if schema.allows("string") {
    return self.text_block(first, last)
  }
  raise Diagnostic(Type, line.number, None, "unexpected block")
}

///|
/// Decode using the supplied schema and, optionally, caller-provided resources.
pub fn decode(
  source : String,
  schema~ : Value = Null,
  registry~ : Array[Value] = [],
  draft~ : String = "",
  strict~ : Bool = false,
) -> Result[Value, TacitError] {
  decode_checked(source, schema, registry, draft, strict, None)
}

///|
fn decode_checked(
  source : String,
  schema : Value,
  registry : Array[Value],
  draft : String,
  strict : Bool,
  trace : ReadTrace?,
) -> Result[Value, TacitError] {
  let control = first_raw_control(source)
  let result = decode_document(source, schema, registry, draft, strict, trace~)
  match (control, result) {
    (
      Some(Diagnostic(_, line, column, _)),
      Err(Diagnostic(Syntax, actual_line, actual_column, detail)),
    ) if line == actual_line &&
      column == actual_column &&
      detail.has_prefix("control character U+") => result
    (
      Some(Diagnostic(_, line, Some(column), _)),
      Err(Diagnostic(Syntax, actual_line, Some(actual_column), detail)),
    ) if detail == "Tab is not allowed here. Use a space." &&
      (actual_line < line || (actual_line == line && actual_column < column)) =>
      result
    (Some(error), _) => Err(error)
    (None, _) => result
  }
}

///|
fn decode_document(
  source : String,
  schema : Value,
  registry : Array[Value],
  draft : String,
  strict : Bool,
  trace~ : ReadTrace? = None,
) -> Result[Value, TacitError] {
  try {
    let context = schema_context(schema, registry, draft~)
    if strict {
      check_schema_context(context)
    }
    let resolved = effective(context, schema)
    ignore(resolved.positions(1))
    let reader = Reader::{ lines: physical_lines(source), trace, }
    let last = reader.lines.length()
    let mut first = reader.next(0, last)
    if first < last &&
      reader.lines[first].indent == 0 &&
      !resolved.has_property("$schema") {
      let body = reader.lines[first].body
      if body.has_prefix("$schema ") || body.has_prefix("$schema: ") {
        let line = reader.lines[first]
        let (_, token) = key_value(structural(line), line.number)
        let reference = if starts(token, '"') {
          unquote(token, line.number)
        } else {
          token
        }
        check_profile_header(context, reference)
        trace_anchor(trace, "header", "", line.number)
        if trace is Some(trace) {
          trace.header.val = Some(reference)
        }
        first = reader.next(first + 1, last)
      }
    }
    if first == last {
      return Ok(empty_value(resolved, 1))
    }
    let line = reader.lines[first]
    let body = structural(line)
    let (body, following) = if is_open(body) &&
      (resolved.allows("object") || resolved.allows("array")) {
      reader.fold(body, first, last, root=true)
    } else {
      (body, first + 1)
    }
    if reader.next(following, last) == last &&
      resolved.only("array") &&
      resolved.item().only("array") &&
      words(body, ' ', 2, line.number).length() > 1 {
      return Ok(reader.array(resolved, first, last, false))
    }
    if reader.next(following, last) == last &&
      (
        is_open(body) ||
        (
          starts(body, '"') &&
          quote_end(body.to_array(), 0, line.number) == body.to_array().length()
        ) ||
        is_number(body) ||
        ["true", "false", "null"].contains(body) ||
        (
          resolved.allows("boolean") &&
          !resolved.allows("string") &&
          ["yes", "no", "on", "off"].contains(body)
        ) ||
        (!resolved.allows("array") && !resolved.allows("object"))
      ) {
      trace_anchor(trace, "value", "", line.number)
      Ok(inline_value(body, resolved, line.number))
    } else {
      if !resolved.allows("object") &&
        !resolved.allows("array") &&
        !resolved.allows("string") {
        syntax(line.number, "block not allowed for this schema")
      }
      Ok(reader.block(resolved, first, last))
    }
  } catch {
    failure => Err(failure)
  }
}
