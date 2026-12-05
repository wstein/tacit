# Tacit conformance cases

The [specification](../spec/tacit-0.8.txt) defines the format. This
language-neutral corpus is the executable reference for its rules. If a
fixture disagrees with the specification, follow the specification until the
discrepancy is resolved.

Each case in `cases/core.json` supplies a schema and optional codec options.
The string `"meta-light"` selects the implementation’s bundled lite meta-schema.
Successful cases have a JSON `value` and an exact encoder result in `text`,
including its final LF.
The decoder consumes `input` when present, otherwise `text`. Error cases supply
`input` and the expected 1-based `errorLine`. A decoder-only port can run all
decoder assertions and defer exact encoding assertions. The options
`formatConfig`, `schemaFormat`, `schemaRef`, and `comments` affect the encoder output only.

The fixture loader and decoder comparison must preserve object key order,
integer versus float, and integer precision. The Ruby and TypeScript runners
compare serialized results to catch discrepancies that ordinary object equality
can hide. When adding numbers whose spelling differs across languages, compare
numeric value and numeric kind explicitly or use a fixture supported by both
runners' serialization conventions.

TypeScript retains JSON numeric tokens, while Ruby's native number types can
round decimals or serialize them differently. For schema keywords such as
`patternProperties`, TypeScript uses ECMAScript regular expressions and Ruby
uses its native regex engine. For example, Ruby treats `^` and `$` as line
anchors. ECMAScript anchors to the entire input unless multiline mode is
enabled. Prefer patterns with shared semantics in common fixtures and flag
engine-sensitive cases when porting to another language.

For a rule change, update the specification and the relevant shared cases in
the same pull request. Include an error case when a rule rejects input.
The GitHub Reference tests workflow runs the full Ruby and TypeScript suites
on pull requests and pushes to main. ReScript will use this same corpus for
the 1.0 reference.

Run the shared cases locally.

```sh
ruby implementations/ruby/test/conformance.rb
cd implementations/typescript
npm ci
npm run build
node --test test/conformance.test.mjs
```

To run the full TypeScript suite, use `npm test` from
`implementations/typescript`. From the repository root, run the remaining Ruby
tests with the same Minitest version as CI.

```sh
gem install minitest --version 5.27.0 --no-document
ruby implementations/ruby/test/test_tacit.rb
ruby implementations/ruby/test/test_formatter.rb
ruby implementations/ruby/test/test_format_config.rb
```

## Generated cross-language round trips

From the repository root, build the TypeScript implementation and run the
shared generator with Node.js and Ruby on your PATH.

```sh
npm run build --prefix implementations/typescript
node conformance/cross-language.mjs
node conformance/cross-language.mjs 42
```

The CI run uses two fixed seeds and checks 600 cases. Each implementation
decodes the other implementation's output and compares the result with
the generated input, including object key order. The generator covers
bracketed containers, record tables, and positional fields. It uses
small integers so that the generated suite can share the same exact
comparison while the implementations differ in their wider numeric support.
Failures print the seed, case number, schema, value, and available Tacit output.
