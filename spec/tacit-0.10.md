# Tacit Draft 0.10 — Specification

[Draft 0.8 archive](tacit-0.8.md) · [Archived plain-text draft](tacit-0.8.txt)

Dec 3, 2026 · @Werner Stein

<a id="section-1"></a>

## 1 Purpose and terminology

Tacit is a text representation for JSON values. Tacit values use a JSON Schema to supply types, so their text needs little punctuation. Indentation provides grouping and values appear without quotation marks. A Tacit document cannot be read unambiguously without its effective schema.

Tacit uses punctuation only where the text would otherwise be ambiguous. Keys, values and indentation suffice in most cases. The full inventory is:

```text
Symbol      Meaning               When used
"…"         Quoted string (JSON)  Strings and keys that would be read differently in raw form (Section 6)
"- "        List marker           When an array would otherwise look like an object. Optional elsewhere (Section 5)
#           Comment line          Comments and annotations only
[…] {…}     Bracketed containers Lists and maps on one line (Section 4)
:           Optional key separator After an object key or $schema before the usual space
=           Map assignment        Explicit key=value pairs on a single line (Section 5.6)
```

There are also two words: null, where the schema allows it, and the $schema header. One or more ASCII spaces separate a key from its value, optionally preceded by a colon. Two or more spaces separate cells on table and row lines.

Section links use `section-` followed by all components of the section number joined with hyphens, such as `section-5-8` or `section-5-8-1` for a deeper subsection. Unnumbered headings use a fixed name after their parent section number, such as `section-4-bracketed-containers`.

Status: Draft 0.10. This proposal keeps the stable section anchors used by Draft 0.8. The released Draft 0.8 text remains archived at [spec/tacit-0.8.md](tacit-0.8.md); its URL and rules match the `v0.8.0` tag. The [shared conformance corpus](../docs/conformance/index.md) exercises the current draft, including the post-release changes described here. The decision tables summarize how those rules apply to representative inputs.

Goal: For every schema S and every JSON value v that the encoder accepts under S, decode(encode(v, S), S) = v. Equality means identical types, values and key order.

<a id="section-1-changes"></a>

### Changes carried forward from Draft 0.8

- Breaking: Comma followed by a space outside quotes now selects comma
  mode in keyed inline scalar lists. Quote literal leading or trailing
  commas. For example, tags Berlin, is now an error.
- Breaking in v0.8.0: Bracketed Tacit replaced inline JSON objects and arrays. The post-release JSON input rules are in Sections 4 and 7.
- Positional objects accept a prefix of declared fields followed by named assignments.
- Subschema shorthand supports references and named schema keywords.
- Breaking: Bare inline map values containing = now require quotes, as in meta source "a=b".
- Breaking: Positional strings containing = now require quotes, as in address "a=" Berlin.
- Breaking: Quote object keys containing =. A single key=value on an
  object line is an assignment, including at the head of a grouped record.
- The keyColon maps setting adds colons to keys supplied by a map schema.
- Formatting: Encoders write the $schema header before generated annotations.
- Formatting: Set schemaKeywordPacking to inline to pack named keywords
  after a type shorthand. Sidecars that used keyColon maps to get this
  layout need the new setting to retain it.

<a id="section-1-changes-0-9"></a>

### Changes in Draft 0.10

- Bracketed containers use per-container separator modes and apply the
  effective schema to bare values.
- Key-value assignments require adjacent equals. Colon followed by a
  space can separate a bracketed map key and value.
- Literal tabs are syntax errors outside comments and text block content.
- Positional fields can use comma-space, and Boolean fields accept
  schema-gated aliases. The [migration guide](../docs/migration-0.8-to-0.10.md)
  covers the changes since v0.8.0.

<a id="section-1-terminology"></a>

### Terminology

- The decoder reads Tacit as JSON. The encoder writes JSON as Tacit.
- Effective schema (E): the evaluated schema for a value ([Section 3](#section-3)).
- Type set T(E): the allowed JSON types null, boolean, integer, number, string, object and array. An empty set allows every type (untyped).
- Container allowed: T(E) allows object or array.
- MUST, MAY and SHOULD have the meanings defined in RFC 2119.

<a id="section-2"></a>

## 2 Lexical rules

A document is UTF-8 text with lines separated by LF. The decoder removes trailing spaces from lines before processing them. An encoder MUST NOT emit meaningful trailing spaces.

Raw U+0000–U+001F and U+007F are syntax errors at their physical line
and code-point column. LF separates lines, and readers accept CRLF as a
line ending. A lone CR is a syntax error. A literal tab is allowed only
in comments and text-block content. Use escapes in quoted strings to
represent these code points as data.

**Whitespace.** Structural spacing uses U+0020. Only ASCII spaces
count towards indentation, separate cells and delimit ordinary
unquoted words. In a bracketed container, a bare word cannot include a
Unicode White_Space character. A non-ASCII whitespace character does
not split the word into two entries. Use a quoted string to include
it as data.

<!-- BEGIN GENERATED WHITE SPACE PROSE -->
For this specification, Unicode White_Space comprises U+0009–U+000D, U+0020,
U+0085, U+00A0, U+1680, U+2000–U+200A, U+2028–U+2029, U+202F, U+205F and
U+3000.
<!-- END GENERATED WHITE SPACE PROSE -->

U+180E is ordinary data. U+FEFF is also data.
For quoting, the writer protects both White_Space and U+FEFF. Quote
keys and schema references containing either, and quote scalar values
when either occurs at the first or last code point. A writer also
quotes U+FEFF anywhere inside a bracketed word. Readers preserve a
bare U+FEFF in a bracketed word for compatibility. Neither Unicode
White_Space nor U+FEFF grants padding beyond the ASCII space rules.
The tab restriction in D4 applies independently. Table detection also
uses the protected set. An unquoted first heading cell cannot contain
White_Space or U+FEFF, and the next cell cannot start with either. Bare
assignment keys also exclude both. Ordinary key lines may still contain
non-ASCII whitespace or U+FEFF as part of the key.

- Indentation: the number of leading spaces. Tabs in indentation are an error. The encoder indents by two spaces per level. The decoder accepts any deeper indentation as a child block and requires consistent indentation within each block.
- Blank line: a line with no characters after trimming. Blank lines at the start and end of the document are ignored.
- Block of a line at indentation i: all subsequent lines with indentation greater than i. Blank lines belong to the block only if a more deeply indented line follows.
- Key line: key or key value. The key extends up to the first space. The separator includes all consecutive ASCII spaces after the key or its optional colon. The value starts after the separator. Use a quoted string to preserve leading spaces in a value.
- Marker line: a line whose text is exactly "-" or begins with "- ".
- Cells: two or more spaces separate cells in table and row lines.
- Quoted string: a JSON string literal (RFC 8259), including escape sequences, for example "a  b". It can appear as a value, a cell or a key. A quoted string is always a string. A high-surrogate escape must be
  followed immediately by a low-surrogate escape. An unpaired surrogate is
  a syntax error in a quoted key or value.
- Bracketed containers: a value beginning with `[`, `{` or `(` starts a bracketed container where a container is allowed.
- Number: a JSON number matching `-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?`.

Optional colon: a colon MAY appear immediately after the key. name: Anna is equivalent to name Anna, and address: is equivalent to address. This applies to raw keys (a trailing colon is removed if the key is longer than one character), quoted keys ("pt br": Olá), keys after markers (- type: string), and the header ($schema: …). Colons inside a key (a:b) or value (url http://x.de) are preserved. The encoder omits the colon. Comma followed by an ASCII space may separate entries in [bracketed containers](#section-4-bracketed-containers), [inline scalar lists](#section-5-5), and [positional prefixes](#section-5-8).

Comments start at an unquoted `#` at the start of a line after indentation
or when immediately preceded and followed by an ASCII space on a syntax
line. Tokens such as `#fff` and `#rust` after a key remain data. Comments extend to the
physical line ending. The preceding syntax remains active. A URL fragment
or a `#` in a quoted string remains data. A quote can start a quoted token
at the start of the line or after an ASCII space, `=`, or an opening
container delimiter. A quote inside bare text does not hide a later comment.
A comment-only line can occur at any indentation and neither ends a block
nor separates objects. Comment-only lines are included in a block only if a
more deeply indented content line follows. Text blocks preserve their literal
content under Section 4. Decoding to JSON omits structural comments.

If a key expects a scalar and the comment leaves it without an inline
value or indented value block, the reader reports a syntax error. If the
schema allows strings, quote a hash-prefixed value such as `color "# red"`
or write `color "" # empty` for an explicitly empty string. Otherwise,
supply a value of the expected type before the comment. Without a schema,
`color # red` follows the ordinary empty-value rule and yields
`{"color": {}}`.

```tacit
# Master data
name Anna
address
  # Primary residence only
  city Berlin
orders
  id  total
  # Credit follows
  1   19.9
```

<a id="section-3"></a>

## 3 Schema evaluation

For each value, the encoder and decoder compute the same effective schema E. It contains only the information needed for reading: the type set, properties, patternProperties, additionalProperties, items, whether prefixItems exists, and the positional declaration if present ([Section 5.8](#section-5-8)). Schema evaluation checks the syntax used for type resolution. Full JSON Schema validation is a separate capability.

1. Types: type is a string or a list of strings. "any" (draft-03) or a non-string entry makes the schema untyped. In the absence of type, derive types from const or from all enum values. A whole number counts as integer.
2. $ref and allOf: merge the schema itself, the targets of $ref and $dynamicRef, and all allOf branches. Intersect the type sets (integer ⊆ number). Take the union of properties and patternProperties. If a key occurs more than once, apply allOf to both definitions. Combine additionalProperties and items with allOf in the same way.
3. anyOf and oneOf: take the union of the type sets. If any branch is untyped, the result is untyped. Inherit properties and related keywords only when exactly one branch allows object. Inherit items only when exactly one branch allows array. Intersect the resulting types with the schema's own types.
4. Contradiction: if an intersection is empty, E is untyped.
5. Property schema for key k: use properties[k] if present, otherwise the first matching patternProperties entry (see [Pattern properties](#pattern-properties)), otherwise additionalProperties, otherwise untyped. For the item schema, use items if it is a schema object and prefixItems is absent. Otherwise the item schema is untyped.
6. References: $id sets the base URI, and $anchor and $dynamicAnchor register anchors. Additional documents come from a registry keyed by $id. $dynamicRef follows the root resource only when its static target declares the same $dynamicAnchor. Otherwise it behaves like $ref.
7. Safe fallback: treat anything that cannot be resolved unambiguously as untyped. This includes unknown targets, cycles through $ref or allOf, and $ref with a sibling $id when the draft is unknown. An untyped schema can represent every value, so the representation remains lossless.

A JSON Pointer can select a schema outside the standard schema keywords.
If an explicit reference also selects an ancestor of that target, establish
the ancestor's schema scope before resolving references at the descendant.
The declaration order of the references does not change the result.

Drafts: $ref semantics depend on the draft. The draft applies per schema resource and is identified by the $schema URI (draft-03 through draft-07, 2019-09 or 2020-12). Without $schema, a resource inherits its enclosing resource's draft. At the root, use a configured default draft if available. Otherwise the draft is unknown.

```text
Draft             $ref and sibling keywords                                     Identifier
03, 04            $ref replaces the entire schema. Siblings, including id, are ignored.  id
06, 07            As in 03 and 04. $id: "#name" declares an anchor.             $id
2019-09, 2020-12  Siblings also apply (Rule 2). A sibling $id sets the $ref base.  $id
Unknown           As in 2020-12, except $ref with a sibling $id is untyped (Rule 7).  $id
```

A $schema value that cannot be mapped to a draft leaves the inherited draft in effect.

### Pattern properties

A `patternProperties` name is a regular expression. The portable subset
includes literals, character classes and ranges (including negated classes),
alternation, capturing and noncapturing groups, the anchors `^` and `$`,
dot, and the quantifiers `?`, `*`, `+`, `{n}`, `{n,}` and `{n,m}`.
Lazy quantifiers have the same matching result as their greedy forms.
Common ECMAScript escapes include `\d`, `\w`, `\s` and their complements,
word boundaries, escaped syntax characters, and character escapes for
ASCII controls and hexadecimal Unicode scalars. Lookaround, backreferences,
named groups, inline flags, and Unicode property escapes are outside the
subset. Portable patterns contain at most 4,096 Unicode scalars and 64
nested groups. Each explicit repetition bound is at most 65,535.

Evaluate portable patterns as ECMAScript regular expressions with the
`u` flag and no other flags. Search anywhere in the key unless the pattern
anchors the match. `^` matches the start and `$` matches the actual end,
including when the last character is a line terminator. `\d` is `[0-9]`
and `\w` is `[A-Za-z0-9_]`. `\s` matches U+0009–U+000D, U+0020,
U+00A0, U+1680, U+2000–U+200A, U+2028, U+2029, U+202F, U+205F,
U+3000 and U+FEFF. Dot consumes one Unicode scalar except LF, CR,
U+2028 and U+2029.

A pattern outside the portable subset is a schema error in every mode.
Invalid patterns and patterns the port cannot evaluate also raise a schema
error at the pattern's JSON Pointer. A port must never silently skip such a
pattern or use its host engine's different meaning.

<a id="section-3-strict-schema-mode"></a>

### Strict schema mode

The `x-tacit-` prefix is reserved for Tacit schema annotations. Strict
mode rejects unrecognized keywords with this prefix and requires
`x-tacit-schema-syntax` to be `subschema`, `type`, or `enum`. Report a
schema error with a JSON Pointer to the keyword. Default mode ignores
unknown annotations and unrecognized shorthand values.

On loading the root schema and each registry document, check the schema
objects under schema-bearing keywords such as `properties`, `items`,
`allOf`, and `$defs`. Check them even if the data does not use them or
a definition has no reference. When an explicit reference selects a schema
outside that walk, check the target and its schema children as well.
Property names, literal data such as `default` or `examples`, and
unrelated metadata are outside this check. Strict mode does not change
when effective positional declarations are checked ([Section 5.8](#section-5-8)).

Strict mode also reports a schema error when a fragment-only `$ref` or
`$dynamicRef` cannot be resolved to a schema. Check these references at
schema load time, including in schema objects the input never uses.
The diagnostic identifies
the reference keyword with a JSON Pointer. Missing local targets, unknown
local anchors and invalid URI fragment encodings are errors in this mode.
Default mode retains its unresolved-reference fallback.

Enable strict mode with the codec option `strict` or the command-line
flag `--strict`.

<a id="section-4"></a>

## 4 Values

A value appears inline as a token after the key or marker, or as a block beneath it. The line determines the form independently of the content.

Inline token t under E, using the first matching rule:

1. If t begins with ", read it as a quoted string.
2. If t begins with [ or { and a container is allowed, parse it using the
   bracketed Tacit rules D1–D7. Check the resulting value and its
   descendants against their effective types.
3. If t is the bare token `null` and E allows null, read it as JSON null.
   Otherwise continue through the remaining rules. For example, `t null`
   reads as the string `"null"` when `t` has type `string`, and as JSON null
   when `t` is untyped or has type `["string", "null"]`. An integer field
   reports a type error. The quoted token `"null"` denotes a string.
4. If t is `true` or `false` and boolean is allowed, read it as a Boolean.
   If boolean is allowed and string is disallowed, also read lowercase
   `yes` and `on` as true and `no` and `off` as false. These aliases apply
   only to values, including typed list items, assignments, positional fields,
   table cells, and bare entries inside bracketed containers. In each
   case, use the effective schema for that value. Quoted aliases are strings.
5. If t is a number and E allows number, or E allows integer and t is
   mathematically integral, read t as a number. Otherwise continue to
   the next rule. If string is allowed, a non-integral number under an
   integer-only type set is read as a string. For example, bare `1.5`
   under `integer|string` is the string `"1.5"`; under `integer|number`
   it is numeric. `1.0` remains the floating-point value 1.0 when its
   value is integral and integer is allowed.
6. If string is allowed, read t as a string, character for character.
7. Otherwise, report an error.

Numbers retain their kind. An integer remains an integer, and a floating-point number remains a floating-point number even if it is mathematically integral. A value of 1.0 in an integer field is therefore written and read as 1.0. JSON Schema treats both numeric forms as integer when their values are integral. The encoder always writes floating-point numbers with a decimal point or exponent. Applications may normalize numbers such as 1.0 to 1.

| Effective type set | Bare token | Result |
| --- | --- | --- |
| `integer` | `1.5` | Error; no allowed string fallback |
| `integer` or `string` | `1.5` | String `"1.5"` |
| `integer` or `number` | `1.5` | Number `1.5` |
| `integer` or `string` | `1.0` | Number `1.0`; its value is mathematically integral |

<a id="section-4-bracketed-containers"></a>

### Bracketed containers

Lists use `[ ]`, named maps use `{ }`, and positional or named argument
lists use `( )`. Maps and argument lists both produce objects. Containers
can nest. The decoder MUST check each container and descendant against
its effective property or item type. Full JSON Schema validation is a
separate step. A string-only field can contain bracket-looking text.

#### D1. Separator mode per container

An unquoted separator comma (see D3) at a container's own bracket level
selects comma mode. In that mode, separator commas split entries, and
interior spaces belong to the value. In space mode, ASCII spaces (U+0020)
separate entries. Quoted and nested commas never select the mode of an
enclosing container.

| Input | Value with untyped items |
| --- | --- |
| `["x,y" z]` | `["x,y","z"]` |
| `[[1, 2] 3]` | `[[1,2],3]` |
| `[[1 2], 3 4]` | `[[1,2],"3 4"]` |
| `[1, 2, 3 4]` | `[1,2,"3 4"]` |
| `[1 2 3 4]` | `[1,2,3,4]` |

**R2. Typing.** The decoder MUST determine entry boundaries before interpreting types. For example, with integer
items, `[1, 2, 3 4]` fails at the third entry. Bare tokens follow their
effective schema, including inside brackets. Untyped positions use JSON
literal types for numbers, booleans and null. For example, `{t: null}`
resolves `null` against the effective schema for `t` under Section 4.
Other bare tokens in untyped
positions are strings. Double-quoted tokens always denote strings.

#### D2. Key and value separators

Ordinary Tacit lines accept `: ` and `=` as key and value separators.
Inside containers, D7 selects the separator and D3 defines when a colon separates.
An assignment `=` must be adjacent to both the key and the value. Spaces
on either side of the assignment are a syntax error with the hint
“remove the spaces around `=` or use `: `”. Colons inside tokens such as
`xml:lang`, `12:30`, and `http://x` remain part of the token. A key that
contains `: ` or `=` must be quoted.

| Input | Result |
| --- | --- |
| `a: 1` or `a=1` | `{"a":1}` |
| `{a: 1}` or `(a=1)` | `{"a":1}` |
| `(a = 1)`, `(a= 1)`, or `(a =1)` | Syntax error |
| `note = draft` | Syntax error |
| `note "= draft"` | `{"note":"= draft"}` |
| `{a:1}` | Syntax error with the hint “use `{a: 1}` or `(a=1)`” |
| `{"a": 1}` | `{"a":1}` |
| `{"a":1}` | Syntax error with the hint “use `{a: 1}` or `(a=1)`” |
| `{"a: b": 1 "c=d": 2}` | `{"a: b":1,"c=d":2}` |
| `t: 12:30` | `{"t":"12:30"}` |
| `{url: http://x, t: 12:30}` | `{"url":"http://x","t":"12:30"}` |

**Breaking change from v0.8.0.** The line `note = draft` previously read
as `{"note":"= draft"}`. Write `note "= draft"` to keep that value.

These are Tacit rules. JSON-looking input uses these rules when read as
Tacit. Converting strict JSON remains an explicit operation, such as
`tacit encode SCHEMA data.json`.

#### D3. A space or line ending after a separator

In separator positions, an unquoted comma or colon separates only when
followed by an ASCII space (U+0020) or the end of the line. Otherwise the
punctuation is part of the token, subject to D4. A trailing comma or colon
immediately before a closing delimiter is a syntax error. A separator
comma followed only by spaces and the closing bracket also fails because
it has no following entry.

| Input | Result |
| --- | --- |
| `[1, 2]` | `[1,2]` |
| `[1,2]` | `["1,2"]` with untyped items |
| `[1,2]` with integer items | Type error with the hint “use `, ` between entries” |
| `[a,]`, `[a, ]`, or `{a:}` | Syntax error |
| `tags a,b c` with string items | `{"tags":["a,b","c"]}` |
| `name Schmidt,Anna Maria` with positions `last first` | `{"name":{"last":"Schmidt,Anna","first":"Maria"}}` |

Existing comma-space inline lists and positional prefixes require no
migration.

#### D4. Literal tabs

A literal horizontal tab (U+0009) is allowed in comment content and in
text block content after the required space indentation. In a text block
the tab is preserved. Elsewhere, including indentation, a tab is a syntax
error. Report it at the tab with the hint “Tab is not allowed here. Use a
space.” A double-quoted string can represent a tab with the escape `\t`.

#### D5. Edge spaces in comma mode and after list markers

In comma mode, remove leading and trailing ASCII spaces (U+0020) from
each entry, key, and value. Preserve interior spaces exactly. Spaces
directly inside the brackets are padding. Quote a value to preserve an
edge space. The formatter MUST quote such values and emit
`, ` between entries when it writes a comma-mode container.

After a list marker, remove all following ASCII spaces before interpreting
the item. Spaces inside a quoted item remain part of the value.

| Input | Result |
| --- | --- |
| `[a ,  b c ]` | `["a","b c"]` |
| `[a, b  c]` | `["a","b  c"]` |
| `[ x, y ]` | `["x","y"]` |
| `[" a", b]` | `[" a","b"]` |
| `{a: 1 , b: x y }` | `{"a":1,"b":"x y"}` |
| `{ a: 1, b: 2 }` | `{"a":1,"b":2}` |


#### D6. Colons inside list entries

An unquoted colon followed by an ASCII space is a syntax error in a list
entry in either mode. The decoder reports the hint
“use `{a: 1}` for a map or quote `"a: 1"`”. A colon with no following
space stays literal, except immediately before a closing delimiter
(see D3).

| Input | Result |
| --- | --- |
| `[a: 1, b]` or `[a: 1]` | Syntax error |
| `["a: 1", b]` | `["a: 1","b"]` |
| `[a:1]` | `["a:1"]` |

#### D7. Explicit container forms

A brace map MUST use `: ` between each key and value. `{a: 1 b: 2}`
and `{a: 1, b: 2}` are valid. `{a 1}` and `{a=1}` are syntax errors.

Inside parentheses, named arguments use adjacent `=`. A positional
argument requires an effective `x-tacit-positional` declaration. Bind
positions from left to right, then bind named arguments in input order.
Reject any position after a named argument, any excess position and any
duplicate key, including a named argument that repeats a position.
R2 applies to the effective schema for each bound property. Quoted keys
are allowed in both object forms.

| Input | Result with positions `zip city` |
| --- | --- |
| `(10115 Berlin)` | `{"zip":"10115","city":"Berlin"}` with string properties |
| `(10115, Bad Homburg, country=DE)` | `{"zip":"10115","city":"Bad Homburg","country":"DE"}` |
| `(country=DE)` | `{"country":"DE"}`, even without positional fields |
| `(country=DE, Berlin)` | Syntax error |
| `(country: DE)` | Syntax error with the hint “use `country=DE`” |
| `()` or `{}` | `{}` |

The diagnostic uses the offending key as written and the source value up
to the next separator. Leading ASCII spaces after the separator are
omitted. Values that span lines or exceed 20 code points appear as `…`.

Writers use `{key: value, …}` for explicit maps and `{}` for an explicit
empty object. Existing unparenthesized positional output still applies.
Writers quote strings starting with `(` where an object could be read.

#### D8. Containers spanning physical lines

An open list, map or argument list may continue onto subsequent physical
lines. Its matching delimiter closes it. A nonblank continuation that
does not begin with a matching closing delimiter MUST be indented further
than the line on which the innermost open container began. A continuation
starting with that closing delimiter MAY have the same indentation as
its opener. Blank lines and comment-only lines do not affect indentation.
A closing delimiter on a line by itself uses the same rule as one
followed by more syntax.

Outside quoted strings, discard structural comments, remove continuation
indentation and join the physical lines with one ASCII space. Determine
separator mode at each container level on that logical line. A comma at
the end of a physical line followed by another entry selects comma mode.
A line break alone does not separate entries in comma mode. Quoted tokens
stay on one physical line. Text-block content is exempt from these rules.

```tacit
address (
  10115,
  Berlin, # City
  country=DE
)
```

Writer layouts for explicit containers remain single-line.

#### Common bracketed syntax errors

These hints apply after a syntax error. A comma without a following
ASCII space still belongs to the token when the input parses, as in
`{a: 1,b}`.

| Input | Diagnostic hint |
| --- | --- |
| `{a: x y}` | Quote values containing spaces or use comma-space between map entries. |
| `{a: 1,b: 2}` | Use `, ` between entries. |
| `[a<NBSP>b]` (with a literal U+00A0) | Quote words containing Unicode whitespace. |
| `[a, b, ]` | Remove the trailing comma or add an entry after it. |
| `[ , a]` | Expected an entry before the comma. |
| `{a: }` | Expected a value after the map key. |
| `{: 1}` | Expected a map key before the separator. |
| `{a: 1 b: x, c: 3}` | Quote values containing colon-space or use comma-space between map entries. |

The [shared Draft 0.10 fixtures](../conformance/draft-0.10/d1-d3.json)
cover D1–D6 and R2.

Block under E, based on the first non-blank line L:

1. If array is allowed and L is a marker line, read a marked array ([Section 5.4](#section-5-4)).
2. If object is allowed, read an object.
3. If array is allowed, read an unmarked array (Sections 5.1–5.3).
4. If string is allowed, read a text block.
5. Otherwise, report an error.

With neither a value nor a block (a bare key), use the first allowed value from {}, [], "" in that order. If none is allowed, report a syntax error on the key line.

Object: key lines or packed assignment lines at the same indentation in document order ([Section 5.6](#section-5-6)). Duplicate keys and marker lines are errors. A key line can have an inline value or a child block. An inline map can also continue in a child block ([Section 5.6](#section-5-6)).

Text block: remove the indentation of the first line from each line in the block and join the lines with LF. Blank lines become empty lines, and deeper indentation is preserved. Lines beginning with # at the block's indentation or deeper are literal text. Less indented # lines remain comments. A # line at the end of a text block is always a comment.

```tacit
bio
  Backend developer.

  Based in Berlin.
```

<a id="section-5"></a>

## 5 Arrays

Arrays can use the following forms. For unmarked arrays, the item schema I determines the form. For marked arrays, each item can take a different form.

<a id="section-5-1"></a>

### 5.1 List (T(I) is neither {object} nor {array})

each line contains an inline value under I.

<a id="section-5-2"></a>

### 5.2 Objects (T(I) = {object})



- Groups (Variant A): objects appear consecutively. A blank line followed by a line at the block's indentation separates them. Intervening comment lines do not cancel the blank separator. The decoder also starts a new object when a key repeats.
- Table (Variant B): the first line is the header if it does not start with a quoted string and the first word is followed by two or more spaces. The header cells are the keys. Quote a column name containing =. A first word containing = does not introduce a table. In a flat table, each subsequent line is an object with the same number of cells. Each cell contains an inline value under its property schema.

- Table with nested fields: use the same header as Variant B, with two or more spaces between column names. When at least one row has an indented object block, each row uses one or more spaces between scalar tokens, with JSON quotes for values containing spaces. Rows may omit trailing columns, subject to schema validation. An explicit null is a value. The indented object block adds named fields to the preceding row. Duplicate fields are errors. Blank and comment lines do not delimit rows. See [Section 6](#section-6) for when the encoder selects this form.

<a id="section-5-3"></a>

### 5.3 Rows (T(I) = {array})

each line is an inner array whose cells contain inline values under the item schema of I.

<a id="section-5-4"></a>

### 5.4 Markers

each line at the block's indentation is a marker line with one item per marker.

- A bare "-": the item is the block beneath it or the empty value from [Section 4](#section-4).
- "- t" with a compact I (object is allowed and string is disallowed), when t is neither a literal under I nor begins with [ or {: the item is an object. t is its first key line at indentation +2, and subsequent keys use that same indentation.
- In all other cases, "- t" is an inline value under I. A block below it is an error.

Markers are allowed in every array, even where the encoder does not need them. Either every item uses a marker or none does. If an array's first line begins with a marker, [Section 5.4](#section-5-4) applies. Otherwise, a marker line in a list, table or rows is an error. This rule resolves whether - x is the item x or the literal text - x.

```tacit
matrix
  1   2  3
  40  5  6
deep
  -
    1  2
    3
  -
    4
allOf
  - $ref "#/$defs/line"
  - properties
      qty
        minimum 0
  - true
```

Encoder choice, using the first matching rule:

1. If the array schema also allows object, use markers so the block is interpreted as an array.
2. If T(I) = {object} and all items are non-empty objects, use a table when Variant B is active and the objects are eligible. Otherwise, use groups. A flat table requires at least two keys, each writable without quoting, the same ordered keys in every item, and scalar values only. A table with nested fields uses the longest leading sequence of writable scalar keys as columns. Each row must supply a nonempty prefix of those columns in order. At least one row must have remaining fields, which are written as an object block beneath its cells. The encoder quotes string cells containing spaces and separates records with a blank line. When a group starts with a packed assignment line, indent the remaining fields by two additional spaces.
3. If T(I) = {array}, the inner item schema disallows containers, and every item is a non-empty array of scalars, use rows with aligned columns.
4. If every item is scalar, use a list.
5. Otherwise, use markers. A non-empty object under a compact I starts on the marker line. Write an empty object as `- {}`.

This supports arbitrary nesting, with rows at the innermost level and markers at each outer level.

The encoder aligns table and row columns by display width.
The decoder relies on the cell separators. The basic widths use
[Unicode Character Database 17.0.0](../data/unicode/17.0.0/manifest.json)
and are summed over Unicode code points.

- General categories Mn, Me, and Cf have width 0. Middle and final
  Hangul Jamo in U+1160–U+11FF, U+D7B0–U+D7C6, and U+D7CB–U+D7FB
  also have width 0.
- Spacing marks (Mc) have width 1.
- Emoji_Presentation characters and East Asian Wide or Fullwidth
  characters have width 2. East Asian Ambiguous and other characters
  have width 1. Text-presentation emoji follow East Asian Width.
  For example, U+3030 WAVY DASH has width 2.

The following adjustments apply as code points are read.

1. U+FE0F (VS16) sets the width of an immediately preceding character
   with the Unicode Emoji property to 2.
   U+FE0E (VS15) sets the last visible base character’s width to 1.
2. U+200D (ZWJ) following a base suppresses the width of an immediately
   following Extended_Pictographic character. Variation selectors
   do not restore width to a suppressed character.
3. Group consecutive Regional Indicators into pairs from left to right.
   Each pair contributes 2 columns. A remaining unpaired indicator
   also contributes 2.
4. U+20E3 (keycap) sets the preceding keycap base (a digit, `#`, or
   `*`) to width 2 when it follows the base directly or after one VS16.
5. An Emoji_Modifier immediately following an Emoji_Modifier_Base
   contributes zero columns.

This rule defines Tacit's table alignment. It approximates display
width and does not apply the full grapheme segmentation rules of
UAX #29.

```tacit
name  n
東京  1
Köln  22
```

<a id="section-5-5"></a>

### 5.5 Inline simple lists

When a key's effective schema allows array and disallows object and string,
and its effective item schema disallows containers, the value may be written
on the key line as tokens separated by one or more ASCII spaces. Decode each
token under the item schema using the inline rules from [Section 4](#section-4).

```tacit
required id name
scores 1.0 2 3
tags admin dev "on call"
mixed text 42 "42"
```

A bare token must be non-empty, contain no spaces or control characters, and
must not start with `"`, `[`, `{`, or `(`. A quoted token is a JSON string literal. Spaces
and escapes inside it belong to the item. A closing quote before another
token must be followed by an ASCII space.

A comma followed by one ASCII space outside a quoted item selects comma
mode for the entire inline scalar list. Only comma-space separates items
in that mode, so bare items may contain internal spaces. For example,
tags admin, dev, on call has three items. The item schema still controls
types. Commas without following spaces inside an item are literal, as in
1,5 or a,b. Quote an item containing comma-space, as in tags "a, b", c.

In comma mode a bare item cannot start or end with a comma, a Unicode
White_Space code point, or U+FEFF. Exactly one ASCII space follows a
separator comma. A bare item cannot contain double quotes or control characters, or begin with `[`, `{`, or `(`. Empty
items, leading or trailing commas, and text after a closing quote without
an intervening separator are errors. Quote literal leading or trailing
commas in either mode. A single multiword item still needs an indented
list or bracketed Tacit. These rules do not change scalar fields, marked
lists, positional objects, maps, tables, or bracketed containers.

Bracketed containers and standalone quoted values follow [Section 4](#section-4).
A single quoted token is a string. A single token matching the syntax of an
allowed null, boolean or numeric value keeps its scalar interpretation. To
write a singleton array whose item would be read as a scalar, use an indented
list or bracketed Tacit.

A key with an inline simple list cannot also have a child block. The
shorthand applies only to values after keys, outside table and row cells.
For example, the lite meta-schema allows array and boolean for required.
Under that schema, required id name is a list, required true is a Boolean,
and required ["true"] is a list containing the string "true".

Encoders MAY offer an option to emit this form for eligible non-empty arrays.
They MUST quote an item if its bare form has spaces, starts with `[`, `{`, or `(`, or
would otherwise be read differently. Use the normal array rules when the
option is disabled or any item is ineligible.

<a id="section-5-6"></a>

### 5.6 Inline simple maps and explicit assignments

An inline map can use either alternating bare keys and scalar tokens
separated by ASCII spaces, or a space-separated sequence of key=value
assignments. Decode each value under the property schema of its key.
Preserve key order and reject duplicate keys.

```tacit
properties
  id type integer minimum 1
  name type string maxLength 80
```

The space-separated form is available when the effective schema allows
object and disallows string. The assignment form is available whenever
object is allowed. Where string is also allowed, including an untyped
schema, at least two assignments are required to distinguish the map from
a single string such as source=import. Where string is disallowed, a single
assignment is enough.

A bare key in either form cannot contain White_Space or U+FEFF.
The two forms do not mix on one line. In the space-separated form, a bare
key or value that contains = is an error; quote such a value, as in
meta source "a=b", or use assignments throughout. A line such as
meta source a=b is therefore rejected rather than read as a value "a=b".

```tacit
meta source=import version=3
```

An object block can also contain a line of one or more assignments:

```tacit
meta
  source=import version=3
```

An assignment separates its key and value with = and has no whitespace
around the separator. A bare key must be writable without quoting, cannot
start with [ or {, and ends at the first =. A quoted key is a JSON string
literal, followed immediately by =. This allows keys such as "pt br" and
"a=b". A value is either a JSON-quoted string or a bare token following
[Section 5.5](#section-5-5). For example, note="gift wrap" is a
string containing a space. Bare `note=null` follows Section 4, so it is
JSON null when allowed and a string in a string-only field. Quoted
`note="null"` denotes a string. Separate assignments with ASCII spaces.
Spaces around an assignment’s `=` are errors, including in a packed line
that starts with a valid assignment. For example, `a=1 b= 2` and
`a=1 b =2` must be written as `a=1 b=2`. In an inline map under a schema
that allows an object and excludes strings, this also applies to the first
assignment, as in `meta a=1`.

A line qualifies as explicit assignments only when every token is an
assignment. Inside an object block, one or more complete assignments form
an assignment line. An unquoted object key MUST NOT contain =. Other properties can follow on sibling lines. In a grouped
array of objects, a packed line may also introduce a deeper block of members
that continues the same record:

```tacit
orders
  id=1 total=19.9 note="gift wrap"
    items
      sku  qty
      A-1  2
      B-7  1

  id=2
    total 5
    items []
```

Read the packed pairs before the indented members and reject duplicate keys
in the combined record. The ordinary group boundary rules still apply:
a blank separator or a key repeated on a line at the array's indentation
starts a new record. Only keys on lines at that indentation participate
in this boundary check. A duplicate in an indented continuation is an
error on the line where it occurs. A packed line in a grouped array remains a group line even
with multiple spaces between assignments. Only a packed line at the
array's indentation in a grouped record can have a child block. A
packed line inside its continuation cannot open another child block.
Explicit array markers are also available.

A packed object line may also omit all equals signs if all its keys are
declared properties and the first property's schema allows only
non-string scalars. The first key and value must be separated by one
space so this form does not conflict with table headers. Bare keys may
take the usual optional trailing colon before that space, for example
id: 1 total 19.9 note: "gift wrap". If a line can be read as a normal
string value, preserve that reading unless it consists of explicit
assignments. One key per line remains valid.

Standalone quoted values and bracketed Tacit retain their existing meanings.
Quote a data key containing =. This rule applies to keys, not ordinary
string values. Under a list item schema allowing strings, a single marked
token such as - repair=scheduled remains a string.

An inline map in either form may continue with additional object members
in an indented child block:

```tacit
address city=Berlin zip=10115
  geo lat=52.53 lon=13.38
```

Read the inline pairs first, then the child block under the same object
schema, preserving key order. A duplicate key anywhere in the combined
map is an error. The continuation must be an object block. It is not
available for scalar values, inline lists, or bracketed Tacit. A packed
assignment line may continue into a block only within a grouped array
record as described above. The shorthand applies outside table and row cells. The reference encoders prefer spaces
for inline maps where the schema rules out strings and use explicit
assignments for eligible maps under ambiguous schemas or maps with keys
requiring quotes. With inline maps
enabled, they may also pack runs of consecutive scalar fields in array
records using explicit assignments. Nested fields and annotated fields
keep their own lines. The --markers option selects explicit markers for
object arrays that are not formatted as tables.

<a id="section-5-7"></a>

### 5.7 Wrapped simple lists

When an unmarked list's item schema disallows strings and containers, a block
line may contain multiple bare tokens separated by ASCII spaces. Decode each
token under the item schema and append the values to the same flat array,
in line and token order. Bare tokens follow the rules in [Section 5.5](#section-5-5).
Other list lines continue to use the usual single-value rules.

```tacit
values
  1 2 3 4
  8 4 2 2
  4 5
```

The example represents the flat array [1, 2, 3, 4, 8, 4, 2, 2, 4, 5] under
an integer item schema. Arrays of arrays still use rows. A list that allows
strings still reads one value per line, so on call remains one item.

Encoders MAY pack eligible bare tokens onto indented lines to a specified
display width, including indentation. They MAY exceed that width for a single
token that cannot be split. The reference CLIs expose this option as
--list-width. When inline lists are also enabled, they emit the entire list
on the key line only if it fits within the requested width.

<a id="section-5-8"></a>

### 5.8 Positional object prefixes

An object schema may declare x-tacit-positional as an array of at least two
distinct property names. Every name must occur in the effective properties
map, and each named property's schema must disallow containers. The effective
schema of the positional object must allow only object. A declaration that
does not meet these requirements is a schema error. In default mode,
implementations MUST report it when first using the effective schema for
that object, even if the object is written with named fields. Report a
JSON Pointer to the annotation in the schema that declares it. Loading a
schema does not check positional declarations on unused nested objects.

A keyed object may start with positional tokens, followed by named
assignments, in the way function calls combine positional and named
arguments. Positional tokens fill the declared positions from the left; at
least one is required, trailing positions may be omitted, and none may be
skipped. Tokens follow the rules for inline simple lists ([Section 5.5](#section-5-5)),
including JSON-quoted strings. Decode each token under the property schema
of that position. Quote a string position starting with `[`, `{`, or `(`.
An unquoted token containing `=` must be a well-formed assignment.
After the first key=value assignment ([Section 5.6](#section-5-6)), only
assignments may follow; a bare token after an assignment is an error.
Indented members may continue the object. Preserve the order of positional,
named and indented members, and reject duplicate keys, including a named
assignment for a position already filled.

```tacit
address 10115
address 10115 Berlin country=DE
address 10115 city="Bad Homburg"
```

With positions [zip, city] for address and [lat, lon] for geo:

```tacit
address 10115 Berlin
  geo 52.53 13.38
```

Draft 0.10 breaking change: outside quotes, comma followed by a single
ASCII space selects comma mode for positional values. Before this change,
`name Schmidt, Anna` retained the comma in the first position. To retain it
now, write `name "Schmidt," Anna`. Commas inside balanced containers at token boundaries do not select comma
mode for the positional prefix. A named assignment can carry such a
container. A positional string beginning with an opening delimiter must
still be quoted. For example, `address 10115 Berlin geo=(52.53, 13.38)`
uses space-separated address positions and comma-separated geo arguments.
Split the positional prefix at comma-space using
the comma-mode item rules from [Section 5.5](#section-5-5). Items may contain
internal spaces. A bare comma without a following space is literal inside a
token. Comma mode permits only positional values on that line. Use indented
members for named fields, or use space-separated positions for inline named
assignments. A string field without positional syntax retains literal commas.

With positions `last` and `first` for `name`, `name: Schmidt, Anna`
represents `{"name":{"last":"Schmidt","first":"Anna"}}`. The reference
encoders emit space-separated positions by default and quote a token ending
in a comma.

| Input and context | Draft 0.8 | Draft 0.10 |
| --- | --- | --- |
| `name Schmidt, Anna`, positions `[last, first]` | `last` is `"Schmidt,"`; `first` is `"Anna"` | `last` is `"Schmidt"`; `first` is `"Anna"` |
| `name "Schmidt," Anna`, positions `[last, first]` | `last` is `"Schmidt,"`; `first` is `"Anna"` | Same values; the quoted comma is literal |
| `name Schmidt, Anna title=Dr`, positions `[last, first]` | Positionals may be followed by the assignment | Error in comma mode; put the named member in an indented continuation |

Explicit assignments and standalone bracketed Tacit or quoted strings retain
their ordinary meanings. If the first bare token is a declared property
name, including a key with its optional colon, interpret the line as
ordinary named pairs. Quote a positional value that would look like such
a name, or that contains =. Otherwise there must be at least one and at
most as many positional tokens as the declaration names.
Named block properties remain available.

Take the first well-formed positional name list from the schema itself,
its resolved reference, or its allOf parts, in that order. Check that
the resulting effective object and its properties support the list afterward. Declarations inside
anyOf and oneOf branches do not propagate through the union.

The reference formatters emit positional objects only when requested through
an explicit option, a positional layout path, or a `positional: true`
formatting hint. The hint may be global in `defaults` or local to the
object schema. The precedence rules are in [Section 10](#section-10). A formatter MUST NOT use positional output if the declared order
differs from the actual leading keys, the values cannot safely be written inline,
or the layout would lose comments attached to those fields. This is a
syntax declaration, independent of x-tacit-format presentation hints.

<a id="section-6"></a>

## 6 Quoting

The encoder writes a string raw unless it could be read differently, in which case it writes a quoted string. A decoder MUST accept any valid quoted string, including where quoting is optional.

A string MUST be quoted whenever one of these conditions applies:

```text
Condition                                           Example                      Where
E disallows string                                  "abc" in object|boolean      Everywhere
Empty string                                        ""                           Everywhere
Leading or trailing White_Space or U+FEFF           " a"                         Everywhere
Begins with "                                       "\"q"                        Everywhere
Is "-" or begins with "- "                          "- x"                        Everywhere
Contains a control character (U+0000–U+001F, U+007F) "a\tb"                       Everywhere
Looks like null and E allows null                   "null"                       Everywhere
Is true or false and E allows boolean               "true"                       Everywhere
Is a number and E allows integer or number          "42"                         Everywhere
Begins with [ or { and E allows a container         "[x"                         Everywhere
Contains two consecutive spaces                     "a  b"                       Cells
```

The control character rule includes LF and tab. In a field that allows only string, null, 42 and [x remain raw. Quote a potential multiline JSON opener in a keyed string value so it
cannot absorb following lines. In cells, quote text with a bracket or brace
at a token boundary so it cannot merge adjacent rows as multiline JSON.

A string that would start a line with # MUST be quoted. This applies to list items, cells and root values. It also applies to keys beginning with #. Quote a value starting with `#` or containing space followed by `#` when emitting it on a syntax line. For example, write `note "# important"` or `- "#tag"`. This applies to reference fragments written after a key or marker. A reference directly after an assignment operator remains an ordinary token, as in `items=#/$defs/row`. A multiline string whose last line begins with # is quoted instead of written as a text block.

Multiline strings SHOULD be written as text blocks if E allows string and no container, the string contains LF but no CR, it has no leading or trailing space, no line ends with a space or tab, and the only control characters present are tabs and LF.

Quote keys that are empty, contain =, spaces or control characters, begin with ", [ or {, or are exactly "-". Also quote the first key of an object if the object's schema would interpret it as a literal. This keeps its meaning clear after a marker: - "true" 1 means {"true": 1}, while - true means true.

A key longer than one character that itself ends in : MUST be quoted ("k:" v) to prevent the decoder from treating that colon as an optional separator.

<a id="section-7"></a>

## 7 Root, encoder requirements and errors

Root: a document represents a value without a key. A bare scalar follows
the normal Tacit rules. For example, 42 reads as a string under a string
schema. A bracketed list or map follows the effective type check from
[Section 4](#section-4). JSON Schema validation is a separate step.

Apply the empty-value rule from [Section 4](#section-4) to an empty
document. When that rule yields an object and implicit empty collections
are enabled, write an empty root object as an empty line. A single line
representing a quoted string, JSON scalar,
eligible Boolean alias or bracketed value is read inline. If a row
schema applies and the first bracketed cell is followed by a two-space
cell separator, read the line as a row. If E disallows containers, a
single line is also read inline. Otherwise read the document as a block.

$schema header: the first content line of a document MAY be $schema `<ref>`, starting in column 0 with an unquoted key. Comments may precede it. It identifies the document's schema. The reference is raw or a quoted string. Encoders that emit a schema header and generated annotations write the header before those annotations. With `keyColon: prefer`, encoders write the header key as `$schema:`.

- URL, for example $schema https://example.com/person.schema.json. Implementations need not fetch URLs. The spike looks for a registry document with a matching $id and performs no fetch. For json-schema.org meta-schema URLs, the lite meta-schema MAY substitute for the referenced meta-schema.
- Local path, relative to the document, for example $schema schemas/person.schema.tacit. Relative paths keep working when a folder is copied. Absolute paths and file: URLs are allowed but SHOULD be avoided because they can break on another machine.
- The schema may be JSON or Tacit. A Tacit schema names its meta-schema in its own header. If it has no header, the lite meta-schema applies.
- If the root schema declares a $schema property, as every JSON meta-schema does, the line is both a header and data. Otherwise the header is excluded from the data, and a $schema data key in column 0 MUST be quoted: "$schema" x.

```tacit
$schema schemas/person.schema.tacit
name Anna Schmidt
```

The encoder MUST:

- Quote a raw string at the root if E allows a container or if the
  string would otherwise be read as a different Tacit scalar.
- Quote root strings, first list items and first row cells when their bare
  form would make the first content line look like a `$schema` header.
- Write a root container as bracketed Tacit if its normal representation would be a single line that looks like a bracketed container, JSON scalar or eligible Boolean alias.
  Also use a lossless bracketed form when the root body would decode
  as a different value. Preserve any schema header and generated
  annotations before the bracketed body.
- Write an empty object or array as a bare key only if the empty-value rule yields exactly that type. Otherwise write {} or [].
- Reject a container whose kind E disallows. Use bracketed output only
  when the container and its descendants pass the same effective type
  check as the decoder.
- Reject scalars whose types E disallows, subject to the exception for strings in [Section 6](#section-6). The encoder MUST never emit a value that the decoder would read differently.

The decoder MUST report an error and include the line number for a literal tab outside comment or text block content, incorrect block indentation, a child block following an inline value other than an inline map, a duplicate key, a marker line in an object or in a mixed marked and unmarked array, an incorrect number of cells, an invalid or incomplete quoted string or bracketed Tacit value, a token that is not a value under [Section 4](#section-4), or a block where E allows only scalars. Error messages SHOULD be specific enough for an LLM to correct its output, for example line 2: "abc" is not a valid integer.

Once a line is classified as a key line, the decoder also accepts extra spaces after a colon or between a key and a value separated by spaces. The assignment separator `=` permits no adjacent spaces. Table and row classification uses the original spacing. The decoder also accepts optional quoting, indentation increments greater than two spaces, a missing blank line between objects when a key repeats, and trailing spaces. The encoder does not produce these forms.

Annotations (encoder option comments): write the effective schema's title and description as comment lines above the key at the same indentation. Write the title first, then the description, with one comment line per line of text. Blank lines become #. Take annotations from the schema itself when present, then from the $ref target, then from the first allOf branch. anyOf and oneOf provide no annotations. Annotate the root at the beginning of the document. For a table column, write # key: Title - Description above the header. In arrays, annotate only the first item. Annotations never change the data.

```tacit
# Order
# Order number
id 7
lines
  # sku: Article
  sku  qty
  A    1
```

<a id="section-8"></a>

## 8 Schemas in Tacit, example and open questions

A *.schema.tacit file is a JSON Schema written in Tacit. Read it with a meta-schema: either the default lite meta-schema, a flat document covering keywords from draft-03 through 2020-12 and treating unknown keywords as untyped, or the official 2020-12 meta-schema supplied through a registry. The expanded schema forms work with either meta-schema. The lite meta-schema also exists as a self-readable .tacit file. Headers form a chain in which a data document names its schema and the schema names the meta-schema.

The lite meta-schema accepts schema-valued dependencies and JSON string lists under dependencies, and a single schema or a marked tuple of subschemas under items. The const and default keywords accept any JSON value. Bare pairs on a subschema line require declared keyword names. Use explicit assignments for extension keywords or a bracketed Tacit list such as [a c] for a property dependency list.

The lite meta-schema enables schema shorthand through the x-tacit-schema-syntax annotation. Other meta-schemas may opt in by annotating the equivalent schema nodes.

- With the "subschema" annotation, a keyed subschema can begin with a bare JSON Schema type name. "name string" expands to a subschema whose first keyword is "type": "string". Indented keywords extend that subschema. An indented "type" is a duplicate key. A keyed subschema can also carry a type list on its first line, as in 'nick: string "null"'. The colon is optional. The spelled-out header 'nick type string "null"' also works. The type is the one positional argument of a subschema: named keywords may follow it on the same line as key=value assignments, as in "updated: string format=date minLength=10" or 'nick: string "null" minLength=1'. A bare word after an assignment, a word that is not a type name before an assignment, and an assignment to "type" are errors. A single word that contains #, / or : is a reference instead of a type, because type names never contain these characters: "item: $ref=#/$defs/item" sets the same reference using an assignment, and named keywords may follow it. The same shorthand applies to an assignment value whose property is a subschema: "tags: array items=string" and "rows: array items=#/$defs/row" give items {"type": "string"} and {"$ref": "#/$defs/row"}. A quoted value stays a string. Any other schema keywords go on indented lines below it. A marked subschema also accepts a type, type union, or reference followed by
optional named assignments. Examples include "- string", '- string "null"',
and "- meta/core description=x". A lone bare word that is neither a type,
reference nor declared keyword is an error. An explicit key followed by a
value uses the usual schema rules. For example, under the lite meta-schema,
`- pe integer` reads as `{"pe":"integer"}`. Boolean schemas keep their usual
interpretation. Indented keywords extend
the subschema. Compact formatters can shorten a marked reference-only schema
to its bare reference.
- With the "type" annotation, two or more space-separated JSON Schema type names form an array of strings. Bare and JSON-quoted names are allowed. The compact encoder writes type "null" as a quoted token inside this list, as in 'type string "null"'. A single type still produces a string. Bracketed Tacit lists such as [string "null"] and block forms remain available. The lite meta-schema declares x-tacit-positional as an array of strings, so it also accepts the inline list form, such as "x-tacit-positional zip city".

- With the "enum" annotation, a keyed enum may use an inline list of scalar tokens. Bare numbers, true, false, and null retain their JSON types. Use JSON quotes to preserve strings with spaces or strings that would otherwise read as numbers, booleans, or null. Bracketed lists can include nested values. In a keyed subschema, the enum keyword and its list may also appear on the first line, as in "currency: enum EUR CHF" or 'currency: enum [EUR CHF]'. Any indented sibling keywords extend that subschema.

Example schema (using an inline list for required and inline maps for id and total):

```tacit
type object
required name orders
properties
  name
    type string
  nick
    type
      string
      null
  tags
    type array
    items
      type string
  orders
    type array
    items
      $ref "#/$defs/order"
$defs
  order
    type object
    properties
      id type integer
      total type number
```

Example data:

```tacit
name Anna Schmidt
nick null
tags
  admin
  on call
orders
  id  total
  1   19.9
  22  5
```

Conformance: an implementation SHOULD pass the language-neutral cases in conformance/cases/core.json and round-trip every schema and valid test instance in the official JSON Schema Test Suite in both variants. The shared cases specify schema, Tacit text, and expected JSON values or error lines. See conformance/README.md for the comparison rules.

<a id="section-8-tacit-schema-annotations"></a>

### Tacit schema annotations

The [annotations schema](tacit-annotations.schema.json) describes the
supported keyword values for editors.

| Keyword | Purpose | Value | Inheritance | Error behavior |
| --- | --- | --- | --- | --- |
| [`x-tacit-positional`](#section-5-8) | Decoding. Declares the order of positional fields. | Array of at least two distinct declared scalar property names. | The first declaration wins in the effective schema. See the order below. | An invalid declaration is a schema error with a pointer to the annotation. |
| [`x-tacit-profile`](#section-8-reading-profiles) | Decoding. Adds positional declarations to a registry schema. | A reading overlay map keyed by schema pointers. | Applies in the selected profile, resolving references in their original resources. | Invalid imports, overlay pointers and conflicting declarations are schema errors. |
| [`x-tacit-schema-syntax`](#section-8) | Decoding. Enables JSON Schema shorthand. | `subschema`, `type`, or `enum`. | The first recognized declaration wins in the effective schema. See the order below. | An unrecognized value is ignored in default mode and reported as a schema error in strict mode. |
| [`x-tacit-format`](#section-10) | Presentation. Supplies formatter hints when requested. | A document configuration at the root, or local positional settings in a subschema. | Document defaults come from the root annotation. Local settings use the order below, independently per setting. | Invalid settings used by the formatter produce a configuration error. Local errors identify the affected data value. |

The effective annotation order is the schema itself, resolved references,
then its `allOf` parts. Legacy drafts that replace a schema with its
`$ref` target ignore its siblings. Annotations on `anyOf` and `oneOf`
branches apply within the branch and do not propagate to the parent
as a whole. [Strict schema mode](#section-3-strict-schema-mode) checks unknown
`x-tacit-*` keyword names.

<a id="section-8-reading-profiles"></a>

#### Imported reading profiles

A reading profile wraps one schema resource with a single
`allOf: [{ "$ref": "…" }]` and an `x-tacit-profile.reading` object.
The import identifies a resource root in the caller's registry. Resolve
relative imports using the wrapper's retrieval URI and declared ID under
its dialect. The wrapper and imported schema use the same dialect. Imports
never fetch the network and cannot import another profile. References
inside the imported schema retain their original resolution context.

Each member of `reading` maps an RFC 6901 schema pointer to an object
containing only `x-tacit-positional`. The pointer is relative to the
imported resource root, including when that resource has an embedded ID
or a registry alias. The empty pointer selects that root. Pointer
traversal follows the physical schema and cannot traverse a reference.
Each target must be a schema object, and the positional names must be
valid in its effective schema.

The overlay applies to every use of its target within this profile and
does not modify the registry. Declarations on the same target or on
schemas that apply together must agree. If several alternatives can
supply incompatible positional orders, the reader reports a schema
error unless it can select the alternative before interpreting positions.
When a header and a supplied schema select a profile, both selections
must identify the same resource. An alias of that profile agrees.

<a id="section-8-open-questions"></a>

### Open questions

- [ ] Final name (working title Tacit, extension .tacit) and media type.
- [ ] Expand LLM tests to models from other providers, larger and deeper data, and reading without a schema.

Version 0.2 introduced draft semantics through $schema ([Section 3](#section-3)), preservation of number kind ([Section 4](#section-4)), and display-width alignment ([Section 5](#section-5)). Version 0.3 added comments (Sections 2, 4 and 6). Version 0.4 introduced the working title Tacit, annotations ([Section 7](#section-7)), and the all-or-none marker rule ([Section 5](#section-5)). In the initial LLM test, Claude Haiku, Sonnet and Opus wrote all three test documents without loss using only a short primer. When reading an unmarked list, all three interpreted - x as a marked item.

<a id="section-9"></a>

## 9 Pretty-printing

The formatting specification in docs/formatting.md defines the reference
layouts and links to the executable Markdown fixtures. The language
rules in this document govern their interpretation.

A schema-aware formatter decodes the document under its schema and encodes the
result with the chosen layout options. It MUST preserve the decoded value,
including key order and number kind, and retain an existing $schema reference
unless the caller supplies a replacement. If the schema treats the header as
data, the formatter preserves it as data. Formatting MAY normalize the
header's quoting, indentation, separators, and the representation of arrays
or objects. A formatter operating through the data model discards structural
comments and preserves text that the decoder includes in string values. It MAY
generate fresh schema annotations with the encoder's comments option.

The reference CLIs expose this operation as format. They accept a document
whose $schema header identifies the schema, or an explicit schema and a
document path or stdin. They write the formatted document to stdout. Options
for tables, inline lists and inline maps select the corresponding encoder
layouts. Formatting the result again with the same options yields the same
layout.

The reference CLIs offer --compact as a presentation profile. It enables
inline maps and lists, packs eligible scalar runs in ordinary objects,
moves leading assignments onto the parent key line when the map has more
members, indents remaining members under a packed group summary, uses
explicit empty collections, and quotes multiword cells. Text blocks remain
blocks. The tables option still controls whether eligible object arrays
are rendered as tables.

A comment-preserving formatter may use the decoded value to choose the layout
and retain structural comments separately. If it repositions comments, they
must remain structural comments and the decoded value must remain the same.


<a id="section-10"></a>

## 10 Formatting configuration

Formatters MAY accept a JSON sidecar containing profile, defaults, and
paths. The root schema MAY carry the same object in x-tacit-format.
A formatter applies the annotation only when requested. The language
decoder MUST ignore both sources.

The optional profile is default or compact. The defaults object may set
assignmentSeparator to auto or equals, keyColon to omit, prefer or maps,
and emptyCollections to explicit or implicit-when-safe. With maps, a key
line carries the optional colon when the object's effective schema does
not declare the key under properties, that is, when the key is a name
from patternProperties, additionalProperties or an untyped object. In a
schema written in Tacit this marks property and definition names
(shop:, product:) and leaves JSON Schema keywords bare. The colon never
changes the decoded value. With the compact profile, schemaKeywordPacking
may be block (default) or inline. Inline permits named keyword assignments
after a subschema type shorthand when the assignment form is available
and respects formatting limits. This choice is independent of keyColon.
A bare empty value
is permitted only when the effective schema selects the same collection
type. Formatting preferences never change value types, presence, key
order, or number kind.

Use the formatter terms consistently: `default` and `compact` are
presentation profiles; `inline`, `block`, `table`, `markers`, `positional`,
and `named` are layout choices. `x-tacit-positional` declares positional
syntax in the decoding schema. The `positional` default, local hint, CLI
option, or path hint controls whether a formatter emits that syntax. A profile or layout
hint never changes how a Tacit token is decoded.

The paths object maps RFC 6901 JSON Pointers into the input data to one
of auto, inline, block, groups, table, nested-table, markers, rows,
positional, or named. A path hint
applies to the selected value only. A formatter MUST preserve the value
if the requested form is unavailable under the effective schema. It may
use the ordinary layout in that case.

A positional path opts a keyed object into position-based encoding and
falls back to named fields if that form is unavailable. A named path
keeps separate named fields. These paths override the document's
positional default. An explicit false positional option disables all
positional output. An explicit true enables positional output for
eligible objects while respecting named and block paths.

When schema hints are enabled, a nested object schema may supply a Boolean
`positional` or a `positionalSeparator` of `space`, `auto`, or `comma`.
Put the settings directly inside `x-tacit-format` or inside its `defaults`
object. The formatter MUST report an error if an annotation it uses mixes
the two forms, contains another setting, or supplies an invalid value.
The diagnostic gives the JSON Pointer to the affected data value.
Each setting applies only to the keyed object selected by that schema and
overrides the corresponding document default, including a sidecar default.
An explicit formatter option or a positional, named, or block path takes
precedence over the local `positional` hint. The local separator is used
whenever the formatter emits positions for that object. The first valid
value for each hint is taken from the schema itself, then its resolved
references, then its `allOf` parts. Hints on `anyOf` and `oneOf` alternatives
are not propagated from those alternatives to the parent schema.

When schema hints are enabled, a sidecar overrides the schema profile,
individual default fields, and matching paths. A decoding schema and a
formatting configuration are independent. The defaults may also set packing
to all or records and lineWidth to a positive integer. The records mode
restricts automatic key packing to object array records. lineWidth is a soft
limit in Unicode code points, including indentation. Formatters may exceed
it when a value cannot be split without changing its meaning. See docs/format-config.md for
option details and executable fixtures.

The defaults.inlineContainers setting chooses block (default) or bracketed.
Bracketed layout can be emitted where it fits within the configured width
(default 100 code points for bracketed output) and comments can be preserved.
The legacy defaults.inlineMapSeparator setting is accepted for configuration compatibility. Explicit maps always use colon pairs.
These settings control encoding only.

The optional Boolean defaults.inlineLists and defaults.inlineMaps select
automatic inline layout for eligible keyed lists and maps. If omitted,
the profile and packing rules select it. Explicit encoder options
override the defaults. Explicit inline and block path hints still apply.
Disabling inline maps prevents moving packed fields up to the map key line.
Bracketed containers and packing within blocks use their own settings.
The optional Boolean defaults.markers prefers explicit markers for object
arrays that are not formatted as tables. Explicit options and path layouts
can override the preference. Markers required by the syntax remain.

The defaults.listSeparator setting controls eligible inline scalar lists.
auto (default) selects comma-space where it removes quotes around a
multiword item and no item contains comma-space. space prefers space
separation. comma prefers comma-space for lists with at least two items.
If the preferred layout does not fit, the encoder may try a space-separated
list or use the ordinary block layout. The decoder accepts both forms.

Use `yes` and `no` for answers and `on` and `off` for toggles. The
decoder recognizes these words only where the schema allows Boolean and
excludes strings, so ordinary text and Boolean-or-string values keep their
meaning.

The `defaults.booleanStyle` setting selects `true-false` (default), `yes-no`,
or `on-off`. Alternate spellings are emitted only in scalar positions that
accept the aliases. Bracketed containers and positions that also allow string
keep the canonical Boolean spelling.

The defaults.positionalSeparator setting applies when positional formatting
is enabled. space (default) writes space-separated values. auto selects
comma-space when it saves quotes on a multiword value and no positional
value contains comma-space. comma prefers comma-space for at least two
positions, quoting literal commas as required. If comma mode is ineligible
or does not fit, the encoder falls back to spaces or named fields.

The `defaults.tables` and `defaults.comments` settings take Boolean values
and default to false. Tables prefer tabular layouts for eligible object
arrays unless a path selects another layout. Comments enable generation
of annotations from schema titles and descriptions. Explicit formatter
options take precedence over these defaults.


<a id="section-11"></a>

## 11 Syntax grammar

The grammar uses Parsing Expression Grammar (PEG) notation. A slash
selects the first matching alternative. `&` and `!` test the next input
without consuming it. The physical-line lexer supplies `LF`, `INDENT`
and `DEDENT` before the grammar runs. The private-use characters in the
executable copy represent those tokens only.

The physical-line lexer splits at LF and removes trailing spaces as
described in [Section 2](#section-2). A CRLF line ending can be normalized
to LF before lexing. The indentation stack starts at zero. A larger
indent opens a block. A smaller indent closes structural blocks and must
reach an enclosing indent. Structural lines reject tabs in indentation.
Before projecting a syntax line into the document grammar, remove any
end-of-line comment and the space padding before it. Keep full comment
lines and all text-block content intact for the caller.

Blank lines and comments do not change the stack.

When `- t` supplies the first key line of a compact object item under
[Section 5.4](#section-5-4), the item has a virtual continuation at the
marker's indent plus two ASCII spaces. A dedent within that item can
reach this level even if its first child was indented more deeply.
The continuation ends at the next content line at or above the marker's
level. A bare `-` takes its child indentation from the following block.

For a selected text block, strip only the block's base indent under
[Section 4](#section-4). The remaining spaces and tabs are content and
do not push or pop structural indentation. A line beginning with `#`
in text block content is data.

The PEG defines the token, quoted-string, and bracketed-container
syntax for a selected form. At document level it enumerates candidate
forms. The decoder selects the applicable form as specified in
[Sections 4](#section-4), [5](#section-5) and [7](#section-7). For example,
the same line can be a key and value, a row, or string content.
`RawText` preserves that possibility. It cannot be used to recover from
a syntax error once the applicable form has been selected. Literal tabs
are permitted in comment content and in text blocks as specified by D4.

The checker tests structural dedents and rejects tabs outside comments
and selected text blocks. After normalizing CRLF and splitting physical
lines, it rejects any other raw C0 controls and DEL. Escape control
characters in quoted strings when they are data. It treats a nonempty marker as a candidate for
the compact continuation. The fixture runner projects a source span as
text block content when removing its literal base indent produces an
expected multiline string or a tab-bearing string in an indented block.
This preserves relative indentation while exercising the same lexer on
root strings, marked strings, and keyed text. The projection uses fixture
expectations to exercise the lexer; it does not infer a production
document's schema or replace form selection. For every successful
fixture, the checker uses the reference decoder to locate the spans
read as bracketed values. It checks each span directly with the
corresponding PEG production, including nested containers. This avoids
classifying bracket-looking strings as containers.

The header is recognized only at the document start after any leading
blank or comment lines, under [Section 7](#section-7).
For bracketed containers, test for an unquoted separator comma at the
current level first. Use the comma production if one is present and
the space production otherwise. The PEG encodes that choice with
ordered alternatives and entry-boundary lookahead. Spaces at entry
edges are padding in comma mode. A nested container runs its own
choice. D1–D6 in [Section 4](#section-4) define the separator details and
restrictions.

The grammar describes syntax. Effective schema evaluation, scalar types
(R2), union selection including the `integer|string` fallback, Boolean
aliases, and type errors are specified in
[Sections 3](#section-3) and [4](#section-4). Schema-dependent eligibility
for tables and positional forms is specified in [Section 5](#section-5).
The PEG itself checks candidate syntax without applying a schema.

<!-- BEGIN GENERATED TACIT PEG -->
```peg
// The physical-line lexer inserts these two markers. See the specification.
Document = Trivia* Header? Node* !.
Trivia = Comment? LF
Node = INDENT (Line Node*)? DEDENT / Line
Line = (Comment / Marker / Packed / Table / KeyLine / Value &LF / RawText)? LF
Header = "$schema" ":"? Space+ (!"\t" LineChar)+ LF
Comment = "#" RawText?
Marker = "-" (Space+ (Packed / KeyLine / Value / RawText))? &LF
Packed = Assignment (Space+ Assignment)* &LF
KeyLine = Key (":" &LF / Colon LineValue / Space+ LineValue)? &LF
LineValue = (Packed / Table / PositionalPrefix / Value) &LF / RawText
Table = Cell (Space Space+ Cell)+ &LF
Cell = Quoted / (!(Space Space / LF / "\t") LineChar)+
PositionalPrefix = Value (Space+ Value)+ &LF
Assignment = AssignmentKey "=" Value
AssignmentKey = Quoted / (!(WhiteSpace / "\uFEFF" / Equals / ColonBoundary / Bracket / '"') LineChar)+
Key = Quoted / (!(Space / LF / Equals / ColonBoundary / Bracket / '"' / "\t") LineChar)+

Value = Quoted / Container / Bare
Container = List / Map / Arguments
List = "[" Space* (&OwnComma ListEntry (Separator ListEntry)+ / !OwnComma (SpaceValue (Space+ SpaceValue)*)?) Space* "]"
ListEntry = CommaValue Space* &(CommaBoundary / "]")
Map = "{" Space* (&OwnComma MapEntry (Separator MapEntry)+ / !OwnComma (MapPair (Space+ MapPair)*)?) Space* "}"
MapEntry = ExplicitKey Space* Colon CommaValue Space* &(CommaBoundary / "}")
MapPair = ExplicitKey Space* Colon SpaceValue
Arguments = "(" Space* (&OwnComma CommaArguments / !OwnComma SpaceArguments?) Space* ")"
CommaArguments = CommaNamed (Separator CommaNamed)*
               / CommaPosition (Separator CommaPosition)* (Separator CommaNamed)*
CommaPosition = CommaValue Space* &(CommaBoundary / ")")
CommaNamed = ExplicitKey "=" CommaPosition
SpaceArguments = Named (Space+ Named)*
               / SpacePosition (Space+ SpacePosition)* (Space+ Named)*
SpacePosition = !Named SpaceValue
Named = ExplicitKey "=" SpaceValue

SpaceValue = Quoted / Container / Bare
CommaValue = Quoted / Container / Bare (Space+ Bare)*
ExplicitKey = Quoted / Bare
Bare = (!(Space / Equals / ColonBoundary / CommaBoundary / TrailingPunctuation / Reserved) LineChar)+
OwnComma = (Quoted / Container / !(Bracket / '"' / CommaBoundary / LF) LineChar)* CommaBoundary
TrailingPunctuation = [,:] &("]" / "}" / ")")
Separator = Space* "," Space+
CommaBoundary = "," &(Space / LF)
ColonBoundary = ":" &(Space / LF)
Colon = ":" Space+
Equals = "="
Reserved = Bracket / '"' / WhiteSpace / [\u0000-\u001f\u007f]
Bracket = "[" / "]" / "{" / "}" / "(" / ")"
Quoted = '"' (Escape / [^"\\\u0000-\u001f\u007f])* '"'
Escape = "\\" (["\\/bfnrt] / "u" (HighSurrogate "\\u" LowSurrogate / !SurrogatePrefix Hex Hex Hex Hex))
HighSurrogate = [dD] [89aAbB] Hex Hex
LowSurrogate = [dD] [c-fC-F] Hex Hex
SurrogatePrefix = [dD] [89a-fA-F]
Hex = [0-9a-fA-F]

RawText = LineChar+
LineChar = ![\u0000-\u0008\u000A-\u001F\u007F\uE000\uE001] .
WhiteSpace = [\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028-\u2029\u202F\u205F\u3000]
Space = " "
LF = "\n"
INDENT = "\uE000"
DEDENT = "\uE001"
```
<!-- END GENERATED TACIT PEG -->
