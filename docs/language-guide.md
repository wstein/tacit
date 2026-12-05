# Tacit language guide

## Keys and values

An object member is a key followed by a space and its value. A colon after
the key is optional. The `$schema` header identifies the schema that gives
each value its type.

```tacit
$schema person.schema.tacit
name Anna Schmidt
age 34
```

Here, `name` is a string and `age` is an integer. Spaces within an ordinary
string value can stay bare.

## Nested objects

Put a child object on indented lines below its key. Keys at the same
indentation belong to the same object. The reference formatters use two
spaces per level.

```tacit
address
  zip 10115
  city Berlin
  geo
    lat 52.53
    lon 13.38
```

The schema keeps `zip` as a string and reads the coordinates as numbers.

## Lists and markers

An array can put each item on its own indented line. Use a `-` marker to make
item boundaries explicit, especially when items contain nested values. Use
markers for every item in that array.

```tacit
tags
  - admin
  - dev
  - on call
```

When the property's schema allows an array and rules out objects and strings,
and the item schema rules out containers, a scalar list can be written inline.

```tacit
tags admin dev "on call"
```

Alternatively, use comma-space to keep multiword items bare.

```tacit
tags admin, dev, on call
```

All items on that line use comma-space separation. Write `tags "a, b", c`
for a literal comma-space inside one item. A comma without a following space
inside a word stays literal, and trailing commas are errors. Bracketed lists
continue to use spaces.

Use `--inline-lists` to emit eligible inline lists. Flat arrays whose items
disallow strings and containers can also wrap across lines.

```tacit
values
  1 2 3 4
  8 4 2 2
  4 5
```

All ten numbers belong to the same array. Use `--list-width 9` to emit this
layout for these values. The width includes indentation.

## Quoting and null

Use JSON double quotes for keys with spaces, inline items with spaces, and
strings that would otherwise read as a different type. Within a type union,
the schema determines which bare values can be numbers, booleans, or null.

```tacit
labels
  "pt br" Olá
mixed text 42 "42"
```

In this list, `42` is an integer and `"42"` is a string. Bare `null` is the
JSON null value where the schema allows it. `"null"` is the string. A missing
key leaves the property absent, and `[]` and `{}` explicitly represent empty
collections. See Section 6 of the [specification](../spec/tacit-0.9.md#section-6)
for the full quoting rules, including leading spaces, a leading
`"`, `- `, or `#`, and consecutive spaces inside a table cell.

## Text blocks

Put multiline strings on indented lines below their key. The schema must
allow the value to be read as a string block. The decoder removes the first
line’s indentation from the block. Deeper indentation stays in the value, as
do blank lines within the block.

```tacit
bio
  Backend developer.
  Likes Ruby and long walks.

  Based in Berlin.
```

## Tables and grouped records

For arrays of similarly shaped objects, a header can name the columns once.
Separate cells with two or more spaces. An indented block under a row can
carry nested fields.

```tacit
points
  sku    qty
  X-1    10
  "Y 2"  3
```

Use `--tables` to emit eligible tables. Grouped records repeat their keys
and remain easy to read individually. Use `--markers` to make record
boundaries explicit when writing grouped arrays.

## Comments

A line beginning with `#` after indentation is a comment in a data block.
A `#` in a key's value or a reference is part of that value. Within a text
block, a `#` line at the block’s indentation or deeper is literal text when
followed by more block content.

```tacit
# Product translations are keyed by language code.
labels
  en Hello
  de Hallo
```

The [product catalog](../examples/catalog/catalog.tacit) shows comments
generated from schema titles and descriptions.

## Compact maps

Explicit assignments such as `meta source=import version=3` distinguish a
map from text when the schema allows both. With a schema that allows objects
and disallows strings, `meta source import version 3` also works. Assignments
can use quoted values such as `note="gift wrap"` and quoted keys.

```tacit
labels en=Hello de=Hallo "pt br"=Olá
address zip=10115 city=Berlin
  geo lat=52.53 lon=13.38
```

An object line can be a single assignment, such as `remarks="gate=west"`.
In a grouped array, that line can introduce an indented continuation.
Quote a key that contains `=`, as in `"a=b" value`. A marked scalar item
such as `- repair=scheduled` stays a string when the item schema allows it.

The assignments and the indented continuation form one object with distinct
keys. Within array records, `--inline-maps` packs consecutive scalar fields
and leaves nested fields on sibling lines. Use `--inline-lists --inline-maps`
to enable both compact forms. For one key per line, leave `--compact` and
`--inline-maps` off.

## JSON Schema shorthand

A subschema can start with its type and add scalar keywords as assignments.

```tacit
required id name
properties
  id: integer minimum=1
  name: string maxLength=80
```

Both reference CLIs decode [the full example](../examples/inline.schema.tacit) with the bundled lite
meta-schema. The [schema formatting preset](../examples/schema.format.json) reproduces
this compact style.

A reference can stand in for a subschema. Use `items=#/$defs/row` as an
assignment or a bare reference as a marked item.

```tacit
allOf
  - meta/core
```

The marked item expands to `{"$ref":"meta/core"}`. The [Draft 2020-12
meta-schema](../examples/json-schema-2020-12/schema.tacit) uses this form
for its vocabulary references.

For older JSON Schema drafts, the lite meta-schema also accepts schema-valued
`dependencies` entries such as `a: string`, property lists such as
`b [a c]`, and tuple-form `items` using one marked schema per line.
`const` and `default` accept any JSON value. Use bracketed Tacit for structured
values such as `default {}`. The lite meta-schema describes how to read the
document, and a JSON Schema validator enforces the selected draft's rules.

## Bracketed lists and maps

Use `[a b c 1 2 3 true]` for a mixed native Tacit list. Maps accept either
`{a b c 4}` or `{a=b c=4}`, and each map uses one separator style.
Nested values are allowed, for example `{tags=[admin "on call"]}`.
Bare numbers, booleans, and `null` keep their types inside native Tacit
brackets. Quote strings such as `"true"` or `"42"` to preserve their type.

Draft 0.9 also accepts strict JSON arrays and objects at a value boundary
when the effective schema allows that container:

```tacit
tags ["admin", "on call"]
meta {"source": "import", "flags": [true, false]}
```

The JSON values inside a container are checked recursively against the
effective property and item schemas. For example, `{"zip": 10115}` is an
error when `zip` is a string property. This is type interpretation, not
full JSON Schema validation.

Native bracket syntax and strict JSON syntax stay separate. With a schema
that allows the shown fields, `meta {a=1 b=[x] c=string}` is native Tacit,
and `meta {"a": 1, "b": ["x"], "c": "string"}` is JSON. The mixed form
`meta {a: 1, b: [x], c: string}` is invalid: it is neither grammar. JSON can
appear next to native Tacit, as in `meta source=import flags=[true, false]`.
See the [container comparison in the migration guide](migration-0.8-to-0.9.md#json-containers-inside-tacit)
for YAML flow syntax, bracketed Tacit, and strict JSON side by side.

For multiline embedded JSON, put the opening delimiter on the value line.
Indent every nonblank continuation and the closing delimiter deeper than
that Tacit line. After the close, ordinary Tacit can resume at the
surrounding indentation. JSON whitespace inside the container includes
tabs and line breaks. The formatter continues to write Tacit layouts.

## Standalone JSON

When no schema argument or Tacit `$schema` header is supplied, a complete
strict JSON document is read as JSON first. A standalone `42` is an integer,
and a complete object or array needs no wrapper. JSON whitespace may appear
around the value, but trailing non-JSON text makes the whole input invalid
as standalone JSON.

With a schema argument or a Tacit `$schema` header, root values keep Tacit
semantics. Under a string root schema, bare `42` means the string `"42"`.
A strict JSON object or array is accepted only when the effective root
schema allows that container; nested values must match their effective
property and item types. A `$schema` data property inside JSON does not act
as a Tacit header.

| Context | Input | Interpretation |
| --- | --- | --- |
| No schema argument or header | `42` | JSON number `42` |
| Root schema is string | `42` | Tacit string `"42"` |
| Root schema allows an object; `zip` is string | `{"zip": 10115}` | Type error at `/zip` |
| Tacit header selects a string root | `42` in the body | Tacit string `"42"` |

See the [Draft 0.8 to 0.9 migration guide](migration-0.8-to-0.9.md) for
the complete precedence table and positional changes.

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

In Draft 0.8, comma-space was part of the first positional string:
`name Schmidt, Anna` meant `last="Schmidt,"` and `first="Anna"`. In Draft
0.9, the unquoted comma-space selects two positions, so it means
`last="Schmidt"` and `first="Anna"`. Quote a literal comma as
`name "Schmidt," Anna`. Comma mode is only for positions on that line; put
named fields in an indented continuation.

The [structured person schema](../examples/person-positional/person.schema.tacit)
declares `last first` as the positions for `name` and `zip city` for
`address`. Local formatter hints choose comma-space for `name` and spaces
for `address`. The example puts the two styles side by side to show how one
schema can format each field differently. Comma-space separates list items
in `tags`. The postcode is a string, and the schema reference is a document
header.

```tacit
properties
  name object
    x-tacit-positional last first
    x-tacit-format positional=true positionalSeparator=comma
  address object
    x-tacit-positional zip city
    x-tacit-format positional=true positionalSeparator=space
```

| [Tacit](../examples/person-positional/person.tacit) | [JSON](../examples/person-positional/person.json) |
| --- | --- |
| `$schema: person.schema.tacit` | `{` |
| `name: Schmidt, Anna` | `"name": {"last": "Schmidt", "first": "Anna"},` |
| `age: 34` | `"age": 34,` |
| `tags: admin, dev, on call` | `"tags": ["admin", "dev", "on call"],` |
| `address: 10115 Berlin` | `"address": {"zip": "10115", "city": "Berlin"}` |
| | `}` |

From the repository root, reproduce this layout with either CLI:

```sh
tacit format examples/person-positional/person.tacit --schema-format
```

`--schema-format` reads the example schema's formatting hints, including
`defaults.positional: true`.

Quote a value containing a literal comma-space, as in
`name Schmidt, "Anna, Marie"`. Use an indented continuation for any named
fields that follow comma-separated positions.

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

The Playground lets you compare the same Person record in
[Readable](../examples/person.intro.tacit),
[Compact](../examples/person.intro.compact.tacit), and
[Compact with positional fields](../examples/person.intro.positional.tacit).
Compact packs the root scalars and keeps the address field names. The
positional variant uses the schema's `zip city` order for the address.
