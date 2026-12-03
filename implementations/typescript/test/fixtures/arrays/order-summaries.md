---
{
  "title": "Packed orders with nested item tables",
  "schema": "examples/person.schema.json",
  "options": {
    "tacitCompact": true,
    "tacitTables": true
  }
}
---

## Input

```tacit
orders
  id 1
  total 19.9
  note gift wrap
  items
    sku A-1
    qty 2

    sku B-7
    qty 1

  id 2
  total 5
  items
```

## Output

```tacit
orders
  id=1 total=19.9 note="gift wrap"
    items
      sku  qty
      A-1  2
      B-7  1

  id=2 total=5
    items []
```
