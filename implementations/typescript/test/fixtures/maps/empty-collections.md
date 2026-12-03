---
{
  "title": "Make empty collections explicit",
  "schema": "examples/person.schema.json",
  "options": {
    "tacitCompact": true
  }
}
---

## Input

```tacit
orders
  id 2
  items
meta
```

## Output

```tacit
orders
  id 2
  items []
meta {}
```
