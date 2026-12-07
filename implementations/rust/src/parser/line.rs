//! Candidate forms within a physical or folded logical line.

/// Find the end of a leading quoted token, honoring JSON escape boundaries.
pub(crate) fn quoted_end(source: &str) -> Option<usize> {
    let source = source.strip_prefix('"')?;
    let mut escape = false;
    for (offset, ch) in source.char_indices() {
        if escape {
            escape = false;
        } else if ch == '\\' {
            escape = true;
        } else if ch == '"' {
            return Some(offset + 2);
        }
    }
    None
}

pub(crate) fn key_line(source: &str) -> Option<(&str, &str)> {
    let width = if source.starts_with('"') {
        quoted_end(source)?
    } else {
        source.find(' ').unwrap_or(source.len())
    };
    if width == 0 {
        return None;
    }
    let (key, tail) = source.split_at(width);
    if key.starts_with('"') {
        let tail = tail.strip_prefix(':').unwrap_or(tail);
        if !tail.is_empty() && !tail.starts_with(' ') {
            return None;
        }
        Some((key, tail.trim_start_matches(' ')))
    } else {
        let key = if key.len() > 1 {
            key.strip_suffix(':').unwrap_or(key)
        } else {
            key
        };
        Some((key, tail.trim_start_matches(' ')))
    }
}

/// Split outside quoted spans and bracketed subexpressions.
pub(crate) fn cells(source: &str, separator: Separator) -> Vec<&str> {
    let mut result = Vec::new();
    let mut stack = Vec::new();
    let mut start = 0;
    let mut quoted = false;
    let mut escaped = false;
    let mut cursor = source.char_indices().peekable();
    while let Some((offset, ch)) = cursor.next() {
        if quoted {
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                quoted = false;
            }
            continue;
        }
        if ch == '"'
            && (offset == start
                || !stack.is_empty()
                || matches!(
                    source.as_bytes().get(offset.wrapping_sub(1)),
                    Some(b' ' | b'=')
                ))
        {
            quoted = true;
            continue;
        }
        if let Some(close) = match ch {
            '[' => Some(']'),
            '{' => Some('}'),
            '(' => Some(')'),
            _ => None,
        } {
            let previous = source.as_bytes().get(offset.wrapping_sub(1));
            if matches!(separator, Separator::PositionalComma) {
                if offset == start || matches!(previous, Some(b' ' | b'=')) {
                    if let Some(width) = crate::lexer::balanced_prefix(&source[offset..]) {
                        while cursor
                            .peek()
                            .is_some_and(|(next, _)| *next < offset + width)
                        {
                            cursor.next();
                        }
                    }
                }
            } else if !matches!(separator, Separator::ScalarCell | Separator::Comma)
                && (offset == start || !stack.is_empty() || previous == Some(&b'='))
            {
                stack.push(close);
            }
        } else if stack.last() == Some(&ch) {
            stack.pop();
        }
        if !stack.is_empty() {
            continue;
        }
        let split = match separator {
            Separator::Word => ch == ' ',
            Separator::Cell | Separator::ScalarCell => {
                ch == ' ' && cursor.peek().is_some_and(|(_, next)| *next == ' ')
            }
            Separator::Comma | Separator::PositionalComma => {
                ch == ',' && cursor.peek().is_some_and(|(_, next)| *next == ' ')
            }
        };
        if split {
            result.push(source[start..offset].trim_matches(' '));
            while cursor.peek().is_some_and(|(_, next)| *next == ' ') {
                cursor.next();
            }
            start = cursor.peek().map_or(source.len(), |(offset, _)| *offset);
        }
    }
    result.push(source[start..].trim_matches(' '));
    result
}

#[derive(Clone, Copy)]
pub(crate) enum Separator {
    Word,
    Cell,
    ScalarCell,
    Comma,
    PositionalComma,
}

pub(crate) fn assignment(source: &str) -> Option<(&str, &str)> {
    let separator = if source.starts_with('"') {
        quoted_end(source)?
    } else {
        source.find('=')?
    };
    let (key, tail) = source.split_at(separator);
    let value = tail.strip_prefix('=')?;
    if key.is_empty()
        || value.is_empty()
        || value.starts_with(' ')
        || (!key.starts_with('"')
            && (key.starts_with(['[', '{', '(']) || key.chars().any(crate::lexer::protected_space)))
    {
        return None;
    }
    Some((key, value))
}

pub(crate) fn inline_items(source: &str) -> Option<Vec<&str>> {
    comma_items(source, cells(source, Separator::Comma))
}

pub(crate) fn comma_items<'a>(source: &'a str, parts: Vec<&'a str>) -> Option<Vec<&'a str>> {
    if source.starts_with(',') || source.ends_with(',') {
        return None;
    }
    if parts.len() == 1 {
        return Some(cells(source, Separator::Word));
    }
    let mut consumed = 0;
    for part in &parts {
        if part.is_empty() || part.starts_with(',') || part.ends_with(',') {
            return None;
        }
        if (part.contains('"') || part.contains(", ")) && quoted_end(part) != Some(part.len()) {
            return None;
        }
        let edge = crate::lexer::protected_space;
        if part.chars().next().is_some_and(edge) || part.chars().next_back().is_some_and(edge) {
            return None;
        }
        if !source[consumed..].starts_with(part) {
            return None;
        }
        consumed += part.len() + 2;
    }
    Some(parts)
}
