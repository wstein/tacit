///|
priv struct ReadTrace {
  anchors : Map[(String, String), Int32]
  literal : Set[Int32]
  owners : Map[Int32, Int32]
  header : Ref[String?]
}

///|
fn ReadTrace::new() -> ReadTrace {
  { anchors: {}, literal: Set::new(), owners: {}, header: Ref::new(None), }
}

///|
fn trace_child(path : String, segment : String) -> String {
  path + "/" + escape_pointer(segment)
}

///|
fn trace_anchor(
  trace : ReadTrace?,
  kind : String,
  path : String,
  line : Int32,
) -> Unit {
  if trace is Some(trace) && !trace.anchors.contains((kind, path)) {
    trace.anchors[(kind, path)] = line
  }
}

///|
priv struct SourceComment {
  anchor : (String, String)
  number : Int32
  indent : Int32
  text : String
}

///|
fn sorted_anchors(trace : ReadTrace) -> Array[((String, String), Int32)] {
  let anchors = []
  for key, line in trace.anchors {
    anchors.push((key, line))
  }
  anchors.sort_by((left, right) => {
    let line = left.1.compare(right.1)
    if line != 0 {
      return line
    }
    let kind = (if left.0.0 == "value" { 1 } else { 0 }).compare(
      if right.0.0 == "value" {
        1
      } else {
        0
      },
    )
    if kind != 0 {
      return kind
    }
    let depth = path_depth(left.0.1).compare(path_depth(right.0.1))
    if depth != 0 {
      return depth
    }
    left.0.1.compare(right.0.1)
  })
  anchors
}

///|
fn source_comments(
  source : String,
  trace : ReadTrace,
) -> Array[SourceComment] raise TacitError {
  let result = []
  let anchors = sorted_anchors(trace)
  let mut cursor = 0
  for line in physical_lines(source) {
    if trace.literal.contains(line.number) {
      continue
    }
    let (_, offset) = structural_offset(line)
    if offset is Some(start) {
      let chars = line.body.to_array()
      let minimum = trace.owners
        .get(line.number)
        .unwrap_or(if start == 0 { line.number + 1 } else { line.number })
      while cursor < anchors.length() && anchors[cursor].1 < minimum {
        cursor += 1
      }
      let anchor = anchors
        .get(cursor)
        .map(pair => pair.0)
        .unwrap_or(("eof", ""))
      result.push({
        anchor,
        number: line.number,
        indent: line.indent,
        text: slice(chars, start, chars.length()),
      })
    }
  }
  result
}

///|
fn nearest_anchor(
  anchor : (String, String),
  trace : ReadTrace,
  eof : Int32,
) -> Int32? {
  if anchor.0 == "eof" {
    return Some(eof)
  }
  if trace.anchors.get(anchor) is Some(line) {
    return Some(line)
  }
  if anchor.0 == "table" {
    return nearest_anchor(("value", trace_child(anchor.1, "0")), trace, eof)
  }
  if anchor.0 == "value" && anchor.1 != "" {
    let chars = anchor.1.to_array()
    let mut i = chars.length() - 1
    while i >= 0 && chars[i] != '/' {
      i -= 1
    }
    return nearest_anchor(("value", slice(chars, 0, i)), trace, eof)
  }
  sorted_anchors(trace).get(0).map(pair => pair.1)
}

///|
fn restore_comments(
  output : String,
  before : Array[SourceComment],
  value : Value,
  schema : Value,
  registry : Array[Value],
  draft : String,
  strict : Bool,
) -> String? raise TacitError {
  let trace = ReadTrace::new()
  guard decode_document(
      output,
      schema,
      registry,
      draft,
      strict,
      trace=Some(trace),
    )
    is Ok(_) else {
    return None
  }
  let target = source_comments(output, trace)
  let physical = physical_lines(output)
  let inserted : Map[Int32, Array[String]] = {}
  let replaced : Set[Int32] = Set::new()
  let mut previous = 0
  for comment in before {
    guard nearest_anchor(comment.anchor, trace, physical.length()) is Some(line) &&
      line >= previous else {
      return None
    }
    let spaces = physical
      .get(line - 1)
      .map(target => target.indent)
      .unwrap_or(comment.indent)
    let at_line = inserted.get(line).unwrap_or([])
    at_line.push(pad(spaces, comment.text))
    inserted[line] = at_line
    previous = line
    for existing in target {
      if existing.anchor == comment.anchor &&
        existing.text == comment.text &&
        !replaced.contains(existing.number) {
        replaced.add(existing.number)
        break
      }
    }
  }
  let result = []
  let expected = []
  let target_lines : Map[Int32, String] = {}
  for item in target {
    target_lines[item.number] = item.text
  }
  for line in physical {
    for comment in inserted.get(line.number).unwrap_or([]) {
      result.push(comment)
      expected.push(trim_spaces(comment))
    }
    if !replaced.contains(line.number) {
      result.push(line.raw)
      if target_lines.get(line.number) is Some(text) {
        expected.push(text)
      }
    }
  }
  let candidate = result.join("\n")
  let traced = ReadTrace::new()
  guard decode_document(
      candidate,
      schema,
      registry,
      draft,
      strict,
      trace=Some(traced),
    )
    is Ok(decoded) &&
    decoded == value else {
    return None
  }
  if source_comments(candidate, traced).map(comment => comment.text) == expected {
    Some(candidate)
  } else {
    None
  }
}

///|
/// Reformat a Tacit document and preserve its header and source comments.
/// If comment placement cannot be verified against the decoded value,
/// return the original source.
pub fn format(
  source : String,
  schema~ : Value = Null,
  registry~ : Array[Value] = [],
  draft~ : String = "",
  strict~ : Bool = false,
  options~ : FormatOptions = FormatOptions::default(),
) -> Result[String, TacitError] {
  try {
    let trace = ReadTrace::new()
    let value = match
      decode_checked(source, schema, registry, draft, strict, Some(trace)) {
      Ok(value) => value
      Err(error) => raise error
    }
    let notes = source_comments(source, trace)
    let options = if options.schema_ref == None {
      { ..options, schema_ref: trace.header.val, }
    } else {
      options
    }
    let boundaries : Set[String] = Set::new()
    for note in notes {
      if note.anchor.0 == "value" {
        boundaries.add(note.anchor.1)
      }
    }
    let output = format_encoded(
      value,
      schema,
      registry,
      draft,
      options,
      boundaries,
      !notes.is_empty(),
    )
    if notes.is_empty() {
      return Ok(output)
    }
    Ok(
      restore_comments(output, notes, value, schema, registry, draft, strict).unwrap_or(
        source,
      ),
    )
  } catch {
    failure => Err(failure)
  }
}
