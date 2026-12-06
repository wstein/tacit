# Draft 0.10 change D7

The container split was decided in [issue #65](https://github.com/wstein/tacit/issues/65).
The normative rules are in the [Draft 0.10 specification](tacit-0.10.md#section-4-bracketed-containers).

## Container forms

| Delimiters | Result | Entry form |
| --- | --- | --- |
| `[ ]` | Array | Values in order |
| `{ }` | Object | Named pairs with `: ` |
| `( )` | Object | Positional values followed by optional `key=value` assignments, or named assignments alone |

Inside braces every pair MUST use `: `. `{a: 1}` and
`{a: 1, b: 2}` are valid. `{a=1}` MUST fail with a hint to use
`{a: 1}` or `(a=1)`. The implicit brace pair `{a 1}` MUST fail.
D3 still distinguishes a separator from a colon in a free token such
as `12:30` or `http://x`. Quoted keys are allowed in both object forms.

Inside parentheses, named arguments MUST use an adjacent `=`.
`(country: DE)` MUST fail with a hint to use `country=DE`.
Spaced assignments such as `(country = DE)` remain errors under D2.
An unquoted colon-space at the argument level does not make an argument
a map entry. To pass a map as the value, use braces.

Parentheses are optional wherever the existing unparenthesized form
already applies. The optional key colon and ordinary line-level assignments
retain their existing meanings. For example, with `x-tacit-positional`
set to `["lat", "lon"]`, both `geo: 52.53 13.38` and
`geo: (52.53, 13.38)` describe the same keyed object. Parentheses also
make that object available as a nested value, as in
`points [(52.53, 13.38) (48.14, 11.58)]`.

## Separators and typing

D1, D3 and D5 apply at every container level. An unquoted comma followed
by an ASCII space at the current level selects comma mode. In comma mode
each entry can contain spaces. Otherwise ASCII spaces separate entries.
Commas inside a quoted string or nested container do not affect the outer
mode. Trim ASCII edge spaces in comma mode as specified by D5.

For an address whose declared positions are `zip` and `city`:

| Input | Result |
| --- | --- |
| `(10115 Berlin)` or `(10115, Berlin)` | `{"zip":"10115","city":"Berlin"}` |
| `(10115, Bad Homburg)` | `{"zip":"10115","city":"Bad Homburg"}` |
| `(10115 Bad Homburg)` | Error because the prefix contains three values |
| `(10115 Berlin country=DE)` or `(10115, Berlin, country=DE)` | `{"zip":"10115","city":"Berlin","country":"DE"}` |
| `(country=DE)` | `{"country":"DE"}`, including under schemas with no positional declaration |

A positional value requires an effective, valid `x-tacit-positional`
declaration. Apply its positions left to right, then apply named arguments
in input order. Reject a positional value after a named argument,
too many positions, and duplicate keys, including a named argument
that repeats a filled position. In this explicit form, a bare positional
token that matches a property name still fills a position.
R2 governs scalar typing. The effective property schema governs each
argument, and type checking also applies to nested values.

## Writer and migration

Readers accept both `{}` and `()` as an empty object. Writers MUST use
`{}` whenever they emit an explicit empty object. Existing rules for
implicit empty values still apply.

The flat bracketed-map writer uses explicit colon pairs, for example
`{zip: 10115, city: Berlin}`. Replace legacy `{zip=10115 city=Berlin}`
with that form or `(zip=10115 city=Berlin)`. The explicit argument form
does not replace existing eligible bare positional output.

Where an object is allowed, quote a string value beginning with `(`
so it cannot be read as an argument list. String-only schema positions
continue to accept bracket-looking text.

## Conformance and grammar

The [D7 fixtures](../conformance/draft-0.10/d7.json) include values,
diagnostics and writer expectations for the coordinated codec change.
The syntax-only [PEG](grammar/tacit.peggy) checks explicit containers and
their separator layers. It delegates schema-dependent rules, including
the number and types of positional fields, to the typer.

Tree-sitter integration is tracked in [issue #76](https://github.com/wstein/tacit/issues/76).
