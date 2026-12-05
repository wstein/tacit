import { FormatConfig, localPositionalFormat } from "./format-config.js";
import { loadFormatConfig } from "./format-config-file.js";
import { resolve } from "node:path";
import { doc, type Plugin } from "prettier";
import { Decoder, type DocumentLayout } from "./decoder.js";
import { Encoder, type EncodeOptions } from "./encoder.js";
import { commentBoundaries, restoreComments } from "./format-comments.js";
import { schemaReference, type Json } from "./index.js";
import { Resolver } from "./schema.js";
import { loadReference, loadRegistry, loadSchema, metaLight } from "./schema-files.js";

interface Document {
  source: string;
  value: Json;
  layout: DocumentLayout;
  resolver: Resolver;
  schemaRef?: string;
}

function encodeOptions(flags: TacitPrettierOptions, width: number, resolver: Resolver, ref?: string): EncodeOptions {
  const sidecar = flags.tacitFormatConfig ? loadFormatConfig(flags.tacitFormatConfig) : undefined;
  const formatConfig = flags.tacitSchemaFormat ? FormatConfig.fromSchema(resolver.root, sidecar) : sidecar;
  const compact = flags.tacitCompact || (formatConfig?.profile === "compact");
  return {
    formatConfig: sidecar, schemaFormat: flags.tacitSchemaFormat, positional: flags.tacitPositional,
    tables: flags.tacitTables, comments: flags.tacitComments,
    compact,
    markers: flags.tacitMarkers,
    inlineLists: flags.tacitInlineLists,
    inlineMaps: flags.tacitInlineMaps,
    listWidth: flags.tacitListWidth ?? ((flags.tacitInlineLists ?? formatConfig?.inlineLists) || compact ? width : undefined),
    schemaRef: ref,
  };
}

export interface TacitPrettierOptions {
  tacitSchema?: string;
  tacitFormatConfig?: string;
  tacitSchemaFormat?: boolean;
  tacitPositional?: boolean;
  tacitRegistry?: string;
  tacitDraft?: string;
  tacitTables?: boolean;
  tacitComments?: boolean;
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
    tacitPositional: { type: "boolean", category, description: "Use schema-declared positional fields when their order matches the data." },
    tacitSchemaFormat: { type: "boolean", category, description: "Use x-tacit-format hints from the schema.", default: false },
    tacitFormatConfig: { type: "path", category, description: "Formatting sidecar path, relative to the working directory." },
    tacitSchema: { type: "path", category, description: "Schema path for Tacit documents, relative to the working directory." },
    tacitRegistry: { type: "path", category, description: "Directory of registry schemas, relative to the working directory." },
    tacitDraft: { type: "string", category, description: "Default JSON Schema draft for Tacit reference resolution." },
    tacitMarkers: { type: "boolean", category, description: "Use markers for object arrays that are not formatted as tables." },
    tacitCompact: { type: "boolean", category, description: "Use compact layouts with explicit empty collections and quoted multiword cells.", default: false },
    tacitTables: { type: "boolean", category, description: "Render eligible object arrays as tables." },
    tacitComments: { type: "boolean", category, description: "Emit comments from schema titles and descriptions." },
    tacitInlineLists: { type: "boolean", category, description: "Render eligible lists inline." },
    tacitListWidth: { type: "int", category, description: "Maximum display width for wrapped scalar lists." },
    tacitInlineMaps: { type: "boolean", category, description: "Render eligible maps inline." },
  },
  parsers: {
    tacit: {
      astFormat: "tacit-document",
      locStart: () => 0,
      locEnd: node => node.source.length,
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
        const resolver = new Resolver(schema, settings.registry, settings.draft, flags.tacitSchemaFormat ? localPositionalFormat : undefined);
        const decoder = new Decoder(text, resolver, true);
        return { source: text, value: decoder.decode(), layout: decoder.layout!, resolver, schemaRef: ref };
      },
    },
  },
  printers: {
    "tacit-document": {
      print(path, options) {
        const { source, value, layout, resolver, schemaRef } = path.node;
        const settings = encodeOptions(options as typeof options & TacitPrettierOptions, options.printWidth, resolver, schemaRef);
        const encoded = new Encoder(resolver, settings, {
          hasSourceComments: layout.comments.size > 0,
          commentBoundaries: commentBoundaries(value, layout),
          printWidth: options.printWidth,
        }).encode(value);
        const output = layout.comments.size ? (restoreComments(encoded, value, layout, resolver) ?? source) : encoded;
        return doc.builders.join(doc.builders.literalline, output.split("\n"));
      },
    },
  },
};

export default plugin;
