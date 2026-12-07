use std::fmt;

/// The class of a Tacit diagnostic.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ErrorKind {
    /// The input does not match the grammar.
    Syntax,
    /// The value does not match its effective schema type.
    Type,
    /// A schema annotation or reference is invalid.
    Schema,
}

/// A positioned source diagnostic or a schema diagnostic.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Error {
    /// Diagnostic class.
    pub kind: ErrorKind,
    /// One-based source line, or zero for schema diagnostics.
    pub line: u32,
    /// One-based Unicode code-point column, when available.
    pub column: Option<u32>,
    /// JSON Pointer into the schema for schema diagnostics.
    pub schema_pointer: Option<String>,
    /// Diagnostic message without a source prefix.
    pub detail: String,
}

impl fmt::Display for Error {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        if let Some(pointer) = &self.schema_pointer {
            write!(out, "schema {pointer:?}: {}", self.detail)
        } else {
            write!(out, "line {}: {}", self.line, self.detail)
        }
    }
}

impl std::error::Error for Error {}
