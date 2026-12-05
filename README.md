# Tacit

[![Documentation](https://img.shields.io/badge/docs-Tacit-205943)](https://wstein.github.io/tacit/)
[![Documentation build](https://github.com/wstein/tacit/actions/workflows/pages.yml/badge.svg?branch=main)](https://github.com/wstein/tacit/actions/workflows/pages.yml)
[![Reference tests](https://github.com/wstein/tacit/actions/workflows/conformance.yml/badge.svg?branch=main)](https://github.com/wstein/tacit/actions/workflows/conformance.yml)
[![Format draft 0.8](https://img.shields.io/badge/format-draft%200.8-205943)](spec/tacit-0.8.txt)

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
- [Product catalog](examples/catalog/catalog.tacit) for a complete example with tables and comments
- [Draft 2020-12 meta-schema registry](examples/json-schema-2020-12/README.md) for schemas in Tacit
- [CLI and Prettier guide](docs/command-line.md) for formatting and editor setup
- [TypeScript](implementations/typescript/README.md) and [Ruby](implementations/ruby/README.md) implementations
- [Format specification](spec/tacit-0.8.txt), [conformance cases](conformance/README.md), and [contributing to Tacit](CONTRIBUTING.md)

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
