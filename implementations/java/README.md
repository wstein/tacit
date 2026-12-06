# Tacit for Java

Dependency-free Java 21 implementation of Tacit Draft 0.10 Core.
The JPMS module `io.github.wstein.tacit` exports the public API package of
the same name. The shared corpus at format tag `v0.10.0-rc1` is the
conformance baseline.

## Usage

```java
import io.github.wstein.tacit.*;

Schema schema = Schema.fromValue(Tacit.parseJson("""
    {"type":"object","properties":{"name":{"type":"string"},"score":{"type":"number"}}}
    """));
Value value = Tacit.decode("name Ada\nscore 1.20e3\n", schema);
String input = Tacit.writeJson(value); // {"name":"Ada","score":1.20e3}
String output = Tacit.encode(value, schema);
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
- `patternProperties` uses Java's regular expression engine for
  schema patterns.

## Verification

Run `mvn -B verify` in this directory. The test suite checks every
shared fixture for decode values or structured diagnostics, exact
Core-tier output, and round trips. It also checks the bundled schema
against the Ruby copy and duplicate detection beyond 20,000 keys.
Compilation treats warnings as errors, and Spotless enforces
google-java-format.

Run `node scripts/generate-tacit.ts --check` from the repository root
to verify character sets, format option metadata and the bundled
meta-light schema. The generated definitions live in the internal
`Generated` class.

The lexer preserves physical line locations. The parser recognizes line
forms and delegates bracketed input to recursive descent. Schema resolution
and the typer select and interpret each value. The renderer and writer
implement the Core output contract.
