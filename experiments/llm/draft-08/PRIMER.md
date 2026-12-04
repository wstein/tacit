# Tacit Draft 0.8

Use the supplied JSON Schema, including local `$ref`s. Preserve types,
values, array order, and number spelling. Under a string schema `01219`
stays a string. Bare `null` means JSON null only where allowed. In a
string/integer/object list, `- null` and `- repair=scheduled` are strings.
If both string and null are allowed, quote `"null"` to force a string.

Write `key value`; the rest of the line is the value. Colons are optional.
Indent children two spaces. Prefer explicit `{}`, `[]`, and `""`.
Use JSON quotes for ambiguous strings and keys, including edge spaces,
markers, leading quotes, and strings that look like another allowed type.
Inline JSON containers are valid. Indented text blocks preserve blank
lines and indentation beyond the first text line. Quote multiline strings
whose last line starts with `#`.

Scalar lists use one item per line or inline tokens:
`tags admin dev "on call"`. Separate unmarked object records with a
blank line. Tables use a key header and two or more spaces between
cells. Arrays of scalar arrays use rows with the same separator.
Mark every item in mixed or ambiguous lists. `- value` is one item,
and a bare `-` takes an indented item. Never mix marked and unmarked items.

- Readable uses separate keys, inline small lists, and grouped records.
  Tables are off in the benchmark.
- Compact packs adjacent fields together as `name="A B" age=34`.
  Use `key value` for one ordinary field. Inline objects keep names:
  `address zip=10115 city=Berlin`. Quote assignment strings containing
  spaces or equals signs. Indented fields continue the same record.
  Do not read a single token containing `=` as a packed map.
- Positional uses the order in `x-tacit-positional`. For `["zip","city"]`,
  write `address 10115 Berlin`. Quote positional strings containing spaces
  or equals signs. Named assignments or indented fields may follow.

Whole `#` lines are comments outside text blocks. An inline `#` is data.
When requested, emit schema titles and descriptions before their values.
Put any `$schema` header first. Return only the document, without fences.
