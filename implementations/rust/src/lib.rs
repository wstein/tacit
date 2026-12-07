//! Lossless values for the Tacit reference implementation.

#![deny(missing_docs)]

mod error;
mod generated;
mod json;
#[cfg(test)]
mod lexer;
#[cfg(test)]
mod parser;
#[cfg(test)]
mod schema;
mod value;

pub use error::{Error, ErrorKind};
pub use generated::options::{BooleanStyle, EncodeOptions, KeyColon, ListSeparator};
pub use value::{Number, Object, Value};
