# JSON Schema Draft 2020-12 meta-schema

[schema.tacit](schema.tacit) is the top-level [Draft 2020-12
meta-schema](https://json-schema.org/draft/2020-12/schema) written in Tacit.
The schemas are published by [json-schema.org](https://json-schema.org/draft/2020-12).
The JSON snapshots are copied from [Ajv's bundled Draft 2020-12 schemas](https://github.com/ajv-validator/ajv/tree/ecb78b25e50c76bea299c9dfb3e47ae32720f35c/lib/refs/json-schema-2020-12).
The JSON snapshots and their Tacit transcriptions retain the upstream
[JSON Schema Specification Authors’ copyright and license terms](LICENSE.json-schema).
This repository redistributes those schemas under the BSD 3-Clause option.
The [Ajv MIT license and copyright notice](LICENSE.ajv) is also included for
the copies sourced from Ajv.

The seven relative references in the root resolve by `$id` to these files.
Property and definition names use the `keyColon: maps` style. Keyed
reference subschemas use Tacit’s reference shorthand.

| Vocabulary | Tacit | JSON |
| --- | --- | --- |
| Core | [core](meta/core.tacit) | [core](meta/core.json) |
| Applicator | [applicator](meta/applicator.tacit) | [applicator](meta/applicator.json) |
| Unevaluated | [unevaluated](meta/unevaluated.tacit) | [unevaluated](meta/unevaluated.json) |
| Validation | [validation](meta/validation.tacit) | [validation](meta/validation.json) |
| Meta-data | [meta-data](meta/meta-data.tacit) | [meta-data](meta/meta-data.json) |
| Format annotation | [format-annotation](meta/format-annotation.tacit) | [format-annotation](meta/format-annotation.json) |
| Content | [content](meta/content.tacit) | [content](meta/content.json) |

The bundled lite meta-schema declares `$vocabulary` as a map from URI keys
to boolean values. A value of `true` declares a required vocabulary, and
`false` declares an optional one. Tacit preserves these declarations.
Tacit uses the registry to resolve references for decoding. A JSON Schema
validator applies the vocabularies and enforces their validation rules.

For a new keyword, declare its value shape in the meta-schema when its
type matters to decoding. A custom meta-schema can describe extension
keywords at the root. When it reuses the lite meta-schema, nested subschemas
still use the lite definitions. To type an extension at every depth today,
use a meta-schema that declares it in its recursive subschema definition. For occasional structured
values under untyped keywords, bracketed Tacit makes the intended value explicit, as in `default {}`.

After building the TypeScript reference, decode the example from the
repository root.

```sh
node implementations/typescript/dist/cli.js decode examples/json-schema-2020-12/schema.tacit
```


To use the set as a registry, pass `--registry examples/json-schema-2020-12`
to either CLI. Matching JSON and Tacit entries with the same ID load as one
schema. A conflict is reported if their ordered JSON differs. Tacit entries
with standard meta-schema headers are read through the bundled lite
meta-schema so the official root can register itself. Other headers can
select a local file or another registry entry. The loaders retry unresolved
registry headers after each pass, so filenames do not determine resolution
order. A missing header that matches the entry’s own ID can bootstrap through
the lite meta-schema. If a pass makes no progress, the loaders report every
unresolved header.
The CLIs resolve schema URLs locally.

This command uses the official root and its registered references to read
the schema keywords in the input.

```sh
printf '$id 42\nnot\n  $id 43\n' |
  node implementations/typescript/dist/cli.js decode examples/json-schema-2020-12/schema.json \
    --registry examples/json-schema-2020-12
```

Both `$id` values decode as strings. The first is typed through the root's
relative reference to `meta/core`. The second is typed through the
applicator's `$dynamicRef`. The integration tests also run this resolution
with all JSON copies removed from the registry.
