# Tacit for Tree-sitter

This syntax grammar recognizes Tacit document lines and indented blocks,
plus the three explicit container forms. The external scanner keeps the
comma mode and indentation of each open container separate. The grammar
ships highlight and fold queries. The schema-aware reference decoders
resolve ambiguous unquoted lines, text blocks, and positional field types.

Generate the parser with Tree-sitter CLI 0.26.3 and check it against the
shared syntax fixtures.

```sh
cd editors/tree-sitter
tree-sitter generate
node check.mjs
tree-sitter parse --grammar-path . ../../examples/readme/person.multiline.tacit
```

The parser's source scope is `source.tacit`. Point an editor's local
Tree-sitter configuration at this directory and assign the `.tacit`
extension to Tacit. The TextMate extension remains available for VS Code.
