///|
test "formatting options reject unknown defaults and invalid pointers" {
  let schema = Object([("type", Text("object"))])
  let value = Object([("name", Text("Anna"))])
  let invalid_setting = {
    ..FormatOptions::default(),
    sidecar: Some(Object([("defaults", Object([("inlineLits", Bool(true))]))])),
  }
  assert_true(
    format_encode(value, schema~, options=invalid_setting)
    is Err(
      FormatDiagnostic("format config: unsupported defaults key \"inlineLits\""),
    ),
  )
  let bad_pointer = {
    ..FormatOptions::default(),
    sidecar: Some(Object([("paths", Object([("/a~2b", Text("inline"))]))])),
  }
  assert_true(
    format_encode(value, schema~, options=bad_pointer)
    is Err(FormatDiagnostic("format config: invalid JSON Pointer \"/a~2b\"")),
  )
}

///|
test "schema-local formatter options report their instance path" {
  let schema = Object([
    ("type", Text("object")),
    (
      "properties",
      Object([
        (
          "address",
          Object([
            ("type", Text("object")),
            ("x-tacit-format", Object([("positional", Text("yes"))])),
          ]),
        ),
      ]),
    ),
  ])
  let value = Object([("address", Object([("city", Text("Berlin"))]))])
  let options = { ..FormatOptions::default(), schema_format: true, }
  assert_true(
    format_encode(value, schema~, options~)
    is Err(
      FormatDiagnostic(
        "format config: positional must be a boolean at data JSON Pointer \"/address\"",
      ),
    ),
  )
}
