///|
priv suberror PatternError {
  InvalidPattern
  UnsupportedPattern(String)
}

///|
priv struct PatternSource {
  chars : Array[Char]
  mut cursor : Int32
}

///|
fn PatternSource::peek(self : PatternSource) -> Char? {
  self.chars.get(self.cursor)
}

///|
fn PatternSource::take(self : PatternSource, ch : Char) -> Bool {
  if self.peek() == Some(ch) {
    self.cursor += 1
    true
  } else {
    false
  }
}

///|
fn PatternSource::next(self : PatternSource) -> Char raise PatternError {
  match self.peek() {
    Some(ch) => {
      self.cursor += 1
      ch
    }
    None => raise InvalidPattern
  }
}

///|
fn pattern_hex(ch : Char) -> Int32 raise PatternError {
  if ch >= '0' && ch <= '9' {
    ch.to_int() - '0'.to_int()
  } else if ch >= 'a' && ch <= 'f' {
    ch.to_int() - 'a'.to_int() + 10
  } else if ch >= 'A' && ch <= 'F' {
    ch.to_int() - 'A'.to_int() + 10
  } else {
    raise InvalidPattern
  }
}

///|
fn PatternSource::hex_escape(
  self : PatternSource,
  kind : Char,
) -> Int32 raise PatternError {
  let mut point = 0
  if kind == 'u' && self.take('{') {
    point = pattern_hex(self.next())
    while !self.take('}') {
      let digit = pattern_hex(self.next())
      if point > 0x10ffff / 16 {
        raise InvalidPattern
      }
      point = point * 16 + digit
    }
  } else {
    for _ in 0..<(if kind == 'x' { 2 } else { 4 }) {
      point = point * 16 + pattern_hex(self.next())
    }
  }
  if point > 0x10ffff {
    raise InvalidPattern
  }
  if point >= 0xd800 && point <= 0xdfff {
    raise UnsupportedPattern("surrogate code units are unsupported")
  }
  point
}

///|
fn pattern_ranges(ch : Char) -> Array[(Int32, Int32)]? {
  match ch {
    'd' | 'D' => Some([(0x30, 0x39)])
    'w' | 'W' => Some([(0x30, 0x39), (0x41, 0x5a), (0x5f, 0x5f), (0x61, 0x7a)])
    's' | 'S' =>
      Some([
        (0x09, 0x0d),
        (0x20, 0x20),
        (0xa0, 0xa0),
        (0x1680, 0x1680),
        (0x2000, 0x200a),
        (0x2028, 0x2029),
        (0x202f, 0x202f),
        (0x205f, 0x205f),
        (0x3000, 0x3000),
        (0xfeff, 0xfeff),
      ])
    _ => None
  }
}

///|
fn complement_pattern_ranges(
  ranges : Array[(Int32, Int32)],
) -> Array[(Int32, Int32)] {
  let result = []
  let mut start = 0
  for range in ranges {
    if start < range.0 {
      result.push((start, range.0 - 1))
    }
    start = range.1 + 1
  }
  if start <= 0x10ffff {
    result.push((start, 0x10ffff))
  }
  result
}

///|
fn pattern_write_point(out : StringBuilder, point : Int32) -> Unit {
  out.write_string("\\u{")
  out.write_string(point.to_string(radix=16))
  out.write_char('}')
}

///|
fn pattern_write_ranges(
  out : StringBuilder,
  ranges : Array[(Int32, Int32)],
) -> Unit {
  for range in ranges {
    pattern_write_point(out, range.0)
    if range.0 != range.1 {
      out.write_char('-')
      pattern_write_point(out, range.1)
    }
  }
}

///|
fn pattern_decimal(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn pattern_letter(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn PatternSource::literal_escape(
  self : PatternSource,
  ch : Char,
  in_class : Bool,
) -> Int32 raise PatternError {
  match ch {
    'n' => 10
    'r' => 13
    't' => 9
    'f' => 12
    'v' => 11
    'b' if in_class => 8
    '0' if !(self.peek() is Some(next) && pattern_decimal(next)) => 0
    'c' => {
      let letter = self.next()
      if !pattern_letter(letter) {
        raise InvalidPattern
      }
      letter.to_int() & 31
    }
    'x' | 'u' => self.hex_escape(ch)
    '^'
    | '$'
    | '\\'
    | '.'
    | '*'
    | '+'
    | '?'
    | '('
    | ')'
    | '['
    | ']'
    | '{'
    | '}'
    | '|'
    | '/' => ch.to_int()
    '-' if in_class => ch.to_int()
    'p' | 'P' if self.peek() == Some('{') =>
      raise UnsupportedPattern("Unicode property escapes are unsupported")
    ch if !in_class && ((ch >= '1' && ch <= '9') || ch == 'k') =>
      raise UnsupportedPattern("backreferences are unsupported")
    _ => raise InvalidPattern
  }
}

///|
fn PatternSource::class_element(
  self : PatternSource,
) -> (Int32?, Array[(Int32, Int32)]) raise PatternError {
  let ch = self.next()
  if ch != '\\' {
    return (Some(ch.to_int()), [])
  }
  let escaped = self.next()
  match pattern_ranges(escaped) {
    Some(ranges) =>
      if escaped >= 'A' && escaped <= 'Z' {
        (None, complement_pattern_ranges(ranges))
      } else {
        (None, ranges)
      }
    None => (Some(self.literal_escape(escaped, true)), [])
  }
}

///|
fn PatternSource::write_class(
  self : PatternSource,
  out : StringBuilder,
) -> Unit raise PatternError {
  let negate = self.take('^')
  if self.take(']') {
    // The host does not recognize ECMAScript's empty character classes.
    // These are, respectively, any scalar and the complement of any scalar.
    out.write_string(if negate { "." } else { "[^\\u{0}-\\u{10ffff}]" })
    return
  }
  out.write_char('[')
  if negate {
    out.write_char('^')
  }
  while !self.take(']') {
    let (point, ranges) = self.class_element()
    if self.take('-') {
      if self.peek() == Some(']') {
        pattern_write_point(out, 45)
      } else {
        let (last, _) = self.class_element()
        match (point, last) {
          (Some(lo), Some(hi)) if lo <= hi => {
            pattern_write_ranges(out, [(lo, hi)])
            continue
          }
          _ => raise InvalidPattern
        }
      }
    }
    match point {
      Some(point) => pattern_write_point(out, point)
      None => pattern_write_ranges(out, ranges)
    }
  }
  out.write_char(']')
}

///|
fn PatternSource::repeat_count(
  self : PatternSource,
  out : StringBuilder,
) -> Int32 raise PatternError {
  guard self.peek() is Some(first) && pattern_decimal(first) else {
    raise InvalidPattern
  }
  let mut count = 0
  while self.peek() is Some(ch) && pattern_decimal(ch) {
    ignore(self.next())
    count = count * 10 + ch.to_int() - '0'.to_int()
    if count > 65535 {
      raise UnsupportedPattern("repetition count exceeds 65535")
    }
  }
  out.write_string(count.to_string())
  count
}

///|
fn PatternSource::write_repeat(
  self : PatternSource,
  out : StringBuilder,
) -> Unit raise PatternError {
  out.write_char('{')
  let minimum = self.repeat_count(out)
  if self.take(',') {
    out.write_char(',')
    if self.peek() != Some('}') && self.repeat_count(out) < minimum {
      raise InvalidPattern
    }
  }
  if !self.take('}') {
    raise InvalidPattern
  }
  out.write_char('}')
}

///|
fn portable_pattern(pattern : String) -> String raise PatternError {
  let chars = pattern.to_array()
  if chars.length() > 4096 {
    raise UnsupportedPattern("pattern exceeds 4096 characters")
  }
  let source = PatternSource::{ chars, cursor: 0, }
  let out = StringBuilder::new()
  let mut depth = 0
  let mut can_quantify = false
  while source.peek() is Some(_) {
    let ch = source.next()
    let previous_can_quantify = can_quantify
    can_quantify = true
    match ch {
      '[' => source.write_class(out)
      '.' => out.write_string("[^\\n\\r\\u{2028}\\u{2029}]")
      '^' | '$' | '|' => {
        out.write_char(ch)
        can_quantify = false
      }
      '*' | '+' | '?' | '{' => {
        if !previous_can_quantify {
          raise InvalidPattern
        }
        if ch == '{' {
          source.write_repeat(out)
        } else {
          out.write_char(ch)
        }
        if source.take('?') {
          out.write_char('?')
        }
        can_quantify = false
      }
      '(' => {
        can_quantify = false
        depth += 1
        if depth > 64 {
          raise UnsupportedPattern("group nesting exceeds 64 levels")
        }
        out.write_char('(')
        if source.take('?') {
          if !source.take(':') {
            raise UnsupportedPattern("unsupported group extension")
          }
          out.write_string("?:")
        }
      }
      ')' => {
        depth -= 1
        if depth < 0 {
          raise InvalidPattern
        }
        out.write_char(')')
      }
      ']' | '}' => raise InvalidPattern
      '\\' => {
        let escaped = source.next()
        match pattern_ranges(escaped) {
          Some(ranges) => {
            out.write_char('[')
            if escaped >= 'A' && escaped <= 'Z' {
              out.write_char('^')
            }
            pattern_write_ranges(out, ranges)
            out.write_char(']')
          }
          None =>
            if escaped == 'b' || escaped == 'B' {
              can_quantify = false
              out.write_char('\\')
              out.write_char(escaped)
            } else {
              pattern_write_point(out, source.literal_escape(escaped, false))
            }
        }
      }
      _ => out.write_char(ch)
    }
  }
  if depth != 0 {
    raise InvalidPattern
  }
  out.to_string()
}

///|
fn compile_schema_pattern(
  pattern : String,
  pointer : String,
) -> @string.Regex raise TacitError {
  let translated = portable_pattern(pattern) catch {
    InvalidPattern =>
      raise SchemaDiagnostic(pointer, "invalid patternProperties expression")
    UnsupportedPattern(detail) =>
      raise SchemaDiagnostic(
        pointer,
        "unsupported patternProperties expression: " + detail,
      )
  }
  @string.Regex(translated[:]) catch {
    _ => raise SchemaDiagnostic(pointer, "invalid patternProperties expression")
  }
}
