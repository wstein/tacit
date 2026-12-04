# Tacit

[![Documentation](https://img.shields.io/badge/docs-Tacit-205943)](https://wstein.github.io/tacit/)
[![Documentation build](https://github.com/wstein/tacit/actions/workflows/pages.yml/badge.svg?branch=main)](https://github.com/wstein/tacit/actions/workflows/pages.yml)

Tacit is an experimental low-punctuation, schema-driven text representation
for JSON. A JSON Schema supplies the types and indentation supplies the structure.

```tacit
$schema person.schema.tacit
name Anna Schmidt
age 34
tags admin dev "on call"
address
  zip 10115
  city Berlin
```

- [Format specification, draft 0.8](spec/tacit-0.8.txt)
- [Formatting specification](docs/formatting.md) and [Markdown fixtures](docs/fixtures.md)
- [Shared conformance cases](conformance/README.md)
- [TypeScript reference](implementations/typescript/README.md)
- [Original Ruby reference](implementations/ruby/README.md)
- [Product catalog](examples/catalog/catalog.tacit) and its [schema](examples/catalog/catalog.schema.tacit). After building the TypeScript reference, decode it from the repository root with `node implementations/typescript/dist/cli.js decode examples/catalog/catalog.tacit`.
- [JSON Schema Draft 2020-12 meta-schema](examples/json-schema-2020-12/schema.tacit), with a typed `$vocabulary` map and relative schema references. [Source and usage](examples/json-schema-2020-12/README.md)
- [More examples](examples/) and [LLM experiments](experiments/llm/)

A property whose schema allows an array but rules out object and string
values can use an inline list, as in `required id name`. Its item schema
must rule out containers. Both reference CLIs accept it when decoding and can
emit it with `--inline-lists`. Quote items with spaces or that would read as
another type, as in `tags admin dev "on call"` and `mixed text 42 "42"`.

A subschema can start with its type and add scalar keywords as assignments.

```text
required id name
properties
  id: integer minimum=1
  name: string maxLength=80
```

Both reference CLIs decode [the full example](examples/inline.schema.tacit) with the bundled lite meta-schema. The [schema formatting preset](examples/schema.format.json) reproduces this compact style.

For older JSON Schema drafts, the lite meta-schema also accepts schema-valued
`dependencies` entries such as `a: string`, property lists such as
`b ["a", "c"]`, and tuple-form `items` using one marked schema per line.
`const` and `default` accept any JSON value. Use inline JSON for structured
values such as `default {}`. The lite meta-schema describes how to read the
document, and a JSON Schema validator enforces the selected draft's rules.
Use `--inline-lists --inline-maps` to emit both forms. When the schema also
allows strings, explicit assignments distinguish a map from text:

```text
meta source=import version=3
```

The same assignments can go on an indented line beneath `meta`. With a
schema that allows objects and disallows strings, `meta source import version 3`
also works. JSON-quoted strings such as `note="gift wrap"` can appear in
assignments. Keys can also use JSON quotes, as in
`labels en=Hello de=Hallo "pt br"=Olá`. Within array records, `--inline-maps` packs consecutive scalar
fields and leaves nested fields on sibling lines. An inline map can also
continue in a child block:

```text
address city=Berlin zip=10115
  geo lat=52.53 lon=13.38
```

All keys must be distinct across the inline pairs and the block. Packed
summaries in grouped arrays can continue into a deeper block in the same
way. In the person example, each order's `items` sits under its packed
summary. Use `--markers` to mark object records explicitly. For one key
per line, leave both `--compact` and `--inline-maps` off.

Flat lists whose items disallow strings and containers can wrap across lines:

```text
values
  1 2 3 4
  8 4 2 2
  4 5
```

All ten numbers belong to the same array. Use `--list-width 9` to emit this
layout for these values. The width includes indentation.

## Positional objects

A schema can declare a short, fixed property order with
`x-tacit-positional`. In the person schema, `address` uses `["zip", "city"]`
and `geo` uses `["lat", "lon"]`:

```tacit
address 10115 Berlin
  geo 52.53 13.38
```

See the [positional address example](examples/address.positional.tacit).
Both CLIs read the form when the schema declares it. Use `--positional`
or Prettier's `tacitPositional` to emit it when the data has the same
key order. Use named fields when their meaning should be visible in the
document itself.

## Example formats

The same person data and JSON Schema are available side by side.

| Format | Data | Schema |
| --- | --- | --- |
| Tacit | [Tabular with a positional address](examples/person.b.tacit), [grouped](examples/person.a.tacit) | [person.schema.tacit](examples/person.schema.tacit) |
| JSON | [person.json](examples/person.json) | [person.schema.json](examples/person.schema.json) |
| YAML | [person.yaml](examples/person.yaml) | [person.schema.yaml](examples/person.schema.yaml) |

Start with named fields when showing Tacit to readers without the schema.
The [positional address example](examples/address.positional.tacit) assumes
the reader knows the address field order from the schema. Use the
[product catalog](examples/catalog/catalog.tacit) to see how schema titles
and descriptions can appear as comments.

Start with the tabular example to compare repeated records at a glance. The
grouped example repeats each field name, so individual records are readable
when copied on their own. Both are 29 lines. They use `--compact` to pack
short fields, indent record continuations, retain text blocks, and show empty
collections explicitly.

The YAML files are comparison references. The Tacit CLI accepts JSON data for encoding and JSON or Tacit schemas.

## Quick start

With Node.js 24 and npm, run the TypeScript reference from the repository root.

```sh
cd implementations/typescript
npm ci
npm test
node dist/cli.js decode ../../examples/person.b.tacit
```

With Ruby and Minitest, run the original reference from the repository root.

```sh
ruby implementations/ruby/test/test_tacit.rb
ruby implementations/ruby/test/conformance.rb
```

## Pretty-print a Tacit document

From the repository root, format a document using its `$schema` header:

```sh
implementations/ruby/bin/tacit format examples/person.b.tacit --compact --tables --positional
node implementations/typescript/dist/cli.js format examples/person.a.tacit --compact
```

With a headerless document or stdin, pass the schema first. Use `-` for stdin.

```sh
implementations/ruby/bin/tacit format examples/person.schema.json - < examples/person.a.tacit
```

The formatter writes to stdout. It normalizes indentation, quoting and spacing,
and retains the schema reference and decoded values. Structural comments are
discarded. Hash-prefixed text inside string values is preserved. Use `--comments`
to generate annotations from the schema. Without layout flags, the formatter
uses the encoder's default block layout.

## Formatting hints

Select layouts per value with a [formatting sidecar](docs/format-config.md).
The [person sidecar](examples/person.format.json) uses a nested table for orders,
a table for points, and rows for the matrix. Use `--format-config FILE`
to load it. The person schema also carries the same defaults in
`x-tacit-format`, enabled with `--schema-format`.

## Prettier integration

The TypeScript reference includes a Prettier 3 plugin for `.tacit` files.
It preserves comments, uses the document's schema, and uses `printWidth`
to choose layouts for eligible lists, maps, and tables. See the [formatting specification](docs/formatting.md)
for layout rules and the native printer design, and the
[Markdown fixtures](docs/fixtures.md) for before-and-after cases tested by
`npm test`. [Build and configure the plugin](implementations/typescript/README.md#prettier-plugin).

## Documentation site

The Hugo site includes the language specification, formatting guide, and
[Markdown fixtures](docs/fixtures.md). It builds those pages from the
repository sources. Use Node.js 24 and Hugo 0.154.5:

```sh
node scripts/build-site.mjs
```

The generated site is in `site/public/`. To use a Hugo binary outside
your PATH, set `HUGO` to its path. GitHub Actions verifies the fixtures
and builds the site on pull requests. After the repository's Pages
source is set to **GitHub Actions**, pushes to `main` deploy the site.

## Repository decisions

Scores reflect suitability for the current format-development stage.

| Option | Score | Rationale |
| --- | --- | --- |
| Keep the specification, corpus and reference implementations in this repo | 5/5 | A single change can update a format rule, its fixtures and both implementations. |
| Publish each language package from its subdirectory | 5/5 | Consumers get native packages with independent release schedules. |
| Split out mature ports and pin the central corpus version in each port | 4/5 once maintainer teams diverge | Independent ownership and permissions then justify cross-repo coordination. |
| Create a separate repository for every port now | 2/5 | The draft and test corpus are still evolving, so everyday changes would require coordinated PRs. |

### Conformance and the 1.0 reference

The specification defines the format, and the shared corpus is its executable
reference. Run the same schema, Tacit text, and expected JSON cases against
every implementation. When a rule changes, update the specification and add or
update a focused case in the same change. The Reference tests workflow runs the
full TypeScript and Ruby suites, including the shared corpus, on pull requests
and pushes to main.

For 1.0, add a ReScript reference implementation that runs on Node.js and passes
the shared corpus. Use variants and exhaustive pattern matching to make the
format rules explicit. Represent JSON null separately from an absent value,
preserve object key order, and keep numeric kind and precision across the Node
boundary. TypeScript remains a supported implementation, including its Prettier
integration. The corpus stays shared across languages.
