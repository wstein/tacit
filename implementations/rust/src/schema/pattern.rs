//! Dependency-free matching for the literal and character-class forms
//! used by the shared Core schemas. Unsupported expressions fall through.

pub(super) fn matches(pattern: &str, value: &str) -> bool {
    let (front, body) = pattern
        .strip_prefix('^')
        .map_or((false, pattern), |p| (true, p));
    let (back, body) = body.strip_suffix('$').map_or((false, body), |p| (true, p));
    let literal = |part: &str| {
        !part.contains([
            '.', '^', '$', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|', '\\',
        ])
    };
    let starts = std::iter::once(0)
        .chain(value.char_indices().skip(1).map(|(index, _)| index))
        .chain(std::iter::once(value.len()));
    let Some((prefix, tail)) = body.split_once('[') else {
        return literal(body)
            && match (front, back) {
                (true, true) => value == body,
                (true, false) => value.starts_with(body),
                (false, true) => value.ends_with(body),
                (false, false) => value.contains(body),
            };
    };
    let Some((class, suffix)) = tail.split_once(']') else {
        return false;
    };
    if class.is_empty() || class.contains(['\\', '[', '^']) || !literal(prefix) {
        return false;
    }
    let (min, max, suffix) = match suffix.as_bytes().first() {
        Some(b'+') => (1, usize::MAX, &suffix[1..]),
        Some(b'*') => (0, usize::MAX, &suffix[1..]),
        Some(b'?') => (0, 1, &suffix[1..]),
        _ => (1, 1, suffix),
    };
    if !literal(suffix) {
        return false;
    }
    let mut ranges = Vec::new();
    let mut chars = class.chars().peekable();
    while let Some(from) = chars.next() {
        if chars.peek() == Some(&'-') {
            chars.next();
            if let Some(to) = chars.next() {
                if from > to {
                    return false;
                }
                ranges.push(from..=to);
            } else {
                ranges.extend([from..=from, '-'..='-']);
            }
        } else {
            ranges.push(from..=from);
        }
    }
    for start in starts.take(if front { 1 } else { usize::MAX }) {
        let Some(rest) = value[start..].strip_prefix(prefix) else {
            continue;
        };
        let remainders = std::iter::once(rest).chain(
            rest.char_indices()
                .take_while(|(_, ch)| ranges.iter().any(|range| range.contains(ch)))
                .map(|(index, ch)| &rest[index + ch.len_utf8()..]),
        );
        for (count, remainder) in remainders.enumerate().take(max.saturating_add(1)).skip(min) {
            if count <= max
                && if back {
                    remainder == suffix
                } else {
                    remainder.starts_with(suffix)
                }
            {
                return true;
            }
        }
    }
    false
}
