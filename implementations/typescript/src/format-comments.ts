import { Decoder, type DocumentLayout } from "./decoder.js";
import { stringifyJson, type Json, type JsonObject } from "./json.js";
import type { Resolver } from "./schema.js";
import { TacitError } from "./errors.js";
import { type Line } from "./lexer.js";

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

/** Attach a trailing comment to its line or a standalone comment to the next value. */
function* commentAttachments(layout: DocumentLayout) {
  const anchors = [...layout.anchors].sort((a, b) => a[1].start - b[1].start);
  let cursor = 0;
  for (const comment of layout.comments.values()) {
    const owner = comment.commentOwner !== undefined && layout.multilineValues.has(comment.commentOwner)
      ? comment.commentOwner : undefined;
    while (cursor < anchors.length && (owner !== undefined || comment.inlineComment !== undefined
      ? anchors[cursor][1].number < (owner ?? comment.number)
      : anchors[cursor][1].start <= comment.start)) cursor++;
    yield { comment, path: anchors[cursor]?.[0] };
  }
}

/** A comment before a property is a boundary that compact layouts must retain. */
export function commentBoundaries(value: Json, layout: DocumentLayout): WeakMap<JsonObject | Json[], Set<string>> {
  const boundaries = new WeakMap<JsonObject | Json[], Set<string>>();
  for (const { path } of commentAttachments(layout)) {
    if (!path?.startsWith("/")) continue;
    const segments = path.slice(1).split("/").map(key => key.replace(/~1/g, "/").replace(/~0/g, "~"));
    const key = segments.pop()!;
    let parent: Json | undefined = value;
    for (const segment of segments) {
      parent = parent instanceof Map ? parent.get(segment)
        : Array.isArray(parent) ? parent[Number(segment)] : undefined;
    }
    if ((parent instanceof Map && parent.has(key)) || (Array.isArray(parent) && Number(key) < parent.length)) {
      const keys = boundaries.get(parent) ?? new Set<string>();
      keys.add(key);
      boundaries.set(parent, keys);
    }
  }
  return boundaries;
}

/** Reattach each comment before the next value, or at EOF if there is none. */
export function restoreComments(
  output: string, value: Json, source: DocumentLayout, resolver: Resolver,
): string | undefined {
  const target = new Decoder(output, resolver, true);
  try { target.decode(); }
  catch (error) {
    if (error instanceof TacitError) return;
    throw error;
  }

  const lines = output === "\n" ? [] : output.slice(0, -1).split("\n");
  const insertions = new Map<number, string[]>();
  // With comments: true, an existing annotation may already be in the encoded output.
  const generated = new Map<number, string>();
  const reusable = new Map<string, number>();
  for (const { comment, path } of commentAttachments(target.layout!)) {
    const text = content(comment);
    const key = JSON.stringify([path, text]);
    generated.set(comment.number - 1, text);
    reusable.set(key, (reusable.get(key) ?? 0) + 1);
  }
  const expectedComments: string[] = [];
  let previousOffset = -1;
  for (const { comment, path } of commentAttachments(source)) {
    const key = JSON.stringify([path, content(comment)]);
    const copies = reusable.get(key);
    if (copies) {
      reusable.set(key, copies - 1);
      continue;
    }
    const anchor = path === undefined ? undefined : nearestAnchor(path, target.layout!);
    const offset = anchor ? anchor.number - 1 : lines.length;
    if (offset < previousOffset) return;
    previousOffset = offset;
    const bucket = insertions.get(offset) ?? [];
    bucket.push(" ".repeat(anchor?.indent ?? comment.indent) + content(comment));
    insertions.set(offset, bucket);
  }

  const candidateLines = lines.flatMap((line, offset) => {
    const added = insertions.get(offset) ?? [];
    expectedComments.push(...added.map(text => text.trimStart()));
    const existing = generated.get(offset);
    if (existing !== undefined) expectedComments.push(existing);
    return [...added, line];
  });
  const trailing = insertions.get(lines.length) ?? [];
  expectedComments.push(...trailing.map(text => text.trimStart()));
  const candidate = [...candidateLines, ...trailing, ""].join("\n");
  // A comment can turn into literal text if a neighboring value changes layout.
  // Keep the original in that case, or if formatting would alter the decoded value.
  const check = new Decoder(candidate, resolver, true);
  try {
    if (stringifyJson(check.decode()) !== stringifyJson(value)) return;
  } catch (error) {
    if (error instanceof TacitError) return;
    throw error;
  }
  const formattedComments = [...check.layout!.comments.values()].map(content);
  return expectedComments.length === formattedComments.length &&
    expectedComments.every((comment, index) => comment === formattedComments[index]) ? candidate : undefined;
}
