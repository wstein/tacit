# frozen_string_literal: true

module Tacit
  class Bracketed
    RESERVED = [GeneratedSyntax::WHITE_SPACE, GeneratedSyntax::BRACKET_RESERVED, GeneratedSyntax::CONTROLS]
      .map { |pattern| pattern.source[1...-1] }.join
    WORD = /[^#{RESERVED}"]+/u
    TOKEN = /\G(?: +|#{JSON_STRING_TOKEN}|#{GeneratedSyntax::BRACKET_DELIMITERS}|#{GeneratedSyntax::CONDITIONAL_SEPARATORS}(?= |[\]}]|\z)|(?:#{WORD}|#{GeneratedSyntax::CONDITIONAL_SEPARATORS}(?! |[\]}]|\z))+)/


    # Find the end of one bracketed token without interpreting its contents.
    def self.boundary(text, start = 0)
      return unless ["[", "{"].include?(text[start])
      delimiters = []
      cursor = start
      while (match = /#{JSON_STRING_TOKEN}|["\[\]{}\r\n]/.match(text, cursor))
        cursor = match.end(0)
        case match[0]
        when "[" then delimiters << "]"
        when "{" then delimiters << "}"
        when "]", "}"
          return unless delimiters.pop == match[0]
          return cursor if delimiters.empty?
        when '"', "\r", "\n" then return
        end
      end
      nil
    end

    def self.dump(value, separator = "equals", comma_lists = false)
      case value
      when Array
        "[" + value.map { |item| dump(item, separator, comma_lists) }.join(comma_lists ? ", " : " ") + "]"
      when Hash
        glue = { "space" => " ", "colon" => ": " }.fetch(separator, "=")
        entries = value.map do |key, child|
          name = !key.include?("\uFEFF") && key.match?(/\A#{WORD}\z/) ? key : JSON.generate(key)
          name + glue + dump(child, separator, comma_lists)
        end
        "{" + entries.join(" ") + "}"
      when String
        !value.include?("\uFEFF") && value.match?(/\A#{WORD}\z/) && !value.match?(NUM) && !value.match?(/\A-?0[0-9]/) &&
          !%w[true false null].include?(value) ? value : JSON.generate(value)
      else
        JSON.generate(value)
      end
    end

    SPACED_EQUALS_HINT = "remove the spaces around `=` or use `: `"
    LIST_COLON_HINT = 'use `{a: 1}` for a map or quote `"a: 1"`'
    MAP_COLON_HINT = "use `a: 1` or `a=1`"
    MAP_VALUE_SPACE_HINT = "quote values containing spaces or use comma-space between map entries"
    MAP_VALUE_COLON_HINT = "quote values containing colon-space or use comma-space between map entries"
    MISSING_COMMA_SPACE_HINT = "use `, ` between entries."
    MISSING_MAP_KEY_HINT = "expected a map key before the separator"
    MISSING_MAP_VALUE_HINT = "expected a value after the map key"
    EMPTY_ENTRY_HINT = "expected an entry before the comma"
    TRAILING_COMMA_HINT = "remove the trailing comma or add an entry after it"

    Token = Struct.new(:start, :end, :text)
    Part = Struct.new(:token, :child)

    def initialize(text, line)
      @text = text
      @line = line
      @offset = 0
    end

    def parse
      open = advance
      invalid(nil, open.start) unless ["[", "{"].include?(open.text)
      result = container(open)
      invalid unless @offset == @text.length
      result
    rescue JSON::ParserError
      invalid
    end

    private

    def invalid(hint = nil, offset = @offset)
      raise Error, "line #{@line}: invalid bracketed Tacit at offset #{offset} of the bracketed value#{": #{hint}" if hint}"
    end

    def advance
      match = TOKEN.match(@text, @offset)
      unless match
        char = @text[@offset]
        hint = "quote words containing Unicode whitespace" if char && char.ord > 127 && GeneratedSyntax::WHITE_SPACE.match?(char)
        invalid(hint)
      end
      token = Token.new(@offset, match.end(0), match[0])
      @offset = token.end
      token
    end

    def container(open)
      list = open.text == "["
      closing = list ? "]" : "}"
      parts = []
      comma = false
      loop do
        token = advance
        break if token.text == closing
        invalid(nil, token.start) if ["]", "}"].include?(token.text)
        if ["[", "{"].include?(token.text)
          parts << Part.new(token, container(token))
        else
          parts << Part.new(token)
          comma ||= token.text == "," && @text[token.end] == " "
        end
      end
      end_offset = @offset - 1
      index = 0
      peek = -> { parts[index]&.token&.text }
      space = lambda do
        next false unless peek.call&.start_with?(" ")
        index += 1
        true
      end
      error = ->(hint = nil, token = parts[index]&.token) { invalid(hint, token&.start || end_offset) }
      word = lambda do
        part = parts[index]
        error.call if !part || part.child || [",", ":", "="].include?(part.token.text) || part.token.text.start_with?(" ")
        index += 1
        part.token
      end
      entry = lambda do
        if (child = parts[index]&.child)
          index += 1
          next child
        end
        error.call(list ? LIST_COLON_HINT : MAP_COLON_HINT) if peek.call == ":"
        first = word.call
        next first if !comma || first.text.start_with?('"')
        ending = first.end
        while index < parts.length && peek.call != ","
          if peek.call == ":"
            error.call(list ? LIST_COLON_HINT : MAP_VALUE_COLON_HINT)
          end
          error.call(list ? nil : MISSING_COMMA_SPACE_HINT) if peek.call == "="
          error.call if parts[index].child || peek.call.start_with?('"')
          ending = word.call.end unless space.call
        end
        Token.new(first.start, ending, @text[first.start...ending])
      end
      result = list ? [] : {}
      explicit_map = nil
      space.call
      while index < parts.length
        error.call(EMPTY_ENTRY_HINT) if peek.call == ","
        if list
          result << entry.call
          error.call(LIST_COLON_HINT) if peek.call == ":"
        else
          error.call(MISSING_MAP_KEY_HINT) if ["=", ":"].include?(peek.call)
          name = word.call
          key = name.text.start_with?('"') ? JSON.parse(name.text) : name.text
          error.call(nil, name) if result.key?(key)
          before = space.call
          explicit = ["=", ":"].include?(peek.call)
          unless explicit_map.nil? || explicit_map == explicit
            error.call(explicit_map ? MAP_VALUE_SPACE_HINT : nil, name)
          end
          explicit_map = explicit
          case peek.call
          when "="
            index += 1
            error.call(SPACED_EQUALS_HINT) if before || space.call
          when ":"
            index += 1
            error.call(index == parts.length ? MISSING_MAP_VALUE_HINT : MAP_COLON_HINT) unless space.call
          else
            error.call(MAP_COLON_HINT, name) unless before
          end
          error.call(MISSING_MAP_VALUE_HINT) if index == parts.length || peek.call == ","
          result[key] = entry.call
        end
        last = parts[index - 1]&.token&.text
        gap = space.call
        break if index == parts.length
        error.call(TRAILING_COMMA_HINT) if peek.call == "," && index + 1 == parts.length
        if comma
          error.call(list ? nil : MISSING_COMMA_SPACE_HINT) unless peek.call == ","
          index += 1
          error.call unless space.call
          error.call(TRAILING_COMMA_HINT) if index == parts.length
        elsif !gap
          missing_comma_space = !list && [":", "="].include?(peek.call) && last &&
                                !last.start_with?('"') && last.include?(",")
          error.call(missing_comma_space ? MISSING_COMMA_SPACE_HINT : nil)
        end
      end
      result
    end
  end
end
