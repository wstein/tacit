---
{
  "title": "Tables take precedence over markers",
  "schema": "examples/person.schema.json",
  "options": {
    "tacitCompact": true,
    "tacitTables": true,
    "tacitMarkers": true
  }
}
---

## Input

```tacit
orders
  id 1
  items
    sku A-1
    qty 2

  id 2
  items
points
  sku X-1
  qty 10

  sku Y 2
  qty 3
```

## Output

```tacit
orders
  - id 1
    items
      sku  qty
      A-1  2
  - id 2
    items []
points
  sku    qty
  X-1    10
  "Y 2"  3
```
