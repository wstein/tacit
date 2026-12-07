//! JSON Lines adapter for the shared cross-language Core tests.

use std::io::{self, BufRead, Write};

use tacit::{
    DecodeOptions, EncodeOptions, Error, ErrorKind, Object, Schema, SchemaOptions, Value, decode,
    encode,
};

fn object(entries: impl IntoIterator<Item = (&'static str, Value)>) -> Value {
    let mut result = Object::default();
    for (name, value) in entries {
        result
            .insert_unique(name.into(), value)
            .expect("unique protocol field");
    }
    Value::Object(result)
}

fn invalid_request(detail: &str) -> Error {
    Error {
        kind: ErrorKind::Syntax,
        line: 1,
        column: None,
        schema_pointer: None,
        detail: detail.into(),
    }
}

fn reply(line: &str) -> Result<Value, Error> {
    let Value::Object(request) = Value::parse_json(line)? else {
        return Err(invalid_request("request must be an object"));
    };
    let schema = match request.get("schema") {
        Some(schema) => Schema::from_value(schema.clone(), &SchemaOptions::default())?,
        None => Schema::default(),
    };
    let Some(Value::String(text)) = request.get("text") else {
        return Err(invalid_request("text must be a string"));
    };
    let value = request
        .get("value")
        .ok_or_else(|| invalid_request("missing value"))?;
    let read = DecodeOptions::default();
    let mut response = vec![
        ("value", decode(text, &schema, &read)?),
        (
            "text",
            Value::String(encode(value, &schema, &EncodeOptions::default())?),
        ),
    ];
    if let Some(record) = request.get("recordSource") {
        let Value::String(record) = record else {
            return Err(invalid_request("recordSource must be a string"));
        };
        response.push(("record", decode(record, &schema, &read)?));
    }
    Ok(object(response))
}

fn diagnostic(error: Error) -> Value {
    let kind = match error.kind {
        ErrorKind::Syntax => "syntax",
        ErrorKind::Type => "type",
        ErrorKind::Schema => "schema",
    };
    let number = |value: u32| Value::parse_json(&value.to_string()).expect("unsigned integer");
    let mut fields = vec![
        ("kind", Value::String(kind.into())),
        ("line", number(error.line)),
        ("detail", Value::String(error.detail)),
    ];
    if let Some(column) = error.column {
        fields.push(("column", number(column)));
    }
    if let Some(pointer) = error.schema_pointer {
        fields.push(("schemaPointer", Value::String(pointer)));
    }
    object([("diagnostic", object(fields))])
}

fn main() -> io::Result<()> {
    let mut output = io::BufWriter::new(io::stdout().lock());
    for line in io::stdin().lock().lines() {
        let response = reply(&line?).unwrap_or_else(diagnostic);
        writeln!(output, "{}", response.to_json())?;
    }
    output.flush()
}
