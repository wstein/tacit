import type { SyntaxData } from "./tacit-generation-model.ts";

export const escapeRange = (point: number) => point > 0xffff
  ? `\\u{${point.toString(16)}}` : "\\u" + point.toString(16).padStart(4, "0");
export const regexpRanges = (ranges: [number, number][]) => ranges.map(([first, last]) =>
  first === last ? escapeRange(first) : `${escapeRange(first)}-${escapeRange(last)}`).join("");
export const bracketChars = (syntax: SyntaxData) => syntax.bracketDelimiters + syntax.conditionalSeparators;
export const regexpCharacters = (characters: string) =>
  [...characters].map(character => /[\[\]\\^\-]/.test(character) ? "\\" + character : character).join("");
