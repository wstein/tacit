use crate::{
    ErrorKind, Value,
    fixture::{self, Expected},
    reader::read,
};

#[test]
#[ignore = "the Core reader has incomplete conformance coverage"]
fn rc1_reader_audit() {
    let meta = Value::parse_json(include_str!("../resources/meta_light.schema.json")).unwrap();
    let fixtures = fixture::load();
    let mut passed = 0;
    for fixture in &fixtures {
        let actual = read(
            fixture.source(),
            fixture.schema(&meta),
            fixture.registry(),
            fixture.strict(),
        );
        let expected = fixture.expected();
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
        if matches {
            passed += 1;
        } else {
            println!(
                "FAIL {}\n  expected {expected:?}\n  actual {actual:?}",
                fixture.label()
            );
        }
    }
    let total = fixtures.len();
    assert_eq!(passed, total, "{passed}/{total} matched");
}
