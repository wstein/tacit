use crate::{
    DecodeOptions, ErrorKind, Schema, SchemaOptions, Value, decode, encode,
    fixture::{self, Expected},
};

#[test]
fn shared_core_corpus() {
    let meta = Value::parse_json(include_str!("../resources/meta_light.schema.json")).unwrap();
    let Value::Object(format) =
        Value::parse_json(include_str!("../resources/format-options.json")).unwrap()
    else {
        panic!("format option metadata");
    };
    let Some(Value::Object(settings)) = format.get("settings") else {
        panic!("missing settings");
    };
    let fixtures = fixture::load();
    let (mut read_count, mut round_trips, mut write_count) = (0, 0, 0);
    let mut failures = Vec::new();
    for fixture in &fixtures {
        let options = DecodeOptions {
            strict: fixture.strict(),
        };
        let expected = fixture.expected();
        let schema = Schema::from_value(
            fixture.schema(&meta).clone(),
            &SchemaOptions {
                registry: fixture.registry().to_vec(),
                draft: fixture.draft(),
            },
        );
        let actual = schema
            .as_ref()
            .map_err(Clone::clone)
            .and_then(|schema| decode(fixture.source(), schema, &options));
        let matches = match (&expected, &actual) {
            (Expected::Value(expected), Ok(actual)) => *expected == actual,
            (Expected::Schema(pointer), Err(error)) => {
                error.kind == ErrorKind::Schema && error.schema_pointer.as_deref() == Some(pointer)
            }
            (Expected::Source { kind, line, column }, Err(error)) => {
                error.kind == *kind
                    && error.line == *line
                    && column.is_none_or(|column| error.column == Some(column))
            }
            _ => false,
        };
        if !matches {
            failures.push(format!(
                "{}: expected {expected:?}, got {actual:?}",
                fixture.label()
            ));
            continue;
        }
        read_count += 1;
        if fixture.reader_only() {
            continue;
        }
        if let Expected::Value(value) = expected {
            let schema = schema.unwrap();
            let output = match encode(value, &schema, &fixture.encode_options()) {
                Ok(output) => output,
                Err(error) => {
                    failures.push(format!("{}: encode: {error}", fixture.label()));
                    continue;
                }
            };
            let decoded = decode(&output, &schema, &options);
            if decoded.as_ref() == Ok(value) {
                round_trips += 1;
            } else {
                failures.push(format!(
                    "{}: round trip for {output:?}: {decoded:?}",
                    fixture.label()
                ));
            }
            if let Some(expected) = fixture.core_bytes(settings) {
                if output == expected {
                    write_count += 1;
                } else {
                    failures.push(format!(
                        "{}: expected {expected:?}, wrote {output:?}",
                        fixture.label()
                    ));
                }
            }
        }
    }
    let report = format!(
        "{read_count}/{} reads, {round_trips} round trips, {write_count} Core byte comparisons",
        fixtures.len()
    );
    assert!(failures.is_empty(), "{report}\n{}", failures.join("\n"));
    println!("{report}");
}
