---
{
  "title": "Protect strings that look like assignments or numbers",
  "schema": "examples/person.schema.json",
  "options": {
    "tacitInlineLists": true
  }
}
---

## Input

```tacit
meta "source=import version=3"
mixed
  text
  42
  "42"
```

## Output

```tacit
meta "source=import version=3"
mixed text 42 "42"
```
