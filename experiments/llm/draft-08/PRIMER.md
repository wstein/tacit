# Tacit Draft 0.8

Resolve local `$ref`s in the supplied JSON Schema. Preserve values,
types, array order, and number spelling. Under a string schema `01219`
stays a string. Bare `null` is JSON null only if the schema allows it.
If both types are allowed, quote `"null"` to force a string.

## Objects and strings

Write `key value`; the rest of the line is the value. Colons are optional.
Indent children two spaces. Prefer explicit `{}`, `[]`, and `""`.
Use JSON quotes for ambiguous strings or keys: empty, edge whitespace,
control characters, leading quotes or markers, or a token that would
read as another allowed type. Use `[a 1]` and `{a=1}` for bracketed containers.
Indented text blocks preserve blank lines and deeper indentation.
Quote multiline strings whose last line starts with `#`.

## Arrays

A scalar list can put one item on each indented line, or use inline
tokens such as `tags admin dev "on call"`. A list of object records can
separate records with a blank line. Uniform scalar records can use a
header and table rows with two or more spaces between cells. A list of
scalar lists can use rows with the same cell separator.

For mixed scalars and objects, nested values, or ambiguous blocks, mark
every item. `- value` is one item. A bare `-` takes an indented item.
Never mix marked and unmarked items at the same level. In a
string/integer/object list, a single item `- repair=scheduled` is a string,
as is `- null`. A bare marker can introduce an object:

```tacit
exceptions
  - 3
  - null
  - repair=scheduled
  -
    code HOLD-02
    resolved false
```

## Styles

- Readable uses separate keys for ordinary objects, inline small lists,
  and grouped records. Use tables only when requested.
- Compact also packs adjacent fields as `name="A B" age=34` or
  `address zip=10115 city=Berlin`. In assignments, quote strings
  containing spaces or equals signs. An indented object can continue a
  grouped record, even after one assignment like `id=R1`. Quote keys
  containing `=`. A single marked string such as `- repair=scheduled`
  keeps its scalar meaning under a schema allowing strings.
- Positional adds ordered fields where the schema declares
  `x-tacit-positional`. With `["zip", "city"]`, write
  `address 10115 Berlin`. Quote positional strings containing spaces
  or equals signs. Indented children or named assignments can follow
  the positional prefix.

For exact Compact output, keep input key order. Pack consecutive
eligible scalars together, with one space between assignments. Use
inline lists for short scalar lists and named assignments for short
objects. Keep field names even when the schema declares positions.
Use no colons, header, or fences unless requested. End with a newline.

```tacit
routes
  id=R1 driver="Jules Kim"
    shipments
      S-001
      S-002

  id=R2 driver="Alex Quinn"
    shipments
      S-003
```

Whole `#` lines are comments outside text blocks. An inline `#` is data.
When requested, put schema titles and descriptions before their values.
Put any `$schema` header before generated comments.
