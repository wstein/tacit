import { Decoder, type DocumentLayout } from "./decoder.js";
import { stringifyJson, type Json } from "./json.js";
import type { Resolver } from "./schema.js";
import { TacitError, type Line } from "./syntax.js";

const content = (line: Line) => line.raw.slice(line.indent);

function nearestAnchor(path: string, layout: DocumentLayout): Line | undefined {
  for (;;) {
    const line = layout.anchors.get(path);
    if (line) return line;
    const separator = path.lastIndexOf("/");
    if (separator < 0) return;
    path = path.slice(0, separator);
  }
}

/** Reattach each comment before the next value, or at EOF if there is none. */
export function restoreComments(
  original: string, output: string, value: Json, source: DocumentLayout, resolver: Resolver,
): string {
  const target = new Decoder(output, resolver, true);
  try { target.decode(); }
  catch (error) {
    if (error instanceof TacitError) return original;
    throw error;
  }

  const anchors = [...source.anchors].sort((a, b) => a[1].number - b[1].number);
  const lines = output === "\n" ? [] : output.slice(0, -1).split("\n");
  const insertions = new Map<number, string[]>();
  let cursor = 0;
  let previousOffset = -1;
  for (const comment of source.comments.values()) {
    while (cursor < anchors.length && anchors[cursor][1].number <= comment.number) cursor++;
    const next = anchors[cursor];
    const anchor = next && nearestAnchor(next[0], target.layout!);
    const offset = anchor ? anchor.number - 1 : lines.length;
    if (offset < previousOffset) return original;
    previousOffset = offset;
    const bucket = insertions.get(offset) ?? [];
    bucket.push(" ".repeat(anchor?.indent ?? comment.indent) + content(comment));
    insertions.set(offset, bucket);
  }

  const candidate = [...lines.flatMap((line, offset) => [...insertions.get(offset) ?? [], line]),
    ...insertions.get(lines.length) ?? [], ""].join("\n");
  // A comment can turn into literal text if a neighboring value changes layout.
  // Keep the original in that case, or if formatting would alter the decoded value.
  const check = new Decoder(candidate, resolver, true);
  try {
    if (stringifyJson(check.decode()) !== stringifyJson(value)) return original;
  } catch (error) {
    if (error instanceof TacitError) return original;
    throw error;
  }
  const originalComments = [...source.comments.values()].map(content);
  const formattedComments = [...check.layout!.comments.values()].map(content);
  return originalComments.length === formattedComments.length &&
    originalComments.every((comment, index) => comment === formattedComments[index]) ? candidate : original;
}
