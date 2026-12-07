use tacit::{DecodeOptions, ErrorKind, Schema, SchemaOptions, Value, decode};

#[test]
fn bundled_schema_matches_the_ruby_resource() {
    assert_eq!(
        include_bytes!("../resources/meta_light.schema.json"),
        include_bytes!("../../ruby/lib/meta_light.schema.json")
    );
}

#[test]
fn decodes_large_objects_and_reports_the_duplicate_at_the_end() {
    use std::fmt::Write as _;

    let schema = Schema::default();
    let options = DecodeOptions::default();
    let mut source = String::new();
    for index in 0..20_000 {
        writeln!(source, "key{index} {index}").unwrap();
    }
    let Value::Object(object) = decode(&source, &schema, &options).unwrap() else {
        panic!("expected an object");
    };
    assert_eq!(object.iter().len(), 20_000);
    assert_eq!(object.iter().last().unwrap().0, "key19999");
    source.push_str("key0 0\n");
    let duplicate = decode(&source, &schema, &options).unwrap_err();
    assert_eq!(duplicate.kind, ErrorKind::Syntax);
    assert_eq!(duplicate.line, 20_001);
}

#[test]
fn public_api_preserves_schema_error_details() {
    let source = Value::parse_json(r##"{"$ref":"#/$defs/missing"}"##).unwrap();
    let schema = Schema::from_value(source, &SchemaOptions::default()).unwrap();
    let error = decode("", &schema, &DecodeOptions { strict: true }).unwrap_err();
    assert_eq!(error.kind, ErrorKind::Schema);
    assert_eq!(error.schema_pointer.as_deref(), Some("/$ref"));
}

#[test]
fn rejects_a_marked_scalar_with_an_indented_block() {
    let error = decode(
        "a\n  - x\n    y 1\n",
        &Schema::default(),
        &DecodeOptions::default(),
    )
    .unwrap_err();
    assert_eq!((error.kind, error.line), (ErrorKind::Syntax, 2));
}

#[test]
fn ignores_dedented_comments_between_text_block_lines() {
    let schema = Schema::from_value(
        Value::parse_json(r#"{"properties":{"t":{"type":"string"}}}"#).unwrap(),
        &SchemaOptions::default(),
    )
    .unwrap();
    let value = decode(
        "t\n  one\n# mid\n  two\n",
        &schema,
        &DecodeOptions::default(),
    )
    .unwrap();
    assert_eq!(value.to_json(), r#"{"t":"one\ntwo"}"#);
}

#[test]
fn rejects_dedented_scalar_list_entries_and_partial_quotes() {
    let schema = Schema::from_value(
        Value::parse_json(r#"{"properties":{"tags":{"type":"array","items":{"type":"string"}}}}"#)
            .unwrap(),
        &SchemaOptions::default(),
    )
    .unwrap();
    for (source, line) in [
        ("tags\n    one\n   two\n", 3),
        ("tags\n  one\n    two\n", 3),
        ("tags a, b\"c\n", 1),
    ] {
        let error = decode(source, &schema, &DecodeOptions::default()).unwrap_err();
        assert_eq!((error.kind, error.line), (ErrorKind::Syntax, line));
    }
}

#[test]
fn accepts_quoted_first_key_in_a_marked_record() {
    let schema = Schema::from_value(
        Value::parse_json(r#"{"properties":{"tags":{"type":"array","items":{"type":"object"}}}}"#)
            .unwrap(),
        &SchemaOptions::default(),
    )
    .unwrap();
    let value = decode(
        "tags\n  - \"x\"\n    y 1\n",
        &schema,
        &DecodeOptions::default(),
    )
    .unwrap();
    assert_eq!(value.to_json(), r#"{"tags":[{"x":{},"y":1}]}"#);
}

#[test]
fn rejects_dedented_grouped_record_entries() {
    let schema = Schema::from_value(
        Value::parse_json(r#"{"properties":{"tags":{"type":"array","items":{"type":"object"}}}}"#)
            .unwrap(),
        &SchemaOptions::default(),
    )
    .unwrap();
    let error = decode("tags\n    a\n   b\n", &schema, &DecodeOptions::default()).unwrap_err();
    assert_eq!((error.kind, error.line), (ErrorKind::Syntax, 3));
}

#[test]
fn scalar_list_diagnostics_follow_physical_lines() {
    for (item_type, source, line) in [
        ("\"integer\"", "tags\n  -\n    x 1\n", 2),
        ("\"integer\"", "tags\n  [a\n    b]\n", 3),
        ("[\"string\",\"null\"]", "tags\n  [a\n    b]\n", 3),
    ] {
        let schema = Value::parse_json(&format!(
            r#"{{"properties":{{"tags":{{"type":"array","items":{{"type":{item_type}}}}}}}}}"#
        ))
        .unwrap();
        let schema = Schema::from_value(schema, &SchemaOptions::default()).unwrap();
        let error = decode(source, &schema, &DecodeOptions::default()).unwrap_err();
        assert_eq!((error.kind, error.line), (ErrorKind::Syntax, line));
    }
}
