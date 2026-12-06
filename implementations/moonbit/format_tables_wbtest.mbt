///|
test "a mid-key quote falls back to lossless grouped records" {
  let schema = Object([
    ("type", Text("array")),
    ("items", Object([("type", Text("object"))])),
  ])
  let rows = List([
    Object([("a\"b", Text("A")), ("qty", Number("1"))]),
    Object([("a\"b", Text("B")), ("qty", Number("2"))]),
  ])
  let options = {
    ..FormatOptions::default(),
    overrides: Object([("tables", Bool(true))]),
  }
  let core = { ..WriteOptions::default(), tables: true, }
  let expected = "a\"b A\nqty 1\n\na\"b B\nqty 2\n"
  assert_true(
    format_encode(rows, schema~, options~) is Ok(text) && text == expected,
  )
  assert_true(
    encode(rows, schema~, options=core) is Ok(text) && text == expected,
  )
  assert_true(decode(expected, schema~) is Ok(value) && value == rows)
}

///|
test "typed brackets fall back when a quoted override uses the wrong type" {
  let schema = Object([
    ("type", Text("object")),
    ("properties", Object([("x", Object([("type", Text("integer"))]))])),
  ])
  let value = Object([("x", Text("hello"))])
  let options = {
    ..FormatOptions::default(),
    sidecar: Some(
      Object([("defaults", Object([("inlineContainers", Text("bracketed"))]))]),
    ),
  }
  let expected = "x \"hello\"\n"
  assert_true(
    format_encode(value, schema~, options~) is Ok(text) && text == expected,
  )
  assert_true(decode(expected, schema~) is Ok(decoded) && decoded == value)
}
