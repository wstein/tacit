# JSON Schema Draft 2020-12 meta-schema

[schema.tacit](schema.tacit) is the top-level [Draft 2020-12
meta-schema](https://json-schema.org/draft/2020-12/schema) written in Tacit.
The JSON snapshot is the [copy bundled with
Ajv](https://github.com/ajv-validator/ajv/blob/ecb78b25e50c76bea299c9dfb3e47ae32720f35c/lib/refs/json-schema-2020-12/schema.json).
The relative `meta/…` references retain their original meaning under `$id`. The
snapshot comes from Ajv's MIT-licensed distribution. See the accompanying
[Ajv license and copyright notice](LICENSE.ajv).

The bundled lite meta-schema declares `$vocabulary` as a map from URI keys
to boolean values. A value of `true` declares a required vocabulary, and
`false` declares an optional one. Tacit preserves these declarations.
Resolving the referenced meta-schemas and applying their vocabularies are
tasks for a JSON Schema implementation.

For a new keyword, declare its value shape in the meta-schema when its
type matters to decoding. A custom meta-schema can describe extension
keywords at the root. When it reuses the lite meta-schema, nested subschemas
still use the lite definitions. To type an extension at every depth today,
use a meta-schema that declares it in its recursive subschema definition. For occasional structured values under untyped keywords,
inline JSON makes the intended value explicit, as in `default {}`.

After building the TypeScript reference, decode the example from the
repository root.

```sh
node implementations/typescript/dist/cli.js decode examples/json-schema-2020-12/schema.tacit
```
