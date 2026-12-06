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

///|
test "table fallback quotes keys containing a delimiter followed by a quote" {
  let schema = Object([
    ("type", Text("array")),
    ("items", Object([("type", Text("object"))])),
  ])
  let rows = List([
    Object([("a(\"b", Text("A")), ("qty", Number("1"))]),
    Object([("a(\"b", Text("B")), ("qty", Number("2"))]),
  ])
  let options = {
    ..FormatOptions::default(),
    overrides: Object([("tables", Bool(true))]),
  }
  let core = { ..WriteOptions::default(), tables: true, }
  let expected = "\"a(\\\"b\" A\nqty 1\n\n\"a(\\\"b\" B\nqty 2\n"
  assert_true(
    format_encode(rows, schema~, options~) is Ok(text) && text == expected,
  )
  assert_true(
    encode(rows, schema~, options=core) is Ok(text) && text == expected,
  )
  assert_true(decode(expected, schema~) is Ok(value) && value == rows)
}

///|
test "rows wider than the line width use explicit list markers" {
  let schema = Object([
    ("type", Text("array")),
    (
      "items",
      Object([
        ("type", Text("array")),
        ("items", Object([("type", Text("integer"))])),
      ]),
    ),
  ])
  let value = List([List([Number("1")]), List([Number("2"), Number("3")])])
  let options = {
    ..FormatOptions::default(),
    overrides: Object([("lineWidth", Number("3"))]),
  }
  let rows = "1\n2  3\n"
  let marked = "-\n  1\n-\n  2\n  3\n"
  assert_true(format_encode(value, schema~) is Ok(text) && text == rows)
  assert_true(
    format_encode(value, schema~, options~) is Ok(text) && text == marked,
  )
  assert_true(decode(rows, schema~) is Ok(decoded) && decoded == value)
  assert_true(decode(marked, schema~) is Ok(decoded) && decoded == value)
}

///|
test "compact tables quote a multiword final cell" {
  let schema = Object([
    ("type", Text("array")),
    (
      "items",
      Object([
        ("type", Text("object")),
        (
          "properties",
          Object([
            ("id", Object([("type", Text("integer"))])),
            ("note", Object([("type", Text("string"))])),
          ]),
        ),
      ]),
    ),
  ])
  let rows = List([Object([("id", Number("1")), ("note", Text("gift wrap"))])])
  let options = {
    ..FormatOptions::default(),
    overrides: Object([("tables", Bool(true)), ("compact", Bool(true))]),
  }
  let expected = "id  note\n1   \"gift wrap\"\n"
  assert_true(
    format_encode(rows, schema~, options~) is Ok(text) && text == expected,
  )
  assert_true(decode(expected, schema~) is Ok(value) && value == rows)
}

///|
test "compact scalar rows quote multiword cells" {
  let schema = Object([
    ("type", Text("array")),
    (
      "items",
      Object([
        ("type", Text("array")),
        ("items", Object([("type", Text("string"))])),
      ]),
    ),
  ])
  let rows = List([List([Text("gift wrap"), Text("next day")])])
  let options = {
    ..FormatOptions::default(),
    overrides: Object([("compact", Bool(true))]),
  }
  let expected = "\"gift wrap\"  \"next day\"\n"
  assert_true(
    format_encode(rows, schema~, options~) is Ok(text) && text == expected,
  )
  assert_true(decode(expected, schema~) is Ok(value) && value == rows)
}
