import { mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";
import { decode, encode, parseJson, stringifyJson, FormatConfig } from "../implementations/typescript/dist/codec.js";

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
const rnd = n => { seed = (seed * 1103515245 + 12345) >>> 0; return seed % n; };
const strs = ["Berlin", "New York", "東京都", "a b c", "x", "", "#fff", "a # b", "a, b", "k: v", "(optional)", "[x]", "{y}", 'say "hi"', "tab\there", "😀 emoji", "ﾊﾝｶｸ", "é", "true", "null", "42", "-", "a=b", "  pad", "trail ", "line\nbreak", "very long text that keeps going and going past any reasonable width limit to force wrapping", "ä ö ü", "Bad Homburg", "x".repeat(40)];
const nums = ["0", "1", "-7", "3.14", "1e3", "52.53", "1000000", "-0.5", "12345678901234567890"];
function mutate(value) {
  if (value instanceof Map) {
    const result = new Map();
    for (const [key, child] of value) {
      if (rnd(10) === 0 && value.size > 1) continue;
      result.set(key, mutate(child));
    }
    return result;
  }
  if (Array.isArray(value)) {
    const result = value.map(mutate);
    if (result.length && rnd(3) === 0) result.push(mutate(result[rnd(result.length)]));
    if (result.length > 1 && rnd(4) === 0) result.splice(rnd(result.length), 1);
    return result;
  }
  if (typeof value === "string") return rnd(2) ? strs[rnd(strs.length)] : value;
  if (value && typeof value === "object" && "source" in value) {
    return rnd(2) ? parseJson(nums[rnd(nums.length)]) : value;
  }
  if (typeof value === "boolean") return rnd(2) === 0;
  return value;
}

function generate(seedLabel) {
  seed = Number(seedLabel);
  const out = [];
  let skipped = 0;
  for (const fx of fixtures) {
    if (!fx.has("text") || !fx.has("value") || fx.has("diagnostic")) continue;
    const raw = fx.get("options");
    if (!raw?.size || ["preserveComments", "schemaFormat", "schemaRef", "registry"].some(key => raw.has(key))) continue;
    for (let k = 0; k < 4; k++) {
      const options = Object.fromEntries(raw);
      if (options.listWidth) options.listWidth = Number(options.listWidth.source);
      if (options.formatConfig) options.formatConfig = new FormatConfig(options.formatConfig);
      const schema = fx.get("schema");
      if (typeof schema === "string") continue;
      const value = mutate(fx.get("value"));
      let text;
      try {
        text = encode(value, schema, options);
        if (stringifyJson(decode(text, schema, options)) !== stringifyJson(value)) {
          skipped++;
          continue;
        }
      } catch {
        // A mutation can make a value incompatible with the effective schema.
        skipped++;
        continue;
      }
      out.push(new Map([
        ["name", `fuzz S${seedLabel}-${out.length} from ${fx.get("name")}`],
        ["schema", schema], ["input", text], ["value", value], ["options", raw],
        ["text", text], ["writerTier", "formatter"],
      ]));
    }
  }
  if (!out.length) throw new Error(`Seed ${seedLabel} produced no valid cases`);
  const file = resolve(directory, `seed-${seedLabel}.json`);
  writeFileSync(file, "[\n" + out.map(fixture => stringifyJson(fixture)).join(",\n") + "\n]\n", { flag: "wx" });
  console.log(`Seed ${seedLabel}: ${out.length} cases, ${skipped} skipped`);
}

for (const seedLabel of seeds) generate(seedLabel);
