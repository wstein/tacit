# Tacit explicit containers for Tree-sitter

This grammar covers the D7 container fragment of Draft 0.10. It exposes
list, map and argument nodes, recognizes their nesting and separator
modes, and checks that positional arguments precede named arguments.
The schema-aware codec checks the number and types of positional values.

Generate the parser with Tree-sitter CLI 0.26.3 and check it against the
shared D7 fixtures.

```sh
cd editors/tree-sitter
tree-sitter generate
node check.mjs
```

The position and spelling of a separator matter. The external scanner
keeps punctuation inside bare words and distinguishes comma mode at
each container level. The rest of the document grammar, including
indentation, comments and text blocks, is tracked in
[#76](https://github.com/wstein/tacit/issues/76).
