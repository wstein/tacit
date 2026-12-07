//! Lossless values for the Tacit reference implementation.

#![deny(missing_docs)]

mod error;
#[cfg(test)]
mod fixture;
mod generated;
mod json;
#[cfg(test)]
mod lexer;
#[cfg(test)]
mod parser;
#[cfg(test)]
mod reader;
#[cfg(test)]
mod reader_audit;
#[cfg(test)]
mod schema;
#[cfg(test)]
mod typer;
mod value;

pub use error::{Error, ErrorKind};
pub use generated::options::{BooleanStyle, EncodeOptions, KeyColon, ListSeparator};
pub use value::{Number, Object, Value};
