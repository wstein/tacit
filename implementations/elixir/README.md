# Tacit for Elixir

This native Draft 0.10 implementation runs on Elixir 1.18 or newer and
Erlang/OTP 27 or newer. It uses OTP's JSON parser and has no runtime Hex dependencies.

```sh
cd implementations/elixir
mix deps.get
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

## Public API

`Tacit.decode/3`, `Tacit.encode/3`, and `Tacit.format/3` return
`{:ok, result}` or `{:error, %Tacit.Error{}}`. The corresponding
`decode!/3`, `encode!/3`, and `format!/3` raise `Tacit.Error` for codec
failures. Errors expose `kind` (`:syntax` or `:type`), a one-based
`line`, and an optional one-based Unicode code-point `column`. Schema errors use `:schema` and carry `schema_pointer`.

`Tacit.Object` retains key order. `Tacit.Number` retains the source lexeme,
including signed zero, trailing fraction zeroes, and exponents beyond the
range of a float. Pass the schema as an ordered object from
`Tacit.JSON.decode!/1` or as a map.

To read a Tacit schema document, pass `Tacit.Schema.meta_light()` as the
decoding schema.

Schema references resolve using the supplied schema and optional
preloaded `registry: [schema, ...]` documents. Pass `draft:` to set the
fallback draft when a schema omits its own declaration. The library uses
the registry for URI references without fetching URLs.

Pass `strict: true` to check reserved Tacit annotation names and schema
shorthand values in the root schema and registry.
See [strict schema mode](../../spec/tacit-0.10.md#section-3-strict-schema-mode).

## Writer tiers and conformance

`Tacit.Writer` implements Base and Core. Its tables separate cells with
exactly two spaces. Eligible tables take precedence over optional markers,
and flat brackets take precedence over inline forms. If a form cannot
preserve a value, the writer tries the next applicable form.

`Tacit.Formatter` builds on the Core writer with aligned tables, packing,
width limits, positional output, nested brackets, configuration and path
layouts, and comment handling. The public `Tacit.encode!/3` keeps aligned
output for `tables: true`, existing record packing for
`inline_maps: true`, and the default width limit for `flat_brackets: true`.
The standalone Core writer uses no width limit and falls back to
block layout for inline maps whose keys require quoting.

The Elixir suite checks shared decoded values, round trips, diagnostic
kind and line (plus column when specified), exact Base and Core bytes,
exact formatter bytes, and a cross-port display width contract. See the
[porting guide](../../docs/porting.md) for the module map and fixture rules.

`patternProperties` translates the [portable ECMAScript subset](../../spec/tacit-0.10.md#pattern-properties)
to the OTP regular expression engine. The engine can reject compiled expressions
that exceed its size limit even if the source is portable. For example,
`(?:ab){65535}` exceeds the limit, while `a{65535}` compiles. When the
engine cannot evaluate a pattern, Tacit reports a schema error at that pattern.

## Formatter

`Tacit.format!(source, schema, options)` decodes and rewrites a document.
It retains a leading `$schema` reference by default. Supply
`schema_ref: reference` to replace it, or `schema_ref: nil` to omit it.
The supplied schema is still the schema used for decoding.

`Tacit.encode!/3` accepts the same `schema_ref:` option when creating a
document from data. Pass `nested_brackets: true` to request recursive
bracketed output. In that form, `list_separator: :comma` writes comma-separated lists.
Bracketed maps always use colon pairs.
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

Display-width ranges come from the versioned Unicode Character Database
used by all ports. The source data and Unicode licence are in
[data/unicode](../../data/unicode). See [code generation](../../docs/code-generation.md).

The Elixir code uses the [MIT License](LICENSE), this README uses
[CC BY 4.0](LICENSE-CC-BY-4.0), and the generated display-width data
includes the [Unicode licence notice](priv/licenses/unicode-data.txt).
