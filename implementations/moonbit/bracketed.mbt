///|
priv enum Tree {
  Word(String)
  Sequence(Array[Tree])
  Members(Array[(String, Tree)])
  Arguments(Array[(String?, Tree)])
}

///|
priv enum Part {
  Gap(String)
  Comma
  Colon
  Equals
  Item(Tree)
}

///|
fn opening(c : Char) -> Bool {
  c == '[' || c == '{' || c == '('
}

///|
fn closing(c : Char) -> Bool {
  c == ']' || c == '}' || c == ')'
}

///|
fn is_open(text : String) -> Bool {
  text.to_array().get(0).map(opening).unwrap_or(false)
}

///|
fn matching(c : Char) -> Char {
  if c == '[' {
    ']'
  } else if c == '{' {
    '}'
  } else {
    ')'
  }
}

///|
fn bracket_error(line : Int32, detail : String) -> TacitError {
  Diagnostic(Syntax, line, None, "invalid bracketed Tacit: " + detail)
}

///|
fn punctuation(chars : Array[Char], i : Int32) -> Part? {
  let next = chars.get(i + 1)
  match chars[i] {
    '=' => Some(Equals)
    ',' if (next == Some(' ') || next == Some('\n')) ||
      next.map(closing).unwrap_or(true) => Some(Comma)
    ':' if (next == Some(' ') || next == Some('\n')) ||
      next.map(closing).unwrap_or(true) => Some(Colon)
    _ => None
  }
}

///|
fn bracket_parts(
  chars : Array[Char],
  start : Int32,
  line : Int32,
) -> (Array[Part], Int32) raise TacitError {
  let result = []
  let close = matching(chars[start])
  let mut i = start + 1
  while i < chars.length() {
    let c = chars[i]
    if c == close {
      return (result, i + 1)
    }
    if c == ' ' || c == '\n' {
      let beginning = i
      while i < chars.length() && (chars[i] == ' ' || chars[i] == '\n') {
        i += 1
      }
      result.push(
        Gap(slice(chars, beginning, i).replace_all(old="\n", new=" ")),
      )
    } else if opening(c) {
      let (node, next) = bracket_tree(chars, i, line)
      result.push(Item(node))
      i = next
    } else if c == '"' {
      let next = quote_end(chars, i, line)
      result.push(Item(Word(slice(chars, i, next))))
      i = next
    } else if punctuation(chars, i) is Some(part) {
      result.push(part)
      i += 1
    } else {
      let beginning = i
      while i < chars.length() &&
            !opening(chars[i]) &&
            !closing(chars[i]) &&
            (!protected_space(chars[i]) || chars[i].to_int() == generated_bom) &&
            !control(chars[i]) &&
            chars[i] != '"' &&
            !(punctuation(chars, i) is Some(_)) {
        i += 1
      }
      if i == beginning {
        let detail = if protected_space(c) {
          "quote words containing Unicode whitespace"
        } else {
          "invalid or incomplete token"
        }
        raise bracket_error(line, detail)
      }
      result.push(Item(Word(slice(chars, beginning, i))))
    }
  }
  raise bracket_error(line, "unclosed container")
}

///|
fn skip_gap(parts : Array[Part], i : Int32) -> Int32 {
  if parts.get(i) is Some(Gap(_)) {
    i + 1
  } else {
    i
  }
}

///|
fn entry(
  parts : Array[Part],
  start : Int32,
  form : Char,
  comma_mode : Bool,
  line : Int32,
) -> (Tree, Int32) raise TacitError {
  let list_colon = "use `{a: 1}` for a map or quote `\"a: 1\"`"
  match parts.get(start) {
    Some(Item(Word(word))) if comma_mode && !starts(word, '"') => {
      let mut i = start + 1
      let mut result = word
      while i < parts.length() && !(parts[i] is Comma) {
        match parts[i] {
          Gap(space) => result = result + space
          Item(Word(token)) if !starts(token, '"') => result = result + token
          Colon => {
            if form == '[' {
              raise bracket_error(line, list_colon)
            }
            if form == '(' {
              raise bracket_error(line, "use `country=DE`")
            }
            if result.contains(",") {
              raise bracket_error(line, "use `, ` between entries")
            }
            raise bracket_error(
              line, "quote values containing colon-space or use comma-space between map entries",
            )
          }
          _ => raise bracket_error(line, "expected a separator between entries")
        }
        i += 1
      }
      (Word(trim_spaces(result)), i)
    }
    Some(Item(node)) => {
      if form == '[' && parts.get(start + 1) is Some(Colon) {
        raise bracket_error(line, list_colon)
      }
      (node, start + 1)
    }
    Some(Colon) if form == '[' => raise bracket_error(line, list_colon)
    Some(Comma) =>
      raise bracket_error(line, "expected an entry before the comma")
    _ => raise bracket_error(line, "expected an entry")
  }
}

///|
fn bracket_tree(
  chars : Array[Char],
  start : Int32,
  line : Int32,
) -> (Tree, Int32) raise TacitError {
  let form = chars[start]
  let (parts, end) = bracket_parts(chars, start, line)
  let mut in_comma_mode = false
  for i in 1..<parts.length() {
    if parts[i - 1] is Comma && parts[i] is Gap(_) {
      in_comma_mode = true
    }
  }
  let values = []
  let members : Array[(String, Tree)] = []
  let member_names : Set[String] = Set::new()
  let arguments = []
  let mut named = false
  let mut i = skip_gap(parts, 0)
  while i < parts.length() {
    let mut name = None
    if form != '[' {
      let after_key = skip_gap(parts, i + 1)
      if form == '{' || parts.get(after_key) is Some(Equals) {
        match parts.get(i) {
          Some(Item(Word(spelling))) => {
            name = Some(
              if starts(spelling, '"') {
                unquote(spelling, line)
              } else {
                spelling
              },
            )
            let after_separator = skip_gap(parts, after_key + 1)
            if form == '{' {
              if !(parts.get(after_key) is Some(Colon)) {
                let detail = if members.is_empty() {
                  "use `{a: 1}` or `(a=1)`"
                } else {
                  "quote values containing spaces or use comma-space between map entries"
                }
                raise bracket_error(line, detail)
              }
              if after_separator >= parts.length() ||
                parts[after_separator] is Comma {
                raise bracket_error(line, "expected a value after the map key")
              }
              if after_separator == after_key + 1 {
                raise bracket_error(line, "use `{a: 1}` or `(a=1)`")
              }
            } else if after_key != i + 1 || after_separator != after_key + 1 {
              raise bracket_error(
                line, "remove the spaces around `=` or use `: `",
              )
            }
            i = after_separator
          }
          _ =>
            raise bracket_error(line, "expected a map key before the separator")
        }
      } else if parts.get(after_key) is Some(Colon) {
        raise bracket_error(line, "use `country=DE`")
      }
    }
    let (value, next) = entry(parts, i, form, in_comma_mode, line)
    if form == '{' {
      let key = name.unwrap_or("")
      if member_names.contains(key) {
        raise bracket_error(line, "duplicate map key")
      }
      member_names.add(key)
      members.push((key, value))
    } else if form == '(' {
      if named && name == None {
        raise bracket_error(line, "positional argument after a named argument")
      }
      if name is Some(_) {
        named = true
      }
      arguments.push((name, value))
    } else {
      values.push(value)
    }
    let after_space = skip_gap(parts, next)
    if after_space == parts.length() {
      break
    }
    if parts[after_space] is Comma {
      let following = skip_gap(parts, after_space + 1)
      if following == parts.length() {
        raise bracket_error(
          line, "remove the trailing comma or add an entry after it",
        )
      }
      if !in_comma_mode || following == after_space + 1 {
        raise bracket_error(line, "use `, ` between entries")
      }
      i = following
    } else if !in_comma_mode && after_space > next {
      i = after_space
    } else {
      if form == '{' && value is Word(word) && word.contains(",") {
        raise bracket_error(line, "use `, ` between entries")
      }
      raise bracket_error(line, "expected a separator between entries")
    }
  }
  (
    if form == '[' {
      Sequence(values)
    } else if form == '{' {
      Members(members)
    } else {
      Arguments(arguments)
    },
    end,
  )
}

///|
fn type_tree(
  tree : Tree,
  schema : Resolved,
  line : Int32,
) -> Value raise TacitError {
  match tree {
    Word(token) => scalar(token, schema, line, true)
    Sequence(items) => {
      ignore(check_value(List([]), schema, line))
      let values = []
      for value in items {
        values.push(type_tree(value, schema.item(), line))
      }
      List(values)
    }
    Members(items) => {
      ignore(check_value(Object([]), schema, line))
      let values = []
      for pair in items {
        values.push((pair.0, type_tree(pair.1, schema.nested(pair.0), line)))
      }
      Object(values)
    }
    Arguments(items) => {
      ignore(check_value(Object([]), schema, line))
      let positions = schema.positions(line)
      let values = []
      let seen : Set[String] = Set::new()
      for index, pair in items {
        let key = match pair.0 {
          Some(key) => key
          None =>
            match positions.get(index) {
              Some(key) => key
              None =>
                raise bracket_error(
                  line,
                  if positions.is_empty() {
                    "positional arguments require x-tacit-positional"
                  } else {
                    "too many positional arguments"
                  },
                )
            }
        }
        if seen.contains(key) {
          raise bracket_error(line, "duplicate map key")
        }
        seen.add(key)
        values.push((key, type_tree(pair.1, schema.nested(key), line)))
      }
      Object(values)
    }
  }
}

///|
fn inline_value(
  text : String,
  schema : Resolved,
  line : Int32,
) -> Value raise TacitError {
  if is_open(text) && (schema.allows("object") || schema.allows("array")) {
    let chars = text.to_array()
    let (tree, end) = bracket_tree(chars, 0, line)
    if end != chars.length() {
      raise bracket_error(line, "unexpected text after closing bracket")
    }
    type_tree(tree, schema, line)
  } else {
    if text.contains("\n") {
      syntax(line, "value and indented block")
    }
    scalar(text, schema, line, false)
  }
}
