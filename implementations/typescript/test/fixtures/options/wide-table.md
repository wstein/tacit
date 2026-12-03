---
{
  "title": "Use grouped records when a table exceeds the target width",
  "schema": "examples/person.schema.json",
  "options": {"tacitTables": true, "printWidth": 18},
  "status": "todo",
  "reason": "The current adapter prints eligible tables regardless of standard Prettier width."
}
---

## Input

```tacit
points
  sku short
  qty 1

  sku longest sample
  qty 2
```

## Output

```tacit
points
  sku short
  qty 1

  sku longest sample
  qty 2
```
