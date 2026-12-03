# Markdown formatting fixtures

The [formatting specification](formatting.md) links to the executable
examples. Following the
[Flix fixture guide](https://github.com/wstein/prettier-plugin-flix/blob/main/docs/fixtures.md),
Tacit keeps one case per Markdown file under
`implementations/typescript/test/fixtures/<area>/`.

Each file starts with a JSON object between `---` delimiters. Use
`title`, optional `status` (defaults to `pass`), optional Prettier
`options`, and `schema` as a path relative to the repository root.
A `filepath` can set the virtual input location, also relative to
the repository root. If `filepath` is omitted, the runner supplies
`tacitSchema` from `schema`. Use a virtual path and an actual header
to exercise relative header resolution.

~~~~markdown
---
{
  "title": "Explicit empty array",
  "schema": "examples/person.schema.json",
  "options": {"tacitCompact": true}
}
---

## Input

```tacit
orders
  id 2
  items
```

## Output

```tacit
orders
  id 2
  items []
```
~~~~

- **pass** has one `## Output` Tacit fence. Compare the bytes exactly,
  including the final LF. The runner also compares decoded data and
  structural comment text and checks idempotence.
- **error** replaces `## Output` with a `## Diagnostic` text fence.
  The formatter must reject the input with a diagnostic containing that
  text.
- **todo** has one `## Output` Tacit fence and a `reason` in the
  metadata. The output is the desired layout. The runner verifies that
  it preserves data and comments and that the current formatter still
  differs. Promote the case when it starts passing.

Run the fixture suite from the repository root:

```sh
cd implementations/typescript
npm ci
npm run build
node --test test/formatting-fixtures.test.mjs
```

`npm test` also runs the Markdown fixtures. Edit expected output in
Markdown and review the diff along with the corresponding formatter change.
