import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { decode, encode, parseJson, stringifyJson } from "../dist/index.js";

const [directory, flag, ...remaining] = process.argv.slice(2);
if (!directory || (flag && flag !== "--drafts") || remaining.length) {
  console.error("Usage: npm run test:suite -- TESTS_DIR [--drafts]");
  process.exit(2);
}
const read = file => parseJson(readFileSync(file, "utf8"));
const meta = read(new URL("../assets/meta_light.schema.json", import.meta.url));
const files = readdirSync(directory, { recursive: true, withFileTypes: true })
  .filter(entry => entry.isFile() && entry.name.endsWith(".json"))
  .map(entry => join(entry.parentPath, entry.name)).sort();

let schemas = 0;
let instances = 0;
let failures = 0;

function roundtrip(value, schema, options, name) {
  try {
    const expected = stringifyJson(value);
    const text = encode(value, schema, options);
    const actual = stringifyJson(decode(text, schema, options));
    if (expected !== actual) throw new Error(`expected ${expected}, decoded ${actual} from ${JSON.stringify(text)}`);
    return true;
  } catch (error) {
    failures++;
    if (failures <= 10) console.error(`${name} (tables=${options.tables}): ${error.message}`);
    return false;
  }
}

for (const file of files) {
  for (const entry of read(file).get("tests")) {
    const schema = entry.get("schema");
    const name = `${file} / ${entry.get("description")}`;
    const draft = flag === "--drafts"
      ? file.includes("legacy")
        ? stringifyJson(schema).includes('"id":') ? "draft-04" : "draft-07"
        : "2020-12"
      : undefined;
    for (const tables of [false, true]) {
      if (roundtrip(schema, meta, { tables }, name + " / schema")) schemas++;
      for (const item of entry.get("tests")) {
        if (!item.get("valid")) continue;
        if (roundtrip(item.get("data"), schema, { tables, draft }, name + " / " + item.get("description"))) instances++;
      }
    }
  }
}

console.log(`${schemas} schema roundtrips, ${instances} instance roundtrips, ${failures} failures`);
process.exitCode = failures || !schemas || !instances ? 1 : 0;
