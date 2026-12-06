///|
fn expect_format(
  source : String,
  schema : Value,
  overrides : Value,
  text : String,
) -> Unit raise {
  let options = { ..FormatOptions::default(), overrides, }
  assert_true(format(source, schema~, options~) is Ok(actual) && actual == text)
  assert_true(format(text, schema~, options~) is Ok(actual) && actual == text)
}

///|
test "source annotations are retained without duplicating generated comments" {
  let schema = Object([
    ("type", Text("object")),
    ("title", Text("Example")),
    (
      "properties",
      Object([
        (
          "a",
          Object([("type", Text("string")), ("title", Text("First field"))]),
        ),
      ]),
    ),
  ])
  let overrides = Object([("comments", Bool(true))])
  let before = "# handwritten\n# Example\n# First field\na x\n"
  let after = "# Example\n# First field\n# handwritten\na x\n"
  expect_format(before, schema, overrides, before)
  expect_format(after, schema, overrides, after)
}

///|
test "comment boundaries keep positional fields named" {
  let schema = Object([
    ("type", Text("object")),
    (
      "properties",
      Object([
        (
          "address",
          Object([
            ("type", Text("object")),
            ("x-tacit-positional", List([Text("zip"), Text("city")])),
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
  let original = "address\n    zip: 10115\n    # where they live\n    city: Berlin\n"
  let expected = "address\n  zip 10115\n  # where they live\n  city Berlin\n"
  expect_format(
    original,
    schema,
    Object([("positional", Bool(true))]),
    expected,
  )
}

///|
test "comment anchors follow aligned table rows" {
  let schema = Object([
    ("type", Text("array")),
    (
      "items",
      Object([
        ("type", Text("object")),
        (
          "properties",
          Object([
            ("n", Object([("type", Text("string"))])),
            ("score", Object([("type", Text("integer"))])),
          ]),
        ),
      ]),
    ),
  ])
  let original = "# heading\nn  score\n東京  1\n# next row\nx  2\n# end\n"
  let expected = "# heading\nn     score\n東京  1\n# next row\nx     2\n# end\n"
  expect_format(original, schema, Object([("tables", Bool(true))]), expected)
}

///|
test "compact members preserve preceding and trailing source comments" {
  let original = "# start\na: x\n# before b\nb: y\nc: z\n# end\n"
  let expected = "# start\na x\n# before b\nb y\nc z\n# end\n"
  expect_format(
    original,
    Object([("type", Text("object"))]),
    Object([("compact", Bool(true))]),
    expected,
  )
}
