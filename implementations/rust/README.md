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

The internal reader now selects several native forms, including scalar
lists, marked lists, named fields, bracket trees, grouped objects, tables,
and positional fields. It resolves local pointers and registry IDs,
including relative references, and combines effective type constraints.
The reader also checks strict annotations and local references and expands
Meta-Light shorthand. The public codec API, complete resource and draft
evaluation, profiles, and Core writer remain pending.

Run the work-in-progress reader audit with
`cargo test rc1_reader_audit -- --ignored --nocapture`. It evaluates all
reader fixtures and reports any mismatches. Registry values are supplied
from the fixture options, as is the strict-mode flag. Full draft selection
is still pending. The audit fails until all reader fixtures match.

The formatter follows once the Core tier passes the shared corpus and is
merged. Optional Serde conversions and crate publication remain open.

```sh
cargo fmt --check
cargo clippy --all-targets -- -D warnings
cargo test
cargo build --target wasm32-unknown-unknown
```
