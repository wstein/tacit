---
{
  "title": "Orders with a shared header and nested item tables",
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
  # Packed separately
  items
    sku A-1
    qty 2

    sku B-7
    qty 1

  # No items
  id 2
  total 5
  items
```

## Output

```tacit
orders
  id  total  note
  1   19.9   "gift wrap"
    # Packed separately
    items
      sku  qty
      A-1  2
      B-7  1

  # No items
  2   5
    items []
```
