# Generating Tacit definitions

Node 22.18 or later runs the TypeScript generator directly. Run it from the
repository root.

```sh
node scripts/generate-tacit.ts --write
node scripts/generate-tacit.ts --check
```

Edit these inputs and regenerate the outputs.

| Input | Generated output |
| --- | --- |
| [Formatter options](../spec/format-options.json) | Port-specific option readers and declarations, the [JSON Schema](../spec/format-config.schema.json), and tables in the [formatter guide](format-config.md). |
| [Schema annotations](../spec/tacit-annotations.json) | The [annotations JSON Schema](../spec/tacit-annotations.schema.json) and strict-mode keyword lists for the ports. Along with the [meta-light template](../spec/meta-light-template.json), it supplies the three bundled lite meta-schemas. |
| [Syntax data](../spec/syntax-data.json) | Whitespace and control classes, bracket punctuation, and schema type and shorthand names used by the ports. It also supplies the White_Space rule in the PEG grammar and its list of code points in the specification. |
| [Unicode Character Database](../data/unicode/README.md) | Versioned display-width, emoji, and category ranges for all ports. |
| [Formatter decision tables](../conformance/formatter-decisions.json) | Shared separator, quoting, and formatter precedence cases. The expected values and spellings come from the tables. The reference codecs independently verify them. |

The JSON inputs are language-neutral. A port can read them directly or
generate idiomatic source at build time. To add a renderer, export a
default function that accepts the shared model and returns artifacts.
An artifact gives a repository-relative `path` and the generated
`text`. An optional `region` names a section bounded by
`BEGIN GENERATED <region>` and `END GENERATED <region>` markers.

```ts
export default ({ syntax }) => [{
  path: "implementations/example/generated/schema-types.json",
  text: JSON.stringify(syntax.schemaTypes),
}];
```

```sh
node scripts/generate-tacit.ts --write --target ./my-renderer.ts
```

Use `--check` with the same renderer in the new port's CI. The built-in
check mode covers the repository's built-in renderers and shared test
fixtures.

To compare display width across all three ports, build TypeScript with
`npm run build --prefix implementations/typescript` and run
`node conformance/check-display-width.mjs` with Ruby and Elixir on the
path. The check compares all Unicode scalar values and the shared
sequence examples.
