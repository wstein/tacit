# TypeScript reference

Standalone Tacit 0.8 codec and CLI for Node.js 24+.

```sh
npm ci
npm test
node dist/cli.js encode ../../examples/person.schema.tacit ../../examples/person.json --header person.schema.tacit --compact --tables --positional
node dist/cli.js decode ../../examples/person.b.tacit
node dist/cli.js format ../../examples/person.b.tacit --compact --tables --positional
```

The CLI accepts JSON and Tacit schemas. It supports `--compact`, `--tables`, `--markers`, `--inline-lists`, `--inline-maps`, `--list-width N`, `--comments`,
`--header REF`, `--registry DIR` and `--draft DRAFT`. A document can refer to a
local schema relative to its own path, or to a URL resolved from the local
registry. A registry directory accepts `.json` and `.tacit` schemas. Registry resolution makes no HTTP requests. Pass `compact: true` to
`encode` or `format` to select the compact profile. Use `inlineLists: true`
or `inlineMaps: true` to enable individual forms.

The `format` command accepts a Tacit document with a schema header or an
explicit schema followed by a document path or `-` for stdin. It writes the
normalized text to stdout. Structural comments are discarded during decoding.
The library exposes the same operation as `format(text, schema, options)`.

## Library

```ts
import { parseJson, encode, decode, stringifyJson } from "./dist/index.js";

const schema = parseJson('{"type":"object","properties":{"value":{"type":"number"}}}');
const input = parseJson('{"value":1.0}');
const text = encode(input, schema);
console.log(stringifyJson(decode(text, schema))); // {"value":1.0}
```

The `Json` API uses ordered `Map<string, Json>` objects and `JsonNumber` values
that retain their JSON spelling. Use `parseJson` and `stringifyJson` at JSON
boundaries to preserve numeric precision, the integer/float distinction, and the
order of numeric-looking keys. Duplicate JSON object keys raise a syntax error.
Tacit uses the schema to interpret the text.

The encoder uses tables for rows with the same keys in the same order. Rows with
different key order fall back to grouped objects to preserve each row's order.

The [formatting specification](../../docs/formatting.md) describes the
layout rules. The [Markdown fixtures](../../docs/fixtures.md) verify
formatter behavior through Prettier.

## Prettier plugin

The TypeScript package exposes its Prettier 3 plugin at
`@tacit-format/reference-typescript/prettier`. From this checkout, build and run
the local plugin:

```sh
cd implementations/typescript
npm ci
npm run build
npx prettier --plugin ./dist/prettier.js --tacit-compact --check ../../examples/person.a.tacit
```

For editor or project integration, add this configuration at the Tacit
repository root and run Prettier from there:

```json
{
  "plugins": ["./implementations/typescript/dist/prettier.js"],
  "tacitCompact": true,
  "tacitTables": true,
  "tacitListWidth": 80
}
```

Prettier selects the parser for `.tacit` files, including stdin with
`--stdin-filepath`. It resolves relative `$schema` headers from the document's
directory. Set `tacitSchema` for headerless data or to override the header.
Headerless `*.schema.tacit` files use the bundled lite meta-schema. The
`tacitRegistry` and `tacitDraft` options mirror the Tacit CLI. Explicit path
options are resolved from the working directory. Header URLs use the local
registry or the bundled meta-schema. The plugin performs no HTTP requests.

The plugin preserves structural comments by attaching them to the next value.
If relocating comments would change the decoded value or comment order, it
keeps the original layout. Prettier's `printWidth` is the target for inline
maps and tables. With inline lists or compact mode enabled it also controls
eligible scalar lists, unless `tacitListWidth` is set. Indentation stays
at two spaces regardless of `tabWidth`.

## Extended suite

The external [JSON Schema Test Suite](https://github.com/json-schema-org/JSON-Schema-Test-Suite/tree/e2a68a15cd490750fd6b95e604e4054d7d978d1f/validation/tests)
supplies additional roundtrip inputs. Build first with `npm run build`.

```sh
npm run test:suite -- /path/to/JSON-Schema-Test-Suite/validation/tests
npm run test:suite -- /path/to/JSON-Schema-Test-Suite/validation/tests --drafts
```

See [formatting hints](../../docs/format-config.md) for the JSON sidecar and
the optional root schema annotation.
