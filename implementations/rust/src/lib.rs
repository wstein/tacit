//! Lossless values for the Tacit reference implementation.

#![deny(missing_docs)]

mod api;
mod error;
#[cfg(test)]
mod fixture;
mod generated;
mod json;
mod lexer;
mod parser;
mod reader;
#[cfg(test)]
mod reader_audit;
mod render;
mod schema;
mod typer;
mod value;
mod writer;

pub use api::{DecodeOptions, Schema, SchemaOptions, decode, encode};
pub use error::{Error, ErrorKind};
pub use generated::options::{BooleanStyle, EncodeOptions, KeyColon, ListSeparator};
pub use value::{Number, Object, Value};
