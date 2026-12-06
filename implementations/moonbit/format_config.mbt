///|
/// Full formatter inputs. In overrides, an absent setting preserves its
/// inherited value and an explicit false disables the inherited choice.
pub(all) struct FormatOptions {
  sidecar : Value?
  schema_format : Bool
  overrides : Value
  schema_ref : String?
}

///|
pub fn FormatOptions::default() -> FormatOptions {
  {
    sidecar: None,
    schema_format: false,
    overrides: Object([]),
    schema_ref: None,
  }
}

///|
priv struct FormatState {
  settings : Map[String, Value]
  paths : Map[String, String]
  schema_format : Bool
  configured : Bool
  explicit_positional : Bool?
  list_width : Int64?
  line_width : Int64?
  path : String
  record : Bool
  block_current : Bool
  writer : WriteOptions
  comment_boundaries : Set[String]
  source_comments : Bool
}

///|
fn fail_config(detail : String) -> TacitError {
  FormatDiagnostic("format config: " + detail)
}

///|
fn config_entries(
  value : Value,
  field : String,
) -> Array[(String, Value)] raise TacitError {
  if value is Object(entries) {
    return entries
  }
  raise fail_config(field + " must be an object")
}

///|
fn positive_width(value : Value) -> Int64? {
  guard value is Number(source) &&
    !source.has_prefix("0") &&
    !source.is_empty() &&
    source.to_array().all(is_digit) else {
    return None
  }
  let mut width = 0L
  for digit in source.to_array() {
    width = width * 10L + (digit.to_int() - '0'.to_int()).to_int64()
    if width > 9007199254740991L {
      return None
    }
  }
  Some(width)
}

///|
fn validate_setting(
  value : Value,
  key : String,
  definition : Value,
) -> Unit raise TacitError {
  match definition.get("type") {
    Text("boolean") =>
      if !(value is Bool(_)) {
        raise fail_config(key + " must be a boolean")
      }
    Text("integer") =>
      if positive_width(value) == None {
        raise fail_config(key + " must be a positive safe integer")
      }
    Text("string") =>
      if !definition.get("choices").list().contains(value) {
        let choices = definition
          .get("choices")
          .list()
          .filter_map(option => option.text())
        choices.sort()
        raise fail_config(key + " must be one of " + choices.join(", "))
      }
    _ => raise fail_config("unsupported defaults key " + quote_text(key))
  }
}

///|
fn valid_pointer(pointer : String) -> Bool {
  if pointer != "" && !pointer.has_prefix("/") {
    return false
  }
  let chars = pointer.to_array()
  for i, char in chars {
    if char == '~' && ![Some('0'), Some('1')].contains(chars.get(i + 1)) {
      return false
    }
  }
  true
}

///|
fn apply_format_config(
  value : Value,
  settings : Map[String, Value],
  paths : Map[String, String],
  metadata : Value,
) -> Unit raise TacitError {
  for pair in config_entries(value, "root") {
    let (key, child) = pair
    match key {
      "defaults" =>
        for item in config_entries(child, "defaults") {
          validate_setting(item.1, item.0, metadata.get("settings").get(item.0))
          settings[item.0] = item.1
        }
      "profile" => {
        if !metadata.get("profiles").list().contains(child) {
          raise fail_config("unsupported profile " + child.json())
        }
        settings["compact"] = Bool(child == Text("compact"))
      }
      "paths" =>
        for layout in config_entries(child, "paths") {
          let pointer = layout.0
          if !valid_pointer(pointer) {
            raise fail_config("invalid JSON Pointer " + quote_text(pointer))
          }
          if !metadata.get("layouts").list().contains(layout.1) {
            raise fail_config("unsupported layout at " + quote_text(pointer))
          }
          paths[pointer] = layout.1.text().unwrap_or("")
        }
      _ => raise fail_config("unsupported root key " + quote_text(key))
    }
  }
}

///|
fn FormatState::enabled(self : FormatState, key : String) -> Bool {
  self.settings.get(key) == Some(Bool(true))
}

///|
fn FormatState::configured_text(self : FormatState, key : String) -> String {
  self.settings.get(key).unwrap_or(Null).text().unwrap_or("")
}

///|
fn FormatState::layout(self : FormatState) -> String {
  self.paths.get(self.path).unwrap_or("auto")
}

///|
fn FormatState::descend(self : FormatState, segment : String) -> FormatState {
  {
    ..self,
    path: self.path + "/" + escape_pointer(segment),
    record: false,
    block_current: false,
  }
}

///|
fn FormatState::has_descendant_layout(
  self : FormatState,
  compatible : Array[String],
) -> Bool {
  for path, layout in self.paths {
    if path.has_prefix(self.path + "/") && !compatible.contains(layout) {
      return true
    }
  }
  false
}

///|
fn FormatState::fits(self : FormatState, text : String) -> Bool {
  self.line_width
  .map(width => text.to_array().length().to_int64() <= width)
  .unwrap_or(true)
}

///|
fn FormatState::local_format(
  self : FormatState,
  schema : Resolved,
) -> Map[String, Value] raise TacitError {
  let overrides = {}
  if !self.schema_format || self.path == "" {
    return overrides
  }
  for source in schema.sources {
    if source.node.property("x-tacit-format") is Some(value) {
      let settings = scoped_format_settings(value) catch {
        FormatDiagnostic(message) =>
          raise FormatDiagnostic(
            message + " at data JSON Pointer " + quote_text(self.path),
          )
        error => raise error
      }
      for setting in settings {
        if !overrides.contains(setting.0) {
          overrides[setting.0] = setting.1
        }
      }
    }
  }
  overrides
}

///|
fn scoped_format_settings(
  value : Value,
) -> Array[(String, Value)] raise TacitError {
  let metadata = generated_format_data
  let entries = config_entries(value, "nested x-tacit-format")
  let settings = if entries is [("defaults", nested)] {
    config_entries(nested, "nested x-tacit-format defaults")
  } else {
    if value.property("defaults") is Some(_) {
      raise fail_config(
        "nested x-tacit-format must use either direct settings or defaults",
      )
    }
    entries
  }
  for setting in settings {
    if !metadata.get("local").list().contains(Text(setting.0)) {
      raise fail_config(
        "unknown nested x-tacit-format key " + quote_text(setting.0),
      )
    }
    validate_setting(
      setting.1,
      setting.0,
      metadata.get("settings").get(setting.0),
    )
  }
  settings
}

///|
fn format_path_value(value : Value, path : String) -> Value {
  let mut child = value
  if path != "" {
    let segments = path.split("/").map(segment => segment.to_owned()).collect()
    for i in 1..<segments.length() {
      let key = segments[i]
        .replace_all(old="~1", new="/")
        .replace_all(old="~0", new="~")
      child = pointer_child(child, key)
    }
  }
  child
}

///|
fn format_state(
  schema : Value,
  value : Value,
  options : FormatOptions,
) -> FormatState raise TacitError {
  let metadata = generated_format_data
  let definitions = metadata.get("settings")
  let settings : Map[String, Value] = {}
  let paths : Map[String, String] = {}
  let schema_config = if options.schema_format {
    schema.property("x-tacit-format")
  } else {
    None
  }
  let configured = schema_config is Some(_) || options.sidecar is Some(_)
  for definition in definitions.entries() {
    if (configured || definition.0 != "emptyCollections") &&
      definition.1.property("fallback") is Some(fallback) {
      settings[definition.0] = fallback
    }
  }
  if schema_config is Some(config) {
    apply_format_config(config, settings, paths, metadata)
  }
  if options.sidecar is Some(config) {
    apply_format_config(config, settings, paths, metadata)
  }
  let mut explicit_positional = None
  let mut list_width = None
  let mut flat_brackets = false
  for pair in config_entries(options.overrides, "overrides") {
    let (key, value) = pair
    match key {
      "listWidth" => {
        list_width = positive_width(value)
        if list_width == None {
          raise fail_config("list width must be a positive integer")
        }
      }
      "compact" | "flatBrackets" => {
        guard value is Bool(flag) else {
          raise fail_config(key + " must be a boolean")
        }
        if key == "compact" {
          settings[key] = value
        } else {
          flat_brackets = flag
        }
      }
      "positional" => {
        guard value is Bool(flag) else {
          raise fail_config("positional must be a boolean")
        }
        explicit_positional = Some(flag)
      }
      _ => {
        validate_setting(value, key, definitions.get(key))
        settings[key] = value
      }
    }
  }
  let applicable = {}
  for path, mode in paths {
    match format_path_value(value, path) {
      List(_) if mode != "named" && mode != "positional" =>
        applicable[path] = mode
      Object(_) => applicable[path] = mode
      _ => ()
    }
  }
  let writer = WriteOptions::{
    key_colon: match settings.get("keyColon") {
      Some(Text("prefer")) => Prefer
      Some(Text("maps")) => Maps
      _ => Bare
    },
    boolean_style: match settings.get("booleanStyle") {
      Some(Text("yes-no")) => YesNo
      Some(Text("on-off")) => OnOff
      _ => TrueFalse
    },
    list_separator: match settings.get("listSeparator") {
      Some(Text("space")) => Space
      Some(Text("comma")) => CommaSpace
      _ => Auto
    },
    markers: settings.get("markers") == Some(Bool(true)),
    inline_lists: settings.get("inlineLists") == Some(Bool(true)),
    inline_maps: settings.get("inlineMaps") == Some(Bool(true)),
    flat_brackets,
    tables: settings.get("tables") == Some(Bool(true)),
    schema_ref: options.schema_ref,
  }
  {
    settings,
    paths: applicable,
    configured,
    schema_format: options.schema_format,
    explicit_positional,
    list_width,
    line_width: positive_width(settings.get("lineWidth").unwrap_or(Null)),
    path: "",
    record: false,
    block_current: false,
    writer,
    comment_boundaries: Set::new(),
    source_comments: false,
  }
}

///|
fn FormatState::comment_before(self : FormatState) -> Bool {
  self.comment_boundaries.contains(self.path)
}

///|
fn FormatState::commented_children(self : FormatState) -> Bool {
  let prefix = self.path + "/"
  for path in self.comment_boundaries {
    if path.has_prefix(prefix) && path_depth(path) == path_depth(self.path) + 1 {
      return true
    }
  }
  false
}

///|
fn path_depth(path : String) -> Int32 {
  path.to_array().filter(char => char == '/').length()
}
