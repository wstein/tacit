//! Shared-corpus metadata for the Core conformance runner.

use crate::{BooleanStyle, EncodeOptions, ErrorKind, KeyColon, ListSeparator, Object, Value};

pub(crate) struct Fixture {
    name: String,
    data: Object,
}

impl Fixture {
    fn new(value: Value) -> Self {
        let Value::Object(data) = value else {
            panic!("expected fixture object");
        };
        let name = string(data.get("name")).expect("fixture name").into();
        Self { name, data }
    }

    pub(crate) fn reader_only(&self) -> bool {
        self.data.get("readerOnly") == Some(&Value::Bool(true))
    }

    pub(crate) fn label(&self) -> &str {
        &self.name
    }

    fn fail(&self, detail: &str) -> ! {
        panic!("{}: {detail}", self.name)
    }

    pub(crate) fn source(&self) -> &str {
        string(self.data.get("input").or_else(|| self.data.get("text")))
            .unwrap_or_else(|| self.fail("missing input or text"))
    }

    pub(crate) fn schema<'a>(&'a self, meta: &'a Value) -> &'a Value {
        match self.data.get("schema") {
            Some(Value::String(name)) if name == "meta-light" => meta,
            Some(value) => value,
            None => &Value::Null,
        }
    }

    pub(crate) fn registry(&self) -> &[Value] {
        match self.option("registry") {
            Some(Value::Array(entries)) => entries,
            None => &[],
            _ => self.fail("registry must be an array"),
        }
    }

    pub(crate) fn draft(&self) -> Option<String> {
        match self.option("draft") {
            Some(Value::String(value)) => Some(value.clone()),
            Some(Value::Number(value)) => Some(value.as_str().to_owned()),
            None => None,
            _ => self.fail("invalid draft option"),
        }
    }

    pub(crate) fn strict(&self) -> bool {
        match self.option("strict") {
            Some(Value::Bool(value)) => *value,
            None => false,
            _ => self.fail("strict must be a Boolean"),
        }
    }

    fn option(&self, name: &str) -> Option<&Value> {
        self.options().and_then(|options| options.get(name))
    }

    fn options(&self) -> Option<&Object> {
        match self.data.get("options") {
            Some(Value::Object(options)) => Some(options),
            None => None,
            _ => self.fail("options must be an object"),
        }
    }

    pub(crate) fn expected(&self) -> Expected<'_> {
        match (self.data.get("diagnostic"), self.data.get("value")) {
            (None, Some(value)) => Expected::Value(value),
            (Some(Value::Object(diagnostic)), None) => {
                let kind = match string(diagnostic.get("kind")) {
                    Some("syntax") => ErrorKind::Syntax,
                    Some("type") => ErrorKind::Type,
                    Some("schema") => {
                        let pointer = string(diagnostic.get("schemaPointer"))
                            .unwrap_or_else(|| self.fail("schema diagnostic requires a pointer"));
                        return Expected::Schema(pointer);
                    }
                    _ => self.fail("unknown or missing diagnostic kind"),
                };
                let number = |name| match diagnostic.get(name) {
                    None => None,
                    Some(Value::Number(value)) => Some(
                        value
                            .as_str()
                            .parse::<u32>()
                            .ok()
                            .filter(|value| *value > 0)
                            .unwrap_or_else(|| {
                                self.fail("expected a positive diagnostic position")
                            }),
                    ),
                    _ => self.fail("invalid diagnostic position"),
                };
                let line =
                    number("line").unwrap_or_else(|| self.fail("diagnostic requires a line"));
                Expected::Source {
                    kind,
                    line,
                    column: number("column"),
                }
            }
            _ => self.fail("expected exactly one value or diagnostic"),
        }
    }

    pub(crate) fn core_bytes(&self, settings: &Object) -> Option<&str> {
        let mut formatter = match string(self.data.get("writerTier")) {
            None | Some("core") => false,
            Some("formatter") => true,
            _ => self.fail("unknown writer tier"),
        };
        if let Some(options) = self.options() {
            for (name, value) in options.iter() {
                match name {
                    "draft" | "registry" | "strict" | "schemaRef" | "flatBrackets" => {}
                    "compact" | "listWidth" | "schemaFormat" => formatter = true,
                    "formatConfig" => formatter |= self.formatter_config(value, settings),
                    _ => formatter |= self.setting_is_formatter(name, value, settings),
                }
            }
        }
        let base = string(self.data.get("baseText"));
        if base.is_some() && string(self.data.get("baseTextReason")).is_none_or(str::is_empty) {
            self.fail("baseText requires a reason");
        }
        if formatter || self.data.get("diagnostic").is_some() {
            None
        } else {
            base.or_else(|| string(self.data.get("text")))
        }
    }

    pub(crate) fn encode_options(&self) -> EncodeOptions {
        let config = match self.option("formatConfig") {
            Some(Value::Object(config)) => Some(config),
            _ => None,
        };
        let defaults = config.and_then(|config| match config.get("defaults") {
            Some(Value::Object(defaults)) => Some(defaults),
            _ => None,
        });
        let setting = |name| {
            self.option(name)
                .or_else(|| defaults.and_then(|defaults| defaults.get(name)))
                .or_else(|| config.and_then(|config| config.get(name)))
        };
        let boolean = |name| match setting(name) {
            Some(Value::Bool(value)) => Some(*value),
            None => None,
            _ => self.fail(&format!("expected a Boolean value for {name}")),
        };
        EncodeOptions {
            boolean_style: match string(setting("booleanStyle")) {
                None | Some("true-false") => BooleanStyle::TrueFalse,
                Some("yes-no") => BooleanStyle::YesNo,
                Some("on-off") => BooleanStyle::OnOff,
                _ => self.fail("unknown booleanStyle"),
            },
            inline_lists: boolean("inlineLists"),
            inline_maps: boolean("inlineMaps"),
            list_separator: match string(setting("listSeparator")) {
                None | Some("auto") => ListSeparator::Auto,
                Some("space") => ListSeparator::Space,
                Some("comma") => ListSeparator::Comma,
                _ => self.fail("unknown listSeparator"),
            },
            markers: boolean("markers").unwrap_or_default(),
            tables: boolean("tables").unwrap_or_default(),
            key_colon: match string(setting("keyColon")) {
                None | Some("omit") => KeyColon::Omit,
                Some("prefer") => KeyColon::Prefer,
                Some("maps") => KeyColon::Maps,
                _ => self.fail("unknown keyColon"),
            },
            flat_brackets: boolean("flatBrackets").unwrap_or_default(),
            schema_ref: string(self.option("schemaRef")).map(str::to_owned),
        }
    }

    fn formatter_config(&self, value: &Value, settings: &Object) -> bool {
        let Value::Object(config) = value else {
            self.fail("formatConfig must be an object");
        };
        let mut formatter = false;
        for (name, value) in config.iter() {
            match name {
                "profile" => match string(Some(value)) {
                    Some("default") => {}
                    Some("compact") => formatter = true,
                    _ => self.fail("unknown formatter profile"),
                },
                "paths" => match value {
                    Value::Object(paths) => formatter |= paths.iter().len() > 0,
                    _ => self.fail("formatConfig paths must be an object"),
                },
                "defaults" => {
                    let Value::Object(defaults) = value else {
                        self.fail("formatConfig defaults must be an object");
                    };
                    for (name, value) in defaults.iter() {
                        formatter |= self.setting_is_formatter(name, value, settings);
                    }
                }
                _ => formatter |= self.setting_is_formatter(name, value, settings),
            }
        }
        formatter
    }

    fn setting_is_formatter(&self, name: &str, value: &Value, settings: &Object) -> bool {
        let Some(Value::Object(setting)) = settings.get(name) else {
            self.fail(&format!("unknown formatter option {name:?}"));
        };
        let valid_type = matches!(
            (string(setting.get("type")), value),
            (Some("boolean"), Value::Bool(_))
                | (Some("integer"), Value::Number(_))
                | (Some("string"), Value::String(_))
        );
        let valid_choice = match setting.get("enum") {
            Some(Value::Array(choices)) => choices.contains(value),
            None => true,
            _ => false,
        };
        if !valid_type || !valid_choice {
            self.fail(&format!("invalid value for formatter option {name:?}"));
        }
        match string(setting.get("tier")) {
            Some("core") => false,
            Some("formatter") => true,
            _ => self.fail(&format!("unknown tier for formatter option {name:?}")),
        }
    }
}

fn string(value: Option<&Value>) -> Option<&str> {
    match value {
        Some(Value::String(value)) => Some(value),
        _ => None,
    }
}

#[derive(Debug)]
pub(crate) enum Expected<'a> {
    Value(&'a Value),
    Schema(&'a str),
    Source {
        kind: ErrorKind,
        line: u32,
        column: Option<u32>,
    },
}

pub(crate) fn load() -> Vec<Fixture> {
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../conformance");
    let mut fixtures = Vec::new();
    let mut names = std::collections::HashSet::new();
    for section in ["cases", "draft-0.10"] {
        let mut files: Vec<_> = std::fs::read_dir(dir.join(section))
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .filter(|path| path.extension().is_some_and(|ext| ext == "json"))
            .collect();
        files.sort();
        for path in files {
            let input = std::fs::read_to_string(&path)
                .unwrap_or_else(|error| panic!("{}: {error}", path.display()));
            let Value::Array(cases) = Value::parse_json(&input)
                .unwrap_or_else(|error| panic!("{}: {error}", path.display()))
            else {
                panic!("{} is not a fixture array", path.display());
            };
            for value in cases {
                let fixture = Fixture::new(value);
                if !names.insert(fixture.name.clone()) {
                    fixture.fail("duplicate fixture name");
                }
                fixtures.push(fixture);
            }
        }
    }
    fixtures
}

#[test]
fn validates_core_expectation_metadata() {
    let format = Value::parse_json(include_str!("../resources/format-options.json")).unwrap();
    let Value::Object(format) = format else {
        panic!("format option metadata")
    };
    let Some(Value::Object(settings)) = format.get("settings") else {
        panic!("missing settings")
    };
    let fixtures = load();
    let mut byte_expectations = 0;
    for fixture in &fixtures {
        fixture.expected();
        fixture.encode_options();
        if fixture.core_bytes(settings).is_some() {
            byte_expectations += 1;
        }
    }
    assert!(byte_expectations > 0);
}
