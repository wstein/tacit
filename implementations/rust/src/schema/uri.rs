//! URI path and query handling for schema resource identifiers.

struct Uri<'a> {
    scheme: Option<&'a str>,
    authority: Option<&'a str>,
    path: &'a str,
    query: Option<&'a str>,
}

impl<'a> Uri<'a> {
    fn parse(source: &'a str) -> Self {
        let without_fragment = source.split_once('#').map_or(source, |(head, _)| head);
        let (source, query) = match without_fragment.split_once('?') {
            Some((head, query)) => (head, Some(query)),
            None => (without_fragment, None),
        };
        let (scheme, tail) = match source.split_once(':') {
            Some((scheme, tail)) if valid_scheme(scheme) => (Some(scheme), tail),
            _ => (None, source),
        };
        let (authority, path) = match tail.strip_prefix("//") {
            Some(authority) => {
                let split = authority.find('/').unwrap_or(authority.len());
                (Some(&authority[..split]), &authority[split..])
            }
            None => (None, tail),
        };
        Self {
            scheme,
            authority,
            path,
            query,
        }
    }
}

fn valid_scheme(scheme: &str) -> bool {
    let mut bytes = scheme.bytes();
    bytes.next().is_some_and(|byte| byte.is_ascii_alphabetic())
        && bytes.all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'+' | b'-' | b'.'))
}

/// Resolve a resource identifier without fetching or normalizing its authority.
pub(crate) fn resolve(base: Option<&str>, reference: &str) -> String {
    let target = Uri::parse(reference);
    if target.scheme.is_some() {
        return reference.to_owned();
    }
    let Some(base) = base else {
        return reference.to_owned();
    };
    let base = Uri::parse(base);
    let scheme = base.scheme;
    let (authority, path, query) = if target.authority.is_some() {
        (target.authority, dot_segments(target.path), target.query)
    } else if target.path.is_empty() {
        (
            base.authority,
            base.path.to_owned(),
            target.query.or(base.query),
        )
    } else if target.path.starts_with('/') {
        (base.authority, dot_segments(target.path), target.query)
    } else {
        let directory = if base.authority.is_some() && base.path.is_empty() {
            "/"
        } else {
            &base.path[..base.path.rfind('/').map_or(0, |index| index + 1)]
        };
        let merged = format!("{directory}{}", target.path);
        (base.authority, dot_segments(&merged), target.query)
    };
    let mut result = String::new();
    if let Some(scheme) = scheme {
        result.push_str(scheme);
        result.push(':');
    }
    if let Some(authority) = authority {
        result.push_str("//");
        result.push_str(authority);
    }
    result.push_str(&path);
    if let Some(query) = query {
        result.push('?');
        result.push_str(query);
    }
    result
}

fn dot_segments(path: &str) -> String {
    let mut remaining = path;
    let mut result = String::new();
    while !remaining.is_empty() {
        if let Some(rest) = remaining
            .strip_prefix("../")
            .or_else(|| remaining.strip_prefix("./"))
        {
            remaining = rest;
        } else if let Some(rest) = remaining.strip_prefix("/./") {
            remaining = &remaining[2..];
            debug_assert_eq!(&remaining[1..], rest);
        } else if remaining == "/." {
            remaining = "/";
        } else if remaining.starts_with("/../") || remaining == "/.." {
            remaining = if remaining == "/.." {
                "/"
            } else {
                &remaining[3..]
            };
            result.truncate(result.rfind('/').unwrap_or(0));
        } else if remaining == "." || remaining == ".." {
            break;
        } else {
            let from = usize::from(remaining.starts_with('/'));
            let end = remaining[from..]
                .find('/')
                .map_or(remaining.len(), |index| from + index);
            result.push_str(&remaining[..end]);
            remaining = &remaining[end..];
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_relative_resource_identifiers() {
        for (base, reference, expected) in [
            (
                "https://example.test",
                "field",
                "https://example.test/field",
            ),
            (
                "https://example.test/root",
                "./field:1",
                "https://example.test/field:1",
            ),
            (
                "https://example.test/nested/root",
                "../../../field",
                "https://example.test/field",
            ),
            (
                "https://example.test/root?old=1",
                "?new=2",
                "https://example.test/root?new=2",
            ),
            (
                "https://example.test/root",
                "//new.test/a/./b",
                "https://new.test/a/b",
            ),
            ("https://example.test/root", "urn:field", "urn:field"),
        ] {
            assert_eq!(resolve(Some(base), reference), expected);
        }
    }
}
