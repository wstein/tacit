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

///|
test "invalid local formatter defaults are located at their data pointer" {
  let value = Object([("address", Object([("city", Text("Berlin"))]))])
  let options = { ..FormatOptions::default(), schema_format: true, }
  for
    pair in [
      (Bool(false), "nested x-tacit-format must be an object"),
      (
        Object([("defaults", Bool(false))]),
        "nested x-tacit-format defaults must be an object",
      ),
      (
        Object([("defaults", Object([])), ("positional", Bool(true))]),
        "nested x-tacit-format must use either direct settings or defaults",
      ),
    ] {
    let schema = Object([
      ("type", Text("object")),
      (
        "properties",
        Object([
          (
            "address",
            Object([("type", Text("object")), ("x-tacit-format", pair.0)]),
          ),
        ]),
      ),
    ])
    let expected = "format config: " +
      pair.1 +
      " at data JSON Pointer \"/address\""
    assert_true(
      format_encode(value, schema~, options~) is Err(FormatDiagnostic(message)) &&
      message == expected,
    )
  }
}

///|
test "irrelevant positional and named hints leave array layouts automatic" {
  let schema = Object([
    ("type", Text("object")),
    (
      "properties",
      Object([
        (
          "tags",
          Object([
            ("type", Text("array")),
            ("items", Object([("type", Text("string"))])),
          ]),
        ),
      ]),
    ),
  ])
  let value = Object([("tags", List([Text("admin"), Text("dev")]))])
  let auto_options = {
    ..FormatOptions::default(),
    overrides: Object([("inlineLists", Bool(true))]),
  }
  let output = "tags admin dev\n"
  assert_true(
    format_encode(value, schema~, options=auto_options) is Ok(text) &&
    text == output,
  )
  for layout in ["named", "positional"] {
    let options = {
      ..auto_options,
      sidecar: Some(Object([("paths", Object([("/tags", Text(layout))]))])),
    }
    assert_true(
      format_encode(value, schema~, options~) is Ok(text) && text == output,
    )
  }
}
