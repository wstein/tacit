package io.github.wstein.tacit.internal;

import io.github.wstein.tacit.Schema;
import io.github.wstein.tacit.TacitException;
import io.github.wstein.tacit.Value;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

final class FormatComments {
  private record Anchor(String kind, List<String> path) {}

  private record Comment(Anchor anchor, int line, int indent, String text) {}

  private record Copy(Anchor anchor, String text) {}

  record Source(Value value, Trace trace, List<Comment> comments) {
    Set<List<String>> boundaries() {
      var result = new HashSet<List<String>>();
      for (Comment comment : comments) {
        if (comment.anchor != null && comment.anchor.kind.equals("value")) {
          result.add(comment.anchor.path);
        }
      }
      return result;
    }
  }

  static final class Trace {
    final Map<Anchor, Integer> anchors = new HashMap<>();
    final Map<Integer, Integer> owners = new HashMap<>();
    final Set<Integer> literal = new HashSet<>();
    String reference;

    void anchor(String kind, List<String> path, int line) {
      anchors.putIfAbsent(new Anchor(kind, path), line);
    }
  }

  private FormatComments() {}

  static Source decode(String source, Schema schema) {
    var trace = new Trace();
    Value value = Typer.decode(source, schema, trace);
    var ordered = new ArrayList<>(trace.anchors.entrySet());
    ordered.sort(
        Comparator.<Map.Entry<Anchor, Integer>>comparingInt(Map.Entry::getValue)
            .thenComparing(entry -> entry.getKey().kind.equals("value"))
            .thenComparingInt(entry -> entry.getKey().path.size())
            .thenComparing((left, right) -> comparePath(left.getKey().path, right.getKey().path)));
    var comments = new ArrayList<Comment>();
    int next = 0;
    for (Lexer.Line line : Lexer.lines(source)) {
      if (trace.literal.contains(line.number())) continue;
      int offset = Lexer.commentOffset(line.raw());
      if (offset >= line.raw().length()) continue;
      boolean inline = offset > line.indent();
      int minimum =
          trace.owners.getOrDefault(line.number(), inline ? line.number() : line.number() + 1);
      while (next < ordered.size() && ordered.get(next).getValue() < minimum) next++;
      Anchor owner = next < ordered.size() ? ordered.get(next).getKey() : null;
      comments.add(new Comment(owner, line.number(), line.indent(), line.raw().substring(offset)));
    }
    return new Source(value, trace, comments);
  }

  private static int comparePath(List<String> first, List<String> second) {
    for (int i = 0; i < first.size(); i++) {
      int difference = first.get(i).compareTo(second.get(i));
      if (difference != 0) return difference;
    }
    return 0;
  }

  static String restore(String output, String original, Source source, Schema schema) {
    try {
      Source target = decode(output, schema);
      List<Lexer.Line> lines = Lexer.lines(output);
      String[] raw = output.split("\n", -1);
      var copies = new HashMap<Copy, ArrayDeque<Integer>>();
      var existing = new HashMap<Integer, String>();
      for (Comment comment : target.comments) {
        copies
            .computeIfAbsent(new Copy(comment.anchor, comment.text), key -> new ArrayDeque<>())
            .addLast(comment.line);
        existing.put(comment.line, comment.text);
      }
      var insertions = new HashMap<Integer, List<Comment>>();
      var replaced = new HashSet<Integer>();
      int previous = 0;
      for (Comment comment : source.comments) {
        int position = nearest(comment.anchor, target.trace.anchors, raw.length);
        if (position == 0 || position < previous) return original;
        previous = position;
        var available = copies.get(new Copy(comment.anchor, comment.text));
        if (available != null && !available.isEmpty()) replaced.add(available.removeFirst());
        insertions.computeIfAbsent(position, key -> new ArrayList<>()).add(comment);
      }
      var expected = new ArrayList<String>();
      var candidateLines = new ArrayList<String>();
      for (int position = 1; position <= raw.length; position++) {
        for (Comment comment : insertions.getOrDefault(position, List.of())) {
          int indent = position < raw.length ? lines.get(position - 1).indent() : comment.indent;
          candidateLines.add(Render.pad(indent, comment.text));
          expected.add(comment.text);
        }
        if (!replaced.contains(position)) {
          candidateLines.add(raw[position - 1]);
          if (existing.containsKey(position)) expected.add(existing.get(position));
        }
      }
      String candidate = String.join("\n", candidateLines);
      Source actual = decode(candidate, schema);
      return actual.value.equals(source.value)
              && actual.comments.stream().map(Comment::text).toList().equals(expected)
          ? candidate
          : original;
    } catch (TacitException error) {
      return original;
    }
  }

  private static int nearest(Anchor anchor, Map<Anchor, Integer> anchors, int eof) {
    if (anchor == null) return eof;
    Integer line = anchors.get(anchor);
    if (line != null) return line;
    if (anchor.kind.equals("table")) {
      var row = new ArrayList<>(anchor.path);
      row.add("0");
      return nearest(new Anchor("value", row), anchors, eof);
    }
    if (anchor.kind.equals("value") && !anchor.path.isEmpty()) {
      return nearest(
          new Anchor("value", anchor.path.subList(0, anchor.path.size() - 1)), anchors, eof);
    }
    return anchors.values().stream().mapToInt(Integer::intValue).min().orElse(0);
  }
}
