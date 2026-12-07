use crate::{ErrorKind, Value, reader::read};

#[test]
#[ignore = "the Core reader has incomplete conformance coverage"]
fn rc1_reader_audit() {
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../conformance");
    let resources = include_str!("../resources/meta_light.schema.json");
    let meta = Value::parse_json(resources).unwrap();
    let mut total = 0;
    let mut passed = 0;
    for section in ["cases", "draft-0.10"] {
        let mut files = std::fs::read_dir(dir.join(section))
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .filter(|path| path.extension().is_some_and(|ext| ext == "json"))
            .collect::<Vec<_>>();
        files.sort();
        for path in files {
            let Value::Array(cases) =
                Value::parse_json(&std::fs::read_to_string(path).unwrap()).unwrap()
            else {
                panic!()
            };
            for entry in cases {
                let Value::Object(fixture) = entry else {
                    panic!()
                };
                let Some(Value::String(name)) = fixture.get("name") else {
                    panic!()
                };
                let Some(Value::String(source)) =
                    fixture.get("input").or_else(|| fixture.get("text"))
                else {
                    panic!("{name}")
                };
                let schema = match fixture.get("schema") {
                    Some(Value::String(name)) if name == "meta-light" => &meta,
                    Some(schema) => schema,
                    _ => &Value::Null,
                };
                let registry = match fixture.get("options") {
                    Some(Value::Object(options)) => match options.get("registry") {
                        Some(Value::Array(registry)) => registry.as_slice(),
                        _ => &[],
                    },
                    _ => &[],
                };
                let strict = matches!(fixture.get("options"), Some(Value::Object(options))
                    if options.get("strict") == Some(&Value::Bool(true)));
                let actual = read(source, schema, registry, strict);
                total += 1;
                let matches = match (fixture.get("diagnostic"), actual) {
                    (None, Ok(value)) => fixture.get("value") == Some(&value),
                    (Some(Value::Object(diagnostic)), Err(error)) => {
                        let kind = match error.kind {
                            ErrorKind::Syntax => "syntax",
                            ErrorKind::Type => "type",
                            ErrorKind::Schema => "schema",
                        };
                        diagnostic.get("kind") == Some(&Value::String(kind.into()))
                            && if kind == "schema" {
                                diagnostic.get("schemaPointer")
                                    == error.schema_pointer.map(Value::String).as_ref()
                            } else {
                                diagnostic
                                    .get("line")
                                    .is_some_and(|line| line.to_json() == error.line.to_string())
                                    && diagnostic.get("column").is_none_or(|column| {
                                        error.column.is_some_and(|actual| {
                                            column.to_json() == actual.to_string()
                                        })
                                    })
                            }
                    }
                    _ => false,
                };
                if matches {
                    passed += 1;
                } else {
                    println!("FAIL {name}");
                }
            }
        }
    }
    assert_eq!(passed, total, "{passed}/{total} matched");
}
