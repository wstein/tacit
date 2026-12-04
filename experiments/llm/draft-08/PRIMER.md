# Tacit Draft 0.8

Read and write Tacit against the supplied JSON Schema. Resolve local
`$ref`s. Preserve every value, type, list order, and numeric spelling.
A postal code stays a string if the schema says so, even with no quotes.
Numbers, true, false, and null are JSON scalars when the schema allows them.

## Objects and strings

Write `key value` on one line. The rest of the line is the value, including
internal spaces. A colon after the key is optional. A bare key followed
by indented fields starts an object. Use two spaces per nesting level.
A bare key without children selects the first allowed empty value in
object, array, string order. Prefer explicit `{}`, `[]`, and `""`.

Quote with JSON double quotes if a string would be ambiguous: empty,
edge whitespace, a control character, an initial quote, a list marker,
a comment-looking item, or a token that the schema would read as a
different type. Quote keys with spaces or leading `#` or `"`. Inline JSON
objects and arrays are available where the schema allows containers.
For multiline strings use an indented text block. Strip the first
line's indentation from all lines and keep blank lines and deeper
indentation. Use a quoted JSON string when a final line starts with `#`.

## Arrays

A scalar list can put one item on each indented line, or use inline
tokens such as `tags admin dev "on call"`. A list of object records can
separate records with a blank line. Uniform scalar records can use a
header and table rows with two or more spaces between cells. A list of
scalar lists can use rows with the same cell separator.

For mixed scalars and objects, nested values, or ambiguous blocks, mark
every item. `- value` is one item. A bare `-` takes an indented item.
Never mix marked and unmarked items at the same level.

```tacit
exceptions
  - 3
  - "42"
  -
    code HOLD-02
    resolved false
```

## Styles

- Readable uses separate keys for ordinary objects, inline small lists,
  and grouped records. Tables are off in this benchmark.
- Compact also packs adjacent fields as `name="A B" age=34` or
  `address zip=10115 city=Berlin`. In assignments, quote strings
  containing spaces or equals signs. An indented object can continue a
  packed record. The continuation adds fields, without repeating keys.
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

A whole line starting with `#` is a comment except in multiline text.
An inline `#` belongs to the value. For the schema-comments style, add
titles and descriptions before their values and root notes at the top.
If a `$schema` header is present, put it before generated comments.
