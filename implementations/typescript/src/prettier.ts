import { resolve } from "node:path";
import type { Plugin } from "prettier";
import { format, schemaReference } from "./index.js";
import { loadReference, loadRegistry, loadSchema, metaLight } from "./schema-files.js";

interface Document {
  end: number;
  output: string;
}

export interface TacitPrettierOptions {
  tacitSchema?: string;
  tacitRegistry?: string;
  tacitDraft?: string;
  tacitTables?: boolean;
  tacitCompact?: boolean;
  tacitMarkers?: boolean;
  tacitInlineLists?: boolean;
  tacitInlineMaps?: boolean;
  tacitListWidth?: number;
}

const category = "Tacit";

const plugin: Plugin<Document> = {
  languages: [{ name: "Tacit", parsers: ["tacit"], extensions: [".tacit"] }],
  options: {
    tacitSchema: { type: "path", category, description: "Schema path for Tacit documents, relative to the working directory." },
    tacitRegistry: { type: "path", category, description: "Directory of registry schemas, relative to the working directory." },
    tacitDraft: { type: "string", category, description: "Default JSON Schema draft for Tacit reference resolution." },
    tacitMarkers: { type: "boolean", category, description: "Use markers for object arrays that are not formatted as tables.", default: false },
    tacitCompact: { type: "boolean", category, description: "Use compact layouts with explicit empty collections and quoted multiword cells.", default: false },
    tacitTables: { type: "boolean", category, description: "Render eligible object arrays as tables.", default: false },
    tacitInlineLists: { type: "boolean", category, description: "Render eligible lists inline.", default: false },
    tacitListWidth: { type: "int", category, description: "Maximum display width for wrapped scalar lists." },
    tacitInlineMaps: { type: "boolean", category, description: "Render eligible maps inline.", default: false },
  },
  parsers: {
    tacit: {
      astFormat: "tacit-document",
      locStart: () => 0,
      locEnd: node => node.end,
      parse(text, options) {
        const flags = options as typeof options & TacitPrettierOptions;
        const settings = { draft: flags.tacitDraft, registry: flags.tacitRegistry ? loadRegistry(flags.tacitRegistry) : [] };
        const ref = schemaReference(text);
        // Prettier's anonymous stdin and API calls resolve relative headers from cwd.
        const document = resolve(options.filepath || "stdin.tacit");
        const schema = flags.tacitSchema ? loadSchema(flags.tacitSchema, settings)
          : ref !== undefined ? loadReference(ref, document, settings)
          : document.endsWith(".schema.tacit") ? metaLight()
          : undefined;
        if (schema === undefined) {
          throw new Error("Tacit requires a $schema header or the tacitSchema option.");
        }
        const output = format(text, schema, {
          ...settings,
          tables: flags.tacitTables,
          compact: flags.tacitCompact,
          markers: flags.tacitMarkers,
          inlineLists: flags.tacitInlineLists,
          inlineMaps: flags.tacitInlineMaps,
          listWidth: flags.tacitListWidth,
          preserveComments: true,
        });
        return { end: text.length, output };
      },
    },
  },
  printers: {
    "tacit-document": { print: path => path.node.output },
  },
};

export default plugin;
