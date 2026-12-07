# Contributing to Tacit

## Run the reference tests

Run these commands from the repository root with Node.js 24 and npm.

```sh
npm ci --prefix implementations/typescript
npm test --prefix implementations/typescript
```

See the [conformance guide](../conformance/README.md) for Ruby and for running
only the shared cases.

## Update conformance fixtures

Edit the source JSON, then regenerate the readable Markdown before committing.
Use the same check as CI to verify that the generated files are current.

```sh
node scripts/generate-fixture-docs.ts --write
node scripts/generate-fixture-docs.ts --check
```

## Documentation site

The Hugo site includes the language specification, formatting guide, and
[Markdown fixtures](fixtures.md). It builds those pages from the
repository sources. Use Node.js 24 and Hugo 0.154.5:

```sh
npm ci --prefix implementations/typescript
npm ci --prefix site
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
