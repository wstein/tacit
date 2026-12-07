import { displayWidth } from "./display-width.js";
import { pad } from "./render.js";

export function alignTableRows(rows: string[][], indent: number): string[] {
  const widths: number[] = [];
  const measured = rows.map(row => row.map((text, index) => {
    const width = displayWidth(text);
    widths[index] = Math.max(widths[index] ?? 0, width);
    return width;
  }));
  return rows.map((row, i) => pad(indent) + row.map((text, j) =>
    j === row.length - 1 ? text : text + pad(widths[j] - measured[i][j])).join("  "));
}
