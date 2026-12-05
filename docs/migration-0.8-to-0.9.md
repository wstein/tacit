# Migrating from Draft 0.8 to Draft 0.9

Draft 0.9 keeps the Draft 0.8 section anchors and adds explicit rules for
schema-free JSON, JSON containers inside Tacit, schema-directed type checks,
and positional separators. The released Draft 0.8 specification remains
available at [`spec/tacit-0.8.md`](../spec/tacit-0.8.md); that file preserves
the original text at tag `v0.8.0`. The proposed rules are in the
[Draft 0.9 specification](../spec/tacit-0.9.md).

JSON input is provisional in Draft 0.9. A later draft may remove
schema-free JSON documents and strict JSON containers in favor of a single
Tacit syntax with optional punctuation and a JSON import tool; see
[issue #65](https://github.com/wstein/tacit/issues/65). Prefer Tacit syntax
in documents meant to outlive Draft 0.9.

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

Draft 0.8 used native bracketed Tacit for lists and maps. Draft 0.9 also
accepts strict JSON arrays and objects at a Tacit value boundary. The two
container grammars stay distinct:

| Container text | Interpretation |
| --- | --- |
| `{a: 1, b: [x], c: string}` | Invalid: not strict JSON and not native bracketed Tacit |
| `{a=1 b=[x] c=string}` | Native bracketed Tacit map |
| `{"a": 1, "b": ["x"], "c": "string"}` | Strict JSON object |

Use the grammar matching the text you have. JSON uses quoted keys, colons,
commas, and JSON string literals. Native bracketed Tacit uses space-separated
entries or `key=value` assignments, without comma or colon separators.

The decoder checks each JSON or bracketed value's type against its effective
schema, recursively through properties and items. A valid JSON container
with a nested type mismatch is an error; it is not reinterpreted using
Tacit's bare-token rules. This check is not full JSON Schema validation: it
does not enforce `required`, bounds, patterns, or other assertions. An
embedded container’s diagnostic pointer starts at the container value. A
string-only position keeps bracket-looking text as a string.

For multiline embedded JSON, start the container on the value line. Every
nonblank continuation and the closing delimiter must be indented deeper than
the Tacit line that opened it. After the close, ordinary Tacit can resume at
the surrounding indentation. Tabs and line breaks inside the container are
JSON whitespace; outside it, Tacit indentation rules apply.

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
