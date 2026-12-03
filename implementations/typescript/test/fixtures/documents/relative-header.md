---
{
  "title": "Resolve the header relative to the document",
  "schema": "examples/person.schema.json",
  "filepath": "examples/virtual.tacit"
}
---

## Input

```tacit
$schema: "person.schema.json"
address:
    zip: 10115
```

## Output

```tacit
$schema person.schema.json
address
  zip 10115
```
