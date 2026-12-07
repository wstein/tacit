"""Schema resource resolution and Tacit annotations."""

from collections.abc import Iterator, Sequence
from dataclasses import dataclass
from re import Pattern
from urllib.parse import unquote, urldefrag, urljoin, urlsplit, urlunsplit

from ._meta_light import META_LIGHT
from .chars import SCHEMA_ANNOTATIONS, SCHEMA_FORMS, SCHEMA_TYPES
from .errors import schema_error
from .pattern import compile_pattern
from .value import Number, Object, Value, parse_json, quote

_ROOT = "https://tacit.invalid/__schema/root"
_PROFILE = "x-tacit-profile"
_POSITIONAL = "x-tacit-positional"
_MAP_CHILDREN = (
    "properties",
    "patternProperties",
    "definitions",
    "$defs",
    "dependentSchemas",
    "dependencies",
)
_CHILDREN = (
    "allOf",
    "anyOf",
    "oneOf",
    "items",
    "prefixItems",
    "additionalProperties",
    "additionalItems",
    "not",
    "if",
    "then",
    "else",
    "contains",
    "propertyNames",
    "unevaluatedItems",
    "unevaluatedProperties",
    "contentSchema",
)


def _mapping(value: Value) -> Object:
    return value if isinstance(value, dict) else {}


def _array(value: Value) -> list[Value]:
    return value if isinstance(value, list) else []


def pointer_escape(key: str) -> str:
    return key.replace("~", "~0").replace("/", "~1")


def value_kind(value: Value) -> str:
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "boolean"
    if isinstance(value, Number):
        return "integer" if value.is_integer() else "number"
    if isinstance(value, str):
        return "string"
    return "array" if isinstance(value, list) else "object"


def _draft(token: Value, default: int = 0) -> int:
    if isinstance(token, str):
        for text, value in [
            ("draft-03", 3),
            ("draft-04", 4),
            ("draft-06", 6),
            ("draft-07", 7),
            ("2019-09", 2019),
            ("2020-12", 2020),
        ]:
            if text in token:
                return value
    return default


def _address(base: str, reference: str) -> str:
    """Resolve hierarchical URI references, including custom schemes."""
    parts = urlsplit(base)
    if reference.startswith("#"):
        return urldefrag(base)[0] + reference
    if urlsplit(reference).scheme:
        return reference
    proxy = urlunsplit(("https", parts.netloc, parts.path, parts.query, parts.fragment))
    target = urlsplit(urljoin(proxy, reference))
    return urlunsplit(
        (parts.scheme, target.netloc, target.path, target.query, target.fragment)
    )


def _resource(uri: str) -> str:
    return urldefrag(uri)[0]


@dataclass(frozen=True, slots=True)
class _Location:
    node: Value
    resource: str
    path: str
    draft: int
    document: str

    @classmethod
    def start(cls, resource: str, draft: int) -> "_Location":
        return cls(None, resource, "", draft, resource)

    @property
    def key(self) -> tuple[str, str]:
        return self.resource, self.path

    def child(self, node: Value, path: str) -> "_Location":
        schema = _mapping(node)
        draft = _draft(schema.get("$schema"), self.draft)
        identifier = schema.get("id" if 3 <= draft <= 4 else "$id")
        legacy_ref = 0 < draft <= 7 and isinstance(schema.get("$ref"), str)
        resource = self.resource
        if (
            isinstance(identifier, str)
            and not identifier.startswith("#")
            and not legacy_ref
        ):
            resource = _resource(_address(resource, identifier))
        return _Location(node, resource, self.path + path, draft, self.document)

    def children(self) -> Iterator["_Location"]:
        schema = _mapping(self.node)
        for keyword in _MAP_CHILDREN:
            for key, node in _mapping(schema.get(keyword)).items():
                if isinstance(node, dict):
                    yield self.child(node, "/" + keyword + "/" + pointer_escape(key))
        for keyword in _CHILDREN:
            node = schema.get(keyword)
            if isinstance(node, dict):
                yield self.child(node, "/" + keyword)
            elif isinstance(node, list):
                for i, child in enumerate(node):
                    if isinstance(child, dict):
                        yield self.child(child, f"/{keyword}/{i}")


class Schema:
    """A schema with an in-memory registry and optional strict diagnostics."""

    def __init__(
        self, value: Value, registry: Sequence[Value], draft: str, strict: bool
    ) -> None:
        retrieval = _ROOT
        for item in registry:
            if (
                isinstance(item, list)
                and len(item) == 2
                and isinstance(item[0], str)
                and item[1] == value
            ):
                retrieval = _resource(_address(_ROOT, item[0]))
                break
        initial = _Location.start(retrieval, _draft(draft))
        self._root = initial.child(value, "")
        self._resources: dict[str, _Location] = {}
        self._anchors: dict[str, _Location] = {}
        self._sites: dict[tuple[str, str], _Location] = {}
        self._overlays: dict[tuple[str, str], tuple[Value, str]] = {}
        self._dynamic_root = self._root.resource
        self._reading = _PROFILE in _mapping(value)
        self._index(self._root, None)
        self._register(retrieval, self._root)
        deferred: list[tuple[str, str]] = []
        for index, entry in enumerate(registry):
            if (
                isinstance(entry, list)
                and len(entry) == 2
                and isinstance(entry[0], str)
            ):
                address = _resource(_address(self._root.resource, entry[0]))
                document = entry[1]
                if isinstance(document, str):
                    deferred.append(
                        (address, _resource(_address(self._root.resource, document)))
                    )
                    continue
                location = (
                    self._root
                    if document == value
                    else _Location.start(address, initial.draft).child(document, "")
                )
                if location is not self._root:
                    self._index(location, None)
                self._register(
                    address, self._resources.get(location.resource, location)
                )
            else:
                location = _Location.start(f"{_ROOT}/registry/{index}", initial.draft)
                self._index(location.child(entry, ""), None)
        for alias, address in deferred:
            if address in self._resources:
                self._register(alias, self._resources[address])
        self._discover_pointer_targets()
        if self._reading:
            self._install_profile()
        if strict:
            visited: set[tuple[str, str]] = set()
            for location in list(self._resources.values()):
                self._check_strict(location, visited)

        visited_patterns: set[tuple[str, str]] = set()
        for location in list(self._resources.values()):
            self._check_patterns(location, visited_patterns)

    @classmethod
    def from_value(
        cls,
        value: Value,
        *,
        registry: Sequence[Value] = (),
        draft: str = "",
        strict: bool = False,
    ) -> "Schema":
        return cls(value, registry, draft, strict)

    @classmethod
    def meta_light(cls) -> "Schema":
        return cls.from_value(parse_json(META_LIGHT))

    def has_document_format(self) -> bool:
        return "x-tacit-format" in _mapping(self._root.node)

    def document_format(self) -> Value:
        return _mapping(self._root.node).get("x-tacit-format")

    @property
    def root(self) -> "Effective":
        return self._effective(self._root)

    def select_header(self, reference: str) -> None:
        selected = self._reference(self._root, reference)
        other_profile = selected is not None and _PROFILE in _mapping(selected.node)
        if (self._reading or other_profile) and selected != self._root:
            raise schema_error(
                "/$schema",
                "header and supplied schema must select the same reading profile",
            )

    def _register(self, address: str, location: _Location) -> None:
        previous = self._resources.get(address)
        if self._reading and previous is not None:
            if previous.node != location.node:
                raise schema_error(
                    "/allOf/0/$ref", "duplicate schema resource ID " + address
                )
        else:
            self._resources[address] = location

    def _index(self, location: _Location, parent_resource: str | None) -> None:
        self._sites[location.document, location.path] = location
        base = location.resource
        if parent_resource != base:
            self._register(base, location)
        node = _mapping(location.node)
        for keyword in ("$anchor", "$dynamicAnchor"):
            anchor = node.get(keyword)
            if isinstance(anchor, str):
                self._anchors[base + "#" + anchor] = location
        identifier = node.get("id" if 3 <= location.draft <= 4 else "$id")
        if (
            0 < location.draft <= 7
            and isinstance(identifier, str)
            and identifier.startswith("#")
        ):
            self._anchors[base + identifier] = location
        for child in location.children():
            self._index(child, base)

    def _follow(self, root: _Location, pointer: str) -> _Location:
        current = root
        segments = pointer.split("/")[1:]
        for index, segment in enumerate(segments):
            key = segment.replace("~1", "/").replace("~0", "~")
            node = current.node
            if isinstance(node, list):
                value = next(
                    (child for offset, child in enumerate(node) if str(offset) == key),
                    None,
                )
            else:
                value = _mapping(node).get(key)
            suffix = "/" + segment
            path = current.path + suffix
            known = self._sites.get((root.document, path))
            if known is not None:
                current = known
            elif index + 1 == len(segments):
                current = current.child(value, suffix)
            else:
                current = _Location(
                    value, current.resource, path, current.draft, root.document
                )
        return current

    def _discover_pointer_targets(self) -> None:
        # A pointer can make an otherwise arbitrary value a schema site.
        # Index explicitly referenced containers before resolving their descendants.
        while True:
            pending = []
            for source in self._sites.values():
                for keyword in ("$ref", "$dynamicRef"):
                    reference = _mapping(source.node).get(keyword)
                    if isinstance(reference, str):
                        uri, fragment = urldefrag(_address(source.resource, reference))
                        pointer = unquote(fragment)
                        if pointer.startswith("/"):
                            depth = (
                                self._resources[uri].path.count("/")
                                if uri in self._resources
                                else 0
                            )
                            pending.append(
                                (depth + pointer.count("/"), source, reference)
                            )
            size = len(self._sites)
            for _, source, reference in sorted(pending, key=lambda entry: entry[0]):
                target = self._reference(source, reference)
                if (
                    target is not None
                    and (target.document, target.path) not in self._sites
                ):
                    self._index(target, _resource(_address(source.resource, reference)))
            if len(self._sites) == size:
                return

    def _reference(
        self, source: _Location, reference: str, dynamic: bool = False
    ) -> _Location | None:
        uri, token = urldefrag(_address(source.resource, reference))
        start = 0
        while (index := token.find("%", start)) >= 0:
            digits = token[index + 1 : index + 3]
            if len(digits) != 2 or any(
                digit not in "0123456789abcdefABCDEF" for digit in digits
            ):
                return None
            start = index + 3
        try:
            fragment = unquote(token, errors="strict")
        except UnicodeDecodeError:
            return None
        if fragment.startswith("/"):
            resource = self._resources.get(uri)
            target = self._follow(resource, fragment) if resource is not None else None
            return (
                target
                if target is not None and isinstance(target.node, (dict, bool))
                else None
            )
        if not fragment:
            return self._resources.get(uri)
        target = self._anchors.get(uri + "#" + fragment)
        if (
            dynamic
            and target is not None
            and _mapping(target.node).get("$dynamicAnchor") == fragment
        ):
            outer = self._anchors.get(self._dynamic_root + "#" + fragment)
            if (
                outer is not None
                and _mapping(outer.node).get("$dynamicAnchor") == fragment
            ):
                return outer
        return target

    def _references(self, source: _Location) -> Iterator[_Location]:
        for keyword in ("$ref", "$dynamicRef"):
            reference = _mapping(source.node).get(keyword)
            if isinstance(reference, str):
                target = self._reference(source, reference, keyword == "$dynamicRef")
                if target is not None:
                    if (target.document, target.path) not in self._sites:
                        self._index(
                            target, _resource(_address(source.resource, reference))
                        )
                    yield target

    def _sources(
        self, source: _Location, active: frozenset[tuple[str, str]] = frozenset()
    ) -> tuple[_Location, ...]:
        if not isinstance(source.node, dict) or source.key in active:
            return ()
        active = active | {source.key}
        legacy = 0 < source.draft <= 7 and isinstance(source.node.get("$ref"), str)
        if (
            source.draft == 0
            and isinstance(source.node.get("$ref"), str)
            and isinstance(source.node.get("$id"), str)
        ):
            return ()
        if not legacy:
            sources = [source]
        elif source.key in self._overlays:
            sources = [
                _Location(
                    {}, source.resource, source.path, source.draft, source.document
                )
            ]
        else:
            sources = []
        for target in self._references(source):
            sources.extend(self._sources(target, active))
        if not legacy:
            for index, branch in enumerate(_array(source.node.get("allOf"))):
                sources.extend(
                    self._sources(source.child(branch, f"/allOf/{index}"), active)
                )
        return tuple(sources)

    def _effective(self, source: _Location) -> "Effective":
        return Effective(self, self._sources(source))

    @staticmethod
    def _pattern(source: _Location, expression: str) -> Pattern[str]:
        try:
            return compile_pattern(expression)
        except ValueError as error:
            pointer = source.path + "/patternProperties/" + pointer_escape(expression)
            raise schema_error(
                pointer, f"invalid or unsupported patternProperties expression: {error}"
            ) from error

    def _check_patterns(self, source: _Location, visited: set[tuple[str, str]]) -> None:
        if source.key in visited:
            return
        visited.add(source.key)
        for expression in _mapping(_mapping(source.node).get("patternProperties")):
            self._pattern(source, expression)
        for child in source.children():
            self._check_patterns(child, visited)
        for target in self._references(source):
            self._check_patterns(target, visited)

    def _check_strict(self, source: _Location, visited: set[tuple[str, str]]) -> None:
        if source.key in visited:
            return
        visited.add(source.key)
        node = _mapping(source.node)
        for key, value in node.items():
            if key.startswith("x-tacit-") and key not in SCHEMA_ANNOTATIONS:
                raise schema_error(
                    source.path + "/" + pointer_escape(key), "unknown Tacit annotation"
                )
            if key == "x-tacit-schema-syntax" and value not in SCHEMA_FORMS:
                raise schema_error(
                    source.path + "/" + key,
                    "expected a recognized Tacit schema shorthand",
                )
        for child in source.children():
            self._check_strict(child, visited)
        for keyword in ("$ref", "$dynamicRef"):
            reference = node.get(keyword)
            if not isinstance(reference, str):
                continue
            target = self._reference(source, reference, keyword == "$dynamicRef")
            if reference.startswith("#") and (
                target is None or not isinstance(target.node, (dict, bool))
            ):
                raise schema_error(
                    source.path + "/" + keyword,
                    "unresolved local schema reference " + quote(reference),
                )
            if target is not None:
                if (target.document, target.path) not in self._sites:
                    self._index(target, _resource(_address(source.resource, reference)))
                self._check_strict(target, visited)

    def _install_profile(self) -> None:
        root = self._root
        node = _mapping(root.node)
        allowed = {
            "$schema",
            "$id",
            "id",
            "$comment",
            "title",
            "description",
            "allOf",
            _PROFILE,
            "x-tacit-format",
        }
        for keyword in node:
            if keyword not in allowed:
                raise schema_error(
                    "/" + pointer_escape(keyword),
                    "a reading profile cannot add schema assertions",
                )
        profile = _mapping(node.get(_PROFILE))
        reading = profile.get("reading")
        if list(profile) != ["reading"] or not isinstance(reading, dict):
            raise schema_error("/x-tacit-profile", "expected a reading overlay map")
        branches = _array(node.get("allOf"))
        branch = _mapping(branches[0]) if len(branches) == 1 else {}
        reference = branch.get("$ref")
        if (
            list(branch) != ["$ref"]
            or not isinstance(reference, str)
            or not reference
            or urldefrag(reference)[1]
        ):
            raise schema_error(
                "/allOf", "expected one reference to a schema resource root"
            )
        imported = self._resources.get(_resource(_address(root.resource, reference)))
        if imported is None or not isinstance(imported.node, dict):
            raise schema_error("/allOf/0/$ref", "imported schema resource is missing")
        if _PROFILE in imported.node:
            raise schema_error("/allOf/0/$ref", "cannot import a reading profile")
        if root.draft != imported.draft:
            raise schema_error(
                "/allOf/0/$ref", "profile and imported schema must use the same draft"
            )

        self._dynamic_root = imported.resource
        targets: dict[str, _Location] = {}
        pending = [imported]
        while pending:
            location = pending.pop()
            relative = location.path[len(imported.path) :]
            if relative in targets:
                continue
            targets[relative] = location
            pending.extend(location.children())
            for target in self._references(location):
                if target.path.startswith(imported.path + "/"):
                    pointer = target.path[len(imported.path) :]
                    if self._follow(imported, pointer) == target:
                        pending.append(target)
        overlays = []
        for path, overlay in reading.items():
            pointer = "/x-tacit-profile/reading/" + pointer_escape(path)
            selected = targets.get(path)
            if selected is None:
                raise schema_error(
                    pointer, "overlay pointer must select a schema object"
                )
            annotation = _mapping(overlay)
            if list(annotation) != [_POSITIONAL]:
                raise schema_error(pointer, "expected only x-tacit-positional")
            fields = annotation[_POSITIONAL]
            definition = _mapping(selected.node)
            if _POSITIONAL in definition and definition[_POSITIONAL] != fields:
                raise schema_error(
                    pointer,
                    "conflicting positional declaration at "
                    + selected.path
                    + "/"
                    + _POSITIONAL,
                )
            self._overlays[selected.key] = (fields, pointer + "/" + _POSITIONAL)
            overlays.append(selected)
        for target in overlays:
            self._effective(target).positions()


def _declared(node: Object) -> set[str]:
    kind = node.get("type")
    if isinstance(kind, str):
        return set() if kind == "any" else {kind}
    if isinstance(kind, list):
        return {token for token in kind if isinstance(token, str)}
    if "const" in node:
        return {value_kind(node["const"])}
    return {value_kind(value) for value in _array(node.get("enum"))}


@dataclass(frozen=True, slots=True)
class Effective:
    schema: Schema
    sources: tuple[_Location, ...] = ()

    def keyword(self, keyword: str) -> Value:
        for location in self.sources:
            node = _mapping(location.node)
            if keyword in node:
                value = node[keyword]
                if keyword != "x-tacit-schema-syntax" or value in SCHEMA_FORMS:
                    return value
        return None

    def local_format_nodes(self) -> Iterator[Value]:
        for source in self.sources:
            node = _mapping(source.node)
            if source != self.schema._root and "x-tacit-format" in node:
                yield node["x-tacit-format"]

    def allows(
        self, kind: str, active: frozenset[tuple[str, str]] = frozenset()
    ) -> bool:
        for location in self.sources:
            if location.key in active:
                continue
            node = _mapping(location.node)
            declared = _declared(node)
            if (
                declared
                and kind not in declared
                and not (kind == "integer" and "number" in declared)
            ):
                return False
            visited = active | {location.key}
            for keyword in ("anyOf", "oneOf"):
                branches = _array(node.get(keyword))
                if branches and not any(
                    self.schema._effective(
                        location.child(branch, f"/{keyword}/{index}")
                    ).allows(kind, visited)
                    for index, branch in enumerate(branches)
                ):
                    return False
        return True

    def only(self, kind: str) -> bool:
        return self.allows(kind) and all(
            other == kind
            or (kind == "number" and other == "integer")
            or not self.allows(other)
            for other in SCHEMA_TYPES
        )

    def container(self) -> bool:
        return self.allows("array") or self.allows("object")

    def _branches(
        self, source: _Location, keyword: str, kind: str
    ) -> list["Effective"]:
        matches = []
        for index, branch in enumerate(_array(_mapping(source.node).get(keyword))):
            candidate = self.schema._effective(
                source.child(branch, f"/{keyword}/{index}")
            )
            if candidate.allows(kind):
                matches.append(candidate)
        return matches

    def _shaped_sources(self, kind: str) -> tuple[_Location, ...]:
        selected = list(self.sources)
        for source in self.sources:
            for keyword in ("anyOf", "oneOf"):
                matches = self._branches(source, keyword, kind)
                if len(matches) == 1:
                    selected.extend(matches[0].sources)
        return tuple(selected)

    def property(self, key: str) -> "Effective":
        sources = self._shaped_sources("object")
        children = [
            child
            for source in sources
            if key in (fields := _mapping(_mapping(source.node).get("properties")))
            for child in self.schema._sources(
                source.child(fields[key], "/properties/" + pointer_escape(key))
            )
        ]
        if not children:
            for source in sources:
                for pattern, value in _mapping(
                    _mapping(source.node).get("patternProperties")
                ).items():
                    if self.schema._pattern(source, pattern).search(key) is not None:
                        return self.schema._effective(
                            source.child(
                                value, "/patternProperties/" + pointer_escape(pattern)
                            )
                        )
        if not children:
            for source in sources:
                node = _mapping(source.node)
                if "additionalProperties" in node:
                    children.extend(
                        self.schema._sources(
                            source.child(
                                node["additionalProperties"], "/additionalProperties"
                            )
                        )
                    )
        return Effective(self.schema, tuple(children))

    def has_property(self, key: str) -> bool:
        return any(
            key in _mapping(_mapping(source.node).get("properties"))
            for source in self._shaped_sources("object")
        )

    def item(self) -> "Effective":
        sources = self._shaped_sources("array")
        if any("prefixItems" in _mapping(source.node) for source in sources):
            return Effective(self.schema)
        return Effective(
            self.schema,
            tuple(
                child
                for source in sources
                if "items" in (node := _mapping(source.node))
                for child in self.schema._sources(source.child(node["items"], "/items"))
            ),
        )

    def _annotations(
        self, active: frozenset[tuple[tuple[str, str], ...]]
    ) -> list[tuple[Value, str]]:
        key = tuple(location.key for location in self.sources)
        if key in active:
            return []
        annotations = []
        for source in self.sources:
            overlay = self.schema._overlays.get(source.key)
            node = _mapping(source.node)
            if overlay is not None:
                annotations.append(overlay)
            elif _POSITIONAL in node:
                annotations.append((node[_POSITIONAL], source.path + "/" + _POSITIONAL))
        if self.schema._reading:
            active = active | {key}
            for source in self.sources:
                for keyword in ("anyOf", "oneOf"):
                    branches = self._branches(source, keyword, "object")
                    candidates = [
                        annotation
                        for branch in branches
                        for annotation in branch._annotations(active)
                    ]
                    _check_conflicts(candidates)
                    if len(branches) == 1:
                        annotations.extend(candidates)
            _check_conflicts(annotations)
        return annotations

    def positions(self) -> list[str]:
        annotations = self._annotations(frozenset())
        if not annotations:
            return []
        raw, path = annotations[0]
        names = [name for name in _array(raw) if isinstance(name, str)]
        if len(names) < 2 or len(names) != len(_array(raw)):
            raise schema_error(path, "expected an array of at least two property names")
        if len(set(names)) != len(names):
            raise schema_error(path, "property names must be distinct")
        if not self.only("object"):
            raise schema_error(path, "effective schema must allow only object")
        for name in names:
            if not self.has_property(name):
                raise schema_error(path, "unknown property " + quote(name))
            if self.property(name).container():
                raise schema_error(
                    path, "property " + quote(name) + " must disallow containers"
                )
        return names


def _check_conflicts(annotations: list[tuple[Value, str]]) -> None:
    if annotations:
        first, pointer = annotations[0]
        for other, path in annotations[1:]:
            if first != other:
                raise schema_error(
                    path, "conflicting positional declaration at " + pointer
                )
