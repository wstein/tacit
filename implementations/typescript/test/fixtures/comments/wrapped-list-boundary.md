---
{
  "title": "Keep a comment before its item when wrapping numbers",
  "schema": "implementations/fixtures/person-edge.schema.json",
  "options": {"tacitInlineLists": true, "printWidth": 20}
}
---

## Input

```tacit
nums
    1
    2
    # Group two
    3
    4
```

## Output

```tacit
nums
  1 2
  # Group two
  3 4
```
