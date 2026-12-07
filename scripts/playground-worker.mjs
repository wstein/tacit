import metaLightSchema from "../implementations/typescript/assets/meta_light.schema.json" with { type: "json" };
import readablePreset from "../examples/readable.format.json" with { type: "json" };
import { FormatConfig, parseJson, TacitError } from "../implementations/typescript/src/codec.ts";
import { SchemaError } from "../implementations/typescript/src/schema.ts";
import { createPlayground, loadConformanceCase, PlaygroundSchemaError } from "../implementations/typescript/src/playground.ts";

const readable = new FormatConfig(parseJson(JSON.stringify(readablePreset)));
const runPlayground = createPlayground(readable, parseJson(JSON.stringify(metaLightSchema)));

self.addEventListener("message", ({ data: { id, kind, cursor, json, slug, layoutField, layoutValue, showSchemaLayout, ...request } }) => {
  let layoutInfo;
  try {
    if (kind === "load-case") {
      self.postMessage({ id, loadedCase: loadConformanceCase(json, slug) });
      return;
    }
    if (kind === "complete") {
      self.postMessage({ id, suggestions: runPlayground.complete(request, cursor) });
      return;
    }
    if (kind === "edit-layout") {
      const schema = runPlayground.editSchemaLayout(request.schema, request.schemaSyntax, layoutField, layoutValue);
      self.postMessage({ id, schema });
      return;
    }
    if (showSchemaLayout) layoutInfo = { schemaLayout: runPlayground.schemaLayout(request.schema, request.schemaSyntax) };
    self.postMessage({ id, ...layoutInfo, ...runPlayground.inspect(request) });
  } catch (error) {
    self.postMessage({
      id, ...layoutInfo, error: error instanceof Error ? error.message : String(error),
      ...((error instanceof PlaygroundSchemaError || error instanceof SchemaError) && { schemaError: true }),
      ...(error instanceof SchemaError && { schemaPointer: error.schemaPointer }),
      ...(error instanceof TacitError && error.line !== undefined && { line: error.line }),
    });
  }
});
