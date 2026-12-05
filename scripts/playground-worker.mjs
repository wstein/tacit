import { TacitError } from "../implementations/typescript/src/syntax.ts";
import metaLightSchema from "../implementations/typescript/assets/meta_light.schema.json" with { type: "json" };
import readablePreset from "../examples/readable.format.json" with { type: "json" };
import { FormatConfig, parseJson } from "../implementations/typescript/src/codec.ts";
import { createPlayground, PlaygroundSchemaError } from "../implementations/typescript/src/playground.ts";

const readable = new FormatConfig(parseJson(JSON.stringify(readablePreset)));
const runPlayground = createPlayground(readable, parseJson(JSON.stringify(metaLightSchema)));

self.addEventListener("message", ({ data: { id, kind, cursor, ...request } }) => {
  try {
    if (kind === "complete") {
      self.postMessage({ id, suggestions: runPlayground.complete(request, cursor) });
      return;
    }
    self.postMessage({ id, ...runPlayground.inspect(request) });
  } catch (error) {
    self.postMessage({
      id, error: error instanceof Error ? error.message : String(error),
      ...(error instanceof PlaygroundSchemaError && { schemaError: true }),
      ...(error instanceof TacitError && error.line !== undefined && { line: error.line }),
    });
  }
});
