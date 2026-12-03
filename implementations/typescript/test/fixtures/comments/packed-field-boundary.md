---
{
  "title": "Keep a comment between fields when deciding what to pack",
  "schema": "examples/person.schema.json",
  "options": {"tacitCompact": true},
  "status": "todo",
  "reason": "The current adapter reattaches the zip comment before the shared address line after packing."
}
---

## Input

```tacit
address
  city Berlin
  # Postal code used for routing
  zip 10115
  geo
    lat 52.53
    lon 13.38
```

## Output

```tacit
address
  city Berlin
  # Postal code used for routing
  zip 10115
  geo lat=52.53 lon=13.38
```
