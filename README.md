# Tacit

[![Documentation](https://img.shields.io/badge/docs-Tacit-205943)](https://wstein.github.io/tacit/)
[![Documentation build](https://github.com/wstein/tacit/actions/workflows/pages.yml/badge.svg?branch=main)](https://github.com/wstein/tacit/actions/workflows/pages.yml)
[![Reference tests](https://github.com/wstein/tacit/actions/workflows/conformance.yml/badge.svg?branch=main)](https://github.com/wstein/tacit/actions/workflows/conformance.yml)
[![Format draft 0.10](https://img.shields.io/badge/format-draft%200.10-205943)](spec/tacit-0.10.md)

Tacit is an experimental low-punctuation, schema-driven text representation
for JSON. A JSON Schema supplies the types and indentation supplies the structure.

This JSON document:

```json
{
  "name": {"last": "Schmidt", "first": "Anna"},
  "age": 34,
  "email": "anna@example.com",
  "tags": ["admin", "dev", "on call"],
  "address": {
    "zip": "10115",
    "city": "Berlin",
    "geo": {"lat": 52.53, "lon": 13.38}
  }
}
```

becomes this Tacit document, formatted automatically from its schema:

```tacit
$schema: person.schema.tacit
# Person
# Full name
name: Schmidt, Anna
# Age in years
age: 34
email: anna@example.com
# Roles
tags: admin, dev, on call
# Mailing address
address: 10115 Berlin
  # Coordinates
  geo: lat=52.53 lon=13.38
```

- **Positional fields:** `name: Schmidt, Anna` and `address: 10115 Berlin`
  fill the fields that the schema lists in `x-tacit-positional`, so they
  need neither keys nor braces. The name uses a comma, as people write it.
- **Named assignments:** `geo: lat=52.53 lon=13.38` keeps the names where
  they help, with no braces and no quotes.
- **Types from the schema:** `zip` stays the string `"10115"`, `age` is an
  integer, and `lat`/`lon` are numbers, all without quotes.
- **Comments:** the formatter writes the schema's titles as comments. They
  stay in the document and survive reformatting.
- **Header:** `$schema` names the schema, so the document is
  self-describing. The colons after the keys are optional.

<details>
<summary>The schema behind this layout (<code>person.schema.tacit</code>, written in Tacit)</summary>

```tacit
$schema https://json-schema.org/draft/2020-12/schema
# Formatting preferences used for the README example.
x-tacit-format
  profile compact
  defaults comments=true positional=true keyColon=prefer assignmentSeparator=equals
title Person
type object
additionalProperties false
required name age
properties
  name object
    title Full name
    additionalProperties false
    x-tacit-positional last first
    x-tacit-format
      positionalSeparator comma
    required last first
    properties
      last string
      first string
  age integer
    title Age in years
    minimum 0
  email string
    format email
  tags array
    title Roles
    items string
  address object
    title Mailing address
    additionalProperties false
    x-tacit-positional zip city
    required zip city
    properties
      zip string
        pattern ^[0-9]{5}$
      city string
      geo object
        title Coordinates
        additionalProperties false
        required lat lon
        properties
          lat number
          lon number
```

`x-tacit-format` asks the formatter for comments, positional output, key
colons and `=` assignments, and for a comma between the parts of the name.
`x-tacit-positional` declares the field order that the positional values
fill. See the [JSON](examples/readme/person.json),
[Tacit](examples/readme/person.tacit) and
[schema](examples/readme/person.schema.tacit) files.

</details>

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
and decode the example above back to JSON.

```sh
npm ci --prefix implementations/typescript
npm run build --prefix implementations/typescript
node implementations/typescript/dist/cli.js decode examples/readme/person.tacit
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
