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
