# frozen_string_literal: true

module Tacit
  module FormatComments
    module_function

    # Trailing comments attach to their value line. Standalone comments attach to the next value.
    def attachments(decoder)
      anchors = decoder.layout_anchors.sort_by { |_path, line| line.no }
      cursor = 0
      decoder.comments.values.map do |comment|
        owner = comment.comment_owner if decoder.multiline_values.key?(comment.comment_owner)
        minimum = owner || (comment.inline_comment ? comment.no : comment.no + 1)
        cursor += 1 while cursor < anchors.length && anchors[cursor][1].no < minimum
        [comment, anchors[cursor]&.first]
      end
    end

    def anchor_for(path, anchors)
      return anchors[path] unless path.is_a?(Array)
      until anchors.key?(path) || path.empty?
        path = path[0...-1]
      end
      anchors[path]
    end

    def restore(output, value, source, schema, registry:, draft:, exact_numbers:)
      options = { registry: registry, draft: draft, track_layout: true, exact_numbers: exact_numbers }
      target = Decoder.new(schema, **options)
      target.decode(output)
      lines = output.lines
      insertions = Hash.new { |hash, offset| hash[offset] = [] }
      generated = Hash.new(0)
      attachments(target).each { |comment, path| generated[[path, comment.raw.lstrip]] += 1 }

      previous_offset = -1
      attachments(source).each do |comment, path|
        key = [path, comment.raw.lstrip]
        if generated[key].positive?
          generated[key] -= 1
          next
        end

        anchor = anchor_for(path, target.layout_anchors)
        offset = anchor ? anchor.no - 1 : lines.length
        return if offset < previous_offset

        previous_offset = offset
        insertions[offset] << (" " * (anchor&.indent || comment.indent) + comment.raw.lstrip + "\n")
      end

      expected = []
      merged = lines.each_with_index.flat_map do |line, offset|
        added = insertions[offset]
        expected.concat(added.map { |comment| comment.lstrip.rstrip })
        expected << target.comments[offset + 1].raw.lstrip if target.comments.key?(offset + 1)
        [*added, line]
      end
      trailing = insertions[lines.length]
      expected.concat(trailing.map { |comment| comment.lstrip.rstrip })
      candidate = (merged + trailing).join
      check = Decoder.new(schema, **options)
      return unless JSON.generate(check.decode(candidate)) == JSON.generate(value)

      check.comments.values.map { |line| line.raw.lstrip } == expected ? candidate : nil
    rescue Tacit::Error, JSON::ParserError
      nil
    end
  end
end
