///|
/// A Tacit value. Objects retain member order and numbers retain their spelling.
#derive(Eq, Debug)
pub(all) enum Value {
  Null
  Bool(Bool)
  Number(String)
  Text(String)
  List(Array[Value])
  Object(Array[(String, Value)])
}

///|
#derive(Eq, Debug)
pub(all) enum ErrorKind {
  Syntax
  Type
  Schema
}

///|
#derive(Debug)
pub(all) suberror TacitError {
  Diagnostic(ErrorKind, Int32, Int32?, String)
  SchemaDiagnostic(String, String)
  FormatDiagnostic(String)
}

///|
fn syntax(line : Int32, detail : String) -> Unit raise TacitError {
  raise Diagnostic(Syntax, line, None, detail)
}

///|
fn value_type(value : Value) -> String {
  match value {
    Null => "null"
    Bool(_) => "boolean"
    Number(spelling) =>
      if integral_number(spelling) {
        "integer"
      } else {
        "number"
      }
    Text(_) => "string"
    List(_) => "array"
    Object(_) => "object"
  }
}

///|
pub fn Value::property(self : Value, key : String) -> Value? {
  if self is Object(entries) {
    for entry in entries {
      if entry.0 == key {
        return Some(entry.1)
      }
    }
  }
  None
}

///|
fn Value::get(self : Value, key : String) -> Value {
  self.property(key).unwrap_or(Null)
}

///|
fn Value::text(self : Value) -> String? {
  if self is Text(s) {
    Some(s)
  } else {
    None
  }
}

///|
fn Value::list(self : Value) -> Array[Value] {
  if self is List(items) {
    items
  } else {
    []
  }
}

///|
fn Value::entries(self : Value) -> Array[(String, Value)] {
  if self is Object(entries) {
    entries
  } else {
    []
  }
}

///|
fn is_digit(c : Char) -> Bool {
  c >= '0' && c <= '9'
}

///|
fn is_number(s : String) -> Bool {
  let chars = s.to_array()
  let n = chars.length()
  if n == 0 {
    return false
  }
  let mut i = if chars[0] == '-' { 1 } else { 0 }
  if i >= n || !is_digit(chars[i]) {
    return false
  }
  if chars[i] == '0' {
    i += 1
  } else {
    while i < n && is_digit(chars[i]) {
      i += 1
    }
  }
  if i < n && chars[i] == '.' {
    i += 1
    let start = i
    while i < n && is_digit(chars[i]) {
      i += 1
    }
    if i == start {
      return false
    }
  }
  if i < n && (chars[i] == 'e' || chars[i] == 'E') {
    i += 1
    if i < n && (chars[i] == '+' || chars[i] == '-') {
      i += 1
    }
    let start = i
    while i < n && is_digit(chars[i]) {
      i += 1
    }
    if i == start {
      return false
    }
  }
  i == n
}

///|
pub fn Value::json(self : Value) -> String {
  match self {
    Null => "null"
    Bool(b) => if b { "true" } else { "false" }
    Number(s) => s
    Text(s) => Json::string(s).stringify()
    List(values) => "[" + values.map(v => v.json()).join(",") + "]"
    Object(entries) =>
      "{" +
      entries.map(pair => Text(pair.0).json() + ":" + pair.1.json()).join(",") +
      "}"
  }
}

///|
fn integral_number(spelling : String) -> Bool {
  let chars = spelling.to_array()
  let mut i = if starts(spelling, '-') { 1 } else { 0 }
  let mut fractional = 0
  let mut trailing = 0
  let mut nonzero = false
  let mut after_dot = false
  while i < chars.length() && chars[i] != 'e' && chars[i] != 'E' {
    let c = chars[i]
    if c == '.' {
      after_dot = true
    } else {
      if after_dot {
        fractional += 1
      }
      if c == '0' {
        trailing += 1
      } else {
        nonzero = true
        trailing = 0
      }
    }
    i += 1
  }
  if !nonzero {
    return true
  }
  let mut exponent = 0
  if i < chars.length() {
    i += 1
    let minus = chars.get(i) == Some('-')
    if minus || chars.get(i) == Some('+') {
      i += 1
    }
    while i < chars.length() && exponent <= chars.length() {
      exponent = exponent * 10 + chars[i].to_int() - '0'.to_int()
      i += 1
    }
    if minus {
      exponent = -exponent
    }
  }
  exponent + trailing >= fractional
}

///|
fn schema_json_value(json : Json) -> Value {
  match json {
    Json::Null => Null
    Json::True => Bool(true)
    Json::False => Bool(false)
    Json::Number(value, repr~) => Number(repr.unwrap_or(value.to_string()))
    Json::String(text) => Text(text)
    Json::Array(values) => List(values.map(schema_json_value))
    Json::Object(properties) => {
      let entries = []
      for key, value in properties {
        entries.push((key, schema_json_value(value)))
      }
      Object(entries)
    }
  }
}
