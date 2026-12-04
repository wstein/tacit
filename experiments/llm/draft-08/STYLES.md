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

## Continuations and mixed lists

A packed map can continue with an indented object block. The indented
fields belong to the same record as the named assignments. In an
unmarked array of such records, a blank line separates records.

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

When a list mixes scalars and objects, use a `- ` marker for every item.
A marker on its own introduces a child block. Never mix marked and
unmarked items at the same indentation. Quote a string that would
otherwise be read as a marker or another schema-allowed scalar value.

```tacit
exceptions
  - 3
  - "42"
  -
    code HOLD-02
    resolved false
```

Readable in this benchmark uses grouped records and leaves tables off.
This matches the Playground's initial Tables setting. Some documentation
examples enable tables separately.
