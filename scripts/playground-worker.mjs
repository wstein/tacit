import readablePreset from "../examples/readable.format.json" with { type: "json" };
import { FormatConfig, parseJson } from "../implementations/typescript/src/codec.ts";
import { runPlayground } from "../implementations/typescript/src/playground.ts";

const readable = new FormatConfig(parseJson(JSON.stringify(readablePreset)));

self.addEventListener("message", ({ data: { id, ...request } }) => {
  try {
    self.postMessage({ id, result: runPlayground(request, readable) });
  } catch (error) {
    self.postMessage({ id, error: error instanceof Error ? error.message : String(error) });
  }
});
