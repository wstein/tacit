//! Physical source positions and trivia. Schema-dependent layout is selected later.

use crate::generated::syntax::control;
use crate::{Error, ErrorKind};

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
}
