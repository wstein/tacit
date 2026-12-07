import { readFileSync, readdirSync } from "node:fs";
import assert from "node:assert/strict";
import test from "node:test";
import { metaLight } from "../dist/schema-files.js";
import { decode, encode, parseJson, stringifyJson, TacitError, SchemaError, FormatConfig } from "../dist/index.js";

const draftPath = new URL("../../../conformance/draft-0.10/", import.meta.url);
const files = [
  new URL("../../../conformance/cases/core.json", import.meta.url),
  ...readdirSync(draftPath).filter(name => name.endsWith(".json")).sort().map(name => new URL(name, draftPath)),
];

for (const file of files) {
  for (const fixture of parseJson(readFileSync(file, "utf8"))) {
    test(fixture.get("name"), () => {
      const schema = fixture.get("schema") === "meta-light" ? metaLight() : fixture.get("schema");
      const options = Object.fromEntries(fixture.get("options") ?? []);
      if (options.listWidth) options.listWidth = Number(options.listWidth.source);
      if (options.formatConfig) options.formatConfig = new FormatConfig(options.formatConfig);
      const input = fixture.get("input") ?? fixture.get("text");
      const diagnostic = fixture.get("diagnostic");
      if (fixture.has("diagnostic")) {
        assert.ok(diagnostic instanceof Map);
        const kind = diagnostic.get("kind");
        if (kind === "schema") {
          assert.equal(typeof diagnostic.get("schemaPointer"), "string");
          assert.throws(() => decode(input, schema, options), error => {
            assert.ok(error instanceof SchemaError);
            assert.equal(error.schemaPointer, diagnostic.get("schemaPointer"));
            if (diagnostic.has("includes")) assert.ok(error.message.includes(diagnostic.get("includes")), error.message);
            return true;
          });
          return;
        }
        const line = Number(diagnostic.get("line")?.source);
        assert.ok(kind === "syntax" || kind === "type", "expected a diagnostic kind");
        assert.ok(Number.isInteger(line) && line > 0, "expected a 1-based diagnostic line");
        assert.throws(() => decode(input, schema, options), error => {
          assert.ok(error instanceof TacitError);
          assert.equal(error.line, line);
          if (diagnostic.has("column")) assert.equal(error.column, Number(diagnostic.get("column").source));
          assert.equal(error.kind, kind);
          if (diagnostic.has("includes")) assert.ok(error.message.includes(diagnostic.get("includes")), error.message);
          if (diagnostic.has("suffix")) assert.ok(error.message.endsWith(diagnostic.get("suffix")), error.message);
          return true;
        });
        return;
      }
      const value = fixture.get("value");
      const decoded = decode(input, schema, options);
      assert.equal(stringifyJson(decoded), stringifyJson(value));
      if (fixture.get("readerOnly") === true) return;
      if (fixture.has("text")) {
        assert.equal(encode(value, schema, options), fixture.get("text"));
      } else {
        const output = encode(decoded, schema, options);
        assert.equal(stringifyJson(decode(output, schema, options)), stringifyJson(value));
      }
    });
  }
}
