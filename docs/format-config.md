# Formatting hints

A formatting configuration controls presentation. The JSON Schema still
determines valid Tacit shapes and how tokens are decoded. A hint cannot
change a value's type, discard a null, reorder an object, or turn an empty
collection into an absent key.

## JSON sidecar

Use [person.format.json](../examples/person.format.json) as a template:

```json
{
  "profile": "compact",
  "defaults": {
    "assignmentSeparator": "auto",
    "keyColon": "omit",
    "emptyCollections": "explicit"
  },
  "paths": {
    "/bio": "block",
    "/orders": "nested-table",
    "/points": "table",
    "/matrix": "rows"
  }
}
```

All three fields are optional. The profile defaults to `default`. The
`compact` profile enables short inline forms and packed records.

The [configuration schema](../spec/format-config.schema.json) is generated
from the same definitions as the option readers and tables below. See
[code generation](code-generation.md) for regeneration and adding ports.

<!-- BEGIN GENERATED OPTIONS TABLE -->
| Default | Values | Behavior |
| --- | --- | --- |
| `assignmentSeparator` | `auto` (default), `equals` | Use spaces for unambiguous inline maps with `auto`. Use `=` when the schema or the key spelling requires explicit assignments. `equals` prefers explicit assignments wherever an inline map can use them. Packed record summaries keep `=`. |
| `packing` | `all` (default), `records` | With `records`, automatic packing applies to object array records. Ordinary objects keep separate key lines. Explicit inline map options and path hints can still select inline maps. |
| `lineWidth` | Positive safe integer | A soft limit in Unicode code points, including indentation. Write it as a decimal integer token such as `100`, without a fraction or exponent. JSON Schema checks the numeric value. The formatter also checks the token spelling. Packed forms fall back to narrower layouts where possible. A single long value, comment, or reference can exceed the limit. |
| `booleanStyle` | `true-false` (default), `yes-no`, `on-off` | Select the Boolean spelling when the effective schema allows Boolean and disallows string. Bracketed containers always use `true` and `false`. |
| `inlineLists` | `true`, `false` | Enable or disable automatic inline layout for keyed scalar lists. When omitted, the compact profile enables it. |
| `inlineMaps` | `true`, `false` | Enable or disable automatic inline layout for keyed scalar maps. When omitted, the active profile and packing policy choose the layout. |
| `listSeparator` | `auto` (default), `space`, `comma` | Select separators in eligible keyed inline scalar lists. Auto uses comma-space to save quotes on multiword items when no item contains comma-space. A singleton uses the usual space or block form. |
| `markers` | `true`, `false` (default) | Prefer explicit markers for object arrays that are not formatted as tables. Explicit path layouts and markers required by the syntax still apply. |
| `tables` | `true`, `false` (default) | Prefer tables for eligible arrays of objects. A more specific path layout can select a different form. |
| `comments` | `true`, `false` (default) | Emit comments from schema titles and descriptions. Existing source comments follow the formatter's ordinary comment-preservation rules. |
| `positional` | `true`, `false` (default) | Allow positional output for fields declared in `x-tacit-positional` when their order matches the data. An explicit formatter option takes precedence over this default. |
| `positionalSeparator` | `auto`, `space` (default), `comma` | Choose separators when positional formatting is enabled. Auto uses comma-space to save quotes on a multiword value if none contains comma-space. Comma prefers it for two or more positions. The formatter falls back to spaces or named fields when needed. |
| `inlineContainers` | `block` (default), `bracketed` | Allow one-line bracketed lists and maps that fit the line width, or 100 code points when no width is set. |
| `inlineMapSeparator` | `equals` (default), `space` | Write bracketed maps as `{a=b c=4}` or `{a b c 4}`. Both forms decode independently of this setting. |
| `schemaKeywordPacking` | `block` (default), `inline` | With the compact profile, `inline` tries to write extra schema keywords as assignments after a type shorthand, for example `name string minLength=1`. Comments, unsupported values, and the line width can keep keywords on separate lines. Set this to `inline` in an existing sidecar to keep the packed layout previously selected by `keyColon: maps`. |
| `keyColon` | `omit` (default), `prefer`, `maps` | Prefer `key:` on ordinary key lines when requested. `maps` writes the colon only on keys the schema does not declare under `properties`: names from `additionalProperties` or `patternProperties`. In a Tacit schema this marks property and definition names and leaves keywords bare. `prefer` also writes the document header as `$schema:`. Explicit assignments and table column headers keep their existing forms. |
| `emptyCollections` | `explicit` (default), `implicit-when-safe` | Prefer `[]` and `{}` explicitly, or omit the value when the bare key decodes to the same empty collection. |
<!-- END GENERATED OPTIONS TABLE -->

The default values are `auto`, `omit`, and `explicit` when a formatting
configuration is applied. Documents formatted without a configuration
keep the ordinary CLI or plugin defaults.

### Per-value layouts

Paths are [JSON Pointers](https://www.rfc-editor.org/rfc/rfc6901) into the
decoded data. The empty pointer selects the root. Use `~1` for `/` and
`~0` for `~` in a key. Array indexes are zero-based. For example,
`/orders/0/items` selects the first order's item array. Absent paths and
hints for scalar values have no effect.

<!-- BEGIN GENERATED LAYOUTS TABLE -->
| Layout | When it applies |
| --- | --- |
| `auto` | Use the active profile and global layout flags. |
| `inline` | Prefer a safe inline form for a keyed map or scalar list. |
| `block` | Keep a collection underneath its key. For object arrays, prefer groups. |
| `groups` | Use grouped records for an eligible array of objects. |
| `table` | Use a flat or nested table for eligible object rows. Fall back to groups when the rows cannot form a safe table. |
| `nested-table` | Use a shared header for leading scalar fields and an indented block for remaining fields. Rows can omit trailing columns. Fall back to groups if the layout would change field order or cannot fit. |
| `markers` | Use explicit markers for an array of objects. |
| `rows` | Keep array-of-array rows where the item schema supports them. |
| `positional` | Prefer positional output for the selected keyed object, even when the document default is off. Fall back to named fields when the positional form is unavailable. |
| `named` | Keep the selected object as separate named fields, even when positional output is enabled. |
<!-- END GENERATED LAYOUTS TABLE -->

For example, set `"/name": "positional"` and `"/address": "named"` in
`paths` to use different forms in one document. An explicit
`--no-positional` disables positional output everywhere.
`--positional` overrides the document default and respects `named`
and `block` paths. If both flags appear, the last one wins.

Explicit CLI or Prettier inline options override the corresponding default.
An `inline` or `block` path still controls its selected value.
Disabling inline maps also keeps a packed first line of fields below the
map key. The packing policy still controls named assignments on the object's
own lines. Bracketed containers also have their own setting.

An inapplicable hint falls back to an available layout. For example, a
map containing a nested collection cannot use a scalar inline map.
Automatic layout and width rules continue to apply, including Prettier's
fallback for tables that exceed `printWidth`.

## Load the sidecar

From the repository root, with the TypeScript reference built:

```sh
node implementations/typescript/dist/cli.js format examples/person.b.tacit --format-config examples/person.format.json
implementations/ruby/bin/tacit format examples/person.b.tacit --format-config examples/person.format.json
```

Both CLIs accept the option for `encode` and `format`. Prettier accepts
`tacitFormatConfig`, a path relative to the working directory. Sidecars
are loaded only when selected explicitly.

## Put defaults in a schema

A schema owner can embed the same object as `x-tacit-format` on the root
JSON Schema. The person schema includes it in
[JSON](../examples/person.schema.json), [Tacit](../examples/person.schema.tacit),
and [YAML](../examples/person.schema.yaml). This is a formatter annotation
with no effect on validation.

Opt in with `--schema-format` in either CLI or `tacitSchemaFormat: true`
in Prettier. For example:

```sh
node implementations/typescript/dist/cli.js format examples/person.b.tacit --schema-format
```

With both sources enabled, the sidecar overrides the schema's profile,
individual defaults, and matching pointer entries. An enabled
[nested positional hint](#format-positions-per-object) can override the
merged defaults for its own object. Use `auto` at a
sidecar path to restore normal layout selection there. Explicit global
layout flags select the fallback for paths without a more specific
applicable layout. In Prettier, `tacitTables`, `tacitComments`,
`tacitInlineLists`, `tacitInlineMaps`, `tacitMarkers`, and `tacitPositional`
can override their corresponding defaults. Without opt-in, the encoder
ignores schema formatting hints. The decoder always ignores both
configuration sources.

The [sidecar fixture](../implementations/typescript/test/fixtures/options/format-sidecar.md)
and [schema fixture](../implementations/typescript/test/fixtures/options/schema-format.md)
exercise the same layout through both configuration sources.


Positional object syntax is declared separately with `x-tacit-positional`
on an object schema. See Section 5.8 of the
[language specification](../spec/tacit-0.10.md#section-5-8) and the
[positional address example](../examples/address.positional.tacit).
The formatting annotation never changes how a positional token is decoded.

### Format positions per object

Put `positional` or `positionalSeparator` directly in a nested object's
`x-tacit-format` annotation. With schema formatting enabled, these settings
override the document defaults for that object, including sidecar defaults.
Use a `named` or `block` sidecar path to avoid positional output for that
object. For example, the
[structured person schema](../examples/person-positional/person.schema.tacit)
formats `name` with commas and `address` with spaces:

```tacit
properties
  name object
    x-tacit-positional last first
    x-tacit-format positional=true positionalSeparator=comma
  address object
    x-tacit-positional zip city
    x-tacit-format positional=true positionalSeparator=space
```

The nested annotation accepts only these two settings. They may also be
wrapped in `defaults`:

```tacit
x-tacit-format
  defaults positional=true positionalSeparator=comma
```

Use one shape per annotation. When schema formatting is enabled, the formatter
reports unknown settings and invalid values in nested annotations it uses.
The diagnostic gives a JSON Pointer to the affected data value, including
when its schema is reused through a reference.

A `positional` path or explicit positive formatter option can enable
positions over a local `positional: false`. A `named` or `block` path still
keeps the object in a named form, and an explicit `--no-positional`
disables positional output throughout the document. The local separator
applies whenever positions are written. Fields without local hints use
the document defaults.

### Keep root fields on separate lines

The [readable sidecar](../examples/readable.format.json) keeps ordinary
objects on separate key lines and allows compact array records within
100 Unicode code points. In schemas, it can also pack keywords after a type
shorthand, as in `name string minLength=1`. The colon style remains `omit`.
The width unit is independent of terminal rendering and
gives ports a simple, reproducible budget. For example, 😀 counts as one
code point and two display columns. Table alignment, `--list-width` and
Prettier’s `printWidth` still use display width. An explicit `inline` hint
yields to `lineWidth` when a narrower layout is available.

Apply the same sidecar in either CLI.

```sh
node implementations/typescript/dist/cli.js format examples/person.b.tacit \
  --format-config examples/readable.format.json --tables
```
