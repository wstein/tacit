# Contributing to Tacit

Open an issue for bugs or changes to the format. Include the affected spec
section or implementation version and a small example with expected and
actual results. Use the [security policy](SECURITY.md) for suspected
vulnerabilities.

See the [contributor guide](docs/contributing.md) for build and test commands.
For format changes, update the specification and shared conformance cases
together. Edit conformance cases in JSON and run
`node scripts/generate-fixture-docs.ts --write` before committing.
Run the relevant tests before opening a pull request.

Follow the [Code of Conduct](CODE_OF_CONDUCT.md). The [licensing
section](README.md#licensing) explains the license split. By submitting a
contribution, you agree to license it under the same terms as the files
it changes.
