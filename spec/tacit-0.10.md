# Tacit Draft 0.10 working notes

These notes record the initial D1 and D2 decisions from
[issue #65](https://github.com/wstein/tacit/issues/65). The
[Draft 0.9 specification](tacit-0.9.md) continues to describe the current
reference implementations.

## D1. Separator mode per container

An unquoted entry comma at a container's own bracket level selects comma
mode. In that mode, commas separate entries, and interior spaces belong to
the value. In space mode, spaces separate entries. Quoted and nested
commas never select the mode of an enclosing container.

| Input | Value with untyped items |
| --- | --- |
| `["x,y" z]` | `["x,y","z"]` |
| `[[1, 2] 3]` | `[[1,2],3]` |
| `[[1 2], 3 4]` | `[[1,2],"3 4"]` |
| `[1, 2, 3 4]` | `[1,2,"3 4"]` |
| `[1 2 3 4]` | `[1,2,3,4]` |

Decide entry boundaries before interpreting types. For example, with integer
items, `[1, 2, 3 4]` fails at the third entry. Bare tokens follow their
effective schema, including inside brackets. Untyped positions use JSON
literal types for numbers, booleans and null. Other bare tokens in untyped
positions are strings. Double-quoted tokens always denote strings.

## D2. Key and value separators

Both ordinary Tacit lines and bracketed maps accept `: ` and `=` as key
and value separators. A colon separates only when followed by a space.
Equals may have spaces on either side. Colons inside tokens such as
`xml:lang`, `12:30`, and `http://x` remain part of the token. A key that
contains `: ` or `=` must be quoted.

| Input | Result |
| --- | --- |
| `a: 1` or `a=1` | `{"a":1}` |
| `{a: 1}` or `{a=1}` | `{"a":1}` |
| `{a:1}` | Syntax error |
| `{"a": 1}` | `{"a":1}` |
| `{"a":1}` | Syntax error |
| `{"a: b"=1 "c=d"=2}` | `{"a: b":1,"c=d":2}` |
| `t: 12:30` | `{"t":"12:30"}` |
| `{url: http://x, t: 12:30}` | `{"url":"http://x","t":"12:30"}` |

These are Tacit rules. JSON-looking input uses these rules when read as
Tacit. Converting strict JSON remains an explicit operation, such as
`tacit encode SCHEMA data.json`.

## Proposed conformance cases

The [D1 and D2 cases](../conformance/draft-0.10/d1-d2.json) record expected
Draft 0.10 results. They are outside the Draft 0.9 test corpus. The cases
leave comma-without-space, Unicode whitespace, multiline layout, comment
handling, and profile import decisions open as tracked in issue #65.
