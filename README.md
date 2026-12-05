# Tacit

[![Documentation](https://img.shields.io/badge/docs-Tacit-205943)](https://wstein.github.io/tacit/)
[![Documentation build](https://github.com/wstein/tacit/actions/workflows/pages.yml/badge.svg?branch=main)](https://github.com/wstein/tacit/actions/workflows/pages.yml)
[![Reference tests](https://github.com/wstein/tacit/actions/workflows/conformance.yml/badge.svg?branch=main)](https://github.com/wstein/tacit/actions/workflows/conformance.yml)
[![Format draft 0.10](https://img.shields.io/badge/format-draft%200.10-205943)](spec/tacit-0.10.md)

Tacit is an experimental low-punctuation, schema-driven text representation
for JSON. A JSON Schema supplies the types and indentation supplies the structure.

```tacit
$schema person.schema.tacit
name Anna Schmidt
age 34
tags admin, dev, on call
address
  zip 10115
  city Berlin
```

The `$schema` header points to the schema for this document. It tells Tacit
that `age` is an integer and `zip` is a string. Indentation puts `zip` and
`city` inside `address`.

## Motivation

Structured data is often written or reviewed by hand: configuration,
fixtures, test cases, and more and more often text that a language model
reads or writes. The usual formats each make one part of that harder.

- **JSON** is exact, but most of its characters are punctuation. Quotes,
  braces, brackets, and commas are easy to get wrong when editing, and they
  add tokens without adding information.
- **YAML** removes the punctuation by guessing types from the text. `no`
  can become `false`, `010` can become a number, and a postal code can lose
  its leading zero. The same line can mean different things in different
  places.

Many of these documents already have a JSON Schema, because the application
or API validates them. Tacit uses that schema to read the text. The schema
says that `zip` is a string and `age` is an integer, so neither needs quotes,
and `10115` is never misread as a number. Quotes appear only where a value
would otherwise be ambiguous.

The goals that follow from this:

- **Lossless:** every document converts to JSON and back without changing
  types, values, or key order. Shared conformance cases and byte-for-byte
  comparisons between the Ruby and TypeScript implementations check this.
- **Low punctuation:** indentation carries structure. Tables, inline lists,
  and positional fields keep repetitive data compact.
- **Readable and commentable:** whole-line comments stay in the document
  and survive formatting, and the formatter can write the schema's titles
  and descriptions as comments.
- **Suited to language models:** in the benchmark's Dispatch fixture, Tacit
  needs fewer tokens than compact JSON and clearly fewer than YAML, pretty
  JSON, or XML.
  Error messages name the line and, for common mistakes, the fix. The
  [LLM benchmark](experiments/llm/draft-08/README.md) measures how reliably
  models read and write Tacit compared with JSON, YAML, and XML.

Tacit documents still need an effective schema: a `$schema` header names it,
and the schema itself can also be written in Tacit.

## Try it

[Open the browser playground](https://wstein.github.io/tacit/playground/) to
format Tacit or convert it to and from JSON.

From the repository root, with Node.js 24 and npm, build the TypeScript CLI
and decode the example above to JSON.

```sh
npm ci --prefix implementations/typescript
npm run build --prefix implementations/typescript
node implementations/typescript/dist/cli.js decode examples/person.intro.tacit
```

## Learn more

- [Language guide](docs/language-guide.md) for lists, maps, tables, and JSON Schema shorthand
- [Draft 0.8 to 0.10 migration](docs/migration-0.8-to-0.10.md) for positional separators and other Draft 0.10 changes
- [Product catalog](examples/catalog/catalog.tacit) for a complete example with tables and comments
- [Draft 2020-12 meta-schema registry](examples/json-schema-2020-12/README.md) for schemas in Tacit
- [CLI and Prettier guide](docs/command-line.md) for formatting and editor setup
- [TypeScript](implementations/typescript/README.md) and [Ruby](implementations/ruby/README.md) implementations. The [Elixir port](implementations/elixir/README.md) runs the shared decoder and round-trip cases.
- [Draft 0.10 specification](spec/tacit-0.10.md), [archived Draft 0.8 specification](spec/tacit-0.8.md), [conformance cases](conformance/README.md), and [contributing to Tacit](CONTRIBUTING.md)

## Licensing

Tacit's original code, tooling, tests, conformance fixtures, and examples are
licensed under the [MIT License](LICENSE). The specification in `spec/` and
the project documentation, including the prose on the documentation site,
are licensed under [Creative Commons Attribution 4.0 International](LICENSE-CC-BY-4.0).
Credit **Werner Stein and Tacit contributors** when reusing the specification
or documentation, and indicate any changes.

Third-party material retains its accompanying license and attribution.
See the [JSON Schema registry attribution](examples/json-schema-2020-12/README.md)
for the bundled meta-schema copies. The JSON snapshots and Tacit transcriptions
under `examples/json-schema-2020-12/` follow the upstream BSD 3-Clause terms.
