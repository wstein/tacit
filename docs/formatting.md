# Tacit formatting specification

The [Draft 0.10 language specification](../spec/tacit-0.10.md) defines which documents
are valid and how they decode. This document defines formatting behavior and
records the design for a native Prettier printer. Linked
[Markdown fixtures](fixtures.md) are the executable examples. A passing fixture
describes supported behavior. A fixture marked `todo` describes a proposed
output and records the current gap.

## Required invariants

Input interpretation follows the decoding schema and the root rules in the
language specification. Formatter profiles and path hints select output
layouts only; they do not enable strict JSON decoding, coerce values, or
validate JSON Schema assertions.

1. **Preserve data.** Decode the input and result against the same effective
   schema. Values, types, key order and number kind must match. In the TypeScript
   reference, numeric spelling is preserved too.
2. **Preserve comments in Prettier.** Keep comment text and source order.
   A hash-prefixed line that is part of a text block is string data. Keep it
   in that value. The separate `tacit format` CLI normalizes through the
   data model and drops structural comments by design.
3. **Be idempotent.** A second format with the same schema and options
   produces the same text.
4. **Preserve the schema reference.** Resolve relative references from the
   document directory, including for `--stdin-filepath`. An explicit
   `tacitSchema` selects the decoding schema. A document's existing
   `$schema` header remains in its output.
5. **Surface invalid input.** Report decoder diagnostics with the original
   line number and leave the file untouched. A formatting pass must not
   silently repair duplicate keys or reinterpret a scalar's child block.

## Supported layout

| Area | Rule | Fixture |
| --- | --- | --- |
| Indentation | Emit two spaces per level. Normalize the optional colon after a key. | [Relative header](../implementations/typescript/test/fixtures/documents/relative-header.md) |
| Positional maps | With `tacitPositional`, render a schema-declared positional prefix when it matches the leading key order. Preserve any indented members. | [Positional address](../implementations/typescript/test/fixtures/maps/positional-address.md) |
| Inline maps | In compact mode, use explicit assignments and move eligible leading pairs onto the parent line. Indented members continue the same object. | [Address continuation](../implementations/typescript/test/fixtures/maps/address-continuation.md) |
| Untyped strings | Protect string values that look like assignments. Quoting also distinguishes numeric-looking strings from numbers. | [Ambiguous strings](../implementations/typescript/test/fixtures/maps/ambiguous-strings.md) |
| Grouped records | With compact output, put a packed summary above its indented members. Leave a blank line between records. | [Order summaries](../implementations/typescript/test/fixtures/arrays/order-summaries.md) |
| Tables and markers | Eligible flat tables win when enabled. Explicit markers take precedence over automatic tables with nested fields. Otherwise select explicit markers when requested or required by the schema. Within each table, preserve key order and align using display width. | [Grouped and tabular lists](../implementations/typescript/test/fixtures/arrays/groups-tables-markers.md) |
| Wrapped lists | Wrap eligible bare scalar items at `tacitListWidth`, including indentation. With inline lists or compact mode enabled, use `printWidth` when `tacitListWidth` is absent. Preserve the flat array. | [Numeric wrapping](../implementations/typescript/test/fixtures/arrays/width.md), [standard print width](../implementations/typescript/test/fixtures/options/print-width.md) |
| Width fallback | Expand an inline map or use grouped records when an eligible table exceeds `printWidth`. | [Wide map](../implementations/typescript/test/fixtures/options/wide-map.md), [wide table](../implementations/typescript/test/fixtures/options/wide-table.md) |
| Empty values | In compact mode, use `[]` and `{}` explicitly. Preserve the distinction between an empty collection, an absent member, and null. | [Empty collections](../implementations/typescript/test/fixtures/maps/empty-collections.md) |
| Comments | Keep structural comments in order. A comment before a value prevents packing past that boundary. The formatter retains the original layout if reattachment would change data or reorder comments. | [Comments and text](../implementations/typescript/test/fixtures/comments/text-block.md), [packed fields](../implementations/typescript/test/fixtures/comments/packed-field-boundary.md), [wrapped lists](../implementations/typescript/test/fixtures/comments/wrapped-list-boundary.md) |
| Invalid continuation | Reject duplicate keys across an inline map and its indented continuation. | [Duplicate key](../implementations/typescript/test/fixtures/errors/duplicate-continuation.md) |

Use `tacitCompact` to select the compact profile. Add `tacitTables` to render
eligible arrays as tables, as in [person.b.tacit](../examples/person.b.tacit).
Without these options, leave longer collections indented. Eligible table
rows must have the same keys in the same order. Tables and aligned rows keep
two or more spaces between cells. A string cell such as `"Y 2"` may keep a
single space inside its value.

Both inline maps and packed group summaries support continuation. Indented
members following an inline map belong to the value of its key. Members
following a group's packed summary belong to that array record. A blank
separator or a repeated summary key at the array's indentation starts the
next record. An indented field never starts a new record by itself.

## Formatting hints

Apply [formatting hints](format-config.md) from a selected JSON sidecar or,
when enabled, from the root schema annotation. Hints choose presentation
at exact JSON Pointer paths without changing the decoding schema.

## Formatter design

### Current implementation

The plugin parser resolves the schema, decodes the values, and retains source
line spans for the header, value anchors, and structural comments. The printer
uses those anchors to establish comment boundaries before choosing a layout.
It passes width and placement constraints to the shared TypeScript encoder
and returns a Prettier Doc for the resulting lines. It verifies reattachment
against the original ordered values and comment text.

This is an intermediate printer. It uses standard `printWidth` for eligible
lists, maps, and tables. The shared encoder still chooses layout and alignment
before the Doc is built. Prettier does not yet choose among nested alternative
Docs, and fixed two-space indentation still takes precedence over `tabWidth`.

### Proposed native printer

Keep the existing schema resolver and value decoder as the semantic
reference. Add a parser result that records the document's syntax,
source positions, and resolved value structure. The printer should build
Prettier Docs from that representation instead of accepting a
pre-rendered document.

| Stage | Responsibility | Acceptance criterion |
| --- | --- | --- |
| Parse | Retain source spans for the header, keys, values, packed pairs, markers, rows, text blocks, and comments. Resolve each relevant node's schema. | A comment inside a text block is represented as string content. Diagnostics refer to input positions. |
| Choose layouts | Use the schema to enumerate semantically equivalent layouts. Keep inline maps, block maps, group records and tables as distinct choices. | A map continuation or record continuation always decodes to the same ordered map. |
| Build Docs | Use Prettier groups and indents for structured breaks. Use measured display widths for aligned tables. Treat text-block contents and quoted tokens as literal segments. | Lines break at item or pair boundaries. The document never wraps inside a literal. |
| Attach comments | Anchor a structural comment to its source node, gap or document boundary before choosing layout. Keep a region expanded if compacting it would lose the comment's placement. | Comments between members, before a table row and at EOF retain their content, order and meaning. |
| Verify | Compare semantic and comment signatures, then rerun the formatter on its result. | Each passing fixture checks exact output, preservation and idempotence. |

### Width policy

`printWidth` is a target. `tacitListWidth` overrides it for wrapped scalar
lists. The printer fits individual scalar pairs and list items, expands a
map that cannot fit inline, and falls back to grouped records if a table
exceeds the target. An indivisible token or literal text line can exceed
the target. A narrow table can stay a table when its measured width fits.

The next migration is to express safe inline and expanded forms as Doc
alternatives, so the Prettier renderer can make choices using the actual
surrounding layout. Keep two-space indentation during that migration.

### Architecture choices

| Approach | Rating | Rationale |
| --- | --- | --- |
| Schema-aware syntax tree plus Prettier Docs | **5/5** | Native width decisions, source spans for diagnostics, and comments attached before layout. Reuses Tacit's existing schema semantics. |
| Add a document builder over the decoded value and path annotations | **3/5** | Good for adaptive layout, but cannot distinguish all syntactic comment positions after decoding. Useful as an incremental step. |
| Keep the decode/encode wrapper as the long-term plugin | **2/5** | Useful as a reference and migration baseline. Width and comment placement remain constrained by a string-level interface. |
| Fork the language parser for Prettier | **1/5** | Increases the chance that the formatter and codecs disagree about valid Tacit or schema-dependent types. |

Source line spans and pre-layout comment boundaries are in place. Next,
migrate scalar lists and maps to Doc alternatives, followed by records and tables. Keep the current CLI
formatter as the comparison baseline during migration. Promote a `todo`
fixture once its expected output, data and comment checks, and idempotence
all pass.


### Annotated examples

The [annotated person example](../examples/person.annotated.tacit) shows
schema titles and descriptions as comments. Generate that style with
`--comments` when readers benefit from field descriptions alongside the data.
The first line names the schema for standalone decoding.

```sh
node implementations/typescript/dist/cli.js decode examples/person.annotated.tacit
```
