///|
priv struct SourceLine {
  number : Int32
  indent : Int32
  body : String
  raw : String
}

///|
fn slice(chars : Array[Char], start : Int32, end : Int32) -> String {
  String::from_array(chars[start:end])
}

///|
fn trim_spaces(text : String) -> String {
  let chars = text.to_array()
  let mut start = 0
  let mut end = chars.length()
  while start < end && chars[start] == ' ' {
    start += 1
  }
  while start < end && chars[end - 1] == ' ' {
    end -= 1
  }
  slice(chars, start, end)
}

///|
fn starts(text : String, prefix : Char) -> Bool {
  text.to_array().get(0) == Some(prefix)
}

///|
fn control(char : Char) -> Bool {
  generated_control(char.to_int())
}

///|
fn protected_space(char : Char) -> Bool {
  generated_space(char.to_int())
}

///|
fn quote_end(
  chars : Array[Char],
  start : Int32,
  line : Int32,
) -> Int32 raise TacitError {
  let mut i = start + 1
  while i < chars.length() {
    if chars[i] == '"' {
      return i + 1
    }
    if chars[i] == '\\' {
      i += 1
    }
    i += 1
  }
  raise Diagnostic(Syntax, line, None, "unterminated quoted string")
}

///|
fn unquote(text : String, line : Int32) -> String raise TacitError {
  let parsed = @json.parse(text) catch {
    _ => raise Diagnostic(Syntax, line, None, "invalid quoted string")
  }
  if parsed is String(value) {
    value
  } else {
    raise Diagnostic(Syntax, line, None, "expected a quoted string")
  }
}

///|
fn physical_lines(source : String) -> Array[SourceLine] {
  let lines = []
  for piece in source.split("\n") {
    let chars = piece.to_owned().to_array()
    let mut end = chars.length()
    if end > 0 && chars[end - 1] == '\r' {
      end -= 1
    }
    let mut indent = 0
    while indent < end && chars[indent] == ' ' {
      indent += 1
    }
    lines.push({
      number: lines.length() + 1,
      indent,
      body: slice(chars, indent, end),
      raw: slice(chars, 0, end),
    })
  }
  lines
}

///|
/// Strip a comment that follows a token boundary. Quoted hashes and fragment
/// references remain data.
fn structural(line : SourceLine) -> String raise TacitError {
  let chars = line.body.to_array()
  let mut i = 0
  let mut quote = false
  let mut depth = 0
  while i < chars.length() {
    let c = chars[i]
    if control(c) {
      let detail = if c == '\t' {
        "Tab is not allowed here. Use a space."
      } else {
        "control character"
      }
      raise Diagnostic(Syntax, line.number, Some(line.indent + i + 1), detail)
    }
    if c == '#' &&
      !quote &&
      (i == 0 || chars[i - 1] == ' ' || depth > 0) &&
      (i == 0 || chars.get(i + 1) == Some(' ') || i + 1 == chars.length()) {
      return trim_spaces(slice(chars, 0, i))
    }
    if quote {
      if c == '\\' && i + 1 < chars.length() && !control(chars[i + 1]) {
        i += 1
      } else if c == '"' {
        quote = false
      }
    } else if c == '"' &&
      (i == 0 || [' ', '=', '[', '{', '('].contains(chars[i - 1])) {
      quote = true
    } else if c == '[' || c == '{' || c == '(' {
      depth += 1
    } else if c == ']' || c == '}' || c == ')' {
      depth -= 1
    }
    i += 1
  }
  trim_spaces(line.body)
}

///|
fn pending_brackets(
  text : String,
  stack : Array[Char],
  line : Int32,
) -> Unit raise TacitError {
  let chars = text.to_array()
  let mut i = 0
  while i < chars.length() {
    let c = chars[i]
    let boundary = i == 0 || [' ', '=', '[', '{', '('].contains(chars[i - 1])
    if c == '"' && boundary {
      i = quote_end(chars, i, line)
      continue
    }
    if opening(c) && boundary {
      stack.push(matching(c))
    }
    if closing(c) && !stack.is_empty() {
      if stack.last() != Some(c) {
        syntax(line, "mismatched container closer")
      }
      ignore(stack.pop())
    }
    i += 1
  }
}

///|
fn edge_space(text : String) -> Bool {
  let chars = text.to_array()
  chars.get(0).map(protected_space).unwrap_or(false) ||
  chars.last().map(protected_space).unwrap_or(false)
}

///|
fn pad(indent : Int32, text : String) -> String {
  String::make(indent, ' ') + text
}
