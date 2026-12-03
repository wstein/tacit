---
{
  "title": "Native printer should use standard Prettier width",
  "schema": "examples/person.schema.json",
  "options": {
    "tacitInlineLists": true,
    "printWidth": 12
  },
  "status": "todo",
  "reason": "The current Prettier adapter expects tacitListWidth to wrap flat arrays."
}
---

## Input

```tacit
nums 11 22 33 44 55 66
```

## Output

```tacit
nums
  11 22 33
  44 55 66
```
