//! Physical source positions and trivia. Schema-dependent layout is selected later.

use crate::generated::syntax::control;
use crate::{Error, ErrorKind};

pub(crate) fn protected_space(ch: char) -> bool {
    crate::generated::syntax::white_space(ch) || crate::generated::syntax::bom(ch)
}

/// A physical source line with comment trivia retained for text blocks.
#[derive(Clone, Debug)]
pub(crate) struct Line<'a> {
    pub(crate) number: u32,
    pub(crate) indent: usize,
    pub(crate) physical: &'a str,
    pub(crate) text: &'a str,
    pub(crate) comment: Option<&'a str>,
}

impl Line<'_> {
    // Tabs are allowed in comments and text blocks. Only the selected
    // production knows whether a physical line is in a text block.
    pub(crate) fn check_syntax_tab(&self) -> Result<(), Error> {
        if let Some(offset) = self.text.find('\t') {
            return Err(source_error(
                self.number,
                self.indent + self.text[..offset].chars().count() + 1,
                "Tab is not allowed here. Use a space.".into(),
            ));
        }
        Ok(())
    }
}

pub(crate) fn physical_lines(source: &str) -> Result<Vec<Line<'_>>, Error> {
    let mut result = Vec::new();
    let mut remainder = source;
    let mut number = 1;
    loop {
        let (raw, next) = match remainder.split_once('\n') {
            Some((line, next)) => (line.strip_suffix('\r').unwrap_or(line), Some(next)),
            None => (remainder, None),
        };
        if let Some((column, ch)) = raw
            .chars()
            .enumerate()
            .find(|&(_, ch)| ch != '\t' && control(ch))
        {
            return Err(source_error(
                number,
                column + 1,
                format!("control character U+{:04X} is not allowed", ch as u32),
            ));
        }
        let physical = raw.trim_end_matches(' ');
        let body = physical.trim_start_matches(' ');
        let (content, comment) = match comment_offset(raw.trim_start_matches(' ')) {
            Some(offset) => (body[..offset].trim_end_matches(' '), Some(&body[offset..])),
            None => (body, None),
        };
        result.push(Line {
            number,
            indent: physical.len() - body.len(),
            physical,
            text: content,
            comment,
        });
        let Some(next) = next else { break };
        remainder = next;
        number += 1;
    }
    Ok(result)
}

fn comment_offset(body: &str) -> Option<usize> {
    let mut quote = false;
    let mut escape = false;
    let bytes = body.as_bytes();
    for (offset, &byte) in bytes.iter().enumerate() {
        let previous = offset.checked_sub(1).map(|previous| bytes[previous]);
        if quote {
            if escape {
                escape = false;
            } else if byte == b'\\' {
                escape = true;
            } else if byte == b'"' {
                quote = false;
            }
        } else if byte == b'"' && matches!(previous, None | Some(b' ' | b'=' | b'[' | b'{' | b'('))
        {
            quote = true;
        } else if byte == b'#'
            && (offset == 0 || (previous == Some(b' ') && bytes.get(offset + 1) == Some(&b' ')))
        {
            return Some(offset);
        }
    }
    None
}

fn source_error(line: u32, column: usize, detail: String) -> Error {
    Error {
        kind: ErrorKind::Syntax,
        line,
        column: Some(column as u32),
        schema_pointer: None,
        detail,
    }
}

/// A line after folding a balanced multiline container, with the original
/// physical span retained for diagnostics and text blocks.
#[derive(Debug)]
pub(crate) struct LogicalLine<'a> {
    pub(crate) text: std::borrow::Cow<'a, str>,
    pub(crate) physical: std::ops::Range<usize>,
}

pub(crate) fn logical_lines<'a>(lines: &[Line<'a>]) -> Vec<LogicalLine<'a>> {
    let mut result = Vec::new();
    let mut index = 0;
    while let Some(line) = lines.get(index) {
        let start = index;
        let mut open = Vec::new();
        index += 1;
        let mut text = std::borrow::Cow::Borrowed(line.text);
        if balance(line.text, line.indent, &mut open) && !open.is_empty() {
            if let Some((end, folded)) = continuation(lines, start, &mut open) {
                index = end;
                text = std::borrow::Cow::Owned(folded);
            }
        }
        result.push(LogicalLine {
            text,
            physical: start..index,
        });
    }
    result
}

fn continuation(
    lines: &[Line<'_>],
    start: usize,
    open: &mut Vec<(usize, u8)>,
) -> Option<(usize, String)> {
    let mut chunks = vec![lines[start].text];
    for (index, line) in lines.iter().enumerate().skip(start + 1) {
        if line.text.is_empty() {
            continue;
        }
        let (opener_indent, closer) = *open.last()?;
        let closes = line.text.as_bytes().first() == Some(&closer);
        if line.indent < opener_indent + usize::from(!closes) {
            return None;
        }
        if open.len() == 1
            && chunks.len() == 1
            && line.indent == opener_indent
            && closes
            && line.text.as_bytes().get(1) == Some(&b' ')
            && !line.text.contains('=')
        {
            return None;
        }
        if !balance(line.text, line.indent, open) {
            return None;
        }
        chunks.push(line.text);
        if open.is_empty() {
            return Some((index + 1, chunks.join("\n")));
        }
    }
    None
}

fn balance(text: &str, indent: usize, open: &mut Vec<(usize, u8)>) -> bool {
    scan_balance(text, indent, open, false, false).is_some()
}

pub(crate) fn balanced_prefix(text: &str) -> Option<usize> {
    scan_balance(text, 0, &mut Vec::new(), true, false)
}

/// Find the opening root container's boundary, checking every quoted token.
pub(crate) fn root_bracket_prefix(text: &str) -> Option<usize> {
    scan_balance(text, 0, &mut Vec::new(), true, true)
}

fn valid_quoted_token(content: &str) -> bool {
    let mut chars = content.chars();
    while let Some(ch) = chars.next() {
        if control(ch) {
            return false;
        }
        if ch == '\\' {
            match chars.next() {
                Some('"' | '\\' | '/' | 'b' | 'f' | 'n' | 'r' | 't') => {}
                Some('u')
                    if (0..4).all(|_| chars.next().is_some_and(|c| c.is_ascii_hexdigit())) => {}
                _ => return false,
            }
        }
    }
    true
}

fn scan_balance(
    text: &str,
    indent: usize,
    open: &mut Vec<(usize, u8)>,
    stop_at_close: bool,
    strict_quotes: bool,
) -> Option<usize> {
    let bytes = text.as_bytes();
    let mut index = 0;
    while let Some(&byte) = bytes.get(index) {
        let previous = index.checked_sub(1).map(|previous| bytes[previous]);
        if strict_quotes && byte == b'"' {
            let end = crate::parser::line::quoted_end(&text[index..])? + index;
            if !valid_quoted_token(&text[index + 1..end - 1]) {
                return None;
            }
            index = end;
            continue;
        }
        if byte == b'"' && matches!(previous, None | Some(b' ' | b'=' | b'[' | b'{' | b'(')) {
            index += 1;
            let mut closed = false;
            while let Some(&quoted) = bytes.get(index) {
                index += 1;
                if quoted == b'\\' {
                    index += 1;
                } else if quoted == b'"' {
                    closed = true;
                    break;
                }
            }
            if !closed && !open.is_empty() {
                return None;
            }
            continue;
        }
        match byte {
            b'[' | b'{' | b'('
                if !open.is_empty() || matches!(previous, None | Some(b' ' | b'=')) =>
            {
                let closer = match byte {
                    b'[' => b']',
                    b'{' => b'}',
                    _ => b')',
                };
                open.push((indent, closer));
            }
            b']' | b'}' | b')' => match open.pop() {
                Some((_, closer)) if closer != byte => return None,
                Some(_) if stop_at_close && open.is_empty() => return Some(index + 1),
                _ => {}
            },
            _ => {}
        }
        index += 1;
    }
    (!stop_at_close).then_some(index)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_comment_boundaries_and_original_text() {
        let input = "  title \"a # b\" # comment\r\n  color #fff\n  # full\tline\n";
        let lines = physical_lines(input).unwrap();
        assert_eq!(lines[0].number, 1);
        assert_eq!(lines[0].indent, 2);
        assert_eq!(lines[0].text, "title \"a # b\"");
        assert_eq!(lines[0].physical, "  title \"a # b\" # comment");
        assert_eq!(lines[0].comment, Some("# comment"));
        assert_eq!(lines[1].text, "color #fff");
        assert_eq!(lines[2].comment, Some("# full\tline"));
        lines[2].check_syntax_tab().unwrap();
    }

    #[test]
    fn counts_columns_by_code_point() {
        let lines = physical_lines("# comment\r\n  €\tword").unwrap();
        let error = lines[1].check_syntax_tab().unwrap_err();
        assert_eq!((error.line, error.column), (2, Some(4)));
        let error = physical_lines("α💚\r").unwrap_err();
        assert_eq!((error.line, error.column), (1, Some(3)));
    }

    #[test]
    fn folds_multiline_containers_with_physical_spans() {
        let lines = physical_lines("address (\n  10115, # zip\n  Berlin\n)\nactive true").unwrap();
        let logical = logical_lines(&lines);
        assert_eq!(logical[0].text, "address (\n10115,\nBerlin\n)");
        assert_eq!(logical[0].physical, 0..4);
        assert_eq!(logical[1].text, "active true");
        assert_eq!(logical[1].physical, 4..5);
    }

    #[test]
    fn leaves_a_sibling_key_outside_an_incomplete_container() {
        let lines = physical_lines("note [\n] 2").unwrap();
        let logical = logical_lines(&lines);
        assert_eq!(logical.len(), 2);
        assert_eq!(logical[1].text, "] 2");
    }
}
