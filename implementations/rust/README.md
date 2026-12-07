# Tacit for Rust

A dependency-free Rust implementation of Tacit Draft 0.10 Core. It targets
Rust 1.85 and builds for `wasm32-unknown-unknown`.

```rust
use tacit::{DecodeOptions, EncodeOptions, Schema, SchemaOptions, Value, decode, encode};

fn main() -> Result<(), tacit::Error> {
    let schema = Schema::from_value(
        Value::parse_json(r#"{"type":"object","properties":{"zip":{"type":"string"}}}"#)?,
        &SchemaOptions::default(),
    )?;
    let value = decode("zip 01234\n", &schema, &DecodeOptions::default())?;
    assert_eq!(value.to_json(), r#"{"zip":"01234"}"#);
    assert_eq!(encode(&value, &schema, &EncodeOptions::default())?, "zip 01234\n");
    Ok(())
}
```

- `Schema::default()` selects untyped input. `Schema::meta_light()` loads the
  bundled Meta-Light resource. Set `SchemaOptions::registry` to resolve references
  from application-supplied resources. The library performs no I/O.
- `Value::parse_json` and `Value::to_json` preserve object order and numeric
  lexemes. `Number::to_f64` is an explicit lossy conversion.
- `Error` distinguishes syntax, type, and schema diagnostics. Source columns
  count Unicode code points. Schema diagnostics carry a JSON Pointer.
- `EncodeOptions` covers the Core layouts, including tables with two spaces
  between cells. Aligned tables and the full formatter are a separate tier.
- `patternProperties` supports ECMAScript-style literals, anchors, dot,
  alternation, capturing and noncapturing groups, character classes, common
  escapes, and bounded or unbounded quantifiers. Matching uses Unicode scalar
  values. Backreferences, lookaround, named groups, Unicode property escapes,
  and surrogate code-unit escapes are unsupported and produce a schema
  diagnostic at the pattern. Invalid expressions that can be identified as
  malformed are skipped, as in the other ports. Patterns are limited to
  4,096 characters and 64 levels of group nesting.

The shared corpus checks decoded values, diagnostics, round trips, and Core
writer bytes. Formatter fixtures participate in the reader and round-trip
checks. The cross-language driver compares generated Core cases against
TypeScript.

```sh
cargo fmt --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
cargo build --locked --target wasm32-unknown-unknown
```

See the [porting guide](../../docs/porting.md) for codec layers and conformance
tiers.
