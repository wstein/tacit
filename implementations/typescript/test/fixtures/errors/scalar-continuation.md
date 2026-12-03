---
{
  "title": "Reject an object block beneath a scalar",
  "schema": "examples/person.schema.json",
  "status": "error"
}
---

## Input

```tacit
age: 34
  score 98.5
```

## Diagnostic

```text
line 1: value and indented block
```
