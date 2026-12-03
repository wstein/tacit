---
{
  "title": "Use schema-declared positions for the address and coordinates",
  "schema": "examples/person.schema.json",
  "options": {"tacitPositional":true}
}
---

## Input

```tacit
address
  zip 10115
  city Berlin
  geo
    lat 52.53
    lon 13.38
```

## Output

```tacit
address 10115 Berlin
  geo 52.53 13.38
```
