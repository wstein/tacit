# Tacit test tasks

Read PRIMER.md (in this folder) first. Use only PRIMER.md and the files in cases/.
Do not run any code, do not look for or use any Tacit implementation or other folders
on this machine: write every answer by hand, as a human would.

Write your answers into the output folder you were given, one file per task:

1. `shop.tacit`   - cases/shop.json written as Tacit, for schema cases/shop.schema.json.
   Prefer the table form for `items`.
2. `config.tacit` - cases/config.json written as Tacit, for schema cases/config.schema.json.
3. `user.schema.tacit` - the JSON Schema cases/user.schema.json itself written as Tacit.
   The schema for this task is cases/meta.schema.json (a meta-schema: it describes
   JSON Schema documents; follow its $ref to #/$defs/schema).
4. `read.json`    - cases/read.tacit converted to JSON, for schema cases/shop.schema.json.
   Write plain JSON.

Every file must contain only the answer, no explanations or code fences.
When done, also write `notes.md` with at most 5 bullet points: what was unclear or hard
in the primer.

The checked-in read case, its expected result and the archived model results
use English translations of the original German sample strings. The archived
results retain the models' original parsing decisions.
