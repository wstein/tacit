///|
test "only pattern atoms can be quantified" {
  for
    pattern in [
      "\\b?", "\\B{2}", "^*", "$+", "*n", "a++", "a???", "a{2}{3}", "(?:+x)", "a|{2}",
    ] {
    let rejected = try {
      ignore(compile_schema_pattern(pattern, "/patternProperties/example"))
      false
    } catch {
      SchemaDiagnostic(path, detail) =>
        path == "/patternProperties/example" &&
        detail == "invalid patternProperties expression"
      _ => false
    }
    assert_true(rejected)
  }
  for pattern in ["(?:\\b)?", "\\b", "^a*?$", "a??", "a{2,3}?"] {
    ignore(compile_schema_pattern(pattern, "/patternProperties/example"))
  }
}
