//! Schema-independent bracket tree. The typer owns conversion of bare lexemes.

use std::{borrow::Cow, collections::HashSet};

use crate::generated::syntax::{bracket_delimiter, conditional_separator, control, white_space};
use crate::{Error, ErrorKind, Value};

#[derive(Debug, Eq, PartialEq)]
pub(crate) enum Tree<'a> {
    Bare(Cow<'a, str>),
    Quoted(String),
    List(Vec<Tree<'a>>),
    Map(Vec<(String, Tree<'a>)>),
    Arguments(Vec<(Option<String>, Tree<'a>)>),
}

enum Token<'a> {
    Word(&'a str),
    Quoted(String),
    Nested(Tree<'a>),
    Space,
    Comma,
    Colon,
    Equals,
}

struct Parser<'a> {
    source: &'a str,
    at: usize,
}

pub(crate) fn parse(text: &str) -> Result<Tree<'_>, Error> {
    let mut parser = Parser {
        source: text,
        at: 0,
    };
    let tree = parser.container(0)?;
    if parser.at != text.len() {
        return Err(parser.error("unexpected text after closing bracket"));
    }
    Ok(tree)
}

impl<'a> Parser<'a> {
    fn peek(&self) -> Option<char> {
        self.source[self.at..].chars().next()
    }

    fn next(&mut self) -> Option<char> {
        let ch = self.peek()?;
        self.at += ch.len_utf8();
        Some(ch)
    }

    fn error(&self, detail: &str) -> Error {
        let prefix = &self.source[..self.at];
        Error {
            kind: ErrorKind::Syntax,
            line: (prefix.bytes().filter(|&b| b == b'\n').count() + 1) as u32,
            column: Some((prefix.rsplit('\n').next().unwrap_or("").chars().count() + 1) as u32),
            schema_pointer: None,
            detail: format!("invalid bracketed Tacit: {detail}"),
        }
    }

    fn container(&mut self, depth: usize) -> Result<Tree<'a>, Error> {
        if depth > 256 {
            return Err(self.error("bracket nesting limit exceeded"));
        }
        let opener = self.next();
        let close = match opener {
            Some('[') => ']',
            Some('{') => '}',
            Some('(') => ')',
            _ => return Err(self.error("expected an opening delimiter")),
        };
        let mut tokens = Vec::new();
        loop {
            let at = self.at;
            let token = match self.peek() {
                Some(ch) if ch == close => {
                    self.next();
                    break;
                }
                Some(']' | '}' | ')') => return Err(self.error("unexpected closing bracket")),
                Some('[' | '{' | '(') => Token::Nested(self.container(depth + 1)?),
                Some('"') => Token::Quoted(self.quoted()?),
                Some(' ' | '\n') => {
                    self.next();
                    while matches!(self.peek(), Some(' ' | '\n')) {
                        self.next();
                    }
                    Token::Space
                }
                Some('=') => {
                    self.next();
                    Token::Equals
                }
                Some(ch) if conditional_separator(ch) && self.is_separator(ch) => {
                    self.next();
                    if ch == ',' {
                        Token::Comma
                    } else {
                        Token::Colon
                    }
                }
                Some('\t') => return Err(self.error("Tab is not allowed here. Use a space.")),
                Some(ch) if white_space(ch) => {
                    return Err(self.error("quote words containing Unicode whitespace"));
                }
                Some(ch) if control(ch) => {
                    return Err(self.error("control character in bracketed word"));
                }
                Some(_) => {
                    while let Some(ch) = self.peek() {
                        if white_space(ch)
                            || control(ch)
                            || bracket_delimiter(ch)
                            || ch == '"'
                            || (conditional_separator(ch) && self.is_separator(ch))
                        {
                            break;
                        }
                        self.next();
                    }
                    Token::Word(&self.source[at..self.at])
                }
                None => return Err(self.error("missing closing bracket")),
            };
            tokens.push((at, token));
        }
        self.entries(opener.unwrap(), tokens)
    }

    fn is_separator(&self, ch: char) -> bool {
        matches!(
            self.source[self.at + ch.len_utf8()..].chars().next(),
            Some(' ' | '\n' | ']' | '}' | ')') | None
        )
    }

    fn quoted(&mut self) -> Result<String, Error> {
        let start = self.at;
        self.next();
        let mut escaped = false;
        while let Some(ch) = self.peek() {
            if control(ch) {
                return Err(self.error("control character in quoted token"));
            }
            self.next();
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                return match Value::parse_json(&self.source[start..self.at]) {
                    Ok(Value::String(value)) => Ok(value),
                    _ => {
                        self.at = start;
                        Err(self.error("invalid quoted token"))
                    }
                };
            }
        }
        Err(self.error("unclosed quoted token"))
    }

    fn entries(
        &mut self,
        opener: char,
        tokens: Vec<(usize, Token<'a>)>,
    ) -> Result<Tree<'a>, Error> {
        let comma_mode = tokens
            .windows(2)
            .any(|pair| matches!((&pair[0].1, &pair[1].1), (Token::Comma, Token::Space)));
        let mut tokens = tokens.into_iter().peekable();
        let mut list = Vec::new();
        let mut map = Vec::new();
        let mut arguments = Vec::new();
        let mut names = HashSet::new();
        let mut named = false;
        consume_space(&mut tokens);
        while let Some((at, token)) = tokens.next() {
            let key = if opener == '{'
                || (opener == '(' && matches!(tokens.peek().map(|t| &t.1), Some(Token::Equals)))
            {
                let key = match token {
                    Token::Word(key) => key.to_owned(),
                    Token::Quoted(key) => key,
                    Token::Equals if opener == '(' => {
                        return Err(
                            self.error_at(at, "expected an argument key before the separator")
                        );
                    }
                    _ => return Err(self.error_at(at, "expected a map key")),
                };
                if !names.insert(key.clone()) {
                    return Err(self.error_at(at, "duplicate map key"));
                }
                if opener == '{' {
                    consume_space(&mut tokens);
                    if !matches!(tokens.next().map(|t| t.1), Some(Token::Colon)) {
                        return Err(self.error_at(at, "use colon-space in a map"));
                    }
                    if !consume_space(&mut tokens) {
                        return Err(self.error_at(at, "expected a space after the colon"));
                    }
                } else {
                    tokens.next();
                    if matches!(tokens.peek().map(|t| &t.1), Some(Token::Space)) {
                        return Err(self.error_at(at, "remove the spaces around `=` or use `: `"));
                    }
                    named = true;
                }
                Some(key)
            } else {
                if named {
                    return Err(self.error_at(at, "positional argument after a named argument"));
                }
                let value = self.entry(at, token, comma_mode, &mut tokens)?;
                if opener == '[' {
                    list.push(value);
                } else {
                    arguments.push((None, value));
                }
                if !self.separator(comma_mode, &mut tokens)? {
                    break;
                }
                continue;
            };
            let (value_at, token) = tokens
                .next()
                .ok_or_else(|| self.error_at(at, "expected a value"))?;
            let value = self.entry(value_at, token, comma_mode, &mut tokens)?;
            if opener == '{' {
                map.push((key.unwrap(), value));
            } else {
                arguments.push((key, value));
            }
            if !self.separator(comma_mode, &mut tokens)? {
                break;
            }
        }
        Ok(match opener {
            '[' => Tree::List(list),
            '{' => Tree::Map(map),
            '(' => Tree::Arguments(arguments),
            _ => unreachable!(),
        })
    }

    fn entry(
        &mut self,
        at: usize,
        token: Token<'a>,
        comma_mode: bool,
        rest: &mut Tokens<'a>,
    ) -> Result<Tree<'a>, Error> {
        match token {
            Token::Nested(tree) => Ok(tree),
            Token::Quoted(value) => Ok(Tree::Quoted(value)),
            Token::Word(word) => {
                let mut end = at + word.len();
                if comma_mode {
                    while let Some((next_at, next)) = rest.peek() {
                        match next {
                            Token::Comma => break,
                            Token::Word(word) => end = next_at + word.len(),
                            Token::Space => {}
                            _ => {
                                return Err(
                                    self.error_at(*next_at, "expected a separator between entries")
                                );
                            }
                        }
                        rest.next();
                    }
                }
                let text = &self.source[at..end];
                Ok(Tree::Bare(if text.contains('\n') {
                    Cow::Owned(text.replace('\n', " "))
                } else {
                    Cow::Borrowed(text)
                }))
            }
            _ => Err(self.error_at(at, "expected an entry")),
        }
    }

    fn separator(&mut self, comma_mode: bool, rest: &mut Tokens<'a>) -> Result<bool, Error> {
        let space = consume_space(rest);
        match rest.peek() {
            None => Ok(false),
            Some((at, Token::Comma)) => {
                let at = *at;
                rest.next();
                if !comma_mode || !consume_space(rest) || rest.peek().is_none() {
                    return Err(
                        self.error_at(at, "remove the trailing comma or add an entry after it")
                    );
                }
                Ok(true)
            }
            Some(_) if space && !comma_mode => Ok(true),
            Some((at, _)) => Err(self.error_at(*at, "expected a separator between entries")),
        }
    }

    fn error_at(&mut self, at: usize, detail: &str) -> Error {
        self.at = at;
        self.error(detail)
    }
}

type Tokens<'a> = std::iter::Peekable<std::vec::IntoIter<(usize, Token<'a>)>>;

fn consume_space(tokens: &mut Tokens<'_>) -> bool {
    if matches!(tokens.peek().map(|t| &t.1), Some(Token::Space)) {
        tokens.next();
        true
    } else {
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn selects_separator_mode_for_each_level() {
        assert_eq!(
            parse(r#"[[1 2], 3 4, "x,y"]"#).unwrap(),
            Tree::List(vec![
                Tree::List(vec![Tree::Bare("1".into()), Tree::Bare("2".into())]),
                Tree::Bare("3 4".into()),
                Tree::Quoted("x,y".into()),
            ]),
        );
        assert_eq!(
            parse("[1,2]").unwrap(),
            Tree::List(vec![Tree::Bare("1,2".into())])
        );
    }

    #[test]
    fn retains_map_and_argument_order() {
        assert_eq!(
            parse(r#"{url: http://x, "a=b": (12 city=Berlin)}"#).unwrap(),
            Tree::Map(vec![
                ("url".into(), Tree::Bare("http://x".into())),
                (
                    "a=b".into(),
                    Tree::Arguments(vec![
                        (None, Tree::Bare("12".into())),
                        (Some("city".into()), Tree::Bare("Berlin".into()))
                    ])
                ),
            ]),
        );
    }

    #[test]
    fn rejects_punctuation_in_the_wrong_form() {
        for text in [
            "{x=1}",
            "{x:1}",
            "{x:}",
            "[a, ]",
            "(x=1 Berlin)",
            "(x =1)",
            "[a: b]",
            "[a\tb]",
        ] {
            assert!(parse(text).is_err(), "{text}");
        }
    }
}
