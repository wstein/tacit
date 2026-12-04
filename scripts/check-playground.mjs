import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const page = await readFile(new URL("../site/public/playground/index.html", import.meta.url), "utf8");
assert.match(page, /id="playground-input"/);
assert.match(page, /id="playground-schema"/);
assert.match(page, /src="[^"]+\/js\/playground\.mjs"/);

let onMessage;
let response;
globalThis.self = {
  addEventListener(event, callback) {
    assert.equal(event, "message");
    onMessage = callback;
  },
  postMessage(message) { response = message; },
};
await import("../site/public/js/playground-worker.mjs");
const common = { schema: '{"type":"object","properties":{"name":{"type":"string"}}}', preset: "default", tables: false };
onMessage({ data: { ...common, id: 1, mode: "decode", input: "name Anna Schmidt\n" } });
assert.deepEqual(response, { id: 1, result: '{\n  "name": "Anna Schmidt"\n}\n' });
onMessage({ data: { ...common, id: 2, mode: "encode", input: "{" } });
assert.equal(response.id, 2);
assert.match(response.error, /JSON/);

onMessage({ data: {
  ...common, id: 3, mode: "format", preset: "readable",
  input: '# keep this comment\nname: Anna Schmidt\n',
} });
assert.deepEqual(response, { id: 3, result: "# keep this comment\nname Anna Schmidt\n" });
