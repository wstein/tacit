# Changelog

## v0.10.0

This release follows [v0.8.0](#v080). See the
[Draft 0.10 specification](spec/tacit-0.10.md) and the
[v0.8.0 to 0.10 migration guide](docs/migration-0.8-to-0.10.md).

### Breaking changes

- An unquoted `#` surrounded by ASCII spaces starts an end-of-line comment.
  Quote values containing ` # `. Hash-prefixed values such as `#fff` and
  URL fragments stay data. Text blocks preserve literal hashes.

- Invalid `x-tacit-positional` declarations raise a schema error with a
  pointer to the annotation.
- Bare bracketed values follow the effective schema. Untyped tokens
  retain their JSON literal types.
- Spaced assignments such as `note = draft` are syntax errors. Write
  `note "= draft"` to preserve the earlier value.
- Literal tabs are syntax errors outside comment and text block content.
- Bracketed lists and maps use per-container separator modes. A comma
  followed by a space selects comma mode, and a colon followed by a space
  separates map keys and values. Unquoted colon-space is an error in lists.
- Brace maps require colon-space pairs. Migrate `{a=1}` or `{a 1}` to
  `{a: 1}`. Parentheses accept adjacent named assignments and
  schema-declared positions. Writers use colon pairs in braces regardless
  of the legacy `inlineMapSeparator` setting.
- In a schema-declared positional prefix, an unquoted comma followed by a
  space now separates values. For example, `name Schmidt, Anna` now reads
  the first position as `Schmidt`. To keep the comma, quote the value as in
  `name "Schmidt," Anna`.

### Changed

- Opt-in strict schema mode reports unknown reserved Tacit annotations
  and unrecognized schema shorthand values.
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
  resource supplied through the registry. Ruby, TypeScript, and Elixir
  share the same profile conformance cases.

- Read multiline lists, brace maps and argument lists with balanced closers,
  indented continuations and line-end comments. Each bracket level retains
  its own separator mode.

- Check native bracketed Tacit containers against their effective
  schemas, including nested properties and items.
- Trim ASCII edge padding in comma-mode containers while preserving
  interior spaces. Both decoders give targeted hints for common
  separator mistakes.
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
