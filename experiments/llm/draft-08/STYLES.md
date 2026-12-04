# Draft 0.8 styles

Inline lists can put multiple scalar items after the key. Use a JSON
double-quoted token for an item containing spaces, as in
`tags admin dev "on call"`.

- **Readable** keeps ordinary object fields on separate lines. Small lists
  can stay inline. Records may use compact layouts.
- **Compact** can pack scalars as `name="A B" age=34` and write a short
  object as `address zip=10115 city=Berlin`. The equals sign attaches
  a value to its key. Quote an assignment value that contains spaces.
- **Positional** uses Compact plus schema-declared field order. With
  `"x-tacit-positional": ["zip", "city"]`, the address can be
  `address 10115 Berlin`. A positional prefix may be followed by named
  fields or an indented continuation.

With schema comments enabled, write titles and descriptions as `#` lines
immediately before the corresponding value, or at the top for root notes.
Keep a schema header first if one is present. Comments are never part of
the JSON result.
