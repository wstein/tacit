# Tacit conformance cases

Browse the [generated conformance cases](../docs/conformance/index.md).
The Markdown uses `␠` for significant spaces, `␉` for tabs, `␍` for CR,
`⍽` for NBSP, `[U+XXXX]` for other invisible characters, and `⏎̸` for a
missing final LF. These symbols describe the JSON fixtures and are for display only.

The [Draft 0.10 specification](../spec/tacit-0.10.md) defines the current
format. This language-neutral corpus is the executable reference for its
rules. If a fixture disagrees with the specification, follow the
specification until the discrepancy is resolved. For the Draft 0.8 release,
use the [conformance corpus at `v0.8.0`](https://github.com/wstein/tacit/tree/v0.8.0/conformance).

## Shared fixture format

Both directories use the same JSON fixture structure. A case has a
`name`, an optional `schema`, and optional codec `options`. Omitting the
schema exercises decoding without one. The string `"meta-light"` selects
the bundled lite meta-schema.

- `input` is the Tacit text to decode. If omitted, use `text`.
- `value` is the expected decoded JSON value, including explicit null.
- `text` is the exact encoder output, including its final LF. If absent
  on a success case, assert decode–encode–decode instead. For byte checks,
  a Core writer uses `baseText` when present and `text` otherwise.
  `baseTextReason` explains the difference. Full writers assert `text`.
- `writerTier: "formatter"` reserves the exact layout assertion for full
  writers. Core ports still run the applicable decoding, diagnostic,
  and round-trip assertions.
- `diagnostic` replaces `value` on error cases, which always have
  `input`. Its `kind` is `syntax` or `type`, and `line` is the 1-based
  source line. For schema errors, use `kind: "schema"` and a
  `schemaPointer` to the failing keyword instead of a source line.
  Each port must assert the diagnostic kind and its location. An empty or
  incomplete diagnostic fails the suite. Optional `includes` and `suffix`
  constrain wording in the Ruby and TypeScript reference implementations.
  The Elixir runner checks `column` where present as a 1-based Unicode
  code-point position. Columns remain optional for other ports.

A reader-only port can check values, error classes and positions and
defer encoder assertions. `formatConfig`, `schemaFormat`, `schemaRef`,
and `comments` affect the encoder output only.

The fixture loader and decoder comparison preserve object key order and
original numeric tokens. Both runners compare serialized results to catch
discrepancies ordinary object equality can hide. The Ruby runner enables
exact numbers, as the Ruby CLI does.

For schema keywords such as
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

For each Ruby version in CI, two fixed seeds generate 600 cases. Each
implementation decodes the other's output and compares it with the original
input. The encoder output must also match byte for byte. The generator covers
bracketed containers, record tables, positional fields, and numbers with
decimal, exponent, signed zero, and large integer spellings. Failures print
the seed, case number, schema, value, and available Tacit output.

The `draft-0.10/*.json` corpus exercises D1–D6 and schema-directed typing.
Both reference test suites check expected values, diagnostic classes and
hints, and decode–encode–decode round trips. The cross-language runner
also checks matching diagnostics and byte-for-byte encoder output.

## Release migration fixtures

[draft-0.10/migration-0.8.json](draft-0.10/migration-0.8.json) checks the
v0.8.0 upgrade using the same runners as the rest of the corpus. Each
case records the v0.8.0 source and input under `legacy`, the migrated
input under `input`, and the baseline JSON value under `value`.
`legacy.source` identifies either a released file or corpus case, or a
probe based on the released specification. The v0.8.0 Ruby and TypeScript
decoders verified the baseline. The Ruby, TypeScript, and Elixir suites
compare current decode and round-trip results with that baseline.

## Formatter mutation checks

The Reference tests workflow checks seeds 1 and 2 on pull requests and
pushes to main. Its weekly and manual runs check seeds 1 through 20.
The generator mutates scalar values in formatter fixtures while keeping
their shapes, schemas, and options. This run covers data layouts. Comment
and schema-header fixtures continue to run in the shared conformance
suite. TypeScript supplies the expected bytes. A TypeScript round-trip
failure aborts with the seed and input. The generator reports mutations
that the encoder rejected as incompatible with the schema.

To reproduce a failure, build TypeScript and run the affected port with
the seed from the failed fixture's name. Install the port's usual test
dependencies before running the check.

```sh
npm ci --prefix implementations/typescript
npm run build --prefix implementations/typescript
node conformance/check-formatter-fuzz.mjs python 2
```

The runner accepts `ruby`, `python`, `elixir`, `java`, and `moonbit`.
Run it once at a time in a checkout. It temporarily places generated
fixtures in the shared corpus and removes them when the runner exits.

### Reader comparisons with mutated inputs

CI runs `node conformance/check-reader-fuzz.mjs PORT --corpus 1 2` for
Ruby, Python, Elixir, Java, MoonBit and Rust after building TypeScript.
The fixed seeds vary spaces, indentation, tokens and Unicode values around
reader boundaries. With `--corpus`, they also generate up to four distinct
mutations of each shared input. The mutations change line endings, insert
blank or comment lines, alter trailing padding or interior separators, and
insert syntax tokens or delete one to three Unicode code points.
Run without `--corpus` for the targeted smoke comparison.

Each port's shared runner checks the generated outcomes against TypeScript's
decoded value or structured diagnostic. The generated fixtures set
`readerOnly` so decoding comparisons do not also test encoding. A mismatch
fails CI and prints the seed, fixtures and their SHA-256 fingerprints.

TypeScript supplies the automatic comparison baseline. Settle new differences
against the specification and add an ordinary shared regression case recording
the decision. To temporarily exempt a known mismatch, add its `port`, fixture
`name`, printed `sha256` and GitHub `issue` URL to
`reader-fuzz-allowlist.json`. Remove that entry once the shared fix lands.
Changed fingerprints and unused entries for a requested seed fail the run.
