# Tacit language guide

## Inline lists and schema shorthand

A property whose schema allows an array but rules out object and string
values can use an inline list, as in `required id name`. Its item schema
must rule out containers. Both reference CLIs accept it when decoding and can
emit it with `--inline-lists`. Quote items with spaces or that would read as
another type, as in `tags admin dev "on call"` and `mixed text 42 "42"`.

A subschema can start with its type and add scalar keywords as assignments.

```text
required id name
properties
  id: integer minimum=1
  name: string maxLength=80
```

Both reference CLIs decode [the full example](../examples/inline.schema.tacit) with the bundled lite meta-schema. The [schema formatting preset](../examples/schema.format.json) reproduces this compact style.

For older JSON Schema drafts, the lite meta-schema also accepts schema-valued
`dependencies` entries such as `a: string`, property lists such as
`b ["a", "c"]`, and tuple-form `items` using one marked schema per line.
`const` and `default` accept any JSON value. Use inline JSON for structured
values such as `default {}`. The lite meta-schema describes how to read the
document, and a JSON Schema validator enforces the selected draft's rules.
Use `--inline-lists --inline-maps` to emit both forms. When the schema also
allows strings, explicit assignments distinguish a map from text:

```text
meta source=import version=3
```

The same assignments can go on an indented line beneath `meta`. With a
schema that allows objects and disallows strings, `meta source import version 3`
also works. JSON-quoted strings such as `note="gift wrap"` can appear in
assignments. Keys can also use JSON quotes, as in
`labels en=Hello de=Hallo "pt br"=Olá`. Within array records, `--inline-maps` packs consecutive scalar
fields and leaves nested fields on sibling lines. An inline map can also
continue in a child block:

```text
address zip=10115 city=Berlin
  geo lat=52.53 lon=13.38
```

All keys must be distinct across the inline pairs and the block. Packed
summaries in grouped arrays can continue into a deeper block in the same
way. In the person example, each order's `items` sits under its packed
summary. Use `--markers` to mark object records explicitly. For one key
per line, leave both `--compact` and `--inline-maps` off.

Flat lists whose items disallow strings and containers can wrap across lines:

```text
values
  1 2 3 4
  8 4 2 2
  4 5
```

All ten numbers belong to the same array. Use `--list-width 9` to emit this
layout for these values. The width includes indentation.

## Positional objects

A schema can declare a short, fixed property order with
`x-tacit-positional`. In the person schema, `address` uses `["zip", "city"]`
and `geo` uses `["lat", "lon"]`:

```tacit
address 10115 Berlin
  geo 52.53 13.38
```

See the [positional address example](../examples/address.positional.tacit).
Both CLIs read the form when the schema declares it. Use `--positional`
or Prettier's `tacitPositional` to emit it when the data has the same
key order. Use named fields when their meaning should be visible in the
document itself.

## Example formats

The same person data and JSON Schema are available side by side.

| Format | Data | Schema |
| --- | --- | --- |
| Tacit | [Tabular with a positional address](../examples/person.b.tacit), [grouped](../examples/person.a.tacit) | [person.schema.tacit](../examples/person.schema.tacit) |
| JSON | [person.json](../examples/person.json) | [person.schema.json](../examples/person.schema.json) |
| YAML | [person.yaml](../examples/person.yaml) | [person.schema.yaml](../examples/person.schema.yaml) |

Start with named fields when showing Tacit to readers without the schema.
The [positional address example](../examples/address.positional.tacit) assumes
the reader knows the address field order from the schema. Use the
[product catalog](../examples/catalog/catalog.tacit) to see how schema titles
and descriptions can appear as comments.

Start with the tabular example to compare repeated records at a glance. The
grouped example repeats each field name, so individual records are readable
when copied on their own. They use `--compact` to pack
short fields, indent record continuations, retain text blocks, and show empty
collections explicitly.

The YAML files are comparison references. The Tacit CLI accepts JSON data for encoding and JSON or Tacit schemas.
