use crate::{Error, ErrorKind, Value};

/// Resource and dialect options for constructing a schema.
#[derive(Clone, Debug, Default)]
pub struct SchemaOptions {
    /// Resources available for reference resolution.
    pub registry: Vec<Value>,
    /// Default JSON Schema dialect URI for resources with no declared dialect.
    pub draft: Option<String>,
}

/// Options for reading a Tacit document.
#[derive(Clone, Debug, Default)]
pub struct DecodeOptions {
    /// Check schema annotations and local references before reading data.
    pub strict: bool,
}

/// A root schema and the resources supplied for its references.
#[derive(Clone, Debug)]
pub struct Schema {
    pub(crate) root: Value,
    pub(crate) options: SchemaOptions,
}

impl Default for Schema {
    fn default() -> Self {
        Self {
            root: Value::Null,
            options: SchemaOptions::default(),
        }
    }
}

impl Schema {
    /// Construct a schema from an ordered JSON value. Use `Value::Null` for
    /// untyped input.
    pub fn from_value(root: Value, options: &SchemaOptions) -> Result<Self, Error> {
        if !matches!(root, Value::Object(_) | Value::Bool(_) | Value::Null) {
            return Err(Error {
                kind: ErrorKind::Schema,
                line: 0,
                column: None,
                schema_pointer: Some(String::new()),
                detail: "expected a schema object or Boolean".into(),
            });
        }
        Ok(Self {
            root,
            options: options.clone(),
        })
    }

    /// The bundled meta-schema for reading Tacit schemas.
    pub fn meta_light() -> Self {
        let root = Value::parse_json(include_str!("../resources/meta_light.schema.json"))
            .expect("bundled Meta-Light resource must be valid JSON");
        Self {
            root,
            options: SchemaOptions::default(),
        }
    }
}

/// Read Tacit text using the supplied schema and options.
pub fn decode(source: &str, schema: &Schema, options: &DecodeOptions) -> Result<Value, Error> {
    crate::reader::read_with_draft(
        source,
        &schema.root,
        &schema.options.registry,
        options.strict,
        schema.options.draft.as_deref(),
    )
}

/// Write a value using the Core layout and the supplied schema and options.
pub fn encode(
    value: &Value,
    schema: &Schema,
    options: &crate::EncodeOptions,
) -> Result<String, Error> {
    crate::writer::write(
        value,
        &schema.root,
        &schema.options.registry,
        schema.options.draft.as_deref(),
        options,
    )
}
