---
{
  "title": "Separate structural comments from literal hashes",
  "schema": "examples/person.schema.json",
  "options": {
    "tacitInlineLists": true
  }
}
---

## Input

```tacit
# Profile
name: Anna Schmidt
bio:
    Backend developer.
    # This is part of the biography
    Based in Berlin.
# Tags for search
tags:
    admin
    on call
# EOF
```

## Output

```tacit
# Profile
name Anna Schmidt
bio
  Backend developer.
  # This is part of the biography
  Based in Berlin.
# Tags for search
tags admin "on call"
# EOF
```
