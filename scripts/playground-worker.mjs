import { runPlayground } from "../implementations/typescript/src/playground.ts";

self.addEventListener("message", ({ data: { id, ...request } }) => {
  try {
    self.postMessage({ id, result: runPlayground(request) });
  } catch (error) {
    self.postMessage({ id, error: error instanceof Error ? error.message : String(error) });
  }
});
