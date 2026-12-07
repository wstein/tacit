# Migrating from Draft 0.8 to Draft 0.10

The released [Draft 0.8 specification](../spec/tacit-0.8.md) remains
available at tag `v0.8.0`. The updated rules are in the
[Draft 0.10 specification](../spec/tacit-0.10.md).

## Bracketed values and separators

- An unquoted `#` surrounded by ASCII spaces starts an end-of-line comment.
  Quote data such as `note "a # b"`. Values such as `#fff`, `#/$defs/item`
  and URL fragments keep their meaning, as do literal text blocks.
- Bare bracketed values follow the effective schema. For string items,
  `[12, true, null]` now reads as `["12","true","null"]`. Untyped items
  retain the JSON literal types. Quote values when their type must
  remain a string.
- Draft 0.8 accepted raw controls such as U+0001 and U+007F in bare
  values and comments. Draft 0.10 rejects them, including a lone CR.
  Use quoted escapes for values and remove raw controls from comments.
  CRLF line endings and tabs in comments and text blocks remain valid.
- An unquoted comma followed by a space selects comma mode for its own
  bracket level. `[1, 2]` has two items. `[1,2]` has one literal item when
  untyped and fails under an integer item schema.
- In comma mode, spaces at entry edges are padding. Interior spaces are
  preserved. Quote a value to preserve leading or trailing spaces.
- Replace brace forms such as `{a=1}` and `{a 1}` with `{a: 1}` or
  `(a=1)`. Parentheses also accept schema-declared positions before named
  arguments. A separating colon needs a space, as in `{"a": 1}`.
- Quote strings starting with `(` where their schema also allows objects.
  Writers always use colon pairs in braces. The old `inlineMapSeparator`
  setting is accepted for compatibility and has no effect.
  A colon followed by a space inside a list entry must be quoted, or
  written as a map.
- `note = draft` is a syntax error. Use `note "= draft"` to retain the
  Draft 0.8 value. Assignments require no spaces around `=`.

## Literal tabs

Tabs are syntax errors outside comments and text block content. Use a
space for indentation and separators, or `\t` in a quoted string to
represent a tab as data.

## Positional comma-space

Draft 0.8 treated comma-space as part of the positional value. For a `name`
object with positions [`last`, `first`]:

| Input | Draft 0.8 value | Draft 0.10 value |
| --- | --- | --- |
| `name Schmidt, Anna` | `last: "Schmidt,"`, `first: "Anna"` | `last: "Schmidt"`, `first: "Anna"` |
| `name "Schmidt," Anna` | `last: "Schmidt,"`, `first: "Anna"` | Same; the quoted comma is literal |

In Draft 0.10, an unquoted comma followed by one ASCII space selects
comma-separated positions. A comma without a following space stays literal.
Comma mode applies only to the positional prefix on that line; put named
members in an indented continuation. Use space-separated positions when
same-line named assignments follow.

## Bare fractional numbers in type unions

A bare fractional token falls through to string when the schema allows
`integer|string` but not `number`. Thus `1.5` is the string `"1.5"` under
that union, is an error under `integer` alone, and is numeric under
`integer|number`. Bare values inside native brackets do not use this fallback:
`[1.5]` fails an `integer|string` item schema because the bracketed value is
numeric. Write `["1.5"]` to provide a string.

## Boolean aliases

Unquoted `yes` and `on` read as `true`, and `no` and `off` read as
`false`, in scalar positions whose effective schema allows Boolean and
excludes string. A quoted alias stays a string. Bare aliases also stay
strings where strings are allowed. JSON and bracketed Tacit continue to use
`true` and `false` for Booleans. Formatters keep that default, with
optional `booleanStyle: yes-no` or `booleanStyle: on-off` for eligible
scalar positions.

## Formatter terms

Formatting choices describe output; they do not choose the decoding schema
or reinterpret input:

| Term | Meaning |
| --- | --- |
| `default`, `compact` | Presentation profiles |
| `inline`, `block`, `table`, `markers`, `positional`, `named` | Layout choices |
| `x-tacit-positional` | Schema declaration of positional syntax |
| `defaults.positional`, `positionalSeparator`, formatter options | Choices controlling emitted positional layout |
| `tacitSchema`, `$schema` header | Decoding schema selection |
| `x-tacit-format`, JSON sidecar | Optional presentation hints |

Use the [language guide](language-guide.md) for Tacit examples and the
[formatting hints guide](format-config.md) for formatter settings.

### Invalid positional declarations

An invalid `x-tacit-positional` declaration now raises a schema error
with a pointer to the annotation. Supply at least two distinct declared
property names whose effective schemas exclude arrays and objects.
The annotated schema must allow only objects. Remove the annotation
if the object should use named fields only.

## Spaces after list markers

ASCII spaces following a list marker are padding. Write `- "  x y"` to
preserve leading spaces in a string item.

## Verified migrations

The [shared migration cases](../conformance/draft-0.10/migration-0.8.json)
pair v0.8.0 inputs with their 0.10 equivalents. They cover released Person
and Catalog documents, brace assignments, schema reference fragments, a
literal hash in a raw value, and a literal comma in a positional name.
The three reference ports check the migrated values and round trips.
