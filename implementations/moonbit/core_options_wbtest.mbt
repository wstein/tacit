///|
fn assert_layout(
  value : Value,
  schema : Value,
  options : WriteOptions,
  expected : String,
) -> Unit raise {
  assert_true(
    encode(value, schema~, options~) is Ok(written) && written == expected,
  )
  assert_true(decode(expected, schema~) is Ok(decoded) && decoded == value)
}

///|
test "flat brackets precede inline lists and maps" {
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
        (
          "address",
          Object([
            ("type", Text("object")),
            (
              "properties",
              Object([
                ("zip", Object([("type", Text("string"))])),
                ("city", Object([("type", Text("string"))])),
              ]),
            ),
          ]),
        ),
      ]),
    ),
  ])
  let value = Object([
    ("tags", List([Text("admin"), Text("dev")])),
    ("address", Object([("zip", Text("10115")), ("city", Text("Berlin"))])),
  ])
  let options = {
    ..WriteOptions::default(),
    inline_lists: true,
    inline_maps: true,
    flat_brackets: true,
  }
  assert_layout(
    value, schema, options, "tags [admin dev]\naddress {zip: 10115, city: Berlin}\n",
  )
}

///|
test "nested lists fall back to the base layout" {
  let item = Object([("type", Text("integer"))])
  let row = Object([("type", Text("array")), ("items", item)])
  let schema = Object([
    ("type", Text("object")),
    (
      "properties",
      Object([("tags", Object([("type", Text("array")), ("items", row)]))]),
    ),
  ])
  let value = Object([("tags", List([List([Number("1"), Number("2")])]))])
  let options = {
    ..WriteOptions::default(),
    inline_lists: true,
    flat_brackets: true,
  }
  assert_layout(value, schema, options, "tags\n  1  2\n")
}

///|
test "tables precede optional markers and use exactly two spaces" {
  let schema = Object([
    ("type", Text("array")),
    (
      "items",
      Object([
        ("type", Text("object")),
        (
          "properties",
          Object([
            ("sku", Object([("type", Text("string"))])),
            ("qty", Object([("type", Text("integer"))])),
          ]),
        ),
      ]),
    ),
  ])
  let value = List([
    Object([("sku", Text("X-1")), ("qty", Number("10"))]),
    Object([("sku", Text("Y 2")), ("qty", Number("3"))]),
  ])
  let options = { ..WriteOptions::default(), tables: true, markers: true, }
  assert_layout(value, schema, options, "sku  qty\nX-1  10\nY 2  3\n")
}
