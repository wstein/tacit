# Tacit in 5 minutes

Tacit is a text format for JSON data. It is always read together with a JSON Schema:
the schema says which type each value has, so the text is low-punctuation: punctuation only where it would otherwise be ambiguous.
Nesting is done by indentation (2 spaces per level).

## Objects
```
name Anna Schmidt        <- key, one space, value (rest of the line, spaces allowed)
age 34
address                  <- key alone + indented block = nested object
  city Berlin
  zip 10115              <- schema says string, so 10115 stays the string "10115"
```
A colon after the key is optional: `name: Anna` means the same as `name Anna`.
A key alone with nothing indented under it means an empty value: `{}`, `[]` or `""`
(whichever of object, array, string the schema allows first, in that order).

## Scalars
- `true`, `false`, numbers and `null` are written as in JSON, but only count as such
  where the schema allows that type. In a string-only field `null`, `42`, `true` are just text.
- Strings are written raw. Use a JSON string in double quotes ONLY when the raw form
  would be misread:
  - empty string `""`, leading/trailing spaces, tabs or other control characters
  - starts with `"`, or is `-` or starts with `- `
  - looks like `null`/`true`/`false`/a number AND the schema also allows that type
  - starts with `[` or `{` and the schema also allows an object or array
  - in a table cell or list line: starts with `#`, or (cells only) contains two spaces in a row
  - keys: quote keys that are empty, contain spaces, start with `"` or `#`, or are `-`
- Numbers keep their form: `1.0` stays `1.0`.

## Multi-line text
Key alone, text lines indented under it. Blank lines inside are kept.
```
note
  First line.

  Second paragraph.
```
(Only where the field is string-only. A last line starting with `#` is not allowed in a text
block; use a quoted JSON string with \n instead.)

## Arrays
- Array of scalars: one value per line.
```
tags
  admin
  on call
```
- Array of objects: objects one after another, separated by a blank line.
```
orders
  id 1
  total 19.9

  id 2
  total 5
```
- Or, if all objects have the same keys and only scalar values: a table, columns separated
  by 2 or more spaces (aligning them is nice but optional).
```
orders
  id  total
  1   19.9
  2   5
```
- Array of arrays of scalars: one row per inner array, cells separated by 2+ spaces.
```
matrix
  1  2  3
  4  5  6
```
- `- ` list markers are needed where a block could also be read as an object: when the
  schema of the array allows objects too, or has no type at all, and for deeper nesting.
  `- value` is an inline item; `-` alone has its item as an indented block below.
```
extra
  - 1
  - text
  -
    key value
```
  Where items may be objects but not strings (e.g. `allOf`: object or boolean), an object
  may start on the marker line: `- type string` then further keys indented to align with it.

## No type in the schema
A value whose schema has no `type` (e.g. `{}`) can be anything; then the shape decides:
value on the line = scalar, indented key lines = object, indented `- ` lines = array.

## Comments
A line whose first non-space character is `#` is a comment and is ignored
(whole lines only; `key a # b` has the value `a # b`).
Exception: inside a multi-line text block, `#` lines are text.

## Escape hatch
Where the schema allows a container, a value may be written as inline JSON: `extra {"a":1}`.
Use it only when nothing else works.
