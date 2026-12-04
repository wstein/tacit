import metaLightSchema from "../implementations/typescript/assets/meta_light.schema.json" with { type: "json" };
import readablePreset from "../examples/readable.format.json" with { type: "json" };
import { FormatConfig, parseJson } from "../implementations/typescript/src/codec.ts";
import { createPlayground } from "../implementations/typescript/src/playground.ts";

const readable = new FormatConfig(parseJson(JSON.stringify(readablePreset)));
const runPlayground = createPlayground(readable, parseJson(JSON.stringify(metaLightSchema)));

self.addEventListener("message", ({ data: { id, cursor, ...request } }) => {
  let suggestions;
  try {
    if (cursor !== undefined) suggestions = runPlayground.complete(request, cursor);
    self.postMessage({ id, ...suggestions !== undefined && { suggestions }, ...runPlayground.inspect(request) });
  } catch (error) {
    self.postMessage({ id, ...suggestions !== undefined && { suggestions }, error: error instanceof Error ? error.message : String(error) });
  }
});
