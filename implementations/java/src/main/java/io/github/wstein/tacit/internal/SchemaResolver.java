package io.github.wstein.tacit.internal;

import static io.github.wstein.tacit.internal.SchemaUri.resolveUri;
import static io.github.wstein.tacit.internal.SchemaUri.resourceAddress;

import io.github.wstein.tacit.*;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;

final class SchemaResolver {
  private static final String SCHEME_ROOT = "tacit-internal://schema/root";
  private static final String POSITIONAL = "x-tacit-positional";
  private static final String PROFILE = "x-tacit-profile";
  private static final Obj EMPTY = new Obj(Map.of());
  private static final List<String> REF_KEYWORDS = List.of("$ref", "$dynamicRef");
  private static final List<String> ALTERNATIVE_KEYWORDS = List.of("anyOf", "oneOf");
  private static final List<String> MAP_KEYWORDS =
      List.of(
          "properties",
          "patternProperties",
          "definitions",
          "$defs",
          "dependentSchemas",
          "dependencies");
  private static final List<String> CHILD_KEYWORDS =
      List.of(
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
          "contentSchema");

  private final Location root;
  private final Map<String, Location> resources = new LinkedHashMap<>();
  private final Map<String, Location> anchors = new LinkedHashMap<>();
  private final Map<LocationKey, Annotation> overlays = new LinkedHashMap<>();
  private String dynamicRoot;

  private record LocationKey(String resource, String path) {}

  private record Annotation(Value fields, String path) {}

  private record Alias(String name, Value target) {}

  private record PointerReference(Location source, String reference, long depth) {}

  private record Location(Value node, String resource, String path, int draft, String document) {
    static Location start(String resource, int draft) {
      return new Location(Null.INSTANCE, resource, "", draft, resource);
    }

    LocationKey key() {
      return new LocationKey(resource, path);
    }

    Location child(Value value, String suffix) {
      int version = version(string(get(value, "$schema")), draft);
      String id = string(get(value, idKeyword(version)));
      String nextResource = resource;
      if (id != null
          && !id.startsWith("#")
          && !(version > 0 && version <= 7 && get(value, "$ref") instanceof Str)) {
        nextResource = resourceAddress(resolveUri(resource, id));
      }
      return new Location(value, nextResource, path + suffix, version, document);
    }
  }

  private final Map<String, Pattern> patterns = new LinkedHashMap<>();
  private final Map<LocationKey, Location> sites = new LinkedHashMap<>();

  SchemaResolver(Schema schema) {
    var options = schema.options();
    String retrieval = SCHEME_ROOT;
    for (Value entry : options.registry()) {
      Alias alias = alias(entry);
      if (alias != null && alias.target.equals(schema.value())) {
        retrieval = resourceAddress(resolveUri(SCHEME_ROOT, alias.name));
        break;
      }
    }
    Location initial = Location.start(retrieval, version(options.draft(), 0));
    root = initial.child(schema.value(), "");
    dynamicRoot = root.resource;
    index(root, "", true);
    register(retrieval, root);
    var deferred = new ArrayList<Alias>();
    for (int i = 0; i < options.registry().size(); i++) {
      Value entry = options.registry().get(i);
      Alias alias = alias(entry);
      if (alias == null) {
        index(
            Location.start("tacit-internal://schema/registry/" + i, initial.draft).child(entry, ""),
            "",
            true);
      } else if (alias.target instanceof Str) {
        deferred.add(alias);
      } else {
        String address = resourceAddress(resolveUri(root.resource, alias.name));
        Location located =
            alias.target.equals(root.node)
                ? root
                : Location.start(address, initial.draft).child(alias.target, "");
        if (located != root) index(located, "", true);
        register(address, resources.getOrDefault(located.resource, located));
      }
    }
    for (Alias alias : deferred) {
      String source = resourceAddress(resolveUri(root.resource, string(alias.target)));
      Location location = resources.get(source);
      if (location != null)
        register(resourceAddress(resolveUri(root.resource, alias.name)), location);
    }
    discoverPointerTargets();
    installProfile();
    if (options.strict()) {
      Set<LocationKey> visited = new HashSet<>();
      for (Location resource : List.copyOf(resources.values())) checkSchema(resource, visited);
    }
    Set<LocationKey> visited = new HashSet<>();
    for (Location resource : List.copyOf(resources.values())) checkPatterns(resource, visited);
  }

  private static Alias alias(Value value) {
    List<Value> parts = list(value);
    return parts.size() == 2 && parts.getFirst() instanceof Str name
        ? new Alias(name.value(), parts.get(1))
        : null;
  }

  static Map<String, Value> entries(Value value) {
    return value instanceof Obj object ? object.entries() : Map.of();
  }

  static List<Value> list(Value value) {
    return value instanceof Arr array ? array.values() : List.of();
  }

  static Value get(Value value, String key) {
    return entries(value).getOrDefault(key, Null.INSTANCE);
  }

  static String string(Value value) {
    return value instanceof Str text ? text.value() : null;
  }

  static String escape(String segment) {
    return segment.replace("~", "~0").replace("/", "~1");
  }

  static String unescape(String segment) {
    return segment.replace("~1", "/").replace("~0", "~");
  }

  static TacitException syntax(int line, String detail) {
    return new TacitException(TacitException.Kind.SYNTAX, line, 0, null, detail);
  }

  static TacitException type(int line, String detail) {
    return new TacitException(TacitException.Kind.TYPE, line, 0, null, detail);
  }

  static TacitException schema(String pointer, String detail) {
    return new TacitException(TacitException.Kind.SCHEMA, 0, 0, pointer, detail);
  }

  static String kind(Value value) {
    return switch (value) {
      case Null ignored -> "null";
      case Bool ignored -> "boolean";
      case Num number -> Json.integral(number.lexeme()) ? "integer" : "number";
      case Str ignored -> "string";
      case Arr ignored -> "array";
      case Obj ignored -> "object";
    };
  }

  private static String idKeyword(int version) {
    return version >= 3 && version <= 4 ? "id" : "$id";
  }

  private static int version(String dialect, int fallback) {
    if (dialect == null) return fallback;
    for (int version : new int[] {3, 4, 6, 7}) {
      if (dialect.contains("draft-0" + version)) return version;
    }
    if (dialect.contains("2019-09")) return 2019;
    if (dialect.contains("2020-12")) return 2020;
    return fallback;
  }

  private static List<Location> children(Location source) {
    var children = new ArrayList<Location>();
    for (String keyword : MAP_KEYWORDS) {
      entries(get(source.node, keyword))
          .forEach(
              (key, value) -> {
                if (value instanceof Obj)
                  children.add(source.child(value, "/" + keyword + "/" + escape(key)));
              });
    }
    for (String keyword : CHILD_KEYWORDS) {
      Value value = get(source.node, keyword);
      if (value instanceof Obj) children.add(source.child(value, "/" + keyword));
      else {
        List<Value> items = list(value);
        for (int index = 0; index < items.size(); index++) {
          if (items.get(index) instanceof Obj)
            children.add(source.child(items.get(index), "/" + keyword + "/" + index));
        }
      }
    }
    return children;
  }

  private void register(String address, Location source) {
    Location previous = resources.get(address);
    if (profile(root.node) && previous != null) {
      if (!previous.node.equals(source.node))
        throw schema("/allOf/0/$ref", "duplicate schema resource ID " + address);
    } else resources.put(address, source);
  }

  private void index(Location source, String parent, boolean top) {
    sites.put(new LocationKey(source.document, source.path), source);
    if (top || !source.resource.equals(parent)) register(source.resource, source);
    for (String keyword : List.of("$anchor", "$dynamicAnchor")) {
      String anchor = string(get(source.node, keyword));
      if (anchor != null) anchors.put(source.resource + "#" + anchor, source);
    }
    String id = string(get(source.node, idKeyword(source.draft)));
    if (source.draft > 0 && source.draft <= 7 && id != null && id.startsWith("#")) {
      anchors.put(source.resource + id, source);
    }
    for (Location child : children(source)) index(child, source.resource, false);
  }

  private static Value pointerChild(Value value, String key) {
    if (!(value instanceof Arr array)) return get(value, key);
    try {
      int index = Integer.parseInt(key);
      if (index >= 0 && index < array.values().size() && key.equals(Integer.toString(index))) {
        return array.values().get(index);
      }
    } catch (NumberFormatException ignored) {
      // Invalid JSON Pointer array index.
    }
    return Null.INSTANCE;
  }

  private Location follow(Location node, String pointer) {
    int start = 1;
    while (start <= pointer.length()) {
      int next = pointer.indexOf('/', start);
      if (next < 0) next = pointer.length();
      String segment = pointer.substring(start, next);
      Value child = pointerChild(node.node, unescape(segment));
      String path = node.path + "/" + segment;
      Location known = sites.get(new LocationKey(node.document, path));
      if (known != null) node = known;
      else if (next == pointer.length()) node = node.child(child, "/" + segment);
      else node = new Location(child, node.resource, path, node.draft, node.document);
      start = next + 1;
    }
    return node;
  }

  private void discoverPointerTargets() {
    // Explicitly targeted containers establish their scope before descendants.
    while (true) {
      var pending = new ArrayList<PointerReference>();
      for (Location source : sites.values()) {
        for (String keyword : REF_KEYWORDS) {
          String ref = string(get(source.node, keyword));
          if (ref == null) continue;
          String address = resolveUri(source.resource, ref);
          String resource = resourceAddress(address);
          if (address.length() <= resource.length() + 1) continue;
          String fragment = SchemaUri.decodeFragment(address.substring(resource.length() + 1));
          if (fragment == null || !fragment.startsWith("/")) continue;
          Location base = resources.get(resource);
          long depth = (base == null ? "" : base.path).chars().filter(ch -> ch == '/').count();
          pending.add(
              new PointerReference(
                  source, ref, depth + fragment.chars().filter(ch -> ch == '/').count()));
        }
      }
      int before = sites.size();
      pending.sort(Comparator.comparingLong(PointerReference::depth));
      for (PointerReference request : pending) {
        Location target = reference(request.source, request.reference, false);
        if (target != null && !sites.containsKey(new LocationKey(target.document, target.path))) {
          index(
              target,
              resourceAddress(resolveUri(request.source.resource, request.reference)),
              false);
        }
      }
      if (before == sites.size()) return;
    }
  }

  private Location reference(Location from, String reference, boolean dynamic) {
    String address = resolveUri(from.resource, reference);
    String resource = resourceAddress(address);
    Location base = resources.get(resource);
    if (address.length() <= resource.length() + 1) return base;
    String fragment = SchemaUri.decodeFragment(address.substring(resource.length() + 1));
    if (fragment == null) return null;
    if (fragment.startsWith("/")) {
      if (base == null) return null;
      Location found = follow(base, fragment);
      return found.node instanceof Obj || found.node instanceof Bool ? found : null;
    }
    Location selected = anchors.get(resource + "#" + fragment);
    if (selected != null
        && dynamic
        && fragment.equals(string(get(selected.node, "$dynamicAnchor")))) {
      Location outer = anchors.get(dynamicRoot + "#" + fragment);
      if (outer != null && fragment.equals(string(get(outer.node, "$dynamicAnchor")))) return outer;
    }
    return selected;
  }

  private List<Location> references(Location source) {
    var targets = new ArrayList<Location>();
    for (String keyword : REF_KEYWORDS) {
      String ref = string(get(source.node, keyword));
      if (ref != null) {
        Location target = reference(source, ref, keyword.equals("$dynamicRef"));
        if (target != null) {
          if (!sites.containsKey(new LocationKey(target.document, target.path)))
            index(target, resourceAddress(resolveUri(source.resource, ref)), false);
          targets.add(target);
        }
      }
    }
    return targets;
  }

  private List<Location> sources(Location source, Set<LocationKey> active) {
    if (!(source.node instanceof Obj) || !active.add(source.key())) return List.of();
    try {
      boolean ref = get(source.node, "$ref") instanceof Str;
      boolean legacy = source.draft > 0 && source.draft <= 7 && ref;
      if (source.draft == 0 && ref && get(source.node, "$id") instanceof Str) return List.of();
      var list = new ArrayList<Location>();
      if (!legacy) list.add(source);
      else if (overlays.containsKey(source.key()))
        list.add(new Location(EMPTY, source.resource, source.path, source.draft, source.document));
      for (Location target : references(source)) list.addAll(sources(target, active));
      if (!legacy) {
        List<Value> allOf = list(get(source.node, "allOf"));
        for (int index = 0; index < allOf.size(); index++) {
          list.addAll(sources(source.child(allOf.get(index), "/allOf/" + index), active));
        }
      }
      return list;
    } finally {
      active.remove(source.key());
    }
  }

  Resolved root() {
    return at(root);
  }

  private Resolved at(Location source) {
    return new Resolved(sources(source, new HashSet<>()));
  }

  private Resolved untyped() {
    return new Resolved(List.of());
  }

  private Pattern pattern(Location source, String expression) {
    try {
      return patterns.computeIfAbsent(expression, SchemaPattern::compile);
    } catch (IllegalArgumentException error) {
      throw schema(
          source.path + "/patternProperties/" + escape(expression),
          "invalid or unsupported patternProperties expression: " + error.getMessage());
    }
  }

  private void checkPatterns(Location source, Set<LocationKey> visited) {
    if (!visited.add(source.key())) return;
    for (String expression : entries(get(source.node, "patternProperties")).keySet()) {
      pattern(source, expression);
    }
    for (Location child : children(source)) checkPatterns(child, visited);
    for (Location target : references(source)) checkPatterns(target, visited);
  }

  private void checkSchema(Location source, Set<LocationKey> visited) {
    if (!visited.add(source.key())) return;
    for (var entry : entries(source.node).entrySet()) {
      String key = entry.getKey();
      if (key.startsWith("x-tacit-")
          && !key.equals(PROFILE)
          && !Generated.ANNOTATIONS.contains(key)) {
        throw schema(source.path + "/" + escape(key), "unknown Tacit annotation");
      }
      if (key.equals("x-tacit-schema-syntax") && !hasShorthand(entry.getValue())) {
        throw schema(source.path + "/" + key, "expected a recognized Tacit schema shorthand");
      }
    }
    for (Location child : children(source)) checkSchema(child, visited);
    for (String keyword : REF_KEYWORDS) {
      String ref = string(get(source.node, keyword));
      if (ref == null) continue;
      Location target = reference(source, ref, keyword.equals("$dynamicRef"));
      if (ref.startsWith("#")
          && (target == null || !(target.node instanceof Obj || target.node instanceof Bool))) {
        throw schema(
            source.path + "/" + keyword, "unresolved local schema reference " + Json.quote(ref));
      }
      if (target != null && !visited.contains(target.key())) {
        if (!sites.containsKey(new LocationKey(target.document, target.path)))
          index(target, resourceAddress(resolveUri(source.resource, ref)), false);
        checkSchema(target, visited);
      }
    }
  }

  private static boolean hasShorthand(Value value) {
    return value instanceof Str form && Generated.SCHEMA_FORMS.contains(form.value());
  }

  private static boolean profile(Value value) {
    return entries(value).containsKey(PROFILE);
  }

  private void installProfile() {
    if (!profile(root.node)) return;
    Set<String> allowed =
        Set.of(
            "$schema",
            "$id",
            "id",
            "$comment",
            "title",
            "description",
            "allOf",
            PROFILE,
            "x-tacit-format");
    for (String key : entries(root.node).keySet())
      if (!allowed.contains(key)) {
        throw schema("/" + escape(key), "a reading profile cannot add schema assertions");
      }
    Value overlay = get(root.node, PROFILE);
    Value reading = get(overlay, "reading");
    if (entries(overlay).size() != 1 || !(reading instanceof Obj))
      throw schema("/" + PROFILE, "expected a reading overlay map");
    List<Value> imports = list(get(root.node, "allOf"));
    String ref =
        imports.size() == 1 && entries(imports.getFirst()).size() == 1
            ? string(get(imports.getFirst(), "$ref"))
            : null;
    if (ref == null || ref.isEmpty() || (ref.contains("#") && !ref.endsWith("#"))) {
      throw schema("/allOf", "expected one reference to a schema resource root");
    }
    Location imported = resources.get(resourceAddress(resolveUri(root.resource, ref)));
    if (imported == null || !(imported.node instanceof Obj)) {
      throw schema("/allOf/0/$ref", "imported schema resource is missing");
    }
    if (profile(imported.node)) throw schema("/allOf/0/$ref", "cannot import a reading profile");
    if (root.draft != imported.draft)
      throw schema("/allOf/0/$ref", "profile and imported schema must use the same draft");
    dynamicRoot = imported.resource;
    var targets = new LinkedHashMap<String, Location>();
    var pending = new ArrayList<Location>();
    pending.add(imported);
    while (!pending.isEmpty()) {
      Location location = pending.removeLast();
      String relative = location.path.substring(imported.path.length());
      if (targets.putIfAbsent(relative, location) != null) continue;
      pending.addAll(children(location));
      for (Location target : references(location)) {
        if (target.path.startsWith(imported.path + "/")) {
          String path = target.path.substring(imported.path.length());
          if (follow(imported, path).equals(target)) pending.add(target);
        }
      }
    }
    var selected = new ArrayList<Location>();
    for (var entry : entries(reading).entrySet()) {
      String pointer = "/" + PROFILE + "/reading/" + escape(entry.getKey());
      Location target = targets.get(entry.getKey());
      if (target == null) throw schema(pointer, "overlay pointer must select a schema object");
      Map<String, Value> fields = entries(entry.getValue());
      if (fields.size() != 1 || !fields.containsKey(POSITIONAL))
        throw schema(pointer, "expected only " + POSITIONAL);
      Value declaration = fields.get(POSITIONAL);
      if (entries(target.node).containsKey(POSITIONAL)
          && !get(target.node, POSITIONAL).equals(declaration)) {
        throw schema(
            pointer, "conflicting positional declaration at " + target.path + "/" + POSITIONAL);
      }
      overlays.put(target.key(), new Annotation(declaration, pointer + "/" + POSITIONAL));
      selected.add(target);
    }
    for (Location target : selected) at(target).positions();
  }

  void checkHeader(String header) {
    Location selected = reference(root, header, false);
    boolean selectsProfile = selected != null && profile(selected.node);
    if ((profile(root.node) || selectsProfile) && !root.equals(selected)) {
      throw schema("/$schema", "header and supplied schema must select the same reading profile");
    }
  }

  private Annotation positionAnnotation(Location source) {
    Annotation overlay = overlays.get(source.key());
    if (overlay != null) return overlay;
    if (!entries(source.node).containsKey(POSITIONAL)) return null;
    return new Annotation(get(source.node, POSITIONAL), source.path + "/" + POSITIONAL);
  }

  private List<Annotation> profilePositions(Resolved resolved, Set<List<Location>> active) {
    if (!active.add(resolved.sources)) return List.of();
    try {
      var positions = new ArrayList<Annotation>();
      for (Location source : resolved.sources) {
        Annotation annotation = positionAnnotation(source);
        if (annotation != null) positions.add(annotation);
      }
      for (Location source : resolved.sources) {
        for (String key : ALTERNATIVE_KEYWORDS) {
          List<Resolved> matching =
              alternatives(source, key).stream().filter(branch -> branch.allows("object")).toList();
          List<Annotation> declared =
              matching.stream()
                  .flatMap(branch -> profilePositions(branch, active).stream())
                  .toList();
          checkConflicts(declared);
          if (matching.size() == 1) positions.addAll(declared);
        }
      }
      checkConflicts(positions);
      return positions;
    } finally {
      active.remove(resolved.sources);
    }
  }

  private static void checkConflicts(List<Annotation> positions) {
    if (positions.isEmpty()) return;
    Annotation first = positions.getFirst();
    for (Annotation annotation : positions) {
      if (!first.fields.equals(annotation.fields))
        throw schema(annotation.path, "conflicting positional declaration at " + first.path);
    }
  }

  private List<Resolved> alternatives(Location source, String keyword) {
    var result = new ArrayList<Resolved>();
    var branches = list(get(source.node, keyword));
    for (int index = 0; index < branches.size(); index++)
      result.add(at(source.child(branches.get(index), "/" + keyword + "/" + index)));
    return result;
  }

  private static List<String> declared(Value value) {
    Value type = get(value, "type");
    if (type instanceof Str name)
      return name.value().equals("any") ? List.of() : List.of(name.value());
    if (type instanceof Arr types)
      return types.values().stream()
          .filter(Str.class::isInstance)
          .map(SchemaResolver::string)
          .toList();
    if (entries(value).containsKey("const")) return List.of(kind(get(value, "const")));
    return list(get(value, "enum")).stream().map(SchemaResolver::kind).toList();
  }

  final class Resolved {
    private final List<Location> sources;

    private Resolved(List<Location> sources) {
      this.sources = sources;
    }

    Resolved untyped() {
      return SchemaResolver.this.untyped();
    }

    List<Value> localFormatNodes() {
      return sources.stream()
          .filter(source -> !source.equals(root))
          .map(source -> entries(source.node).get("x-tacit-format"))
          .filter(java.util.Objects::nonNull)
          .toList();
    }

    Value keyword(String keyword) {
      for (Location source : sources) {
        Value value = entries(source.node).get(keyword);
        if (value != null && (!keyword.equals("x-tacit-schema-syntax") || hasShorthand(value)))
          return value;
      }
      return Null.INSTANCE;
    }

    boolean allows(String kind) {
      return allows(kind, new HashSet<>());
    }

    private boolean allows(String kind, Set<LocationKey> active) {
      for (Location source : sources) {
        if (!active.add(source.key())) continue;
        try {
          List<String> types = declared(source.node);
          if (!types.isEmpty()
              && !types.contains(kind)
              && !(kind.equals("integer") && types.contains("number"))) return false;
          for (String keyword : ALTERNATIVE_KEYWORDS) {
            List<Resolved> choices = alternatives(source, keyword);
            if (!choices.isEmpty()
                && choices.stream().noneMatch(candidate -> candidate.allows(kind, active)))
              return false;
          }
        } finally {
          active.remove(source.key());
        }
      }
      return true;
    }

    boolean only(String kind) {
      return allows(kind)
          && Generated.SCHEMA_TYPES.stream()
              .allMatch(
                  other ->
                      other.equals(kind)
                          || (kind.equals("number") && other.equals("integer"))
                          || !allows(other));
    }

    boolean containers() {
      return allows("object") || allows("array");
    }

    private List<Location> shape(String kind) {
      var result = new ArrayList<>(sources);
      for (Location source : sources) {
        for (String keyword : ALTERNATIVE_KEYWORDS) {
          List<Resolved> matches =
              alternatives(source, keyword).stream().filter(branch -> branch.allows(kind)).toList();
          if (matches.size() == 1) result.addAll(matches.getFirst().sources);
        }
      }
      return result;
    }

    boolean hasProperty(String key) {
      return shape("object").stream()
          .anyMatch(source -> entries(get(source.node, "properties")).containsKey(key));
    }

    Resolved child(String key) {
      var object = shape("object");
      var result = new ArrayList<Location>();
      for (Location source : object) {
        Value field = entries(get(source.node, "properties")).get(key);
        if (field != null)
          result.addAll(at(source.child(field, "/properties/" + escape(key))).sources);
      }
      if (result.isEmpty()) {
        for (Location source : object) {
          for (var entry : entries(get(source.node, "patternProperties")).entrySet()) {
            if (pattern(source, entry.getKey()).matcher(key).find()) {
              return at(
                  source.child(entry.getValue(), "/patternProperties/" + escape(entry.getKey())));
            }
          }
        }
        for (Location source : object) {
          Value additional = entries(source.node).get("additionalProperties");
          if (additional != null)
            result.addAll(at(source.child(additional, "/additionalProperties")).sources);
        }
      }
      return new Resolved(result);
    }

    Resolved item() {
      var arrays = shape("array");
      if (arrays.stream().anyMatch(source -> entries(source.node).containsKey("prefixItems")))
        return untyped();
      var result = new ArrayList<Location>();
      for (Location source : arrays) {
        Value items = entries(source.node).get("items");
        if (items != null) result.addAll(at(source.child(items, "/items")).sources);
      }
      return new Resolved(result);
    }

    List<String> positions() {
      List<Annotation> declared =
          profile(root.node)
              ? profilePositions(this, new HashSet<>())
              : sources.stream()
                  .map(SchemaResolver.this::positionAnnotation)
                  .filter(annotation -> annotation != null)
                  .toList();
      if (declared.isEmpty()) return List.of();
      Annotation declaration = declared.getFirst();
      List<Value> fields = list(declaration.fields);
      List<String> names =
          fields.stream().filter(Str.class::isInstance).map(SchemaResolver::string).toList();
      if (names.size() < 2 || names.size() != fields.size())
        throw schema(declaration.path, "expected an array of at least two property names");
      if (new HashSet<>(names).size() != names.size())
        throw schema(declaration.path, "property names must be distinct");
      if (!only("object"))
        throw schema(declaration.path, "effective schema must allow only object");
      for (String name : names) {
        if (!hasProperty(name))
          throw schema(declaration.path, "unknown property " + Json.quote(name));
        if (child(name).containers())
          throw schema(
              declaration.path, "property " + Json.quote(name) + " must disallow containers");
      }
      return names;
    }

    Value checked(Value value, int line) {
      if (!allows(kind(value))) throw type(line, "unexpected " + kind(value) + " value");
      return value;
    }

    boolean literal(String token) {
      return (Json.isNumber(token) && allows("integer"))
          || (token.equals("null") && allows("null"))
          || ((token.equals("true") || token.equals("false")) && allows("boolean"));
    }

    boolean booleanAlias(String token) {
      return List.of("yes", "on", "no", "off").contains(token)
          && allows("boolean")
          && !allows("string");
    }

    Value scalar(String token, int line, boolean bracketed) {
      if (token.startsWith("\"")) {
        var value = new Str(Lexer.unquote(token, line));
        return bracketed ? checked(value, line) : value;
      }
      Value value =
          switch (token) {
            case "true", "false" ->
                allows("boolean") ? new Bool(token.equals("true")) : new Str(token);
            case "yes", "on", "no", "off" ->
                booleanAlias(token)
                    ? new Bool(token.equals("yes") || token.equals("on"))
                    : new Str(token);
            case "null" -> allows("null") ? Null.INSTANCE : new Str(token);
            default ->
                Json.isNumber(token)
                        && (allows("number") || (allows("integer") && Json.integral(token)))
                    ? new Num(token)
                    : new Str(token);
          };
      return checked(value, line);
    }
  }
}
