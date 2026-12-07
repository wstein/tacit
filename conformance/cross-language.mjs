import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { metaLight } from "../implementations/typescript/dist/schema-files.js";
import { decode, encode, FormatConfig, parseJson, stringifyJson } from "../implementations/typescript/dist/index.js";

const seeds = process.argv.length > 2 ? process.argv.slice(2).map(Number) : [42, 8128];
assert.ok(seeds.every(seed => Number.isInteger(seed) && seed > 0 && seed <= 0xffffffff), "Use nonzero 32-bit seeds");

function generator(seed) {
  let state = seed;
  return limit => {
    state ^= state << 13;
    state ^= state >>> 17;
    state ^= state << 5;
    return (state >>> 0) % limit;
  };
}

const words = ["", "plain", "two words", "a  b", "07123", "true", "42", "a=b", "a:b", "a,b", "[x", '"quoted"', "東京", "😀", "line\nbreak", "a\u00a0", "\u00a0b", 'a"b'];
const keys = ["first", "second", "has space", "a=b", "a:b", "a,b", "😀", "", "2"];
const numberTokens = ["-0", "1e2", "1e400", "1e-400", "9007199254740993", "-0.000", "0.1234567890123456789", "2.50E+2"];
const record = {
  type: "object",
  properties: { id: { type: "integer" }, name: { type: "string" }, active: { type: "boolean" } },
};
const schema = {
  type: "object",
  properties: {
    address: {
      type: "object",
      "x-tacit-positional": ["zip", "city"],
      properties: { zip: { type: "string" }, city: { type: "string" } },
    },
    tags: { type: "array", items: { type: "string" } },
    rows: { type: "array", items: record },
  },
};

const dispatchSchema = {
  type: "object",
  properties: {
    description: { type: "string" },
    readings: { type: "array", items: { type: "number" } },
    events: {
      type: "array",
      items: {
        type: "object",
        properties: {
          code: { type: "string" },
          details: {
            type: "object",
            properties: { note: { type: "string" } },
          },
          amount: { type: "number" },
        },
      },
    },
    mixed: { type: "array" },
  },
};

function cases(seed) {
  const random = generator(seed);
  const word = () => words[random(words.length)];
  const integer = () => random(2001) - 1000;
  const list = make => Array.from({ length: random(5) }, make);
  const nested = (depth = 0) => {
    switch (random(depth >= 3 ? 6 : 8)) {
      case 0: return null;
      case 1: return false;
      case 2: return true;
      case 3: return integer();
      case 4: return word();
      case 5: return JSON.rawJSON(numberTokens[random(numberTokens.length)]);
      case 6: return list(() => nested(depth + 1));
      case 7: return Object.fromEntries(list(() => [keys[random(keys.length)], nested(depth + 1)]));
    }
  };

  return Array.from({ length: 300 }, (_, index) => {
    if (index % 3 === 0) {
      return {
        schema, tables: index % 2 === 0, positional: index % 4 < 2,
        format_config: { defaults: { listSeparator: ["auto", "space", "comma"][index / 3 % 3] }, paths: { "/tags": "inline" } },
        value: {
          address: { zip: "0" + (1000 + random(9000)), city: ["Paris", "New York", "東京"][random(3)] },
          tags: list(() => word()),
          rows: list(() => ({ id: integer(), name: word().replaceAll("\n", " "), active: random(2) === 0 })),
        },
      };
    }
    return {
      schema: true, value: [nested(), nested()],
      format_config: {
        defaults: { inlineContainers: "bracketed", inlineMapSeparator: index % 3 === 1 ? "equals" : "space", lineWidth: 1000 },
      },
    };
  });
}

function dispatchCases(seed) {
  // A separate generator keeps the original cases and their random sequence intact.
  const random = generator(seed);
  const numberToken = () => numberTokens[random(numberTokens.length)];
  const decimal = () => JSON.rawJSON(numberToken());
  const integer = () => random(2001) - 1000;

  return Array.from({ length: 60 }, (_, index) => {
    const firstCode = random(100);
    const records = ["continued", "next stop"].map((note, offset) => ({
      code: `D-${(firstCode + offset) % 100}`,
      note,
      amount: numberToken(),
    }));
    const events = records.map(({ code, note, amount }) => ({
      code, details: { note }, amount: JSON.rawJSON(amount),
    }));
    const recordSeparator = index % 2 === 0 ? "\n" : "";
    const recordSource = "events\n" + records.map(({ code, note, amount }) =>
      `  code=${code}\n    details\n      note ${note}\n    amount ${amount}\n`,
    ).join(recordSeparator);
    return {
      schema: dispatchSchema,
      recordSource,
      format_config: { profile: "compact", paths: { "/mixed": "markers" } },
      value: {
        description: `Dispatch ${index}\n\n# literal text\n    ${integer()}`,
        readings: [decimal(), decimal()],
        events,
        mixed: [words[random(words.length)], [integer()], { amount: decimal() }],
      },
    };
  });
}

const booleanSchema = {
  type: "object",
  properties: {
    flag: { type: "boolean" },
    answer: { type: ["boolean", "string"] },
    toggle: { type: ["boolean", "string"] },
  },
};

function booleanCases(seed) {
  const values = [true, false, "yes", "no", "on", "off"];
  return ["true-false", "yes-no", "on-off"].flatMap(booleanStyle =>
    values.map((answer, index) => ({
      schema: booleanSchema,
      format_config: { defaults: { booleanStyle } },
      value: {
        flag: (seed + index) % 2 === 0,
        answer,
        toggle: values[(index + seed % values.length) % values.length],
      },
    })),
  );
}

function positionalCases(seed) {
  const cities = ["Dresden Altstadt", "van der Meer", "Paris,", "Berlin, Mitte", "Tokyo"];
  const zip = "0" + (1000 + generator(seed)(9000));
  return ["space", "auto", "comma"].flatMap(positionalSeparator =>
    cities.map(city => ({
      schema,
      positional: true,
      format_config: { defaults: { positionalSeparator } },
      value: { address: { zip, city } },
    })),
  );
}

const coreDriver = process.env.TACIT_CORE_DRIVER ? JSON.parse(process.env.TACIT_CORE_DRIVER) : undefined;
if (coreDriver !== undefined) {
  assert.ok(Array.isArray(coreDriver) && coreDriver.length && coreDriver.every(arg => typeof arg === "string"),
    "TACIT_CORE_DRIVER must be a JSON command array");
}

function checkCorePort(testCases, seed) {
  const [command, ...args] = coreDriver;
  const requests = testCases.map(({ schema, text, value, recordSource }) => ({ schema, text, value, recordSource }));
  const result = spawnSync(command, args, {
    cwd: fileURLToPath(new URL("../", import.meta.url)),
    input: requests.map(request => JSON.stringify(request)).join("\n") + "\n",
    encoding: "utf8", timeout: 30_000, maxBuffer: 8 * 1024 * 1024,
  });
  if (result.error) throw result.error;
  assert.equal(result.status, 0, result.stderr);
  const responses = result.stdout.trimEnd().split("\n");
  assert.equal(responses.length, requests.length);
  for (const [index, request] of requests.entries()) {
    const reply = parseJson(responses[index]);
    try {
      assert.equal(reply.get("diagnostic"), undefined);
      const expected = JSON.stringify(request.value);
      assert.equal(stringifyJson(reply.get("value")), expected, "Core decoding TypeScript output");
      const schema = parseJson(JSON.stringify(request.schema));
      assert.equal(typeof reply.get("text"), "string", "Core encoder output");
      assert.equal(stringifyJson(decode(reply.get("text"), schema)), expected, "TypeScript decoding Core output");
      if (request.recordSource) {
        assert.equal(stringifyJson(reply.get("record")), JSON.stringify({ events: request.value.events }),
          "Core decoding a single-assignment record head");
      }
    } catch (error) {
      throw new Error(`Seed ${seed}, case ${index}\n${JSON.stringify(request)}\nCore reply: ${responses[index]}`, { cause: error });
    }
  }
  console.log(`Seed ${seed}: ${requests.length} cases passed between TypeScript and ${command}`);
}

for (const seed of seeds) {
  const testCases = [...cases(seed), ...dispatchCases(seed), ...booleanCases(seed), ...positionalCases(seed)];
  for (const [index, testCase] of testCases.entries()) {
    const { schema, value, tables, positional, format_config } = testCase;
    try {
      testCase.text = encode(parseJson(JSON.stringify(value)), parseJson(JSON.stringify(schema)), {
        tables, positional, formatConfig: format_config && new FormatConfig(parseJson(JSON.stringify(format_config))),
      });
    } catch (error) {
      throw new Error(`Seed ${seed}, case ${index}: TypeScript encode failed\n${JSON.stringify(testCase)}`, { cause: error });
    }
  }

  if (coreDriver) {
    checkCorePort(testCases, seed);
    continue;
  }

  const ruby = spawnSync(process.env.RUBY || "ruby", [fileURLToPath(new URL("./cross-language.rb", import.meta.url))], {
    input: testCases.map(testCase => JSON.stringify(testCase)).join("\n") + "\n",
    encoding: "utf8", timeout: 30_000, maxBuffer: 8 * 1024 * 1024,
  });
  if (ruby.error) throw ruby.error;
  assert.equal(ruby.status, 0, ruby.stderr);
  const replies = ruby.stdout.trimEnd().split("\n");
  assert.equal(replies.length, testCases.length);
  for (const [index, testCase] of testCases.entries()) {
    const reply = parseJson(replies[index]);
    const expected = JSON.stringify(testCase.value);
    try {
      assert.equal(reply.get("error"), undefined);
      assert.equal(reply.get("text"), testCase.text, "Ruby and TypeScript encoder output");
      assert.equal(stringifyJson(reply.get("value")), expected, "Ruby decoding TypeScript output");
      const schema = parseJson(JSON.stringify(testCase.schema));
      assert.equal(stringifyJson(decode(reply.get("text"), schema)), expected, "TypeScript decoding Ruby output");
      if (testCase.recordSource) {
        const expectedRecord = JSON.stringify({ events: testCase.value.events });
        assert.equal(stringifyJson(reply.get("record")), expectedRecord, "Ruby decoding a single-assignment record head");
        assert.equal(stringifyJson(decode(testCase.recordSource, schema)), expectedRecord, "TypeScript decoding a single-assignment record head");
      }
    } catch (error) {
      throw new Error(`Seed ${seed}, case ${index}\n${JSON.stringify(testCase)}\nRuby reply: ${replies[index]}`, { cause: error });
    }
  }
  console.log(`Seed ${seed}: ${testCases.length} cases passed in both directions`);
}

if (!coreDriver) {
  const draftPath = new URL("./draft-0.10/", import.meta.url);
  const fixtureFiles = readdirSync(draftPath).filter(name => name.endsWith(".json")).sort();
  const draftCases = fixtureFiles.flatMap(file => parseJson(readFileSync(new URL(file, draftPath), "utf8")));
  const draftRuby = spawnSync(process.env.RUBY || "ruby", [fileURLToPath(new URL("./cross-language.rb", import.meta.url))], {
    input: draftCases.map(fixture => stringifyJson(new Map([
      ["schema", fixture.get("schema") ?? null], ["draft_fixture", fixture],
    ]))).join("\n") + "\n",
    encoding: "utf8", timeout: 30_000, maxBuffer: 8 * 1024 * 1024,
  });
  if (draftRuby.error) throw draftRuby.error;
  assert.equal(draftRuby.status, 0, draftRuby.stderr);
  const draftReplies = draftRuby.stdout.trimEnd().split("\n").map(line => parseJson(line));
  assert.equal(draftReplies.length, draftCases.length);
  for (const [index, fixture] of draftCases.entries()) {
    const name = fixture.get("name");
    const schema = fixture.get("schema") === "meta-light" ? metaLight() : fixture.get("schema");
    const reply = draftReplies[index];
    const settings = fixture.get("options");
    const options = { registry: settings?.get("registry"), draft: settings?.get("draft"), strict: settings?.get("strict") };
    if (fixture.has("diagnostic")) {
      assert.equal(typeof reply.get("error"), "string", name);
      const diagnostic = fixture.get("diagnostic");
      const expected = { kind: diagnostic.get("kind") };
      if (expected.kind === "schema") {
        expected.schemaPointer = diagnostic.get("schemaPointer");
      } else {
        expected.line = Number(diagnostic.get("line").source);
        if (diagnostic.has("column")) expected.column = Number(diagnostic.get("column").source);
      }
      for (const [field, value] of Object.entries(expected)) {
        const actual = reply.get(field);
        assert.equal(typeof value === "number" ? Number(actual?.source) : actual, value, name);
      }
      // Preserve exact message parity for fixtures with explicit wording.
      if (diagnostic.has("includes") || diagnostic.has("suffix")) expected.message = reply.get("error");
      assert.throws(() => decode(fixture.get("input"), schema, options), expected, name);
    } else {
      const expected = stringifyJson(fixture.get("value"));
      const value = decode(fixture.get("input"), schema, options);
      assert.equal(stringifyJson(value), expected, name);
      assert.equal(stringifyJson(reply.get("value")), expected, name);
      assert.equal(stringifyJson(reply.get("roundtrip")), expected, name);
      assert.equal(encode(value, schema, options), reply.get("text"), name);
    }
  }
  console.log("Draft 0.10: " + draftCases.length + " shared cases passed in both references");
}
