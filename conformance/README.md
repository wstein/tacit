# Tacit conformance cases

The [specification](../spec/tacit-0.7.txt) defines the format. Each case in
`cases/core.json` supplies a schema and optional codec options. Successful cases
have a JSON `value` and an exact encoder result in `text`, including its final LF.
The decoder consumes `input` when present, otherwise `text`. Error cases supply
`input` and the expected 1-based `errorLine`.

The fixture loader and decoder comparison must preserve object key order,
integer versus float, and integer precision. The Ruby and TypeScript runners
compare serialized results to catch discrepancies that ordinary object equality
can hide. When adding numbers whose spelling differs across languages, compare
numeric value and numeric kind explicitly or use a fixture supported by both
runners' serialization conventions.

Run the shared cases through the reference implementations.

```sh
ruby implementations/ruby/test/conformance.rb
cd implementations/typescript
npm ci
npm test
```
