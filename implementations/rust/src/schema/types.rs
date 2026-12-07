use crate::{Value, generated::syntax::SCHEMA_TYPES};

/// Number includes integers. A separate bit represents fractional numbers so
/// that integer intersects with number, without making the reverse true.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) struct Types(u8);

impl Types {
    pub(crate) const NULL: Self = Self(1);
    pub(crate) const BOOLEAN: Self = Self(2);
    pub(crate) const OBJECT: Self = Self(4);
    pub(crate) const ARRAY: Self = Self(8);
    pub(crate) const STRING: Self = Self(16);
    pub(crate) const INTEGER: Self = Self(32);
    pub(crate) const NUMBER: Self = Self(32 | 64);
    pub(crate) const ANY: Self = Self(127);
    pub(crate) const NONE: Self = Self(0);

    fn named(name: &str) -> Option<Self> {
        if !SCHEMA_TYPES.contains(&name) {
            return None;
        }
        match name {
            "null" => Some(Self::NULL),
            "boolean" => Some(Self::BOOLEAN),
            "object" => Some(Self::OBJECT),
            "array" => Some(Self::ARRAY),
            "string" => Some(Self::STRING),
            "integer" => Some(Self::INTEGER),
            "number" => Some(Self::NUMBER),
            _ => None,
        }
    }

    pub(crate) fn for_value(value: &Value) -> Self {
        match value {
            Value::Null => Self::NULL,
            Value::Bool(_) => Self::BOOLEAN,
            Value::Object(_) => Self::OBJECT,
            Value::Array(_) => Self::ARRAY,
            Value::String(_) => Self::STRING,
            Value::Number(number) if number.is_integral() => Self::INTEGER,
            Value::Number(_) => Self(64),
        }
    }

    pub(crate) fn from_node(node: &Value) -> Self {
        let Value::Object(object) = node else {
            return Self::ANY;
        };
        match object.get("type") {
            Some(Value::String(name)) => return Self::named(name).unwrap_or(Self::ANY),
            Some(Value::Array(names)) => {
                let mut types = Self::NONE;
                for name in names {
                    let Value::String(name) = name else {
                        return Self::ANY;
                    };
                    let Some(next) = Self::named(name) else {
                        return Self::ANY;
                    };
                    types = types.union(next);
                }
                return types.or_untyped();
            }
            Some(_) => return Self::ANY,
            None => {}
        }
        if let Some(value) = object.get("const") {
            return Self::for_value(value);
        }
        if let Some(Value::Array(values)) = object.get("enum") {
            return values
                .iter()
                .fold(Self::NONE, |types, value| {
                    types.union(Self::for_value(value))
                })
                .or_untyped();
        }
        Self::ANY
    }

    pub(crate) fn allows(self, ty: Self) -> bool {
        self.0 & ty.0 != 0
    }

    pub(crate) fn intersect(self, other: Self) -> Self {
        Self(self.0 & other.0)
    }

    pub(crate) fn union(self, other: Self) -> Self {
        Self(self.0 | other.0)
    }

    pub(crate) fn or_untyped(self) -> Self {
        if self == Self::NONE { Self::ANY } else { self }
    }
}
