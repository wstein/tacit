/** Check portable restrictions after native Unicode-mode syntax validation. */
export function outsidePortablePattern(pattern: string): string | undefined {
  if ([...pattern].length > 4096) return "pattern exceeds 4096 characters";
  let inClass = false;
  let depth = 0;
  for (let index = 0; index < pattern.length; index++) {
    const character = pattern[index];
    if (character === "\\") {
      const escape = pattern[++index];
      if (escape === "p" || escape === "P") return "Unicode property escapes are unsupported";
      if (!inClass && (escape === "k" || /^[1-9]$/.test(escape))) return "backreferences are unsupported";
      if (escape === "u") {
        const digits = /^(?:\{([0-9a-f]+)\}|([0-9a-f]{4}))/i.exec(pattern.slice(index + 1));
        const point = digits ? Number.parseInt(digits[1] ?? digits[2], 16) : NaN;
        if (point >= 0xd800 && point <= 0xdfff) return "surrogate code units are unsupported";
        if (digits) index += digits[0].length;
      }
      continue;
    }
    if (character === "[" && !inClass) inClass = true;
    else if (character === "]" && inClass) inClass = false;
    else if (!inClass) {
      if (character === "(") {
        if (pattern[index + 1] === "?" && pattern[index + 2] !== ":") return "unsupported group extension";
        if (++depth > 64) return "group nesting exceeds 64 levels";
      } else if (character === ")") {
        depth--;
      } else if (character === "{") {
        const repeat = /^\{(\d+)(?:,(\d*))?\}/.exec(pattern.slice(index));
        if (repeat && [repeat[1], repeat[2]].some(count => count && BigInt(count) > 65_535n)) {
          return "repetition count exceeds 65,535";
        }
      }
    }
  }
}
