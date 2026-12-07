use tacit::{ErrorKind, Value};

#[test]
fn retains_order_and_numeric_tokens() {
    let source = r#"{"z": -0, "a": 0.10, "large": 1e400, "exponent": 1E+020}"#;
    let value = Value::parse_json(source).unwrap();
    assert_eq!(
        value.to_json(),
        r#"{"z":-0,"a":0.10,"large":1e400,"exponent":1E+020}"#
    );
    let Value::Object(object) = value else {
        panic!("expected an object")
    };
    let Some(Value::Number(number)) = object.get("large") else {
        panic!("expected a number")
    };
    assert_eq!(number.as_str(), "1e400");
    assert!(number.to_f64().is_infinite());
}

#[test]
fn validates_escapes_and_utf8_columns() {
    let value = Value::parse_json(r#""\ud83d\udc9a\u0000\\\"""#).unwrap();
    assert_eq!(value, Value::String("💚\0\\\"".into()));
    assert_eq!(Value::parse_json(&value.to_json()).unwrap(), value);
    for text in [
        r#""\ud800""#,
        r#""\udc00""#,
        r#""\ud800\u1234""#,
        r#""\u💚""#,
        "[01]",
        "[1e]",
        "[1,]",
        "false false",
    ] {
        assert_eq!(
            Value::parse_json(text).unwrap_err().kind,
            ErrorKind::Syntax,
            "{text}"
        );
    }
    let error = Value::parse_json("{\"💚\":1, \"💚\":2}").unwrap_err();
    assert_eq!(error.column, Some(9));
}

#[test]
fn rejects_a_duplicate_after_twenty_thousand_keys() {
    let mut json = String::from("{\n");
    for index in 0..20_000 {
        json.push_str(&format!("\"key{index}\":{index},\n"));
    }
    let valid = format!("{}\n}}", json.trim_end_matches(",\n"));
    let Value::Object(value) = Value::parse_json(&valid).unwrap() else {
        panic!("expected an object")
    };
    assert_eq!(value.iter().len(), 20_000);
    json.push_str("\"key0\":0}");
    let error = Value::parse_json(&json).unwrap_err();
    assert_eq!((error.kind, error.line), (ErrorKind::Syntax, 20_002));
}

#[test]
fn bundled_meta_light_matches_the_reference() {
    let bundled = include_str!("../resources/meta_light.schema.json");
    assert_eq!(
        bundled,
        include_str!("../../ruby/lib/meta_light.schema.json")
    );
    assert!(matches!(
        Value::parse_json(bundled).unwrap(),
        Value::Object(_)
    ));
}

#[test]
fn parses_every_rc1_fixture_without_losing_json_values() {
    use std::{fs, path::Path};
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../conformance");
    let mut count = 0;
    for section in ["cases", "draft-0.10"] {
        for entry in fs::read_dir(root.join(section)).unwrap() {
            let path = entry.unwrap().path();
            if path.extension().is_none_or(|ext| ext != "json") {
                continue;
            }
            let source = fs::read_to_string(&path).unwrap();
            let value = Value::parse_json(&source)
                .unwrap_or_else(|error| panic!("{}: {error}", path.display()));
            let Value::Array(fixtures) = &value else {
                panic!("{} is not a fixture array", path.display())
            };
            count += fixtures.len();
            assert_eq!(Value::parse_json(&value.to_json()).unwrap(), value);
        }
    }
    assert!(count > 0);
}

#[test]
fn detects_mathematically_integral_numbers_without_rounding() {
    for (token, expected) in [
        ("-0e-9999999999999999999999", true),
        ("1e-9999999999999999999999", false),
        ("1.5e+9999999999999999999999", true),
        ("1.5e-000", false),
        ("1.0", true),
        ("1.00E+00000", true),
        ("100.00e-2", true),
        ("100.00e-3", false),
        ("9007199254740991.1", false),
    ] {
        let Value::Number(number) = Value::parse_json(token).unwrap() else {
            panic!("expected a number")
        };
        assert_eq!(number.is_integral(), expected, "{token}");
    }
}
