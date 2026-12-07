//! Schema resource and pointer primitives for the typer.

use crate::Value;

/// Decode a URI fragment before splitting it into JSON Pointer segments.
/// Unescape JSON Pointer after splitting, so escaped slashes stay in keys.
pub(crate) fn fragment_pointer<'a>(resource: &'a Value, fragment: &str) -> Option<&'a Value> {
    let decoded = decode_fragment(fragment)?;
    pointer(resource, &decoded)
}

fn decode_fragment(fragment: &str) -> Option<String> {
    let mut source = fragment.bytes();
    let mut decoded = Vec::with_capacity(fragment.len());
    while let Some(byte) = source.next() {
        if byte == b'%' {
            let high = (source.next()? as char).to_digit(16)?;
            let low = (source.next()? as char).to_digit(16)?;
            decoded.push((high * 16 + low) as u8);
        } else {
            decoded.push(byte);
        }
    }
    String::from_utf8(decoded).ok()
}

pub(crate) fn pointer<'a>(resource: &'a Value, path: &str) -> Option<&'a Value> {
    if path.is_empty() {
        return Some(resource);
    }
    let mut current = resource;
    for segment in path.strip_prefix('/')?.split('/') {
        let mut name = String::new();
        let mut chars = segment.chars();
        while let Some(ch) = chars.next() {
            if ch == '~' {
                name.push(match chars.next()? {
                    '0' => '~',
                    '1' => '/',
                    _ => return None,
                });
            } else {
                name.push(ch);
            }
        }
        current = match current {
            Value::Object(object) => object.get(&name)?,
            Value::Array(values) => {
                if name.is_empty()
                    || (name.len() > 1 && name.starts_with('0'))
                    || !name.bytes().all(|byte| byte.is_ascii_digit())
                {
                    return None;
                }
                values.get(name.parse::<usize>().ok()?)?
            }
            _ => return None,
        };
    }
    Some(current)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_fragments_without_conflating_slash_escapes() {
        let schema =
            Value::parse_json(r#"{"props":{"a/b":1,"a":{"b":2},"a~1":3,"é":4},"items":[0,1]}"#)
                .unwrap();
        for (reference, expected) in [
            ("/props/a~1b", "1"),
            ("/props/a%2Fb", "2"),
            ("/props/a~01", "3"),
            ("/props/%C3%A9", "4"),
            ("/items/1", "1"),
        ] {
            assert_eq!(
                fragment_pointer(&schema, reference).unwrap().to_json(),
                expected
            );
        }
        for reference in [
            "/items/01",
            "/items/+1",
            "/items/-",
            "/props/%FF",
            "/props/%ZZ",
            "/props/~2",
            "anchor",
        ] {
            assert_eq!(fragment_pointer(&schema, reference), None, "{reference}");
        }
        assert_eq!(fragment_pointer(&schema, ""), Some(&schema));
    }
}
