# Tacit Draft 0.10 working notes

These notes record the D1 through D5 decisions and typing rule 2 (R2) from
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

**R2. Typing.** Decide entry boundaries before interpreting types. For example, with integer
items, `[1, 2, 3 4]` fails at the third entry. Bare tokens follow their
effective schema, including inside brackets. Untyped positions use JSON
literal types for numbers, booleans and null. Other bare tokens in untyped
positions are strings. Double-quoted tokens always denote strings.

## D2. Key and value separators

Both ordinary Tacit lines and bracketed maps accept `: ` and `=` as key
and value separators. D3 defines when a colon separates.
An assignment `=` must be adjacent to both the key and the value. Spaces
on either side of the assignment are a syntax error with the hint
“remove the spaces around `=` or use `: `”. Colons inside tokens such as
`xml:lang`, `12:30`, and `http://x` remain part of the token. A key that
contains `: ` or `=` must be quoted.

| Input | Result |
| --- | --- |
| `a: 1` or `a=1` | `{"a":1}` |
| `{a: 1}` or `{a=1}` | `{"a":1}` |
| `{a = 1}`, `{a= 1}`, or `{a =1}` | Syntax error |
| `note = draft` | Syntax error |
| `note "= draft"` | `{"note":"= draft"}` |
| `{a:1}` | Syntax error with the hint “use `a: 1` or `a=1`” |
| `{"a": 1}` | `{"a":1}` |
| `{"a":1}` | Syntax error with the hint “use `a: 1` or `a=1`” |
| `{"a: b"=1 "c=d"=2}` | `{"a: b":1,"c=d":2}` |
| `t: 12:30` | `{"t":"12:30"}` |
| `{url: http://x, t: 12:30}` | `{"url":"http://x","t":"12:30"}` |

**Breaking change from v0.8.0.** The line `note = draft` previously read
as `{"note":"= draft"}`. Write `note "= draft"` to keep that value.

These are Tacit rules. JSON-looking input uses these rules when read as
Tacit. Converting strict JSON remains an explicit operation, such as
`tacit encode SCHEMA data.json`.

## D3. A space or line ending after a separator

In separator positions, an unquoted comma or colon separates only when
followed by an ASCII space (U+0020) or the end of the line. Otherwise the
punctuation is part of the token, subject to D4. A trailing comma or colon
immediately before a closing delimiter is a syntax error. A separator
comma followed only by spaces and the closing bracket also fails because
it has no following entry.

| Input | Result |
| --- | --- |
| `[1, 2]` | `[1,2]` |
| `[1,2]` | `["1,2"]` with untyped items |
| `[1,2]` with integer items | Type error with the hint “use `, ` between entries” |
| `[a,]`, `[a, ]`, or `{a:}` | Syntax error |
| `tags a,b c` with string items | `{"tags":["a,b","c"]}` |
| `name Schmidt,Anna Maria` with positions `last first` | `{"name":{"last":"Schmidt,Anna","first":"Maria"}}` |

Existing comma-space inline lists and positional prefixes require no
migration.

## D4. Literal tabs

A literal horizontal tab (U+0009) is allowed in comment content and in
text block content after the required space indentation. In a text block
the tab is preserved. Elsewhere, including indentation, a tab is a syntax
error. Report it at the tab with the hint “Tab is not allowed here. Use a
space.” A double-quoted string can represent a tab with the escape `\t`.

This is a breaking change for Draft 0.9 documents that used literal tabs
in positions now rejected by D4.

## D5. Edge spaces in comma mode

In comma mode, remove leading and trailing ASCII spaces (U+0020) from
each entry, key, and value. Preserve interior spaces exactly. Spaces
directly inside the brackets are padding. Quote a value to preserve an
edge space. The formatter quotes such values automatically and emits
`, ` between entries when it writes a comma-mode container.

| Input | Result |
| --- | --- |
| `[a ,  b c ]` | `["a","b c"]` |
| `[a, b  c]` | `["a","b  c"]` |
| `[ x, y ]` | `["x","y"]` |
| `[" a", b]` | `[" a","b"]` |
| `{a: 1 , b: x y }` | `{"a":1,"b":"x y"}` |
| `{ a: 1, b: 2 }` | `{"a":1,"b":2}` |

## Open points

The role of `: ` inside lists remains open. The diagnostics for an
unquoted multiword map value in space mode (`{a: x y}`) and a missing separator space between map entries
(`{a: 1,b: 2}`) also remain open. Unicode whitespace apart from horizontal
tabs, multiline bracket layout, comments inside brackets, and profile
import remain open.

## Proposed conformance cases

The [D1–D5 and R2 cases](../conformance/draft-0.10/d1-d3.json) record expected
Draft 0.10 results. They are outside the Draft 0.9 test corpus.
