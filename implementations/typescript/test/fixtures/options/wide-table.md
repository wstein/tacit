---
{
  "title": "Use grouped records when a table exceeds the target width",
  "schema": "examples/person.schema.json",
  "options": {"tacitTables": true, "printWidth": 18}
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
