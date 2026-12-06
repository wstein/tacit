# Tacit command line and editor tools

## Pretty-print a Tacit document

From the repository root, format a document using its `$schema` header:

```sh
implementations/ruby/bin/tacit format examples/person.b.tacit --compact --tables --positional
node implementations/typescript/dist/cli.js format examples/person.a.tacit --compact
```

With a headerless document or stdin, pass the schema first. Use `-` for stdin.

```sh
implementations/ruby/bin/tacit format examples/person.schema.json - < examples/person.a.tacit
```

The formatter writes to stdout. It normalizes indentation, quoting and spacing,
and retains the schema reference and decoded values. Structural comments are
discarded. Hash-prefixed text inside string values is preserved. Use `--comments`
to generate annotations from the schema. Without layout flags, the formatter
uses the encoder's default block layout.

Both CLIs retain structural comments when formatting. A hash line inside
a text block remains part of its string. With `--comments`, the formatter
also emits schema titles and descriptions. Structural comments follow their
associated values when the layout changes, for example when records become a
table. If comments cannot be placed safely, the CLI writes the original text
to stdout and a warning to stderr.

## Convert JSON to Tacit

Run `tacit encode SCHEMA data.json` to convert a JSON document into Tacit.
The decode command reads Tacit and writes JSON. To decode an empty stdin
document with a supplied schema, use `tacit decode schema.json -`.

Use `--strict` with `decode`, `encode`, or `format` to check reserved
Tacit annotation names and schema shorthand values. The check covers unused
definitions and reports the schema location as a JSON Pointer.
See [strict schema mode](../spec/tacit-0.10.md#section-3-strict-schema-mode).

## Formatting hints

Select layouts per value with a [formatting sidecar](format-config.md).
The [person sidecar](../examples/person.format.json) uses a nested table for orders,
a table for points, and rows for the matrix. Use `--format-config FILE`
to load it. The person schema also carries the same defaults in
`x-tacit-format`, enabled with `--schema-format`.

Use `--no-tables` to disable the table preference and `--no-comments`
to suppress generated schema annotations. The last flag for each
feature wins. Per-path table layouts still apply, and source comments
remain attached to their values.

Use `--inline-lists` and `--inline-maps` to enable automatic inline
layout, or `--no-inline-lists` and `--no-inline-maps` to disable it,
including with `--compact`. The last flag for each layout wins.
Explicit `inline` and `block` path hints continue to apply.

Use `--markers` or `--no-markers` to override the preference for marked
object arrays. Path-selected layouts and markers required by the syntax
still apply.

## Prettier integration

The TypeScript reference includes a Prettier 3 plugin for `.tacit` files.
It preserves comments, uses the document's schema, and uses `printWidth`
to choose layouts for eligible lists, maps, and tables. See the [formatting specification](formatting.md)
for layout rules and the native printer design, and the
[Markdown fixtures](fixtures.md) for before-and-after cases tested by
`npm test`. [Build and configure the plugin](../implementations/typescript/README.md#prettier-plugin).


## VS Code syntax highlighting

The [Tacit language extension](../editors/vscode/README.md) highlights `.tacit` files
and provides line-comment toggling. Open it in an Extension Development Host
from the repository root.

```sh
code --extensionDevelopmentPath="$PWD/editors/vscode"
```

The documentation site uses the same TextMate patterns for its Tacit examples.
The highlighter works without a schema, so it leaves number-like values
neutral. Schema-dependent distinctions, including text blocks and table
cells, can look like ordinary key lines to a lexical highlighter.

## Playground validation and suggestions

Enable **Validate data** to check supported JSON Schema assertions while
formatting or converting. Results remain available alongside validation issues. Errors use JSON Pointer paths. The checker
supports types, enums and constants, patterns, required properties,
property and item counts, numeric bounds, uniqueness, and
`allOf`, `anyOf`, `oneOf`, and `not`. It also checks conditionals, `multipleOf`,
`contains` counts, property names, and dependent requirements and schemas. It supports local JSON Pointer references
and `prefixItems` with `items` in the Draft 2020-12 form. Other assertions,
including `format` and `unevaluatedProperties`, appear under **Not checked**.
The checker never downloads schemas.

In the CodeMirror editor, suggestions appear as you type. Use Ctrl+Space
to open suggestions, then Tab or Enter to accept. Suggestions use schema
property names and scalar values. Suggestions use the field at the caret
in ordinary lines, packed assignments, positional objects, and tables.
For a new positional object or table header, select the corresponding
formatting option. Suggestions leave surrounding assignments and cells
in place.
