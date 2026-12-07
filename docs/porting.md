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
The parser then reads entries using the separator boundaries in D3.
The result is a tree of maps, lists, ordered arguments and scalar lexemes. The typer checks each shape and applies
R2 to its leaves under the effective item or property schema.
D7 selects the container form from the opening delimiter. Parenthesized
arguments stay ordered until the typer binds positional values through
the effective schema. Writers use colon pairs for explicit maps and
preserve the existing bare positional layout where applicable.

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

From `implementations/elixir`, run `mix deps.get`,
`mix format --check-formatted`, `mix compile --warnings-as-errors`,
`mix test`, and `mix dialyzer`.

See [Tacit schema annotations](../spec/tacit-0.10.md#section-8-tacit-schema-annotations)
for keyword types, inheritance, and error behavior.

## Form selection

The parser enumerates candidate forms. The typer selects a form using
the effective schema and then calls the parser for that form. Parsing
the selected form is deliberately lazy. A line with cells can be a
table row, part of a grouped record, or text depending on the schema.

### Bracketed values and scalar aliases

With a bracket opener and an effective schema that permits a container,
`inline/4` calls `Tacit.Parser.Bracketed.parse!/3` directly. Then
`type_tree/3` checks container shapes and calls `scalar/3` under each
effective property or item schema. A bare Boolean alias follows the
same rule as an ordinary scalar: the value becomes Boolean if its
schema allows Boolean and excludes strings. A quoted alias is a string.
See [Section 4 and R2](../spec/tacit-0.10.md#section-4).

### Root and child blocks

Read each table top to bottom. “Allows” includes unions. “Only” means the
effective type set is a singleton. Trivia is ignored when determining
whether a structural line or child exists.

| Priority | Candidate and effective schema | Selected form and parser | Specification |
| --- | --- | --- | --- |
| Root 1 | Column-zero schema header without a declared data property, then no content | `drop_header/2` consumes the header. `empty/2` chooses object, array, string, or a type error in that order. | [§7](../spec/tacit-0.10.md#section-7), [§4](../spec/tacit-0.10.md#section-4) |
| Root 2 | One line without children, array of arrays, more than one two-space cell | `unmarked_array/3` reads a row using `cells/2`. This includes a bracketed first cell. | [§7](../spec/tacit-0.10.md#section-7), [§5.3](../spec/tacit-0.10.md#section-5-3) |
| Root 3 | One line without children, bracket opener, no allowed container, or a root scalar candidate | `inline/4` chooses the bracket parser or scalar typing. Root scalar candidates include complete quotes, JSON numbers, `true`, `false`, `null`, and Boolean aliases when Boolean is allowed and string is disallowed. | [§7](../spec/tacit-0.10.md#section-7), [§4](../spec/tacit-0.10.md#section-4) |
| Root 4 | Remaining content | `block/2` selects a block. A multiline strict JSON container at the root is rejected with a conversion hint when a container is allowed. | [§7](../spec/tacit-0.10.md#section-7), [D2](../spec/tacit-0.10.md#d2-key-and-value-separators) |
| Block 1 | Array allowed, and either a marker starts the first line or object is disallowed | `array/4` for markers, otherwise `unmarked_array/3`. | [§4](../spec/tacit-0.10.md#section-4), [§5.4](../spec/tacit-0.10.md#section-5-4) |
| Block 2 | Object allowed | `object/5` takes complete `assignments/1` before `key_line/2`. Spaced assignments are errors. A grouped record can use the packed bare-pair form and continue a packed line with indented members. | [§4](../spec/tacit-0.10.md#section-4), [§5.6](../spec/tacit-0.10.md#section-5-6) |
| Block 3 | String allowed after the container branches | `text_block/2` reads physical lines via `Parser.lines/1`, removing their base indentation. This also covers string unions such as string/null. | [§4](../spec/tacit-0.10.md#section-4) |
| Block 4 | Other effective type sets | Type error at the first content line. | [§4](../spec/tacit-0.10.md#section-4) |

For an unmarked array, try these item forms in order:

1. **Table.** Object-only items and a first line matching
   `Lexer.table_header?/1`. Parse the header with two-space `cells/2`.
   Use two-space cells for flat rows, or one-space tokens and child
   objects for a table with nested fields. [§5.2](../spec/tacit-0.10.md#section-5-2)
2. **Grouped objects.** Otherwise, for object-only items, use
   `Parser.records/2`. A blank separator or repeated key starts a record.
   [§5.2](../spec/tacit-0.10.md#section-5-2)
3. **Rows.** Array-only items use `cells/2` with a two-space separator.
   [§5.3](../spec/tacit-0.10.md#section-5-3)
4. **Wrapped list.** If the item excludes both containers and strings,
   use one-space `cells/2` and type every word as an item. A line with
   a bracket opener is passed to `inline/4` as a single token.
   [§5.7](../spec/tacit-0.10.md#section-5-7)
5. **List.** The fallback reads each line as one item via `array/4`
   without markers. [§5.1](../spec/tacit-0.10.md#section-5-1)

### Keyed members

| Priority | Candidate and effective schema | Selected form and parser | Specification |
| --- | --- | --- | --- |
| 1 | No inline token | `empty/2` if no child content exists, otherwise `block/2`. | [§4](../spec/tacit-0.10.md#section-4) |
| 2 | Bracket opener or literal recognized by `literal?/2` | `inline/4`. Complete quotes and allowed scalar literals take precedence over shorthand. The bracket parser runs only if a container is allowed. | [§4](../spec/tacit-0.10.md#section-4) |
| 3 | Schema-syntax `type` with recognized names, or `enum` | `cells/2` with one-space separation. Recognized type names become a string or list. Enum cells use untyped scalar decoding. | [§8](../spec/tacit-0.10.md#section-8) |
| 4 | Array allowed, object and string disallowed, and the item disallows containers | `inline_list/2` picks the separator and parses scalar tokens. Type each token under the item schema. | [§5.5](../spec/tacit-0.10.md#section-5-5) |
| 5 | Object allowed and complete assignments | `assignments/1` then `decode_pairs/3`. An object/string union requires at least two assignments. Spaced assignments are errors in the object-without-string branch. | [§5.6](../spec/tacit-0.10.md#section-5-6) |
| 6 | Object allowed and string disallowed, with no assignment form | For schema-syntax `subschema`, try `schema_head/3` for enum, type, or reference shorthand. Then use `positional_or_inline/3`. | [§8](../spec/tacit-0.10.md#section-8), [§5.8](../spec/tacit-0.10.md#section-5-8) |
| 7 | All remaining inline tokens | Scalar or bracket decoding via `inline/4`. | [§4](../spec/tacit-0.10.md#section-4) |

In step 6, a validated positional declaration applies when the first token
does not name a declared property. The positional reader uses one-space
`cells/2` or comma-mode `inline_list/2`, then `assignments/1` for any
named tail. Otherwise, a token with a space is read with `bare_pairs/3`,
which uses one-space cells and expects key/value pairs. A lone token
uses `inline/4`. After selection, only an unbracketed object result can
take a child block. Child fields continue that object through
`object/5`, which rejects duplicates. See [§5.6](../spec/tacit-0.10.md#section-5-6)
and [§5.8](../spec/tacit-0.10.md#section-5-8).

### Marked items

1. A bare `-` uses the child block or the schema's empty form.
2. For schema-syntax `subschema`, an unbracketed, non-literal payload
   first tries `schema_head/3`. A shorthand object can take child fields.
   Otherwise the payload must start with a known keyword or assignments
   and is parsed as an object.
3. For an item that allows object and excludes strings, an unbracketed,
   non-literal payload starts a compact record. `Parser.marked_record/3`
   supplies the first member at marker indentation +2, and `object/5`
   reads its continuation at that level.
4. Other payloads use `inline/4`. Child content is a syntax error.

See [§5.4](../spec/tacit-0.10.md#section-5-4) and
[§8](../spec/tacit-0.10.md#section-8). The array checks uniform use of
markers at the selected indentation.

## Writer tiers

[Tacit.Writer](../implementations/elixir/lib/tacit/writer.ex) implements
Base and Core from [#71](https://github.com/wstein/tacit/issues/71).
Its tables use exactly two spaces between cells.
[Tacit.Formatter](../implementations/elixir/lib/tacit/formatter.ex)
adds width and alignment, packing, positional output, path rules, and
comments through the Core writer's layout hook. Both modules use
[Tacit.Render](../implementations/elixir/lib/tacit/render.ex) for quoting
and line construction.

A Core-only port runs the shared value, diagnostic, and round-trip
assertions. For byte assertions without writer options and with Core
options, compare against `baseText` when present, otherwise `text`.
`baseTextReason` explains any difference. Cases marked
`writerTier: "formatter"` still exercise decoding and round trips in
Core, with exact layout bytes asserted by full ports against `text`.

The shared [format option data](../spec/format-options.json) declares a
writer tier for each configuration setting. The MoonBit runner reads it
when deciding which expected layouts to compare byte for byte.

For generated embedded resources, verify the generated source byte for
byte with `node scripts/generate-tacit.ts --check`. The MoonBit corpus
runner also compares the decoded lite meta-schema with the reference
schema after compact JSON serialization.

### Core vs Formatter output differences

| Option | Core | Full Elixir encoder |
| --- | --- | --- |
| `tables` | Exactly two spaces between cells | Columns aligned by Unicode display width |
| `flat_brackets` | Eligible flat containers have no width limit | Falls back when output exceeds the configured width, which defaults to 100 code points |
| `inline_maps` | Falls back to a block if a key requires quoting | Can write packed assignments with quoted keys |

Detect duplicate keys with a set. Ordered objects keep their entry list separately.

### Pattern properties

Apply the [portable regex contract](../spec/tacit-0.10.md#pattern-properties)
when selecting a property schema. Preserve declared-property precedence
and pattern order. With a host regex engine, translate syntax tokens in
context so escaped punctuation and character classes retain their meaning.
Use absolute anchors, ASCII digit and word classes, and the spec's whitespace
and line-terminator sets. Match Unicode scalars, including supplementary
characters. Report invalid or unsupported patterns as schema diagnostics at
their JSON Pointers. Strict mode also rejects extensions the host supports.
