# Tacit for VS Code

Open any `.tacit` file to highlight keys, the `$schema` header, full-line
comments, quotes, and list markers. The extension supports toggling line
comments and defaults Tacit files to two spaces per indentation level.
VS Code can still detect the indentation used in an existing file.

Highlighting is lexical, so text-block lines, unmarked list items,
and table rows can resemble keys, and a `#` line inside a text block receives
comment coloring. At the start of an unmarked line, a bare token such as
`2fa`, `2024-01`, or `@type` stays uncolored. Without the schema, the grammar
cannot tell these keys apart from list items or table cells. Quoted keys
such as `"2fa" enabled` and `"@type" value` are highlighted.

To try the extension from a clone, run this from the repository root.

```sh
code --extensionDevelopmentPath="$PWD/editors/vscode"
```

Open an example in the Extension Development Host and select **Tacit**
if the file's language mode has already been overridden. Use
`npm ci && npm test` from this directory to test the grammar with VS Code’s
TextMate engine and with the documentation site’s tokenizer.
