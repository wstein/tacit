# Tacit spike

*Tacit* is a working title: the structure is tacit, carried by the schema.

Schema-driven, indentation-based, **low-punctuation** replacement for JSON:
punctuation only where the text would otherwise be ambiguous. Lossless round-trip
JSON ↔ Tacit, given a JSON Schema. Schemas themselves can be written in
Tacit (`*.schema.tacit`), read via the bundled *meta-schema light*.

## Exact numbers

The CLI preserves JSON number spellings in `encode`, `decode`, and `format`,
including `-0`, `1e2`, and `1e400`. To get the same behavior in Ruby code,
use `Tacit.parse_json(text)` for JSON input or pass `exact_numbers: true` to
`Tacit.load` or `Tacit.load_file`. Ordinary integers remain Ruby integers.
Decimal and exponent spellings, and `-0`, are represented by
`Tacit::JsonNumber`. Its `source`, `to_s`, `JSON.generate`, and
`Tacit.dump` preserve the original token. Equality and hashing use the
token, so `1.0` and `1.00` are distinct hash keys.

Ordering and ordinary arithmetic use the numeric value. Compare `to_r`
results for numeric equality between differently spelled tokens. Operations
with finite Ruby floats use their exact binary values, as returned by
`Float#to_r`. `to_f` opts into float rounding and possible underflow or
overflow. `to_r` and operations that materialize the value raise
`RangeError` when the nonzero number needs more than 100,000 decimal
places of expansion. The exact token is still readable and serializable.

Calls to `Tacit.load` and `Tacit.load_file` without the option retain their
native Ruby number types. Use `exact_numbers: true` on `Tacit.load_schema`
and `Tacit.load_registry` when loading schemas for exact numeric type
inference from `const` or `enum`. The CLI uses these options automatically.

## Rules
- `key value` on one line (`key: value` is read too; the encoder writes no colon,
  and quotes keys that end with `:`); nested object/array/text = indented block (2 spaces).
- Key without value and without block = empty `{}` / `[]` / `""` (by schema type).
- By default a scalar list uses one value per line. A schema can also allow
  inline lists and wrapped non-string scalar lists.
- Grouped object arrays use a blank line between records. With `--tables`,
  eligible flat object arrays become aligned tables with two or more spaces
  between cells.
- Inline maps can use explicit assignments or schema-guided bare pairs.
  Quoted keys and values work in assignments. A map can continue with
  indented members, and a packed group summary can introduce its record's
  indented members. Duplicate keys across the two parts are errors.
- Arrays of scalar arrays: one row per inner array (cells as in tables, aligned).
  Deeper nesting: `- ` per outer level, rows innermost (works at any depth).
- `- ` markers are allowed in every array (all items or none); the encoder uses them only where needed.
- Where an array item may be an object but not a string (e.g. `allOf`: object|boolean),
  an object starts on the marker line: `- $ref #/a`. A first key that would read as a
  value (`true`, `12`, `[x`) is quoted. Where strings are allowed, objects keep `-` + block.
- The schema decides how a token is read. Explicit assignments can
  distinguish a map from text under an untyped or union schema.
- Comments: a line whose first non-space character is `#` (whole lines only).
  Inside a text block, `#` lines at the block's indent are text, except a trailing one.
  Encoder quotes keys, list items and cells that start with `#`.
- Optional first line `$schema <ref>` names the document's schema: a URL or a path
  relative to the file. URLs are never fetched (registry by `$id`; json-schema.org
  meta-schema URLs fall back to meta-light). Where the root schema declares a `$schema`
  property (JSON Schema documents), the line is data as well.
- Exceptions: `null` (only if allowed), `"..."` (strings that would be ambiguous),
  `- ` (only where an array could be an object), inline `[..]`/`{..}` (rare edge cases).

## Schema support (for reading types, not validation)
`$ref` (local, relative, absolute, `$anchor`, other documents via registry), `$dynamicRef`,
`allOf` (merged, types intersected), `anyOf`/`oneOf` (types united), types from `enum`/`const`,
`properties`/`patternProperties`/`additionalProperties`, `items`.
Draft semantics follow `$schema` (or `--draft`): in draft-03..07 `$ref` replaces its
siblings and `id` (03/04) or `$id` (06/07) next to `$ref` is ignored; in 2019-09/2020-12
siblings apply. Unknown draft: a `$ref` next to `$id` is treated as untyped.
Whatever can't be resolved safely degrades to "any type", which stays lossless.
Numbers keep integer vs. float (`1.0` stays `1.0`). Columns align by display width (UAX #11).
Values that contradict the schema raise an error instead of losing information.

## Use

Run these commands from `implementations/ruby`. The two person layouts can
be reproduced with the same options as the TypeScript reference:

```sh
bin/tacit format ../../examples/person.a.tacit --compact
bin/tacit format ../../examples/person.b.tacit --compact --tables --positional
```

    bin/tacit encode SCHEMA.(json|tacit) data.json [--tables]
    bin/tacit decode SCHEMA.(json|tacit) data.tacit
    bin/tacit format data.tacit --tables # pretty-print to stdout using the schema header
    bin/tacit format SCHEMA data.tacit  # pretty-print using an explicit schema
    bin/tacit decode data.tacit          # schema from its "$schema" line
    bin/tacit encode ... --header REF    # write "$schema REF" as first line
    bin/tacit ... --registry DIR    # e.g. official 2020-12 meta-schemas (.json or .tacit)
    bin/tacit ... --draft draft-07  # draft for schemas without $schema
    bin/tacit encode ... --inline-lists # write simple arrays on the key line when eligible
    bin/tacit encode ... --list-width 80 # wrap eligible flat scalar lists to the given display width
    bin/tacit format data.tacit --compact # pack fields and make empty collections explicit
    bin/tacit encode ... --inline-maps  # write small objects inline and pack scalar runs in records
    bin/tacit encode ... --markers      # mark object arrays explicitly when they are not tables
    bin/tacit encode ... --comments # schema title/description as comments above keys
    ruby llm-test/evaluate.rb       # score the LLM test outputs in llm-test/out
    ruby test/test_tacit.rb                        # unit + fuzz
    ruby test/conformance.rb                       # shared codec fixtures
    ruby test/suite_roundtrip.rb JSON-Schema-Test-Suite/validation/tests [--meta DIR]

## Meta-schema light
`lib/meta_light.schema.json` (bootstrap) / `.tacit` (same, self-hosted). Only types,
no validation. Accepts draft-03 .. 2020-12 keywords; unknown keywords are untyped,
so any schema round-trips. A `--registry` directory accepts JSON and Tacit
schemas. With `--registry` the official 2020-12 meta-schema
(allOf of vocabularies, `$dynamicRef`) works as well; output is identical for
2020-12 schemas, legacy-only syntax is rejected there.

`Tacit.format(text, schema, **options)` formats text through the decoder and
encoder. It retains the schema reference. Structural comments are discarded
during decoding. Use `comments: true` to emit schema annotations.

See the [formatting specification](../../docs/formatting.md) for profile
behavior and the [Markdown fixtures](../../docs/fixtures.md) for the
Prettier reference layouts.

See [formatting hints](../../docs/format-config.md) for the JSON sidecar and
the optional root schema annotation.
