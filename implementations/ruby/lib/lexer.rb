# frozen_string_literal: true

module Tacit
  # The lexer retains physical spelling and trivia alongside logical lines.
  # The decoder decides which lines belong to text blocks and may contain tabs.
  module Lexer
    extend self

    DISALLOWED_CONTROLS = /(?=[^\t\n])#{GeneratedSyntax::CONTROLS}/.freeze
    private_constant :DISALLOWED_CONTROLS

    # text = nil for blank and comment lines; comment = line starts with "#"
    Line = Struct.new(:no, :indent, :text, :raw, :comment, :inline_comment, :comment_owner)

    def line_comment_offset(line)
      line.scan(/(?<![^ =\[{(])"(?:[^"\\\r\n]|\\.)*(?:"|$)|^ *#|(?<= )#(?= )/) do
        token = Regexp.last_match
        return token.end(0) - 1 unless token[0].start_with?('"')
      end
      nil
    end

    # Record the first control error so it can be ordered against errors
    # discovered while selecting and reading a block.
    def first_control(source)
      source.each_line.with_index(1) do |raw, line|
        body = raw.delete_suffix("\r\n").delete_suffix("\n")
        offset = body.index(DISALLOWED_CONTROLS)
        return [line, offset, raw] if offset
      end
      nil
    end

    # Text-block and comment membership are known after the decoder runs.
    def validate_controls!(source, control, last_line, text_block_lines)
      source.each_line.with_index(1) do |raw, line|
        break if (control && line > control[0]) || (last_line && line > last_line)
        tab = raw.index("\t")
        break if control && line == control[0] && tab && tab > control[1]
        next unless tab && !text_block_lines[line] && tab < (line_comment_offset(raw) || raw.length)
        raise TabError.new(line, tab + 1)
      end
      if control
        line, offset, raw = control
        literal = text_block_lines[line] || offset >= (line_comment_offset(raw) || raw.length)
        raise ControlError.new(line, offset + 1, raw[offset].ord, literal: literal)
      end
    end

    def scan(source, multiline_json: true, number: 1)
      lines = []
      start = 0
      while start <= source.length
        newline = source.index("\n", start)
        finish = newline || source.length
        first = source[start...finish]
        indent = first[/\A */].length
        comment = first[indent] == "#"
        inline_comment = comment ? nil : line_comment_offset(first)
        folded = multiline_json && newline && !comment ? multiline_container(source, start, finish) : nil
        finish = folded[0] if folded
        raw = source[start...finish].sub(/[ \r]+\z/, "")
        text = folded ? folded[1] : raw[indent...inline_comment]&.sub(/ +\z/, "")
        lines << Line.new(number, indent, text.nil? || text.empty? || comment ? nil : text, raw, comment, inline_comment)
        number += raw.count("\n") + 1
        start = finish + 1
      end
      lines
    end

    def multiline_container(source, start, finish)
      stack = []
      chunks = []
      continued = false

      loop do
        raw = source[start...finish].sub(/\r\z/, "")
        line = raw[0...line_comment_offset(raw)].sub(/ +\z/, "")
        depth = line[/\A[ \t]*/].length
        active = stack.last
        if active && !line.empty? && depth < active[0] + (line[depth] == active[1] ? 0 : 1)
          return
        end

        return if active && stack.length == 1 && chunks.length == 1 && depth == active[0] &&
          line[depth..].start_with?(active[1] + " ") && !line.include?("=")

        line.scan(/(?<![^ =\[{(])"(?:[^"\\\r\n]|\\.)*(?:"|$)|[\[\]{}()]/) do
          match = Regexp.last_match
          token = match[0]
          if token.start_with?('"')
            return if !stack.empty? && (token.length == 1 || !token.end_with?('"'))
          elsif (close = Bracketed::DELIMITERS[token])
            index = match.begin(0)
            stack << [depth, close] if !stack.empty? || index.zero? || [" ", "="].include?(line[index - 1])
          elsif !stack.empty? && token != stack.pop[1]
            return
          end
        end
        chunks << line[depth..] unless line.empty?

        # Keep logical line breaks until the typer selects container syntax.
        return continued ? [finish, chunks.join("\n")] : nil if stack.empty?
        return if finish == source.length
        continued = true
        start = finish + 1
        finish = source.index("\n", start) || source.length
      end
    end
    private :multiline_container
  end
end
