import type { UnicodeWidthData } from "./tacit-generation-unicode.ts";
import type { Decisions } from "./tacit-generation-fixtures.ts";

export type Setting = {
  tier: "core" | "formatter";
  type: "string" | "boolean" | "integer";
  enum?: string[];
  default?: string | boolean;
  minimum?: number;
  maximum?: number;
  description: string;
};

export type FormatOptions = {
  profiles: string[];
  defaultProfile: string;
  settings: Record<string, Setting>;
  layouts: Record<string, string>;
  localSettings: string[];
};

export type SyntaxData = {
  whiteSpace: [number, number][];
  controls: [number, number][];
  bom: number;
  bracketDelimiters: string;
  conditionalSeparators: string;
  schemaTypes: string[];
  schemaForms: string[];
};

export type Model = { annotations: Record<string, unknown>; metaLightTemplate: string; format: FormatOptions; syntax: SyntaxData; decisions: Decisions; grammar: string; unicodeWidth: UnicodeWidthData };
export type Artifact = { path: string; text: string; region?: string };
export type Renderer = (model: Model) => Artifact[];
