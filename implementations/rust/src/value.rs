use std::collections::HashSet;
use std::fmt;

use crate::Error;

/// A JSON number retaining the original token spelling.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Number(pub(crate) String);

impl Number {
    /// Return the original JSON number token.
    pub fn as_str(&self) -> &str {
        &self.0
    }

    /// Convert to a floating-point number, losing precision if necessary.
    pub fn to_f64(&self) -> f64 {
        // Only validated JSON number lexemes can construct a Number.
        self.0.parse().expect("valid JSON number")
    }

    /// Return whether the exact numeric value is an integer.
    pub fn is_integral(&self) -> bool {
        let text = self.0.trim_start_matches('-');
        let (mantissa, exponent) = text.split_once(['e', 'E']).unwrap_or((text, "0"));
        let fraction = mantissa
            .split_once('.')
            .map_or(0, |(_, digits)| digits.len());
        let digits = mantissa.bytes().filter(u8::is_ascii_digit);
        let trailing_zeros = digits
            .clone()
            .rev()
            .take_while(|digit| *digit == b'0')
            .count();
        if trailing_zeros == digits.count() {
            return true;
        }

        // Compare decimal exponents as integers without rounding or requiring
        // their magnitude to fit in a machine integer.
        let widened = exponent.starts_with('-');
        let magnitude = exponent
            .trim_start_matches(['+', '-'])
            .trim_start_matches('0');
        let amount = if magnitude.is_empty() {
            0
        } else {
            magnitude.parse::<usize>().unwrap_or(usize::MAX)
        };
        if widened {
            trailing_zeros >= fraction.saturating_add(amount)
        } else {
            trailing_zeros.saturating_add(amount) >= fraction
        }
    }
}

/// The JSON-compatible data model of a Tacit document.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum Value {
    /// A null.
    Null,
    /// A Boolean.
    Bool(bool),
    /// An exact number.
    Number(Number),
    /// A Unicode string.
    String(String),
    /// An ordered array.
    Array(Vec<Value>),
    /// An object in insertion order.
    Object(Object),
}

impl Value {
    /// Parse JSON while preserving object order and numeric spelling.
    pub fn parse_json(source: &str) -> Result<Self, Error> {
        crate::json::parse(source)
    }

    /// Serialize as compact JSON, preserving order and numeric spelling.
    pub fn to_json(&self) -> String {
        let mut output = String::new();
        crate::json::write_value(&mut output, self);
        output
    }
}

/// An object with unique keys in insertion order.
#[derive(Clone, Debug, Default)]
pub struct Object {
    entries: Vec<(String, Value)>,
    keys: HashSet<String>,
}

impl PartialEq for Object {
    fn eq(&self, other: &Self) -> bool {
        self.entries == other.entries
    }
}

impl Eq for Object {}

impl Object {
    /// Get the value for a key.
    pub fn get(&self, key: &str) -> Option<&Value> {
        self.entries
            .iter()
            .find_map(|(name, value)| (name == key).then_some(value))
    }

    /// Iterate over entries in insertion order.
    pub fn iter(&self) -> impl ExactSizeIterator<Item = (&str, &Value)> {
        self.entries
            .iter()
            .map(|(key, value)| (key.as_str(), value))
    }

    /// Add a property, returning it if that key already exists.
    pub fn insert_unique(&mut self, key: String, value: Value) -> Result<(), (String, Value)> {
        if !self.keys.insert(key.clone()) {
            return Err((key, value));
        }
        self.entries.push((key, value));
        Ok(())
    }
}

impl fmt::Display for Number {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        out.write_str(self.as_str())
    }
}
