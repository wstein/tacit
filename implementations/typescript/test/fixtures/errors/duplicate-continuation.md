---
{
  "title": "Reject duplicate keys across a map continuation",
  "schema": "examples/person.schema.json",
  "status": "error"
}
---

## Input

```tacit
address city=Berlin zip=10115
  city Bonn
```

## Diagnostic

```text
line 2: duplicate key "city"
```
