---
{
  "title": "Compact address continuation",
  "schema": "examples/person.schema.json",
  "options": {
    "tacitCompact": true
  }
}
---

## Input

```tacit
address:
    city Berlin
    zip 10115
    geo:
      lat 52.53
      lon 13.38
```

## Output

```tacit
address city=Berlin zip=10115
  geo lat=52.53 lon=13.38
```
