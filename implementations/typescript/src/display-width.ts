import { emoji, emojiCharacter, modifier, modifierBase, pictographic, spacing, wide, zero } from "./generated-width.js";

type Ranges = readonly (readonly [number, number])[];

function contains(ranges: Ranges, point: number): boolean {
  let left = 0;
  let right = ranges.length;
  while (left < right) {
    const mid = Math.floor((left + right) / 2);
    const [first, last] = ranges[mid];
    if (point < first) right = mid;
    else if (point > last) left = mid + 1;
    else return true;
  }
  return false;
}

export function displayWidth(text: string): number {
  let total = 0;
  let last = 0;
  let base = -1;
  let joinNext = false;
  let regional = false;
  let keycapState = 0;
  let previous = -1;

  for (const character of text) {
    const point = character.codePointAt(0)!;
    const indicator = point >= 0x1f1e6 && point <= 0x1f1ff;
    const keycap = point === 0x20e3 && keycapState > 0;
    const keycapBase = point === 0x23 || point === 0x2a || (point >= 0x30 && point <= 0x39);

    if (point === 0xfe0e || point === 0xfe0f || keycap) {
      if (last > 0 && (point !== 0xfe0f || contains(emojiCharacter, previous))) {
        const adjusted = point === 0xfe0e ? 1 : 2;
        total += adjusted - last;
        last = adjusted;
      }
    } else if (!contains(zero, point) && !(contains(modifier, point) && contains(modifierBase, previous))) {
      const suppress = (joinNext && contains(pictographic, point)) || (regional && indicator);
      last = suppress ? 0
        : contains(spacing, point) ? 1
        : indicator || contains(emoji, point) || contains(wide, point) ? 2 : 1;
      total += last;
      base = point;
    }

    previous = point;
    joinNext = point === 0x200d && base !== -1;
    regional = indicator && !regional;
    keycapState = keycapBase ? 1 : point === 0xfe0f && keycapState === 1 ? 2 : 0;
  }
  return total;
}
