# Changelog

## v0.10.0

This release follows [v0.8.0](#v080). See the
[0.10 specification](spec/tacit-0.10.md) and the
[v0.8.0 to 0.10 migration guide](docs/migration-0.8-to-0.10.md).

### Migration highlights

- Quote values that contain literal ` # ` and list items that need leading spaces.
- Brace maps use colon-space pairs. Use adjacent equals signs for named
  arguments in parentheses. A comma followed by a space separates
  positional values, so quote a positional string that needs a literal comma.
- Tabs outside comments and text blocks, invalid Unicode escapes, and
  malformed schema annotations or patterns receive syntax or schema diagnostics.

### Highlights

- Seven reference readers cover TypeScript, Ruby, Elixir, MoonBit, Python,
  Java, and Rust. Rust provides Core and a WebAssembly build. The other
  six ports include the full formatter.
- The shared corpus checks decoded values, round trips, and structured
  diagnostics. Seeded reader comparisons run without exceptions, and the
  formatter checks compare exact output bytes.
- The Playground opens with the README Person example. Its conformance
  and formatting fixtures can be loaded directly from the documentation.

See the [RC1](#v0100-rc1) and [RC2](#v0100-rc2) entries for the detailed
changes included in this release.

## v0.10.0-rc2

See the [Draft 0.10 specification](spec/tacit-0.10.md) and the
[v0.8.0 to 0.10 migration guide](docs/migration-0.8-to-0.10.md).

### Migration

- ASCII spaces immediately after a list marker are now padding. Quote the
  item to preserve leading spaces, for example `- "  x y"`.

### Changed

- Define portable ECMAScript Unicode matching for schema property names.
  Invalid patterns and patterns outside the portable subset raise a schema
  error in both standard and strict modes.
- Reject unpaired Unicode surrogate escapes in quoted keys and values.
  Valid surrogate pairs still decode to the corresponding Unicode character.
- Commas inside bracketed named assignments no longer select comma mode
  for the enclosing positional prefix. For example,
  `address 10115 Berlin geo=(52.53, 13.38)` now reads as intended.
- All reference ports preserve a lone `:` as a block or inline map key.
  For example, `: hello` reads as `{":":"hello"}`.

- Readers agree on seeded syntax mutations of the shared corpus, including
  bracket boundaries, packed record boundaries, and source diagnostics.
  CI runs the reader comparison across all seven ports with an empty
  allowlist. (#142, #143, #154, #169–#171)

### Added

- Add a dependency-free Rust Core port with schema resolution, reading
  profiles, exact numbers, and a WebAssembly build. (#135)
- Add Python and Java reference ports. Python, Java, and MoonBit now
  include full formatters with schema and path options, display-width
  alignment, and source comment preservation. (#120, #121, #124–#126)
- Align formatter output across the six full formatter ports. Empty root objects use
  an empty line when implicit output applies. Packed records indent
  continuation fields, and marked empty objects use `- {}`. (#127)
- Check formatter byte parity with seeded scalar mutations. (#128)
- Quote bracket-leading strings at the start of a root scalar list so
  they can be read back as data.

- Publish the conformance and formatting fixtures on the documentation
  site with links that load the examples in the Playground. The Playground
  starts with the README Person example in Tacit-to-JSON mode.

## v0.10.0-rc1

This release follows [v0.8.0](#v080). See the
[Draft 0.10 specification](spec/tacit-0.10.md) and the
[v0.8.0 to 0.10 migration guide](docs/migration-0.8-to-0.10.md).

### Breaking changes

- An unquoted `#` surrounded by ASCII spaces starts an end-of-line comment.
  Quote values containing ` # `. Hash-prefixed values such as `#fff` and
  URL fragments stay data. Text blocks preserve literal hashes. (#103, #111)
- Invalid `x-tacit-positional` declarations raise a schema error with a
  pointer to the annotation. (#91)
- Bare bracketed values follow the effective schema. Untyped tokens
  retain their JSON literal types. (#69)
- Spaced assignments such as `note = draft` are syntax errors. Write
  `note "= draft"` to preserve the earlier value. (D2, #69)
- Literal tabs are syntax errors outside comment and text block content.
  (D4, #69)
- Raw C0 controls and DEL are rejected with a line and code-point column.
  CRLF line endings remain valid. A lone CR is a syntax error. Quote and
  escape control characters to keep them as data. (#116)
- Bracketed lists and maps use per-container separator modes. A comma
  followed by an ASCII space or a line ending selects comma mode. A colon
  with the same boundary separates map keys and values. Unquoted
  colon-space is an error in lists. (D1–D3, D6, #69, #104)
- Brace maps require colon-space pairs. Migrate `{a=1}` or `{a 1}` to
  `{a: 1}`. Parentheses accept adjacent named assignments and
  schema-declared positions. Writers use colon pairs in braces regardless
  of the legacy `inlineMapSeparator` setting. Quote strings that begin
  with `(` where the schema allows an object, as in `note "(optional)"`.
  (D7, #99)
- In a schema-declared positional prefix, an unquoted comma followed by a
  space now separates values. For example, `name Schmidt, Anna` now reads
  the first position as `Schmidt`. To keep the comma, quote the value as in
  `name "Schmidt," Anna`.

### Changed

- Opt-in strict schema mode reports unknown reserved Tacit annotations
  and unrecognized schema shorthand values. (#92)
- Ruby percent-decodes URI fragments before splitting JSON Pointers, so
  an encoded slash separates path segments. (#113)
- Strict schema mode checks local references when loading the schema,
  including references the input never uses. (#114)
- When an inline comment consumes the entire value of a scalar field, the
  diagnostic suggests quoting only if the schema allows a string. (#112)
- Explicit argument and map separator hints show the source key and
  value when available. Long or multiline values appear as `…`. (#117)
- Writers quote keys containing Unicode White_Space or U+FEFF and values
  with either at an edge. Bare keys and values still preserve those code
  points where the selected form accepts them. Structural separators use
  ASCII spaces.
- Ruby and TypeScript now quote U+FEFF inside emitted bracketed strings
  and keys. Existing bare U+FEFF in brackets still decodes as data.
- The table-header heuristic now uses the same whitespace set in all
  ports. Quote a Unicode whitespace character inside a bracketed value.

### Added

- Imported reading profiles can declare positional fields over a schema
  resource supplied through the registry. The four readers share profile
  conformance cases. (#109, #110)
- A generated Tacit annotation schema, tighter Meta-Light definitions,
  and an annotation reference document the supported keywords. (#93–#95)
- Read multiline lists, brace maps and argument lists with balanced closers,
  indented continuations and line-end comments. Each bracket level retains
  its own separator mode. (D8, #104)
- Check native bracketed Tacit containers against their effective
  schemas, including nested properties and items.
- Trim ASCII edge padding in comma-mode containers while preserving
  interior spaces. Targeted diagnostics explain common separator
  mistakes. (D5, #69)
- Formatting defaults can enable tables and comments generated from schema
  titles and descriptions. Both CLIs support `--no-tables` and
  `--no-comments` to override those defaults.
- Boolean values accept lowercase `yes`/`no` and `on`/`off` where the
  effective schema allows Boolean and disallows string. Output defaults to
  `true`/`false`, with alternate spellings available through `booleanStyle`.
- The formatter's `defaults.positionalSeparator` can prefer comma-space
  for positional fields. Space separation remains the output default.
- Formatting hints can enable positional output with `defaults.positional`
  and choose `positional` or `named` per object path. Use
  `--no-positional` to keep named fields throughout a document.
- The opt-in `keyColon: prefer` setting also writes an emitted document
  header as `$schema:`.
- Use `inlineLists` and `inlineMaps` formatter defaults to select
  automatic inline layout. Both CLIs support `--no-inline-lists` and
  `--no-inline-maps` to override those defaults or the compact profile.
- Use the `markers` formatter default to prefer marked object arrays.
  Both CLIs support `--no-markers` to override the preference.

### For port authors

The [conformance corpus](conformance/) at the `v0.10.0-rc1` tag is the
contract. Writer tiers are declared by `tier` in
[`spec/format-options.json`](spec/format-options.json). Every subsequent
change to the contract comes with a shared fixture and a changelog entry.

## v0.8.0

First Tacit format release. The TypeScript package and VS Code extension
have independent versions, currently `0.1.0`.

### Breaking changes

- Bracketed Tacit replaces inline JSON arrays and objects. Lists use spaces
  (`[a b 1]`), and maps use either spaces (`{a b c 4}`) or assignments
  (`{a=b c=4}`). JSON commas and colon separators are rejected inside
  brackets. The standalone JSON input and output of the CLI still use JSON.
- In schema-typed, keyed inline scalar lists, a comma followed by a space
  outside quotes selects comma-separated mode. For example,
  `tags admin, on call` contains two items. Quote literal comma-space
  within an item. A trailing bare comma such as in `tags Berlin,` is an
  error.
- In space-separated inline maps, quote values containing `=`, as in
  `meta source "a=b"`.
- In positional objects, quote string values containing `=`, as in
  `address "a=" Berlin`.
- On an object line, a single `key=value` is an assignment, including at the
  head of a grouped record. Quote keys containing `=`, as in `"a=b" second`.

### Migration

If a compact formatting sidecar relied on `defaults.keyColon: maps` to pack
schema keywords after a type shorthand, add
`defaults.schemaKeywordPacking: inline` to keep that layout.

### Added

- Positional object prefixes can be followed by named assignments.
- Subschema shorthand supports references such as `items=#/$defs/x` and
  named keywords such as `name string minLength=1`.
- The `keyColon: maps` formatter setting marks names supplied by a map
  schema with colons.
- Encoders write the `$schema` header before generated annotations.
- Schema formatting options for bracketed containers, map separators and
  inline-list separators.
- Ruby CLI support for preserving original number tokens through conversion
  and formatting, including `-0`, `1e2` and `1e400`. Ruby callers can opt
  in with `exact_numbers: true`.
- A browser playground with schema-aware completion, validation and
  inline diagnostics.
- Shared conformance cases and byte-for-byte encoder comparisons across
  Ruby 3.4, Ruby 4.0 and TypeScript.

### Licensing

Original implementations, tests and examples use MIT. The specification
and documentation use CC BY 4.0. Bundled third-party files retain their
upstream notices. See the [licensing section](README.md#licensing).
