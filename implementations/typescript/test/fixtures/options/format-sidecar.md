---
{
  "title": "A formatting sidecar chooses layouts per path",
  "schema": "examples/person.schema.json",
  "options": {"tacitFormatConfig":"../../examples/person.format.json"}
}
---

## Input

```tacit
orders
  id 2
  items
points
  sku A
  qty 1

  sku B
  qty 2
matrix
  1  2
  3  4
```

## Output

```tacit
orders
  id 2
  items []
points
  sku  qty
  A    1
  B    2
matrix
  1  2
  3  4
```
