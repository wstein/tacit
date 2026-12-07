use std::fmt::Write;

use crate::{Error, ErrorKind, Number, Object, Value};

pub(crate) fn parse(text: &str) -> Result<Value, Error> {
    let mut reader = Reader {
        source: text,
        at: 0,
    };
    let value = reader.value(0)?;
    reader.whitespace();
    if reader.at != text.len() {
        return Err(reader.error("unexpected text after JSON value"));
    }
    Ok(value)
}

struct Reader<'a> {
    source: &'a str,
    at: usize,
}

impl Reader<'_> {
    fn rest(&self) -> &str {
        &self.source[self.at..]
    }

    fn peek(&self) -> Option<u8> {
        self.source.as_bytes().get(self.at).copied()
    }

    fn eat(&mut self, token: u8) -> bool {
        if self.peek() == Some(token) {
            self.at += 1;
            true
        } else {
            false
        }
    }

    fn expect(&mut self, token: u8, message: &'static str) -> Result<(), Error> {
        if self.eat(token) {
            Ok(())
        } else {
            Err(self.error(message))
        }
    }

    fn whitespace(&mut self) {
        while matches!(self.peek(), Some(b' ' | b'\n' | b'\r' | b'\t')) {
            self.at += 1;
        }
    }

    fn error(&self, detail: &str) -> Error {
        let prefix = &self.source[..self.at];
        let tail = prefix.rsplit('\n').next().unwrap_or("");
        Error {
            kind: ErrorKind::Syntax,
            line: (prefix.bytes().filter(|&b| b == b'\n').count() + 1) as u32,
            column: Some((tail.chars().count() + 1) as u32),
            schema_pointer: None,
            detail: detail.into(),
        }
    }

    fn value(&mut self, depth: usize) -> Result<Value, Error> {
        self.whitespace();
        if depth > 256 {
            return Err(self.error("JSON nesting limit exceeded"));
        }
        match self.peek() {
            Some(b'"') => self.string().map(Value::String),
            Some(b'[') => self.array(depth + 1),
            Some(b'{') => self.object(depth + 1),
            Some(b'-' | b'0'..=b'9') => self.number(),
            _ => {
                for (spelling, value) in [
                    ("null", Value::Null),
                    ("true", Value::Bool(true)),
                    ("false", Value::Bool(false)),
                ] {
                    if self.rest().starts_with(spelling) {
                        self.at += spelling.len();
                        return Ok(value);
                    }
                }
                Err(self.error("expected a JSON value"))
            }
        }
    }

    fn number(&mut self) -> Result<Value, Error> {
        let start = self.at;
        self.eat(b'-');
        if !self.eat(b'0') {
            self.digits()?;
        }
        if self.eat(b'.') {
            self.digits()?;
        }
        if self.eat(b'e') || self.eat(b'E') {
            if !self.eat(b'+') {
                self.eat(b'-');
            }
            self.digits()?;
        }
        Ok(Value::Number(Number(self.source[start..self.at].into())))
    }

    fn digits(&mut self) -> Result<(), Error> {
        let start = self.at;
        while matches!(self.peek(), Some(b'0'..=b'9')) {
            self.at += 1;
        }
        if start == self.at {
            Err(self.error("expected a digit"))
        } else {
            Ok(())
        }
    }

    fn array(&mut self, depth: usize) -> Result<Value, Error> {
        self.at += 1;
        self.whitespace();
        let mut items = Vec::new();
        if self.eat(b']') {
            return Ok(Value::Array(items));
        }
        loop {
            items.push(self.value(depth)?);
            self.whitespace();
            if self.eat(b']') {
                return Ok(Value::Array(items));
            }
            self.expect(b',', "expected ',' or ']'")?;
        }
    }

    fn object(&mut self, depth: usize) -> Result<Value, Error> {
        self.at += 1;
        self.whitespace();
        let mut object = Object::default();
        if self.eat(b'}') {
            return Ok(Value::Object(object));
        }
        loop {
            self.whitespace();
            let key_at = self.at;
            let name = self.string()?;
            self.whitespace();
            self.expect(b':', "expected ':' after JSON key")?;
            let value = self.value(depth)?;
            if object.insert_unique(name, value).is_err() {
                self.at = key_at;
                return Err(self.error("duplicate JSON key"));
            }
            self.whitespace();
            if self.eat(b'}') {
                return Ok(Value::Object(object));
            }
            self.expect(b',', "expected ',' or '}'")?;
        }
    }

    fn string(&mut self) -> Result<String, Error> {
        self.expect(b'"', "expected a JSON string")?;
        let mut result = String::new();
        while let Some(ch) = self.rest().chars().next() {
            if ch < ' ' {
                return Err(self.error("literal control character in JSON string"));
            }
            self.at += ch.len_utf8();
            match ch {
                '"' => return Ok(result),
                '\\' => result.push(self.escape()?),
                _ => result.push(ch),
            }
        }
        Err(self.error("unclosed JSON string"))
    }

    fn escape(&mut self) -> Result<char, Error> {
        let ch = self
            .rest()
            .chars()
            .next()
            .ok_or_else(|| self.error("incomplete JSON escape"))?;
        self.at += ch.len_utf8();
        match ch {
            '"' | '\\' | '/' => Ok(ch),
            'b' => Ok('\x08'),
            'f' => Ok('\x0c'),
            'n' => Ok('\n'),
            'r' => Ok('\r'),
            't' => Ok('\t'),
            'u' => {
                let high = self.hex4()?;
                let cp = if (0xd800..=0xdbff).contains(&high) {
                    if !self.eat(b'\\') || !self.eat(b'u') {
                        return Err(self.error("incomplete surrogate pair"));
                    }
                    let low = self.hex4()?;
                    if !(0xdc00..=0xdfff).contains(&low) {
                        return Err(self.error("invalid surrogate pair"));
                    }
                    0x10000 + ((high - 0xd800) << 10) + low - 0xdc00
                } else {
                    high
                };
                char::from_u32(cp).ok_or_else(|| self.error("unpaired low surrogate"))
            }
            _ => Err(self.error("invalid JSON escape")),
        }
    }

    fn hex4(&mut self) -> Result<u32, Error> {
        let mut result = 0;
        for _ in 0..4 {
            let digit = self
                .peek()
                .and_then(|byte| (byte as char).to_digit(16))
                .ok_or_else(|| self.error("expected four hexadecimal digits"))?;
            self.at += 1;
            result = result * 16 + digit;
        }
        Ok(result)
    }
}

pub(crate) fn write_string(out: &mut String, text: &str) {
    out.push('"');
    for ch in text.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\x08' => out.push_str("\\b"),
            '\x0c' => out.push_str("\\f"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\x00'..='\x1f' => write!(out, "\\u{:04x}", ch as u32).unwrap(),
            _ => out.push(ch),
        }
    }
    out.push('"');
}

pub(crate) fn write_value(out: &mut String, value: &Value) {
    match value {
        Value::Null => out.push_str("null"),
        Value::Bool(value) => out.push_str(if *value { "true" } else { "false" }),
        Value::Number(number) => out.push_str(number.as_str()),
        Value::String(text) => write_string(out, text),
        Value::Array(items) => {
            out.push('[');
            for (index, item) in items.iter().enumerate() {
                if index > 0 {
                    out.push(',');
                }
                write_value(out, item);
            }
            out.push(']');
        }
        Value::Object(object) => {
            out.push('{');
            for (index, (key, value)) in object.iter().enumerate() {
                if index > 0 {
                    out.push(',');
                }
                write_string(out, key);
                out.push(':');
                write_value(out, value);
            }
            out.push('}');
        }
    }
}
