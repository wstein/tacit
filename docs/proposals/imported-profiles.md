# Imported Tacit profiles

This proposal extends the design in [#65](https://github.com/wstein/tacit/issues/65).
A Tacit reading profile imports one JSON Schema and adds annotations
without editing the imported resource. An optional formatting profile
can change the layout of those same values.

## Profile shape

Use a JSON Schema wrapper with a single reference under `allOf`.
This retains the meaning of the import in older drafts that ignore
siblings of `$ref`. The wrapper declares the same dialect as the
imported root. Its own `$id`, when present, identifies the wrapper.

An illustrative JSON representation follows. A Tacit schema document
may encode the same wrapper after the meta-schema recognizes the new
annotation.

```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "$id": "https://example.org/tacit/person-profile",
  "allOf": [{ "$ref": "https://example.org/schemas/person" }],
  "x-tacit-profile": {
    "reading": {
      "/$defs/address": { "x-tacit-positional": ["zip", "city"] }
    }
  },
  "x-tacit-format": {
    "defaults": { "positional": true, "tables": true },
    "paths": { "/address": "named" }
  }
}
```

The example accepts a positional address while the writer emits named
fields at `/address`. The `x-tacit-format.paths` keys are **instance
pointers**. The `reading` keys are **schema pointers**.

A data document can select this reading profile with
`$schema person.profile.tacit`, resolved in the same context as other
schema headers. When a caller supplies a reader schema and the document
also has a header, and either selects a reading profile, both selections
must resolve to the same reading profile identity. An alias of the same
profile agrees. Selecting the imported schema directly or choosing a
different profile over it creates a conflict. An unresolved or conflicting
selection is a schema-selection error. If neither selection is a profile,
existing schema selection behavior still applies.

## Imports and reference identity

- Resolve the wrapper's import with the existing draft-aware resolver
  and registry. A relative import resolves against the wrapper's
  retrieval URI or its declared `$id` base, following the wrapper dialect.
- The import must name a schema resource root. References inside it
  keep the original bases, dialects, anchors, and registry identities.
  An embedded `$id` establishes its usual resource boundary.
- The reader resolves resources from the sources explicitly provided by
  the caller. Missing resources are schema errors. Selecting a profile
  creates no network fetches.
- A registry alias is another name for the same resource. Two different
  resources claiming the same canonical ID are an error. Applying an
  overlay creates a profile-local view and never mutates shared schema
  resources, even when two profiles share a registry.
- Profile imports are limited to one hop. Ordinary schema references
  inside the imported resource still use the existing resolver, including
  recursive and dynamic references where the dialect permits them.

## Reading overlays

For the first version, every target is an RFC 6901 pointer rooted at
the resolved imported schema resource. The empty pointer selects that
resource root, including when a registry document embeds it under its
own `$id`. A registry alias and the same resource loaded standalone
give pointers the same base. Pointers can address descendant embedded
resources by their physical location beneath the imported resource root.
They do not follow a reference to another document. Reject unresolved
pointers, targets that are not schema objects, and any annotation besides
`x-tacit-positional`. Validate positional names against the effective
schema at that target.

Attach an overlay to the target schema object's identity in the
profile-local resolver. Every use of that object receives the same
overlay, whether reached directly, through a local reference, or
through a registry alias. When a dynamic reference selects a schema,
use the annotations of that selected schema. An overlay cannot change
reference resolution or add JSON Schema assertions.

## Conflict rules

- An overlay and an existing annotation must agree if both declare an
  ordered position list for the same schema object. Repeat declarations
  with the same list are equivalent. Reject a different list and report
  the overlay pointer and original declaration.
- Reject incompatible position lists from schemas that can apply together
  to one effective object. For alternatives with different declared
  lists, a read may proceed if existing schema selection resolves the
  alternative before positional tokens are interpreted. Otherwise report
  a schema error. Position order never depends on branch or import order.
- A formatting profile contains only `x-tacit-format` settings. It can
  be selected by the formatter without changing the document's reading
  profile. It cannot provide or replace `x-tacit-positional`.
- Formatting precedence stays explicit options, then a selected layout
  configuration, then the reading profile's layout defaults. The
  effective reading schema still decides whether any emitted layout
  can round-trip.

## Implementation and acceptance

1. Register the annotation and permit it on schema documents. Resolve
   imports through the current registry and cover Draft 7 and 2020-12.
2. Build the immutable overlay index and use it in the existing
   positional-field lookup. Add shared cases for a reused reference,
   an escaped pointer, embedded `$id`, missing imports and disallowed
   targets, conflicts, and two profiles over one registry.
3. Exercise the same reading profile with named and positional
   writer layouts. Decode both outputs under that reading profile
   and compare values in Ruby, TypeScript, and Elixir.

For the embedded import case, put a schema resource with `$id` equal to
`urn:person` at `/$defs/P` in a bundle. Give the resource an address
schema at `/properties/address`. Import `urn:person` by its ID and
through a registry alias, then repeat with the same resource loaded
standalone. In all three setups the overlay pointer
`/properties/address` enables `address 10115 Berlin` with positions
`zip` and `city`. The bundle-relative spelling
`/$defs/P/properties/address` fails in this example.

For schema selection, pair an explicit reading profile with a header
that names an alias of it. Then pair the same header with the bare
imported schema as the explicit reader schema. The first pair agrees
and the second reports a schema-selection error.

The implemented reading-profile rules are in the [specification](../../spec/tacit-0.10.md#section-8-reading-profiles).
Separate selection of a layout profile remains a follow-up.
