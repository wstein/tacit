# Tacit for Rust

This crate is the foundation of the Draft 0.10 Rust port, based on
`v0.10.0-rc1`. It targets Rust 1.85 and has no runtime dependencies.

- `Value::parse_json` and `Value::to_json` preserve object order and numeric
  lexemes. `Number::to_f64` is an explicit lossy conversion.
- `Error` distinguishes syntax, type, and schema diagnostics. Source
  columns count Unicode code points. Schema diagnostics carry a JSON Pointer.
- The generator supplies Core writer options and character predicates.
  The crate includes its own Meta-Light resource.
- Internal tests exercise physical source positions and bracket trees.
  The fixture test validates the **JSON fixture representation**.

The schema resolver, Tacit reader and writer, and codec conformance harness
are pending. The formatter follows once the Core tier passes the shared
corpus and is merged. Optional Serde conversions and crate publication
remain open.

```sh
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test
cargo build --target wasm32-unknown-unknown
```
