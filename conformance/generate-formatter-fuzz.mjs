import { mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { decode, encode, parseJson, stringifyJson, FormatConfig, JsonNumber, TacitError } from "../implementations/typescript/dist/codec.js";

const [directory, ...requestedSeeds] = process.argv.slice(2);
const seeds = requestedSeeds.length ? requestedSeeds : ["1", "2"];
if (!directory || seeds.some(seed => !/^[1-9][0-9]*$/.test(seed) || Number(seed) > 0xffffffff) ||
    new Set(seeds).size !== seeds.length) {
  throw new Error("Usage: node conformance/generate-formatter-fuzz.mjs OUTPUT_DIR [SEED ...] (positive uint32 seeds)");
}

const fixtures = ["cases", "draft-0.10"].flatMap(section => {
  const folder = new URL(`./${section}/`, import.meta.url);
  return readdirSync(folder).filter(file => file.endsWith(".json")).sort()
    .flatMap(file => parseJson(readFileSync(new URL(file, folder), "utf8")));
});
mkdirSync(directory, { recursive: true });

let seed;
function rnd(limit) {
  seed = (Math.imul(seed, 1103515245) + 12345) >>> 0;
  return Math.floor(seed / 0x100000000 * limit);
}
const strs = ["Berlin", "New York", "東京都", "a b c", "x", "😀 emoji", "ﾊﾝｶｸ", "é", "ä ö ü", "Bad Homburg", "- x", "-", "[x", "# x", "a # b"];
const nums = ["0", "1", "-7", "3.14", "1e3", "52.53", "1000000", "-0.5", "12345678901234567890"];
function mutate(value, changed) {
  if (value instanceof Map) {
    return new Map([...value].map(([key, child]) => [key, mutate(child, changed)]));
  }
  if (Array.isArray(value)) return value.map(child => mutate(child, changed));
  if (typeof value === "string" && rnd(2)) {
    const replacement = strs[rnd(strs.length)];
    changed.strings += replacement !== value;
    return replacement;
  }
  if (value instanceof JsonNumber && rnd(2)) {
    const replacement = nums[rnd(nums.length)];
    changed.numbers += replacement !== value.source;
    return parseJson(replacement);
  }
  if (typeof value === "boolean") return rnd(2) === 0;
  return value;
}

function generate(seedLabel) {
  seed = Number(seedLabel);
  const out = [];
  let skipped = 0;
  const coverage = { strings: 0, numbers: 0 };
  for (const fx of fixtures) {
    if (!fx.has("text") || !fx.has("value") || fx.has("diagnostic")) continue;
    const raw = fx.get("options");
    if (!raw?.size || ["preserveComments", "comments", "schemaFormat", "schemaRef", "registry"].some(key => raw.has(key))) continue;
    for (let k = 0; k < 4; k++) {
      const options = Object.fromEntries(raw);
      if (options.listWidth) options.listWidth = Number(options.listWidth.source);
      if (options.formatConfig) options.formatConfig = new FormatConfig(options.formatConfig);
      const schema = fx.get("schema");
      if (typeof schema === "string") continue;
      const changed = { strings: 0, numbers: 0 };
      const value = mutate(fx.get("value"), changed);
      let text;
      try {
        text = encode(value, schema, options);
      } catch (error) {
        if (!(error instanceof TacitError)) throw error;
        // A mutation can make a value incompatible with the effective schema.
        skipped++;
        continue;
      }
      const reproduction = () => stringifyJson(new Map([
        ["schema", schema], ["options", raw], ["value", value], ["text", text],
      ]));
      let decoded;
      try {
        decoded = decode(text, schema, options);
      } catch (error) {
        throw new Error(`Seed ${seedLabel}, ${fx.get("name")}: TypeScript could not decode its output\n${reproduction()}`, { cause: error });
      }
      if (stringifyJson(decoded) !== stringifyJson(value)) {
        throw new Error(`Seed ${seedLabel}, ${fx.get("name")}: TypeScript round trip changed the value\n${reproduction()}`);
      }
      coverage.strings += changed.strings;
      coverage.numbers += changed.numbers;
      out.push(new Map([
        ["name", `fuzz S${seedLabel}-${out.length} from ${fx.get("name")}`],
        ["schema", schema], ["input", text], ["value", value], ["options", raw],
        ["text", text], ["writerTier", "formatter"],
      ]));
    }
  }
  if (!coverage.strings || !coverage.numbers) {
    throw new Error(`Seed ${seedLabel} did not exercise both string and number mutations`);
  }
  const file = resolve(directory, `seed-${seedLabel}.json`);
  writeFileSync(file, "[\n" + out.map(fixture => stringifyJson(fixture)).join(",\n") + "\n]\n", { flag: "wx" });
  console.log(`Seed ${seedLabel}: ${out.length} cases, ${skipped} skipped, ${coverage.strings} string and ${coverage.numbers} number replacements`);
}

for (const seedLabel of seeds) generate(seedLabel);
