# Migrating from Draft 0.8 to Draft 0.9

The released [Draft 0.8 specification](../spec/tacit-0.8.md) remains
available at tag `v0.8.0`. The updated rules are in the
[Draft 0.9 specification](../spec/tacit-0.9.md).

The experimental support for reading JSON documents and embedded JSON
containers was removed from the unreleased draft. To convert JSON data,
run `tacit encode SCHEMA data.json`.

## Bracketed container type checks

Draft 0.9 checks native bracketed containers recursively against effective
property and item types. For a string property `zip`, use
`{zip="01219"}`. The native form `{zip=1219}` is a type error at `/zip`.
This check covers types. Full validation of assertions such as `required`,
bounds, and patterns is a separate step. A string-only field still reads
bracket-looking text as text.

## Positional comma-space

Draft 0.8 treated comma-space as part of the positional value. For a `name`
object with positions [`last`, `first`]:

| Input | Draft 0.8 value | Draft 0.9 value |
| --- | --- | --- |
| `name Schmidt, Anna` | `last: "Schmidt,"`, `first: "Anna"` | `last: "Schmidt"`, `first: "Anna"` |
| `name "Schmidt," Anna` | `last: "Schmidt,"`, `first: "Anna"` | Same; the quoted comma is literal |

In Draft 0.9, an unquoted comma followed by one ASCII space selects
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
