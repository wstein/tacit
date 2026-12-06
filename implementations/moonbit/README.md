# Tacit Core for MoonBit

This reference port reads Tacit Draft 0.10 and writes the Base and Core
layouts described in the [porting guide](../../docs/porting.md). It has no
package dependencies.

- `decode(source, schema=…, registry=…, draft=…, strict=…)` returns a
  `Result[Value, TacitError]`. The registry contains schema values
  supplied by the caller. Reading profiles can import one schema resource
  and overlay positional fields using schema pointers.
- `meta_light()` returns the bundled schema used to read Tacit schema
  documents.
- `encode(value, schema=…, registry=…, options=…)` returns a
  `Result[String, TacitError]`. Start with `WriteOptions::default()`.
- `Value::Object` preserves member order and `Value::Number` preserves
  the original JSON number spelling.
- `TacitError::Diagnostic` exposes the error kind, line, optional column,
  and message. `TacitError::SchemaDiagnostic` gives the schema pointer
  and message.

Reading profiles import a registry resource and apply positional overlays
by schema pointer. Give the profile as the schema and the imported
resources as registry entries. Each registry entry may be a schema or a
list pair of a retrieval URI and schema, or an alias and a canonical URI.

The writer supports preferred or map-only key colons, Boolean aliases,
optional markers, inline lists and maps, flat brackets, and tables with
two spaces between cells. Tables take precedence over markers. Flat
brackets take precedence over inline lists and maps where applicable.
The full formatter tiers cover packing, width-based alignment, and
formatter configuration.

`patternProperties` uses MoonBit's standard-library regex engine.
Regular expression syntax and behavior can differ across languages,
so shared schemas should use patterns with common semantics.

## Run conformance

Install the [MoonBit toolchain](https://www.moonbitlang.com/download/)
and Python 3, then run from the repository root.

```sh
python3 implementations/moonbit/check_core.py
(cd implementations/moonbit && moon check --target js && moon fmt --check)
```

The runner compiles a temporary MoonBit driver from the shared corpus and
tests decoded values, diagnostics, round trips, and Core bytes. The
bundled lite meta-schema and character classes are generated from the
same sources as the other ports.

The implementation and test runner are distributed under the
[MIT License](LICENSE).
