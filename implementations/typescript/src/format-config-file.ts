import { readFileSync } from "node:fs";
import { FormatConfig } from "./format-config.js";
import { parseJson } from "./json.js";

export function loadFormatConfig(path: string): FormatConfig {
  return new FormatConfig(parseJson(readFileSync(path, "utf8")));
}
