///|
priv struct UriReference {
  scheme : String?
  authority : String?
  path : String
  query : String?
  fragment : String?
}

///|
fn split_uri_part(value : String, separator : Char) -> (String, String?) {
  let chars = value.to_array()
  for i, char in chars {
    if char == separator {
      return (slice(chars, 0, i), Some(slice(chars, i + 1, chars.length())))
    }
  }
  (value, None)
}

///|
fn uri_alpha(char : Char) -> Bool {
  (char >= 'A' && char <= 'Z') || (char >= 'a' && char <= 'z')
}

///|
fn split_uri_scheme(value : String) -> (String?, String) {
  let chars = value.to_array()
  guard chars.get(0) is Some(first) && uri_alpha(first) else {
    return (None, value)
  }
  for i in 1..<chars.length() {
    let char = chars[i]
    if char == ':' {
      return (Some(slice(chars, 0, i)), slice(chars, i + 1, chars.length()))
    }
    if !uri_alpha(char) &&
      !(char >= '0' && char <= '9') &&
      char != '+' &&
      char != '-' &&
      char != '.' {
      break
    }
  }
  (None, value)
}

///|
fn parse_uri_reference(value : String) -> UriReference {
  let (address, fragment) = split_uri_part(value, '#')
  let (route, query) = split_uri_part(address, '?')
  let (scheme, location) = split_uri_scheme(route)
  if location.has_prefix("//") {
    let chars = location.to_array()
    let (authority, tail) = split_uri_part(slice(chars, 2, chars.length()), '/')
    {
      scheme,
      authority: Some(authority),
      path: tail.map(part => "/" + part).unwrap_or(""),
      query,
      fragment,
    }
  } else {
    { scheme, authority: None, path: location, query, fragment, }
  }
}

///|
fn uri_path_prefix(chars : Array[Char], start : Int32, prefix : String) -> Bool {
  for offset, char in prefix.to_array() {
    if chars.get(start + offset) != Some(char) {
      return false
    }
  }
  true
}

///|
/// RFC 3986 §5.2.4. Keep each output segment with its leading slash so
/// repeated slashes and directory-ending references remain significant.
fn remove_uri_dot_segments(path : String) -> String {
  let chars = path.to_array()
  let parts = []
  let mut i = 0
  while i < chars.length() {
    if uri_path_prefix(chars, i, "../") {
      i += 3
    } else if uri_path_prefix(chars, i, "./") {
      i += 2
    } else if uri_path_prefix(chars, i, "/./") {
      i += 2
    } else if uri_path_prefix(chars, i, "/../") {
      ignore(parts.pop())
      i += 3
    } else {
      let left = chars.length() - i
      if (left == 1 && chars[i] == '.') ||
        (left == 2 && uri_path_prefix(chars, i, "..")) {
        break
      }
      if (left == 2 && uri_path_prefix(chars, i, "/.")) ||
        (left == 3 && uri_path_prefix(chars, i, "/..")) {
        if left == 3 {
          ignore(parts.pop())
        }
        parts.push("/")
        break
      }
      let start = i
      i += 1
      while i < chars.length() && chars[i] != '/' {
        i += 1
      }
      parts.push(slice(chars, start, i))
    }
  }
  parts.join("")
}

///|
fn merge_uri_paths(base : UriReference, path : String) -> String {
  if base.authority is Some(_) && base.path == "" {
    return "/" + path
  }
  let chars = base.path.to_array()
  let mut end = chars.length()
  while end > 0 && chars[end - 1] != '/' {
    end -= 1
  }
  slice(chars, 0, end) + path
}

///|
fn resolve_uri(base : String, reference : String) -> String {
  let relative = parse_uri_reference(reference)
  let origin = parse_uri_reference(base)
  let target = if relative.scheme is Some(_) {
    { ..relative, path: remove_uri_dot_segments(relative.path), }
  } else if relative.authority is Some(_) {
    {
      ..relative,
      scheme: origin.scheme,
      path: remove_uri_dot_segments(relative.path),
    }
  } else if relative.path == "" {
    let query = if relative.query is Some(_) {
      relative.query
    } else {
      origin.query
    }
    {
      ..relative,
      scheme: origin.scheme,
      authority: origin.authority,
      path: origin.path,
      query,
    }
  } else {
    let path = if relative.path.has_prefix("/") {
      relative.path
    } else {
      merge_uri_paths(origin, relative.path)
    }
    {
      ..relative,
      scheme: origin.scheme,
      authority: origin.authority,
      path: remove_uri_dot_segments(path),
    }
  }
  target.scheme.map(scheme => scheme + ":").unwrap_or("") +
  target.authority.map(authority => "//" + authority).unwrap_or("") +
  target.path +
  target.query.map(query => "?" + query).unwrap_or("") +
  target.fragment.map(fragment => "#" + fragment).unwrap_or("")
}

///|
fn uri_hex_digit(char : Char) -> Int32? {
  if char >= '0' && char <= '9' {
    Some(char.to_int() - '0'.to_int())
  } else if char >= 'a' && char <= 'f' {
    Some(char.to_int() - 'a'.to_int() + 10)
  } else if char >= 'A' && char <= 'F' {
    Some(char.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
fn uri_escaped_byte(chars : Array[Char], start : Int32) -> Int32? {
  guard chars.get(start) == Some('%') &&
    chars.get(start + 1) is Some(a) &&
    chars.get(start + 2) is Some(b) &&
    uri_hex_digit(a) is Some(high) &&
    uri_hex_digit(b) is Some(low) else {
    return None
  }
  Some(high * 16 + low)
}

///|
/// Fragment identifiers encode percent escapes as UTF-8 bytes.
fn decode_uri_fragment(fragment : String) -> String? {
  let chars = fragment.to_array()
  let result = StringBuilder::new()
  let mut i = 0
  while i < chars.length() {
    if chars[i] != '%' {
      result.write_char(chars[i])
      i += 1
      continue
    }
    guard uri_escaped_byte(chars, i) is Some(first) else { return None }
    let (width, minimum, initial) = if first < 0x80 {
      (1, 0, first)
    } else if first >= 0xc2 && first <= 0xdf {
      (2, 0x80, first - 0xc0)
    } else if first >= 0xe0 && first <= 0xef {
      (3, 0x800, first - 0xe0)
    } else if first >= 0xf0 && first <= 0xf4 {
      (4, 0x10000, first - 0xf0)
    } else {
      return None
    }
    let mut point = initial
    for offset in 1..<width {
      guard uri_escaped_byte(chars, i + 3 * offset) is Some(byte) &&
        byte >= 0x80 &&
        byte <= 0xbf else {
        return None
      }
      point = point * 64 + byte - 0x80
    }
    if point < minimum ||
      point > 0x10ffff ||
      (point >= 0xd800 && point <= 0xdfff) {
      return None
    }
    result.write_char(point.unsafe_to_char())
    i += width * 3
  }
  Some(result.to_string())
}
