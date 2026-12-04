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

## Formatting hints

Select layouts per value with a [formatting sidecar](format-config.md).
The [person sidecar](../examples/person.format.json) uses a nested table for orders,
a table for points, and rows for the matrix. Use `--format-config FILE`
to load it. The person schema also carries the same defaults in
`x-tacit-format`, enabled with `--schema-format`.

## Prettier integration

The TypeScript reference includes a Prettier 3 plugin for `.tacit` files.
It preserves comments, uses the document's schema, and uses `printWidth`
to choose layouts for eligible lists, maps, and tables. See the [formatting specification](formatting.md)
for layout rules and the native printer design, and the
[Markdown fixtures](fixtures.md) for before-and-after cases tested by
`npm test`. [Build and configure the plugin](../implementations/typescript/README.md#prettier-plugin).
