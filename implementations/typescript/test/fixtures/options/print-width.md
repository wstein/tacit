---
{
  "title": "Native printer should use standard Prettier width",
  "schema": "implementations/fixtures/person-edge.schema.json",
  "options": {
    "tacitInlineLists": true,
    "printWidth": 12
  }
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
