# Draft 0.8 LLM benchmark pilot

The pilot crosses Person, Catalog, and Dispatch with three styles, two directions,
and independent switches for tables and schema comments. It also compares pretty and compact JSON, block
YAML, and XML using the W3C JSON-to-XML mapping. It produces 96 independent
prompts. Dispatch is a larger synthetic logistics ledger with three depots,
six routes, twelve shipments and 48 scans. It exercises deep continuations,
positional addresses, mixed lists, nullable amounts, leading-zero identifiers,
and a revision above JavaScript's safe integer range. The original
experiment and its archived responses remain in the parent directory.

From the repository root, build the TypeScript reference and prepare a
fresh workspace outside the checkout.

```sh
python3 -m pip install -r experiments/llm/draft-08/requirements.txt
npm --prefix experiments/llm/draft-08 ci
npm --prefix implementations/typescript ci
npm --prefix implementations/typescript run build
node experiments/llm/draft-08/pilot.mjs prepare /tmp/tacit-pilot
node experiments/llm/draft-08/pilot.mjs smoke /tmp/tacit-pilot
```

The [Draft 0.8 primer](PRIMER.md) is supplied with each Tacit prompt. It
stays pinned for comparisons and predates Draft 0.9 JSON input, positional
comma separators, and Boolean aliases.
The harness enforces an 800-token ceiling with the pinned offline tokenizer.

The smoke test scores reference answers. For a model run, submit only one
file from `prompts/` per independent session. Keep `manifest.json`
private because it contains the expected results. Save each response as
`<prompt basename>.txt` in a directory per model and repetition, then run:

```sh
node experiments/llm/draft-08/pilot.mjs score /tmp/tacit-pilot /tmp/model-run
```

Report the exact model ID, repetition count, sampling settings and
formatter revision. Start with Haiku, Sonnet and Opus and add at least
one model from a different vendor. Compare each direction, style, and
comment setting separately. Use fresh fixtures for scored conclusions
because the pilot fixtures are published with the harness. Catalog has no positional
fields, so its positional arm serves as a control for the compact arm.
Use the same formatter revision to prepare and score the run. Give every model the
same schema in every condition and the same format primer within each
format. Compare the plain Tacit arms directly with the baseline arms.
The commented Tacit arms measure the separate effect of schema comments.

All read tasks output JSON. Reading JSON therefore serves as a copy or
normalization control rather than a format conversion. XML results apply
to the W3C mapping, since schema-specific XML vocabularies can have very
different sizes. The YAML baseline uses block layout and JSON-compatible
scalars. Full prompt token totals include the format-specific instructions. The
plain styles leave tables off, matching the Playground default. The
`-tables` styles enable tables where the encoder can use them.

The scorer distinguishes missing answers, parse errors and incorrect
data and reports up to 20 differing JSON Pointer paths. It accepts a
single outer Markdown fence and retains the raw response for inspection.
It ignores JSON object order but retains array order, types, and
number spellings. Writing also reports an exact canonical-layout match.
This is stricter than style adherence: a different valid layout can still
follow the requested style. Inspect such answers before drawing style
conclusions. Pilot results are harness checks only.

## Token efficiency

Save provider-reported usage in `usage.json` alongside the responses.
Use one entry per prompt, including attempts with incorrect or malformed
responses. Use total input tokens including any cached input, and keep the
provider's convention for output tokens consistent across the run.

```json
{
  "person-readable-plain-read": { "inputTokens": 1200, "outputTokens": 85 }
}
```

The report totals input and output tokens separately by direction, style,
and comment setting. It divides total measured tokens by the number of
correct measured answers, so failed attempts count toward the cost.
A group with zero correct measured answers reports `null` for that ratio.
Check measured coverage before comparing groups. For cross-model
comparisons, report the provider and model ID alongside the counts.

Reference document sizes and response sizes are also reported in UTF-8
bytes. Provider token counts require real usage data, so a smoke run has
no measured provider tokens. The pinned `o200k_base` tokenizer separately
counts document, JSON source, full prompt, and response-document tokens
offline. Use its document-only counts to compare representations without
primer or schema overhead. Full provider usage includes that overhead.
Offline counts use a common tokenizer and can differ from provider billing.

## Optional model runner

The runner supports endpoints that implement the OpenAI Chat Completions
request and response format. Set `TACIT_BENCHMARK_ENDPOINT` to the full
completion URL and `TACIT_BENCHMARK_API_KEY` through your environment
when authentication is required. Each selected prompt is sent separately
to that endpoint. Specify the exact model ID and use a separate output
directory per repetition.

```sh
node experiments/llm/draft-08/run.mjs /tmp/tacit-pilot /tmp/model-run MODEL_ID \
  dispatch-positional-plain-read dispatch-yaml-block-read
node experiments/llm/draft-08/pilot.mjs score /tmp/tacit-pilot /tmp/model-run
```

Omit the case IDs to run the full matrix. An interrupted run can resume
with the same arguments. The runner records its settings, preserves the
raw answer, and records token usage when returned by the endpoint. Use
the manual path for APIs that do not support this protocol. The runner
retries HTTP 429 and 5xx three times with backoff and honors Retry-After
up to a minute.
