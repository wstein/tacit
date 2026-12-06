export class TacitError extends Error {
  constructor(message: string, readonly line?: number, readonly kind: "syntax" | "type" = "syntax", readonly column?: number) {
    super(line === undefined ? message : `line ${line}: ${message}`);
  }
}
