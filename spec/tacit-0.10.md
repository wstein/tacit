# Tacit Draft 0.10 working notes

These notes record the D1 through D3 decisions from
[issue #65](https://github.com/wstein/tacit/issues/65). The
[Draft 0.9 specification](tacit-0.9.md) continues to describe the current
reference implementations.

## D1. Separator mode per container

An unquoted separator comma (see D3) at a container's own bracket level
selects comma mode. In that mode, separator commas split entries, and
interior spaces belong to the value. In space mode, ASCII spaces (U+0020)
separate entries. Quoted and nested commas never select the mode of an
enclosing container.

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
and value separators. D3 defines when a colon separates.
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

## D3. A space or line ending after a separator

In separator positions, an unquoted comma or colon separates only when
followed by an ASCII space (U+0020) or the end of the line. Otherwise the punctuation is part of the token,
subject to the literal tab rule below. A trailing comma or colon immediately
before a closing bracket is a syntax error. Multiline bracket layout and
the treatment of other Unicode whitespace remain open.

| Input | Result |
| --- | --- |
| `[1, 2]` | `[1,2]` |
| `[1,2]` | `["1,2"]` with untyped items |
| `[1,2]` with integer items | Type error with the hint “use `, ` between entries” |
| `[a,]` or `{a:}` | Syntax error |
| `tags a,b c` with string items | `{"tags":["a,b","c"]}` |
| `name Schmidt,Anna Maria` with positions `last first` | `{"name":{"last":"Schmidt,Anna","first":"Maria"}}` |

Existing comma-space inline lists and positional prefixes require no
migration.

### Literal tabs

A literal horizontal tab (U+0009) outside text block content is a syntax
error. Report it at the tab with the hint “Tab is not allowed here. Use a
space.” This applies after a comma or colon, in a bare or quoted value, and
in indentation. Inside a text block, a tab after the required space
indentation is preserved as content. A double-quoted string can also
represent a tab with the escape `\t`.

This is a breaking change for Draft 0.9 documents that used literal tabs
outside text blocks.

## Proposed conformance cases

The [D1 through D3 cases](../conformance/draft-0.10/d1-d3.json) record expected
Draft 0.10 results. They are outside the Draft 0.9 test corpus. The cases
leave Unicode whitespace, multiline layout, comment
handling, and profile import decisions open as tracked in issue #65.
