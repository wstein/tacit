///|
priv struct SourceLine {
  number : Int32
  indent : Int32
  body : String
  raw : String
  inline_comment : Bool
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
fn surrogate_escape(chars : Array[Char], start : Int32) -> Int32 {
  if start + 5 >= chars.length() ||
    chars[start] != '\\' ||
    chars[start + 1] != 'u' ||
    (chars[start + 2] != 'd' && chars[start + 2] != 'D') {
    return 0
  }
  match chars[start + 3] {
    '8' | '9' | 'a' | 'A' | 'b' | 'B' => 1
    'c' | 'C' | 'd' | 'D' | 'e' | 'E' | 'f' | 'F' => 2
    _ => 0
  }
}

///|
fn check_surrogate_escapes(
  text : String,
  line : Int32,
) -> Unit raise TacitError {
  let chars = text.to_array()
  let mut index = 0
  while index < chars.length() {
    if chars[index] != '\\' {
      index += 1
      continue
    }
    let kind = surrogate_escape(chars, index)
    if kind == 1 && surrogate_escape(chars, index + 6) == 2 {
      index += 12
    } else if kind != 0 {
      syntax(line, "unpaired Unicode surrogate")
    } else {
      index += 2
    }
  }
}

///|
fn unquote(text : String, line : Int32) -> String raise TacitError {
  check_surrogate_escapes(text, line)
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
      inline_comment: false,
    })
  }
  lines
}

///|
fn raw_control(
  chars : Array[Char],
  line : Int32,
  literal : Bool,
) -> TacitError? {
  let mut quoted = false
  let mut comment = false
  let mut first = true
  let mut escaped = false
  for i, c in chars {
    if control(c) && c != '\t' {
      let hex = "0123456789ABCDEF".to_array()
      let point = c.to_int()
      let code = "00" +
        hex[point / 16].to_string() +
        hex[point % 16].to_string()
      let hint = if literal || comment {
        ""
      } else {
        "; use an escape such as \"\\u" + code + "\" in a quoted string"
      }
      return Some(
        Diagnostic(
          Syntax,
          line,
          Some(i + 1),
          "control character U+" + code + " is not allowed" + hint,
        ),
      )
    }
    if !comment {
      if quoted {
        if escaped {
          escaped = false
        } else if c == '\\' {
          escaped = true
        } else if c == '"' {
          quoted = false
        }
      } else if c == '#' &&
        (
          first ||
          (i > 0 && chars[i - 1] == ' ' && chars.get(i + 1) == Some(' '))
        ) {
        comment = true
      } else if c == '"' &&
        (first || [' ', '=', '[', '{', '('].contains(chars[i - 1])) {
        quoted = true
      }
    }
    if c != ' ' {
      first = false
    }
  }
  None
}

///|
fn first_raw_control(source : String) -> TacitError? {
  let mut line = 0
  let mut start = 0
  let all = source.to_array()
  for i, c in all {
    if c == '\n' {
      line += 1
      let end = if i > start && all[i - 1] == '\r' { i - 1 } else { i }
      if raw_control(slice(all, start, end).to_array(), line, false)
        is Some(error) {
        return Some(error)
      }
      start = i + 1
    }
  }
  raw_control(slice(all, start, all.length()).to_array(), line + 1, false)
}

///|
/// Strip whole-line comments and inline hashes surrounded by ASCII spaces.
fn structural(line : SourceLine) -> String raise TacitError {
  structural_parts(line).0
}

///|
fn structural_parts(line : SourceLine) -> (String, Bool) raise TacitError {
  let (body, offset) = structural_offset(line)
  (body, offset.map(index => index > 0).unwrap_or(line.inline_comment))
}

///|
fn structural_offset(line : SourceLine) -> (String, Int32?) raise TacitError {
  let chars = line.body.to_array()
  let mut i = 0
  let mut quote = false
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
      (i == 0 || (chars[i - 1] == ' ' && chars.get(i + 1) == Some(' '))) {
      return (trim_spaces(slice(chars, 0, i)), Some(i))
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
    }
    i += 1
  }
  (trim_spaces(line.body), None)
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
