///|
fn width_ranges(source : String) -> Array[(Int32, Int32)] {
  let tokens = source
    .replace_all(old="\n", new=" ")
    .split(" ")
    .map(piece => piece.to_owned())
    .collect()
  let ranges = []
  for i in 0..<(tokens.length() / 2) {
    let a = @string.parse_int(tokens[2 * i]) catch {
      _ => abort("invalid Unicode width data")
    }
    let b = @string.parse_int(tokens[2 * i + 1]) catch {
      _ => abort("invalid Unicode width data")
    }
    ranges.push((a, b))
  }
  ranges
}

///|
fn width_contains(ranges : Array[(Int32, Int32)], point : Int32) -> Bool {
  let mut low = 0
  let mut high = ranges.length() - 1
  while low <= high {
    let mid = low + (high - low) / 2
    let (a, b) = ranges[mid]
    if point < a {
      high = mid - 1
    } else if point > b {
      low = mid + 1
    } else {
      return true
    }
  }
  false
}

///|
/// Deterministic display columns under the Tacit Unicode 17 width rules.
pub fn display_width(text : String) -> Int32 {
  let mut total = 0
  let mut last = 0
  let mut has_base = false
  let mut join_next = false
  let mut regional = false
  let mut keycap_state = 0
  let mut previous = -1
  for char in text.iter() {
    let point = char.to_int()
    let indicator = point >= 0x1F1E6 && point <= 0x1F1FF
    let keycap = point == 0x20E3 && keycap_state > 0
    let keycap_base = point == 0x23 ||
      point == 0x2A ||
      (point >= 0x30 && point <= 0x39)
    if point == 0xFE0E || point == 0xFE0F || keycap {
      if last > 0 &&
        (point != 0xFE0F || width_contains(emoji_character_ranges, previous)) {
        let adjusted = if point == 0xFE0E { 1 } else { 2 }
        total += adjusted - last
        last = adjusted
      }
    } else if !width_contains(zero_ranges, point) &&
      !(width_contains(modifier_ranges, point) &&
      width_contains(modifier_base_ranges, previous)) {
      last = if (join_next && width_contains(pictographic_ranges, point)) ||
        (regional && indicator) {
        0
      } else if width_contains(spacing_ranges, point) {
        1
      } else if indicator ||
        width_contains(emoji_ranges, point) ||
        width_contains(wide_ranges, point) {
        2
      } else {
        1
      }
      total += last
      has_base = true
    }
    keycap_state = if keycap_base {
      1
    } else if point == 0xFE0F && keycap_state == 1 {
      2
    } else {
      0
    }
    join_next = point == 0x200D && has_base
    regional = indicator && !regional
    previous = point
  }
  total
}
