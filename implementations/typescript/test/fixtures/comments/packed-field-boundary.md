---
{
  "title": "Keep a comment between fields when deciding what to pack",
  "schema": "examples/person.schema.json",
  "options": {"tacitCompact": true}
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
