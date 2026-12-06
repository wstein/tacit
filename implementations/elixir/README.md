# Tacit for Elixir

This native Draft 0.10 implementation runs on Elixir 1.18 or newer and
Erlang/OTP 27 or newer. It uses OTP's JSON parser and has no Hex dependencies.

```sh
cd implementations/elixir
mix test
iex -S mix
```

```elixir
schema = Tacit.JSON.decode!(~s({"type":"object","properties":{"age":{"type":"integer"}}}))
value = Tacit.decode!("name Anna Schmidt\nage 34\n", schema)
Tacit.JSON.encode!(value)
# => "{\"name\":\"Anna Schmidt\",\"age\":34}"

Tacit.encode!(value, schema, key_colon: :prefer)
# => "name: Anna Schmidt\nage: 34\n"
```

The public codec functions are `Tacit.decode!/3` and `Tacit.encode!/3`.
Both accept a schema and keyword options. Codec errors expose
`Tacit.Error.kind` (`"syntax"` or `"type"`) and the 1-based
`Tacit.Error.line` as fields.

`Tacit.Object` retains key order. `Tacit.Number` retains the source lexeme,
including signed zero, trailing fraction zeroes, and exponents beyond the
range of a float. Pass the schema to the decoder and encoder as an ordered
object from `Tacit.JSON.decode!/1` or as a map.

The reader and base writer run every shared fixture from both corpus
directories. Successful fixtures assert the decoded value and a
decode–encode–decode round trip. Error fixtures require and assert both the class and line. The Ruby and TypeScript reference runners own exact
diagnostic text and historical formatter output assertions.

The writer accepts `key_colon: :prefer`, `markers: true`,
`boolean_style: :yes_no` or `:on_off`, `inline_lists: true`,
`list_separator: :comma`, `inline_maps: true`, `flat_brackets: true`,
and `tables: true`. Tables align columns by display width with at least two
spaces between cells. Unformatted scalar rows retain their two-space separators. Eligible
tables take precedence over optional markers and flat brackets take
precedence over inline forms. A layout that cannot preserve a value
falls back to the base form.

To read a Tacit schema document, pass `Tacit.Schema.meta_light()` as the
decoding schema.

Schema references resolve using the supplied schema and optional
preloaded `registry: [schema, ...]` documents. Pass `draft:` to set the
fallback draft when a schema omits its own declaration. The library uses
the registry for URI references without fetching URLs.

The optional formatter features from
[issue #71](https://github.com/wstein/tacit/issues/71) remain follow-up
work. Exact writer coverage includes the shared base layout and the Core
option and precedence examples in the Elixir suite. A fixture can use
`baseText` with `baseTextReason` when its `text` uses formatter alignment.

See the [porting guide](../../docs/porting.md) for the lexer, recursive
parser and schema typer. `Tacit.Error.column` is a one-based Unicode
code-point position when the decoder knows the exact source location.

`patternProperties` uses the OTP regular expression engine. JSON Schema
patterns are specified in terms of ECMA-262, so engine-specific constructs
may behave differently. See [the corpus notes](../../conformance/README.md).

### Formatter

`Tacit.format!(source, schema, options)` decodes and rewrites a document.
It retains a leading `$schema` reference by default. Supply
`schema_ref: reference` to replace it, or `schema_ref: nil` to omit it.
The supplied schema is still the schema used for decoding.

`Tacit.encode!/3` accepts the same `schema_ref:` option when creating a
document from data. Pass `nested_brackets: true` to request recursive
bracketed output. In that form, `list_separator: :comma` and
`inline_map_separator: :space` select separators. Otherwise the bracket
map separator is `=`, or `: ` with `key_colon: :prefer`.
`comments: true` emits root and named-field title/description annotations.
Table columns use schema titles and descriptions when comments are enabled.
The formatter keeps existing comments with their values, including before
table rows and at the end of the document. Hash lines inside text blocks
remain text. If reattaching comments would alter the decoded value or
comment sequence, the formatter returns the original source.

The formatter suite checks exact bytes and round trips for each shared
output fixture with writer options. The Core suite checks every fixture's
decoding.

Pass `schema_format: true` to opt in to root `x-tacit-format` defaults.
Pass `format_config:` an ordered object or string-keyed map, such as a
sidecar read with `Tacit.JSON.decode!/1`. Each sidecar default overrides
the corresponding schema default. Explicit writer options take
precedence over both, including `false`.

Supported config defaults are `comments`, `markers`, `tables`,
`inlineLists`, `inlineMaps`, `inlineContainers`, `inlineMapSeparator`,
`booleanStyle`, `positional`, `positionalSeparator`, `keyColon`,
`listSeparator`, `assignmentSeparator`, `emptyCollections`, and
`schemaKeywordPacking`. The latter enables compact heads such as
`name string minLength=1`. Set `list_width:` to wrap eligible scalar
lists by display width. Positional output uses the order in `x-tacit-positional`
when the leading keys match, with a named fallback for ineligible values.

A `paths` object accepts JSON Pointers with `auto`, `inline`, `block`,
`groups`, `markers`, `table`, `nested-table`, `positional`, or `named` layouts. Sidecar entries override schema
entries at the same pointer. Missing paths and scalar targets have no
effect. `inline` applies to eligible lists and maps, and `table` still
requires eligible rows. Positional separators can be `space`, `comma`,
or `auto`. With schema formatting enabled, field-level settings can
override the document defaults.

Use `profile: "compact"` for automatic inline layouts and assignment
packing. `defaults.packing: "records"` limits assignment runs to array
records. `defaults.lineWidth` counts Unicode code points and guides
optional layouts and assignment runs. An indivisible value may still
exceed the width. Unsupported settings raise `ArgumentError`.

The Elixir display-width ranges are generated from the TypeScript lockfile's
pinned `get-east-asian-width` and `@unicode/unicode-17.0.0` dependencies. After
updating those inputs, run these commands from the repository root.
CI runs the generator in check mode.

```sh
npm ci --prefix implementations/typescript
node scripts/generate-elixir-display-width.mjs --write
node scripts/generate-elixir-display-width.mjs --check
```
