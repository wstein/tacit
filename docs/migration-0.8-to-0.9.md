# Migrating from Draft 0.8 to Draft 0.9

Draft 0.9 keeps the Draft 0.8 section anchors and adds explicit rules for
schema-free JSON, JSON containers inside Tacit, schema-directed type checks,
and positional separators. The released Draft 0.8 specification remains
available at [`spec/tacit-0.8.md`](../spec/tacit-0.8.md); that file preserves
the original text at tag `v0.8.0`. The proposed rules are in the
[Draft 0.9 specification](../spec/tacit-0.9.md).

## Root input precedence

| Context | Input | Draft 0.9 interpretation |
| --- | --- | --- |
| No schema argument or Tacit header | `42` | Standalone JSON integer `42` |
| No schema argument or Tacit header | `{"name":"Anna"}` | Standalone JSON object |
| Root schema is string | `42` | Tacit string `"42"` |
| Root schema is object; `postal` is string | `{"postal": 1219}` | JSON object type error at `/postal` |
| Tacit `$schema` header selects a string root | `42` in the body | Tacit string `"42"` |

Schema-free JSON parsing requires one complete strict JSON value; JSON
whitespace may surround it, but non-whitespace after it is not ignored.
A `$schema` property in a JSON object is ordinary data. Only a Tacit header
line selects a schema. If a schema is supplied or a Tacit header is present,
scalar tokens continue to follow Tacit schema rules. A complete JSON array
or object is accepted only when the effective schema allows that container,
and its nested values must match their effective property and item types.

## JSON containers inside Tacit

Draft 0.8 used space-separated lists and maps with space or equals
separators. Draft 0.9 also accepts commas between entries and colons
between map keys and values. Strict JSON containers are a special case.

| Container text | Interpretation |
| --- | --- |
| `{a: 1, b: [x], c: string}` | Relaxed JSON with bare keys and string values |
| `{a=1 b=[x] c=string}` | Native Tacit spelling for the same object |
| `{"a": 1, "b": ["x"], "c": "string"}` | Strict JSON spelling for the same object |

Inside brackets, only valid JSON literals become numbers, Booleans or
null. All other bare tokens are strings. For example, `01219` is a
string, and `1219` is a number. The decoder checks the resulting value and
its descendants against their effective types. Quote a numeric string for
a string property, as in `{zip: "1219"}`. Quote a complete container if
the schema expects its literal spelling as a string, as in
`note "[1, 2]"`. Other JSON Schema assertions, including `required`,
bounds, and patterns, remain validation rules. Error pointers for an
embedded value start at the container.

For multiline embedded containers, put the opening delimiter on the value
line and indent every nonblank continuation and the closing delimiter
more deeply. Inside the container, spaces, tabs and line breaks are
JSON whitespace.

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
`integer|number`. JSON values inside a container do not use this fallback:
`[1.5]` fails an `integer|string` item schema because the JSON value is a
number. Write `["1.5"]` to provide a JSON string.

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
