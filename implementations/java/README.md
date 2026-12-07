# Tacit for Java

Dependency-free Java 21 implementation of Tacit Draft 0.10 Core and the full formatter.
The JPMS module `io.github.wstein.tacit` exports the public API package of
the same name. The Draft 0.10 shared corpus is the conformance baseline.

## Usage

```java
import io.github.wstein.tacit.*;

Schema schema = Schema.fromValue(Tacit.parseJson("""
    {"type":"object","properties":{"name":{"type":"string"},"score":{"type":"number"}}}
    """));
Value value = Tacit.decode("name Ada\nscore 1.20e3\n", schema);
String json = Tacit.writeJson(value); // {"name":"Ada","score":1.20e3}
String output = Tacit.encode(value, schema);
FormatOptions layout = FormatOptions.builder()
    .schemaFormat(true)
    .option("keyColon", new Str("prefer"))
    .build();
String formatted = Tacit.format("# score sheet\nname Ada\nscore 1.20e3\n", schema, layout);
```

- `Schema.fromValue(value, options)` takes a caller-provided registry,
  draft and strict flag through `DecodeOptions.builder()`.
  `Schema.metaLight()` provides the bundled schema for reading Tacit
  schema documents.
- `Value` is sealed. `Null`, `Bool`, `Num`, `Str`, `Arr` and `Obj`
  are immutable records. `Num.lexeme()` preserves spelling, including
  exponents and negative zero. `Obj.entries()` iterates through the
  original order.
- `TacitException` reports a `kind()` and source `line()`, plus a
  Unicode-code-point `column()` when available. Schema diagnostics
  use an RFC 6901 `schemaPointer()` and a line of zero.
- `EncodeOptions.builder()` enables `keyColon`, `markers`, `booleanStyle`,
  `inlineLists` with `listSeparator`, `inlineMaps`, `flatBrackets`,
  `tables` and an optional `schemaRef`. Tables separate cells by exactly
  two spaces. The Core writer also supports lossless fallback layouts.
- `FormatOptions.builder()` enables widths, packing, positional output, nested
  brackets, aligned tables, and generated schema comments. Pass a parsed
  sidecar using `sidecar(value)`, and opt into schema defaults and path
  annotations using `schemaFormat(true)`. Explicit options override sidecar
  settings, which override schema defaults. `Tacit.encode(value, schema, layout)`
  writes a value. `Tacit.format(source, schema, layout)` also preserves schema headers
  and source comments. If comments cannot be placed without changing the value
  or their order, formatting returns the original source.
- `patternProperties` implements the portable ECMAScript Unicode-mode
  subset. Invalid patterns and expressions outside that subset report a
  schema diagnostic at the pattern's JSON Pointer.

## Verification

Run `mvn -B verify` in this directory. The test suite checks every
shared fixture for decode values or structured diagnostics, exact
Core and formatter output bytes, source comments, and round trips. It also checks the bundled schema
against the Ruby copy and duplicate detection beyond 20,000 keys.
Compilation treats warnings as errors, and Spotless enforces
google-java-format.

Run `node scripts/generate-tacit.ts --check` from the repository root
to verify character sets, format option metadata and the bundled
meta-light schema. The internal `Generated` definitions and `GeneratedWidth`
tables come from the central generator. Display widths use the bundled
Unicode 17.0.0 data, licensed under the Unicode Data Files and Software
License in `src/main/resources/META-INF/LICENSE-unicode`. CI compares Java
and TypeScript widths for every Unicode scalar and the shared sequence cases.

The lexer preserves physical line locations. The parser recognizes line
forms and delegates bracketed input to recursive descent. Schema resolution
and the typer select and interpret each value. The renderer and writer
implement the Core output contract. The full formatter supplies layout policies
to the writer and uses a separate comment reattachment pass.
