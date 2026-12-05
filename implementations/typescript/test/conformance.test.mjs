import { readFileSync, readdirSync } from "node:fs";
import assert from "node:assert/strict";
import test from "node:test";
import { metaLight } from "../dist/schema-files.js";
import { decode, encode, parseJson, stringifyJson, TacitError, FormatConfig } from "../dist/index.js";

const path = new URL("../../../conformance/cases/", import.meta.url);
for (const fixture of parseJson(readFileSync(new URL("core.json", path), "utf8"))) {
  test(fixture.get("name"), () => {
    const schema = fixture.get("schema") === "meta-light" ? metaLight() : fixture.get("schema");
    const options = Object.fromEntries(fixture.get("options") ?? []);
    if (options.listWidth) options.listWidth = Number(options.listWidth.source);
    if (options.formatConfig) options.formatConfig = new FormatConfig(options.formatConfig);
    const input = fixture.get("input") ?? fixture.get("text");
    if (fixture.has("errorLine")) {
      assert.throws(() => decode(input, schema, options), error =>
        error instanceof TacitError && error.line === Number(fixture.get("errorLine").source) &&
        (!fixture.has("errorMessage") || error.message.includes(fixture.get("errorMessage"))) &&
        (!fixture.has("errorMessageSuffix") || error.message.endsWith(fixture.get("errorMessageSuffix"))));
      return;
    }
    const value = fixture.get("value");
    assert.equal(stringifyJson(decode(input, schema, options)), stringifyJson(value));
    assert.equal(encode(value, schema, options), fixture.get("text"));
  });
}

const draftPath = new URL("../../../conformance/draft-0.10/", import.meta.url);
for (const file of readdirSync(draftPath).filter(name => name.endsWith(".json")).sort()) {
  for (const fixture of parseJson(readFileSync(new URL(file, draftPath), "utf8"))) {
    test(fixture.get("name"), () => {
      const schema = fixture.get("schema");
      const input = fixture.get("input");
      if (fixture.has("error")) {
        assert.throws(() => decode(input, schema), error =>
          error instanceof TacitError &&
          (/ is not a valid /.test(error.message) ? "type" : "syntax") === fixture.get("error") &&
          (!fixture.has("hint") || error.message.includes(fixture.get("hint"))));
        return;
      }
      const decoded = decode(input, schema);
      assert.equal(stringifyJson(decoded), stringifyJson(fixture.get("value")));
      assert.equal(stringifyJson(decode(encode(decoded, schema), schema)), stringifyJson(decoded));
    });
  }
}
