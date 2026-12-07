//! Form selection over the schema-independent document candidates.

use crate::lexer::{
    Line, LogicalLine, logical_lines, physical_lines, protected_space, root_bracket_prefix,
};
use crate::parser::{
    Candidate, bracketed, candidates,
    line::{Separator, assignment, cells, inline_items, key_line},
};
use crate::schema::{Context, Effective, profiles, types::Types};
use crate::{Error, ErrorKind, Object, Value, typer};
use std::rc::Rc;

#[cfg(test)]
pub(crate) fn read(
    source: &str,
    schema: &Value,
    registry: &[Value],
    strict: bool,
) -> Result<Value, Error> {
    read_with_draft(source, schema, registry, strict, None)
}

pub(crate) fn read_with_draft(
    source: &str,
    schema: &Value,
    registry: &[Value],
    strict: bool,
    draft: Option<&str>,
) -> Result<Value, Error> {
    let context = Rc::new(Context::new(schema, registry, draft));
    profiles::prepare(&context)?;
    if strict {
        crate::schema::strict::validate_context(&context)?;
    }
    crate::schema::pattern::validate(&context)?;
    let physical = physical_lines(source)?;
    for line in &physical {
        if line.indent == 0 && line.text.starts_with('\t') {
            line.check_syntax_tab()?;
        }
    }
    let logical = logical_lines(&physical);
    let mut roots = candidates(&logical, &physical);
    let schema = Effective::from_scope(Rc::clone(&context), context.root.clone());
    let reader = Reader {
        physical: &physical,
        logical: &logical,
    };
    if let Some(first) = roots.first() {
        let head = reader.text(first);
        if reader.line(first).indent == 0 && !schema.has_named_property("$schema") {
            if let Some(token) = head
                .strip_prefix("$schema ")
                .or_else(|| head.strip_prefix("$schema: "))
            {
                reader.check(first)?;
                let token = token.trim_start_matches(' ');
                let reference = if token.starts_with('"') {
                    match Value::parse_json(token) {
                        Ok(Value::String(value)) => value,
                        _ => {
                            return Err(error(
                                ErrorKind::Syntax,
                                reader.line(first).number,
                                "invalid quoted schema reference",
                            ));
                        }
                    }
                } else {
                    token.to_owned()
                };
                profiles::check_header(&context, &reference)?;
                // Consume only the header, retaining any following content.
                let header = roots.remove(0);
                roots.splice(..0, header.children);
            }
        }
    }
    if let [first, ..] = roots.as_slice() {
        let text = reader.text(first);
        let types = schema.types();
        if (roots.len() > 1 || !first.children.is_empty())
            && opens(text)
            && types.allows(Types::OBJECT.union(Types::ARRAY))
            && !(types == Types::ARRAY
                && schema.item().types() == Types::ARRAY
                && cells(text, Separator::ScalarCell).len() > 1)
            && root_bracket_prefix(text).is_none()
        {
            reader.check(first)?;
            return Err(error(
                ErrorKind::Syntax,
                reader.line(first).number,
                "invalid or unclosed multiline container",
            ));
        }
    }
    if let [root] = roots.as_slice() {
        let text = reader.text(root);
        let types = schema.types();
        if root.children.is_empty()
            && (["[", "{", "("].iter().any(|open| text.starts_with(open))
                || !types.allows(Types::OBJECT.union(Types::ARRAY))
                || Value::parse_json(text).is_ok()
                || typer::bare(text, types, reader.line(root).number)
                    .is_ok_and(|value| !matches!(value, Value::String(_))))
            && !(types == Types::ARRAY
                && schema.item().types() == Types::ARRAY
                && cells(text, Separator::ScalarCell).len() > 1)
        {
            reader.check(root)?;
            return inline(text, &schema, reader.line(root).number);
        }
    }
    let fallback = if schema.types().allows(Types::STRING) {
        1
    } else {
        roots.first().map_or(1, |first| reader.line(first).number)
    };
    reader.block(&roots, &schema, fallback)
}

struct Reader<'a, 'source> {
    physical: &'a [Line<'source>],
    logical: &'a [LogicalLine<'source>],
}

impl Reader<'_, '_> {
    fn text(&self, node: &Candidate) -> &str {
        &self.logical[node.head].text
    }

    fn line(&self, node: &Candidate) -> &Line<'_> {
        &self.physical[self.logical[node.head].physical.start]
    }

    fn check(&self, node: &Candidate) -> Result<(), Error> {
        for line in &self.physical[self.logical[node.head].physical.clone()] {
            line.check_syntax_tab()?;
        }
        Ok(())
    }

    fn block(
        &self,
        nodes: &[Candidate],
        schema: &Effective<'_>,
        fallback: u32,
    ) -> Result<Value, Error> {
        schema.positions()?;
        let ty = schema.types();
        let Some(first) = nodes.first() else {
            return empty(ty, fallback);
        };
        if ty.allows(Types::ARRAY) && (marker(self.text(first)) || !ty.allows(Types::OBJECT)) {
            return self.array(nodes, &schema.item());
        }
        if ty.allows(Types::OBJECT) {
            let mut object = Object::default();
            self.members(nodes, schema, &mut object)?;
            return Ok(Value::Object(object));
        }
        if ty.allows(Types::STRING) {
            let mut start = self.logical[first.head].physical.start;
            if let Some(parent) = self.physical.get(fallback.saturating_sub(1) as usize) {
                let after_parent = fallback as usize;
                if after_parent < start {
                    if let Some(offset) = self.physical[after_parent..start]
                        .iter()
                        .position(|line| line.comment.is_some() && line.indent > parent.indent)
                    {
                        start = after_parent + offset;
                    }
                }
            }
            let indent = self.physical[start].indent;
            let last = nodes.last().unwrap();
            let end = last
                .children
                .last()
                .map_or(last.head + 1, |child| child.block.end.max(child.head + 1));
            let end = self.logical[end - 1].physical.end;
            let mut lines = Vec::new();
            for line in &self.physical[start..end] {
                if line.indent < indent {
                    if line.text.is_empty() && line.comment.is_some() {
                        continue;
                    }
                    if !line.physical.is_empty() {
                        return Err(error(ErrorKind::Syntax, line.number, "text block dedented"));
                    }
                }
                lines.push(line.physical.get(indent..).unwrap_or(""));
            }
            while lines
                .last()
                .is_some_and(|line| line.is_empty() || line.starts_with('#'))
            {
                lines.pop();
            }
            return Ok(Value::String(lines.join("\n")));
        }
        Err(error(
            ErrorKind::Syntax,
            fallback,
            "block not allowed for this schema",
        ))
    }

    fn members(
        &self,
        nodes: &[Candidate],
        schema: &Effective<'_>,
        object: &mut Object,
    ) -> Result<(), Error> {
        let Some(first) = nodes.first() else {
            return Ok(());
        };
        let indent = self.line(first).indent;
        for node in nodes {
            let line = self.line(node);
            if line.indent != indent {
                return Err(error(
                    ErrorKind::Syntax,
                    line.number,
                    "inconsistent indentation",
                ));
            }
            self.check(node)?;
            self.member(self.text(node), line, &node.children, schema, object)?;
        }
        Ok(())
    }

    fn member(
        &self,
        text: &str,
        line: &Line<'_>,
        children: &[Candidate],
        schema: &Effective<'_>,
        object: &mut Object,
    ) -> Result<(), Error> {
        if self.member_head(text, line, children, schema, object)? && !children.is_empty() {
            return Err(error(
                ErrorKind::Syntax,
                line.number,
                "value and indented block",
            ));
        }
        Ok(())
    }

    /// Parse the fields on this line. Packed forms leave their continuation to the caller.
    fn member_head(
        &self,
        text: &str,
        line: &Line<'_>,
        children: &[Candidate],
        schema: &Effective<'_>,
        object: &mut Object,
    ) -> Result<bool, Error> {
        let number = line.number;
        if marker(text) {
            return Err(error(ErrorKind::Syntax, number, "list item in object"));
        }
        let words = cells(text, Separator::Word);
        if let Some(pairs) = words
            .iter()
            .map(|word| assignment(word))
            .collect::<Option<Vec<_>>>()
        {
            self.pairs(pairs, schema, object, number)?;
            return Ok(true);
        }
        let (name, value) =
            key_line(text).ok_or_else(|| error(ErrorKind::Syntax, number, "invalid key line"))?;
        let key = key(name, number)?;
        let child = schema.property(&key);
        let types = child.types();
        if value.starts_with('=') {
            return Err(error(
                ErrorKind::Syntax,
                number,
                "remove the spaces around `=` or use `: `",
            ));
        }
        if words.len() >= 4
            && words.len() % 2 == 0
            && !text.starts_with('"')
            && !text[words[0].len()..].starts_with("  ")
            && words
                .chunks_exact(2)
                .all(|pair| schema.has_named_property(pair[0].strip_suffix(':').unwrap_or(pair[0])))
            && !types.allows(Types::STRING.union(Types::OBJECT).union(Types::ARRAY))
        {
            let mut record = Object::default();
            let pairs = words
                .chunks_exact(2)
                .map(|pair| (pair[0].strip_suffix(':').unwrap_or(pair[0]), pair[1]));
            if self.pairs(pairs, schema, &mut record, number).is_ok() {
                for (key, value) in record.iter() {
                    insert(object, key.to_owned(), value.clone(), number)?;
                }
                return Ok(true);
            }
        }
        let decoded = if value.is_empty() {
            if line.comment.is_some()
                && children.is_empty()
                && !types.allows(Types::OBJECT.union(Types::ARRAY))
            {
                let detail = if types.allows(Types::STRING) {
                    "value starts a comment; quote it"
                } else {
                    "missing value; # starts a comment"
                };
                return Err(error(ErrorKind::Syntax, number, detail));
            }
            self.block(children, &child, number)?
        } else {
            let mut decoded = self.member_value(value, &child, number)?;
            if !children.is_empty() {
                if let Value::Object(object) = &mut decoded {
                    if !opens(value) {
                        self.members(children, &child, object)?;
                    } else {
                        return Err(error(ErrorKind::Syntax, number, "value and indented block"));
                    }
                } else {
                    return Err(error(ErrorKind::Syntax, number, "value and indented block"));
                }
            }
            decoded
        };
        insert(object, key, decoded, number)?;
        Ok(false)
    }

    fn pairs<'a>(
        &self,
        pairs: impl IntoIterator<Item = (&'a str, &'a str)>,
        schema: &Effective<'_>,
        object: &mut Object,
        line: u32,
    ) -> Result<(), Error> {
        for (name, token) in pairs {
            let key = key(name, line)?;
            let value = self.pair_value(token, &schema.property(&key), line)?;
            insert(object, key, value, line)?;
        }
        Ok(())
    }

    fn pair_value(&self, token: &str, schema: &Effective<'_>, line: u32) -> Result<Value, Error> {
        if schema.shorthand() == Some("subschema") {
            self.member_value(token, schema, line)
        } else {
            inline(token, schema, line)
        }
    }

    fn member_value(&self, value: &str, schema: &Effective<'_>, line: u32) -> Result<Value, Error> {
        schema.positions()?;
        let types = schema.types();
        if opens(value)
            || value.starts_with('"') && crate::parser::line::quoted_end(value) == Some(value.len())
        {
            return inline(value, schema, line);
        }
        if let Ok(literal) = typer::bare(value, types, line) {
            if !matches!(literal, Value::String(_)) {
                return Ok(literal);
            }
        }
        match schema.shorthand() {
            Some("type") => {
                if let Some(value) = type_words(&cells(value, Separator::Word), line) {
                    return Ok(value);
                }
            }
            Some("enum") => {
                let untyped = Effective::root(&Value::Null, &[]);
                return cells(value, Separator::Word)
                    .into_iter()
                    .map(|token| inline(token, &untyped, line))
                    .collect::<Result<_, _>>()
                    .map(Value::Array);
            }
            Some("subschema") => {
                if let Some(value) = self.schema_head(value, schema, line)? {
                    return Ok(value);
                }
            }
            _ => {}
        }
        if types.allows(Types::ARRAY)
            && !types.allows(Types::OBJECT.union(Types::STRING))
            && !schema
                .item()
                .types()
                .allows(Types::OBJECT.union(Types::ARRAY))
        {
            let tokens = inline_items(value)
                .ok_or_else(|| error(ErrorKind::Syntax, line, "invalid inline list separator"))?;
            if tokens.iter().any(|token| opens(token)) {
                return Err(error(
                    ErrorKind::Syntax,
                    line,
                    "invalid bare inline list item",
                ));
            }
            return tokens
                .into_iter()
                .map(|token| inline(token, &schema.item(), line))
                .collect::<Result<_, _>>()
                .map(Value::Array);
        }
        if !types.allows(Types::OBJECT) {
            return inline(value, schema, line);
        }
        let compact = !types.allows(Types::STRING);
        let words = cells(value, Separator::Word);
        let explicit = words
            .iter()
            .map(|word| assignment(word))
            .collect::<Option<Vec<_>>>();
        let mut object = Object::default();
        if let Some(pairs) = explicit.filter(|pairs| compact || pairs.len() > 1) {
            self.pairs(pairs, schema, &mut object, line)?;
            return Ok(Value::Object(object));
        }
        if !compact {
            return inline(value, schema, line);
        }
        let comma = cells(value, Separator::PositionalComma);
        let comma_mode = comma.len() > 1;
        if let Some(positions) = schema.positions()?.filter(|_| {
            words
                .first()
                .is_some_and(|first| !schema.has_named_property(first))
        }) {
            let mut next = 0;
            let mut named = false;
            let selected = if comma_mode {
                crate::parser::line::comma_items(value, comma).ok_or_else(|| {
                    error(ErrorKind::Syntax, line, "invalid inline list separator")
                })?
            } else {
                words
            };
            for token in selected {
                if comma_mode && !token.starts_with('"') && token.contains('=') {
                    return Err(error(
                        ErrorKind::Syntax,
                        line,
                        "comma positional values cannot use named assignments",
                    ));
                }
                if let Some((name, value)) = assignment(token) {
                    self.pairs([(name, value)], schema, &mut object, line)?;
                    named = true;
                } else {
                    if opens(token) || (!token.starts_with('"') && token.contains('=')) {
                        return Err(error(
                            ErrorKind::Syntax,
                            line,
                            "invalid bare positional value",
                        ));
                    }
                    if named {
                        return Err(error(
                            ErrorKind::Syntax,
                            line,
                            "positional argument after a named argument",
                        ));
                    }
                    let name = positions.get(next).ok_or_else(|| {
                        error(ErrorKind::Syntax, line, "too many positional arguments")
                    })?;
                    self.pairs([(*name, token)], schema, &mut object, line)?;
                    next += 1;
                }
            }
            return Ok(Value::Object(object));
        }
        if words.len() > 1 {
            if words.iter().any(|token| assignment(token).is_some()) {
                return Err(error(
                    ErrorKind::Syntax,
                    line,
                    "cannot mix bare pairs and assignments",
                ));
            }
            if words.len() % 2 != 0 {
                return Err(error(
                    ErrorKind::Syntax,
                    line,
                    "expected key and value pairs",
                ));
            }
            for pair in words.chunks_exact(2) {
                let name = if pair[0].len() > 1 && !pair[0].starts_with('"') {
                    pair[0].strip_suffix(':').unwrap_or(pair[0])
                } else {
                    pair[0]
                };
                if !name.starts_with('"') && name.chars().any(protected_space) {
                    return Err(error(
                        ErrorKind::Syntax,
                        line,
                        "quote keys containing Unicode whitespace",
                    ));
                }
                if pair[1].starts_with('=') {
                    return Err(error(
                        ErrorKind::Syntax,
                        line,
                        "remove the spaces around `=` or use `: `",
                    ));
                }
                if !pair[1].starts_with('"') && pair[1].contains('=') {
                    return Err(error(ErrorKind::Syntax, line, "quote values containing ="));
                }
                if schema.shorthand() == Some("subschema")
                    && !schema.has_named_property(&key(name, line)?)
                {
                    return Err(error(ErrorKind::Syntax, line, "unknown schema keyword"));
                }
                self.pairs([(name, pair[1])], schema, &mut object, line)?;
            }
            return Ok(Value::Object(object));
        }
        inline(value, schema, line)
    }

    fn schema_head(
        &self,
        source: &str,
        schema: &Effective<'_>,
        line: u32,
    ) -> Result<Option<Value>, Error> {
        let mut object = Object::default();
        if let Some(rest) = source.strip_prefix("enum ") {
            let untyped = Effective::root(&Value::Null, &[]);
            let values = cells(rest.trim_start_matches(' '), Separator::Word)
                .into_iter()
                .map(|token| inline(token, &untyped, line))
                .collect::<Result<Vec<_>, _>>()?;
            insert(&mut object, "enum".into(), Value::Array(values), line)?;
            return Ok(Some(Value::Object(object)));
        }
        let source = source.strip_prefix("type ").unwrap_or(source);
        let tokens = cells(source, Separator::Word);
        let named = tokens
            .iter()
            .position(|token| assignment(token).is_some())
            .unwrap_or(tokens.len());
        let head = if tokens[named..]
            .iter()
            .all(|token| assignment(token).is_some())
        {
            named
        } else {
            tokens.len()
        };
        let words = &tokens[..head];
        let value = if let Some(ty) = type_words(words, line) {
            ("type", ty)
        } else if let [word] = words {
            if !opens(word) && !word.starts_with('"') && word.contains(['#', '/', ':']) {
                ("$ref", Value::String((*word).into()))
            } else if head < tokens.len() {
                return Err(error(
                    ErrorKind::Syntax,
                    line,
                    "unrecognized JSON Schema type",
                ));
            } else {
                return Ok(None);
            }
        } else {
            return Ok(None);
        };
        insert(&mut object, value.0.into(), value.1, line)?;
        self.pairs(
            tokens[head..].iter().filter_map(|token| assignment(token)),
            schema,
            &mut object,
            line,
        )?;
        Ok(Some(Value::Object(object)))
    }

    fn marked_member(
        &self,
        payload: &str,
        node: &Candidate,
        item: &Effective<'_>,
        record: &mut Object,
    ) -> Result<(), Error> {
        let indent = self.line(node).indent + 2;
        // A marker's first key is two columns to the right of the marker.
        // Its own block precedes any remaining fields in the same record.
        let (children, siblings) = node.children.split_at(
            node.children
                .partition_point(|child| self.line(child).indent > indent),
        );
        self.member(payload, self.line(node), children, item, record)?;
        if let Some(first) = siblings.first() {
            if self.line(first).indent != indent {
                return Err(error(
                    ErrorKind::Syntax,
                    self.line(first).number,
                    "inconsistent indentation",
                ));
            }
        }
        self.members(siblings, item, record)
    }

    fn array(&self, nodes: &[Candidate], item: &Effective<'_>) -> Result<Value, Error> {
        let mut values = Vec::new();
        let indent = self.line(&nodes[0]).indent;
        let marked = marker(self.text(&nodes[0]));
        let item_type = item.types();
        for node in nodes {
            let line = self.line(node);
            if line.indent != indent {
                return Err(error(
                    ErrorKind::Syntax,
                    line.number,
                    "inconsistent indentation",
                ));
            }
        }
        if !marked && item_type == Types::OBJECT {
            return self.records(nodes, item);
        }
        if !marked {
            for node in nodes {
                self.check(node)?;
                if marker(self.text(node)) {
                    return Err(error(
                        ErrorKind::Syntax,
                        self.line(node).number,
                        "mixed marked and unmarked list items",
                    ));
                }
                if let Some(child) = node.children.first() {
                    return Err(error(
                        ErrorKind::Syntax,
                        self.line(child).number,
                        "inconsistent indentation",
                    ));
                }
            }
        }
        let cell = item.item();
        // String items and scalar rows use physical line boundaries even
        // when their text resembles the opening of a multiline container.
        if !marked
            && (item_type == Types::STRING
                || item_type == Types::ARRAY
                    && !cell.types().allows(Types::OBJECT.union(Types::ARRAY)))
        {
            for node in nodes {
                for physical in &self.physical[self.logical[node.head].physical.clone()] {
                    if physical.text.is_empty() {
                        continue;
                    }
                    if physical.indent != indent {
                        return Err(error(
                            ErrorKind::Syntax,
                            physical.number,
                            "inconsistent indentation",
                        ));
                    }
                    physical.check_syntax_tab()?;
                    if marker(physical.text) {
                        return Err(error(
                            ErrorKind::Syntax,
                            physical.number,
                            "mixed marked and unmarked list items",
                        ));
                    }
                    if item_type == Types::STRING {
                        values.push(inline(physical.text, item, physical.number)?);
                    } else {
                        values.push(Value::Array(
                            cells(physical.text, Separator::ScalarCell)
                                .into_iter()
                                .map(|token| inline(token, &cell, physical.number))
                                .collect::<Result<_, _>>()?,
                        ));
                    }
                }
            }
            return Ok(Value::Array(values));
        }
        for node in nodes {
            self.check(node)?;
            let line = self.line(node).number;
            let text = self.text(node);
            if marked != marker(text) {
                return Err(error(
                    ErrorKind::Syntax,
                    line,
                    "mixed marked and unmarked list items",
                ));
            }
            if !marked && !item_type.allows(Types::OBJECT.union(Types::ARRAY)) {
                let span = self.logical[node.head].physical.clone();
                if let Some(continuation) = self.physical[span]
                    .iter()
                    .skip(1)
                    .find(|line| !line.text.is_empty() && line.indent != indent)
                {
                    return Err(error(
                        ErrorKind::Syntax,
                        continuation.number,
                        "inconsistent indentation",
                    ));
                }
            }
            if marked {
                let payload = text[1..].trim_start_matches(' ');
                let value = if payload.is_empty() {
                    self.block(&node.children, item, line)?
                } else if !opens(payload)
                    && !payload.starts_with('"')
                    && item.shorthand() == Some("subschema")
                    && !typer::bare(payload, item_type, line)
                        .is_ok_and(|value| !matches!(value, Value::String(_)))
                {
                    let words = cells(payload, Separator::Word);
                    let packed = words.iter().all(|word| assignment(word).is_some());
                    let prefix = payload.split(' ').next().unwrap_or(payload);
                    let shorthand = !packed
                        && !prefix.ends_with(':')
                        && (crate::generated::syntax::SCHEMA_TYPES.contains(&prefix)
                            || prefix.contains(['#', '/', ':']));
                    if shorthand {
                        let Some(Value::Object(mut object)) =
                            self.schema_head(payload, item, line)?
                        else {
                            return Err(error(
                                ErrorKind::Syntax,
                                line,
                                "invalid marked subschema shorthand",
                            ));
                        };
                        self.members(&node.children, item, &mut object)?;
                        Value::Object(object)
                    } else {
                        if !packed
                            && key_line(payload).is_some_and(|(head, token)| {
                                token.is_empty() && !item.has_named_property(head)
                            })
                        {
                            return Err(error(ErrorKind::Syntax, line, "unknown schema keyword"));
                        }
                        let mut record = Object::default();
                        self.marked_member(payload, node, item, &mut record)?;
                        Value::Object(record)
                    }
                } else if item_type.allows(Types::OBJECT)
                    && !item_type.allows(Types::STRING)
                    && !opens(payload)
                    && !typer::bare(payload, item_type, line)
                        .is_ok_and(|value| !matches!(value, Value::String(_)))
                    && (!node.children.is_empty()
                        || crate::parser::line::quoted_end(payload) != Some(payload.len()))
                {
                    let mut record = Object::default();
                    self.marked_member(payload, node, item, &mut record)?;
                    Value::Object(record)
                } else {
                    if !node.children.is_empty() {
                        return Err(error(ErrorKind::Syntax, line, "value and indented block"));
                    }
                    inline(payload, item, line)?
                };
                values.push(value);
            } else if item_type == Types::ARRAY {
                let cells = cells(text, Separator::Cell);
                values.push(Value::Array(
                    cells
                        .into_iter()
                        .map(|token| inline(token, &item.item(), line))
                        .collect::<Result<_, _>>()?,
                ));
            } else if !item_type.allows(Types::OBJECT.union(Types::ARRAY).union(Types::STRING))
                && !opens(text)
            {
                for token in cells(text, Separator::Word) {
                    values.push(inline(token, item, line)?);
                }
            } else {
                values.push(inline(text, item, line)?);
            }
        }
        Ok(Value::Array(values))
    }

    fn records(&self, nodes: &[Candidate], item: &Effective<'_>) -> Result<Value, Error> {
        let heading = self.text(&nodes[0]);
        let header = cells(heading, Separator::Cell);
        if header.len() > 1
            && !header[0].starts_with('"')
            && !header[0].chars().any(|ch| protected_space(ch) || ch == '=')
            && header[1]
                .chars()
                .next()
                .is_some_and(|ch| !protected_space(ch))
        {
            return self.table(nodes, item, header);
        }
        let mut rows = Vec::new();
        let mut record = Object::default();
        let mut seen = std::collections::HashSet::new();
        let mut previous_end = 0;
        for node in nodes {
            self.check(node)?;
            let line = self.line(node).number;
            let start = self.logical[node.head].physical.start;
            let blank = self.physical[previous_end.min(start)..start]
                .iter()
                .any(|line| line.physical.is_empty());
            let mut next = Object::default();
            let packed = self.member_head(
                self.text(node),
                self.line(node),
                &node.children,
                item,
                &mut next,
            )?;
            if record.iter().len() > 0 && (blank || next.iter().any(|(key, _)| seen.contains(key)))
            {
                rows.push(Value::Object(std::mem::take(&mut record)));
                seen.clear();
            }
            for (key, value) in next.iter() {
                seen.insert(key.to_owned());
                insert(&mut record, key.to_owned(), value.clone(), line)?;
            }
            if packed {
                self.members(&node.children, item, &mut record)?;
            }
            let last = node.block.end.max(node.head + 1) - 1;
            previous_end = self.logical[last].physical.end;
            while previous_end > start + 1 && self.physical[previous_end - 1].text.is_empty() {
                previous_end -= 1;
            }
        }
        rows.push(Value::Object(record));
        Ok(Value::Array(rows))
    }

    fn table(
        &self,
        nodes: &[Candidate],
        item: &Effective<'_>,
        header: Vec<&str>,
    ) -> Result<Value, Error> {
        let head = &nodes[0];
        let line = self.line(head).number;
        self.check(head)?;
        let mut keys = Vec::new();
        let mut seen = std::collections::HashSet::new();
        for token in header {
            if !token.starts_with('"') && token.contains('=') {
                return Err(error(
                    ErrorKind::Syntax,
                    line,
                    "quote object keys containing =",
                ));
            }
            let key = key(token, line)?;
            if !seen.insert(key.clone()) {
                return Err(error(ErrorKind::Syntax, line, "duplicate table column"));
            }
            keys.push(key);
        }
        let data = &nodes[1..];
        let nested = data.iter().any(|node| !node.children.is_empty());
        let mut result = Vec::new();
        for node in data {
            self.check(node)?;
            let line = self.line(node).number;
            let tokens = cells(
                self.text(node),
                if nested {
                    Separator::Word
                } else {
                    Separator::Cell
                },
            );
            if tokens.len() > keys.len() || (!nested && tokens.len() != keys.len()) {
                return Err(error(ErrorKind::Syntax, line, "incorrect number of cells"));
            }
            let mut row = Object::default();
            for (key, token) in keys.iter().zip(tokens) {
                let value = self.pair_value(token, &item.property(key), line)?;
                insert(&mut row, key.clone(), value, line)?;
            }
            self.members(&node.children, item, &mut row)?;
            result.push(Value::Object(row));
        }
        Ok(Value::Array(result))
    }
}

fn inline(text: &str, schema: &Effective<'_>, line: u32) -> Result<Value, Error> {
    schema.positions()?;
    let types = schema.types();
    if opens(text) && types.allows(Types::ARRAY.union(Types::OBJECT)) {
        let tree = bracketed::parse(text).map_err(|mut error| {
            if error.line != 1 {
                error.column = None;
            }
            error.line = line;
            error
        })?;
        return typer::bracketed(tree, schema, line);
    }
    if text.starts_with('"') {
        return Value::parse_json(text).map_err(|mut error| {
            error.line += line - 1;
            error
        });
    }
    if text.contains('\n') {
        return Err(error(ErrorKind::Syntax, line, "value and indented block"));
    }
    typer::bare(text, types, line)
}

fn type_words(words: &[&str], line: u32) -> Option<Value> {
    if words.is_empty() || (words.len() == 1 && words[0].starts_with('"')) {
        return None;
    }
    let names = words
        .iter()
        .map(|word| {
            let name = key(word, line).ok()?;
            crate::generated::syntax::SCHEMA_TYPES
                .contains(&name.as_str())
                .then_some(Value::String(name))
        })
        .collect::<Option<Vec<_>>>()?;
    if names.len() == 1 {
        names.into_iter().next()
    } else {
        Some(Value::Array(names))
    }
}

fn opens(text: &str) -> bool {
    text.starts_with(['[', '{', '('])
}

fn marker(text: &str) -> bool {
    text == "-" || text.starts_with("- ")
}

fn empty(types: Types, line: u32) -> Result<Value, Error> {
    if types.allows(Types::OBJECT) {
        Ok(Value::Object(Object::default()))
    } else if types.allows(Types::ARRAY) {
        Ok(Value::Array(Vec::new()))
    } else if types.allows(Types::STRING) {
        Ok(Value::String(String::new()))
    } else {
        Err(error(ErrorKind::Syntax, line, "missing value"))
    }
}

fn key(text: &str, line: u32) -> Result<String, Error> {
    if !text.starts_with('"') {
        if text.contains('=') {
            return Err(error(
                ErrorKind::Syntax,
                line,
                "quote object keys containing =",
            ));
        }
        return Ok(text.to_owned());
    }
    match Value::parse_json(text) {
        Ok(Value::String(value)) => Ok(value),
        _ => Err(error(ErrorKind::Syntax, line, "invalid quoted key")),
    }
}

fn insert(object: &mut Object, key: String, value: Value, line: u32) -> Result<(), Error> {
    object.insert_unique(key, value).map_err(|(key, _)| {
        error(
            ErrorKind::Syntax,
            line,
            &format!("duplicate property {key:?}"),
        )
    })
}

fn error(kind: ErrorKind, line: u32, detail: &str) -> Error {
    Error {
        kind,
        line,
        column: None,
        schema_pointer: None,
        detail: detail.into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_named_fields_lists_and_exact_numbers() {
        let schema = Value::parse_json(
            r#"{"type":"object","properties":{
            "name":{"type":"string"},
            "age":{"type":"integer"},
            "tags":{"type":"array","items":{"type":"string"}},
            "address":{"type":"object","properties":{"zip":{"type":"string"}}}
        }}"#,
        )
        .unwrap();
        let source = "$schema person.schema.tacit\nname Anna Schmidt\nage 34.0\ntags admin, on call\naddress\n  zip 01234\n";
        let result = read(source, &schema, &[], false).unwrap();
        assert_eq!(
            result.to_json(),
            r#"{"name":"Anna Schmidt","age":34.0,"tags":["admin","on call"],"address":{"zip":"01234"}}"#
        );
    }

    #[test]
    fn reads_markers_and_folded_bracket_values() {
        let source = "- [\n  1,\n  2\n]\n- k=v\n";
        let typed = Value::parse_json(r#"{"type":"array","items":{"type":"array"}}"#).unwrap();
        let error = read(source, &typed, &[], false).unwrap_err();
        assert_eq!(error.line, 5);
        let value = read("- [\n  1,\n  2\n]\n- \"x\"\n", &Value::Null, &[], false).unwrap();
        assert_eq!(value.to_json(), r#"[[1,2],"x"]"#);
    }

    #[test]
    fn reports_duplicate_and_tab_positions() {
        let duplicate = read("a 1\na 2\n", &Value::Null, &[], false).unwrap_err();
        assert_eq!((duplicate.kind, duplicate.line), (ErrorKind::Syntax, 2));
        let tab = read("# skip\tthis\né\tx\n", &Value::Null, &[], false).unwrap_err();
        assert_eq!((tab.line, tab.column), (2, Some(2)));
    }

    #[test]
    fn folds_multiline_bare_entries_only_inside_containers() {
        let value = read("[one,\n  two\n  words\n]\n", &Value::Null, &[], false).unwrap();
        assert_eq!(value.to_json(), r#"["one","two words"]"#);
        let schema =
            Value::parse_json(r#"{"type":"object","properties":{"note":{"type":"string"}}}"#)
                .unwrap();
        let err = read("note before [\n  nested\n] after\n", &schema, &[], false).unwrap_err();
        assert_eq!((err.kind, err.line), (ErrorKind::Syntax, 1));
    }

    #[test]
    fn checks_strict_schema_before_reading_any_value() {
        let schema =
            Value::parse_json(r##"{"type":"object","$defs":{"x":{"$ref":"#missing"}}}"##).unwrap();
        let err = read("", &schema, &[], true).unwrap_err();
        assert_eq!(err.kind, ErrorKind::Schema);
        assert_eq!(err.schema_pointer.as_deref(), Some("/$defs/x/$ref"));
        assert!(read("", &schema, &[], false).is_ok());
    }

    #[test]
    fn decodes_schema_shorthand_and_named_keywords() {
        let schema = Value::parse_json(r#"{"type":"object","properties":{
            "x":{"type":"object","x-tacit-schema-syntax":"subschema","properties":{"minimum":{"type":"number"}}}
        }}"#).unwrap();
        let result = read("x integer minimum=1\n", &schema, &[], false).unwrap();
        assert_eq!(result.to_json(), r#"{"x":{"type":"integer","minimum":1}}"#);
    }
}
