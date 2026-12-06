# Porting Tacit Core

Use the [Draft 0.10 grammar](../spec/tacit-0.10.md#section-11) for syntax
and the [shared corpus](../conformance/README.md) for decoded values,
diagnostic kinds and lines, and the writer's exact output. The
[port acceptance checklist](https://github.com/wstein/tacit/issues/71)
also covers packaging and the public API.

## Lexer and parser template

The [Elixir reference](../implementations/elixir) uses three layers:

| Layer | Responsibility |
| --- | --- |
| [Lexer](../implementations/elixir/lib/tacit/lexer.ex) | Identify physical lines, indentation widths, header candidates, quote spans, assignment separators, quote and bracket boundaries used by the parser, and bracket tokens. |
| [Parser](../implementations/elixir/lib/tacit/parser.ex) | Build an untyped tree of positioned lines and candidate child blocks, with trivia in source order. Parse key lines, assignments, cells and inline lists when their form is selected. |
| [Typer](../implementations/elixir/lib/tacit/typer.ex) | Use the effective schema to choose among candidate forms and interpret scalars, aliases, list items, tables and positional fields. It calls the structural parsers when descending into each selected form. |

A physical line node carries its line number, ASCII-space indent and
trimmed body. Keep blank lines and comments available until the form is
known. The same bytes may be a comment, a table row or text-block
content. For an object or array block, its first structural line
establishes the indent. The parser groups deeper lines into candidate children until it reaches
the parent level. The selected structural production checks sibling
indentation. When a text block is selected, it reads lines in source order. A compact marker item supplies a
virtual first key line at marker indent plus two. A selected text block
instead strips its base indent and keeps deeper indentation as data.

The [bracket parser](../implementations/elixir/lib/tacit/parser/bracketed.ex)
uses tokens with a type, spelling, line and optional column. Quote
scanning consumes escape pairs, so quoted punctuation does not alter
container boundaries. The recursive parser descends whenever it
encounters an opening bracket and returns the child tree at its closing
delimiter. Each level chooses comma or space mode from its own tokens.
The parser then reads entries and map members, with D3 separator
boundaries and D2 explicit/implicit map entries. The result is a tree of
maps, lists and scalar lexemes. The typer checks each shape and applies
R2 to its leaves under the effective item or property schema.

[Character predicates](../implementations/elixir/lib/tacit/chars.ex)
separate ASCII delimiters from the whitespace used for compatibility
in token and quoting checks. Keep those sets explicit when porting.
[JSON interop](../implementations/elixir/lib/tacit/value.ex) validates
JSON strings and preserves exact numeric lexemes.

[Errors](../implementations/elixir/lib/tacit/value.ex) retain the
diagnostic kind and one-based source line. When the source location is
known, Elixir also reports a one-based Unicode code-point column.
Physical indentation contributes to columns for structural tabs.
Root bracket scanning advances columns by code points through nested
tokens. A missing column indicates that the reader did not retain an
exact source position for that diagnostic. The example column assertions
in the shared corpus are currently exercised by Elixir.

From `implementations/elixir`, run `mix format --check-formatted`,
`mix compile --warnings-as-errors` and `mix test`.

## Form selection

The parser enumerates candidate forms. The typer selects a form using
the effective schema and then calls the parser for that form. Parsing
the selected form is deliberately lazy. A line with cells can be a
table row, part of a grouped record, or text depending on the schema.

The decision table is pending resolution of two differences between
[Section 4](../spec/tacit-0.10.md#section-4) and the reference behavior.
These probes document the differences for review.

| Input and effective schema | Current behavior | Spec question |
| --- | --- | --- |
| `[yes no on off]`, array of booleans | `inline/4` calls the bracket parser, then `type_tree/3` applies the normal scalar rules to each item. Ruby, TypeScript and Elixir return `[true,false,true,false]`. | Section 4 says aliases inside brackets remain strings. R2 says bare bracketed values follow their effective schema. Decide whether Boolean aliases participate in that type resolution. |
| `{"a":1}`, object | Elixir selects the bracket parser directly and reports a syntax error with the hint to use `a: 1` or `a=1`. | Section 4 still says to attempt JSON first. D2 lists this spelling as a syntax error. |
