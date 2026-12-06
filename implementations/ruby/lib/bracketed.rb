# frozen_string_literal: true

module Tacit
  class Bracketed
    RESERVED = [GeneratedSyntax::WHITE_SPACE, GeneratedSyntax::BRACKET_RESERVED, GeneratedSyntax::CONTROLS]
      .map { |pattern| pattern.source[1...-1] }.join
    DELIMITERS = { "[" => "]", "{" => "}", "(" => ")" }.freeze
    WORD = /[^#{RESERVED}"]+/u
    QUOTED = %r{"(?:[^"\\\x00-\x1f\x7f]|\\(?:["\\/bfnrt]|u[0-9A-Fa-f]{4}))*"}
    TOKEN = /\G(?: +|#{QUOTED}|(#{GeneratedSyntax::BRACKET_DELIMITERS}|#{GeneratedSyntax::CONDITIONAL_SEPARATORS}(?= |[\]})]|\z))|(?:#{WORD}|#{GeneratedSyntax::CONDITIONAL_SEPARATORS}(?! |[\]})]|\z))+)/

    # Find the end of one bracketed token without interpreting its contents.
    def self.boundary(text, start = 0)
      return unless DELIMITERS.keys.include?(text[start])
      delimiters = []
      cursor = start
      while (match = /#{JSON_STRING_TOKEN}|["\[\]{}()\r]/.match(text, cursor))
        cursor = match.end(0)
        case match[0]
        when "[" then delimiters << "]"
        when "{" then delimiters << "}"
        when "(" then delimiters << ")"
        when "]", "}", ")"
          return unless delimiters.pop == match[0]
          return cursor if delimiters.empty?
        when '"', "\r" then return
        end
      end
      nil
    end

    def self.dump(value, comma_lists = false)
      case value
      when Array
        "[" + value.map { |item| dump(item, comma_lists) }.join(comma_lists ? ", " : " ") + "]"
      when Hash
        entries = value.map do |key, child|
          name = !key.start_with?("#") && !key.include?("\uFEFF") && key.match?(/\A#{WORD}\z/) ? key : quote(key)
          name + ": " + dump(child, comma_lists)
        end
        "{" + entries.join(", ") + "}"
      when String
        !value.start_with?("#") && !value.include?("\uFEFF") && value.match?(/\A#{WORD}\z/) && !value.match?(NUM) && !value.match?(/\A-?0[0-9]/) &&
          !%w[true false null].include?(value) ? value : quote(value)
      else
        JSON.generate(value)
      end
    end

    def self.quote(value)
      JSON.generate(value).gsub("\u007f", '\u007f')
    end
    private_class_method :quote

    SPACED_EQUALS_HINT = "remove the spaces around `=` or use `: `"
    LIST_COLON_HINT = 'use `{a: 1}` for a map or quote `"a: 1"`'
    MAP_COLON_HINT = "use `{a: 1}` or `(a=1)`"
    ARGUMENT_COLON_HINT = "use `key=value` for named arguments"
    MAP_VALUE_SPACE_HINT = "quote values containing spaces or use comma-space between map entries"
    MAP_VALUE_COLON_HINT = "quote values containing colon-space or use comma-space between map entries"
    MISSING_COMMA_SPACE_HINT = "use `, ` between entries."
    MISSING_MAP_KEY_HINT = "expected a map key before the separator"
    MISSING_MAP_VALUE_HINT = "expected a value after the map key"
    EMPTY_ENTRY_HINT = "expected an entry before the comma"
    TRAILING_COMMA_HINT = "remove the trailing comma or add an entry after it"

    Arguments = Struct.new(:entries)
    Token = Struct.new(:start, :end, :text, :punctuation)
    Part = Struct.new(:token, :child)

    def initialize(text, line, source = text)
      @source = source
      @text = text
      @line = line
      @offset = 0
    end

    def parse
      open = advance
      invalid(nil, open.start) unless DELIMITERS.keys.include?(open.text)
      result = container(open)
      invalid unless @offset == @text.length
      result
    rescue UnpairedSurrogateError => error
      invalid(error.message)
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
      token = Token.new(@offset, match.end(0), match[0], match[1])
      @offset = token.end
      token
    end

    def container(open)
      list = open.text == "["
      arguments = open.text == "("
      closing = DELIMITERS.fetch(open.text)
      parts = []
      comma = false
      loop do
        token = advance
        break if token.text == closing
        invalid(nil, token.start) if DELIMITERS.values.include?(token.text)
        if DELIMITERS.keys.include?(token.text)
          parts << Part.new(token, container(token))
        else
          parts << Part.new(token)
          comma ||= token.punctuation == "," && @text[token.end] == " "
        end
      end
      end_offset = @offset - 1
      index = 0
      peek = -> { parts[index]&.token&.text }
      punctuation = -> { parts[index]&.token&.punctuation }
      space = lambda do
        next false unless peek.call&.start_with?(" ")
        index += 1
        true
      end
      error = ->(hint = nil, token = parts[index]&.token) { invalid(hint, token&.start || end_offset) }
      pair_hint = lambda do |key, separator, map|
        start = separator.end
        padding = parts.find { |part| part.token.start == separator.end && part.token.text.start_with?(" ") }
        boundary = parts.find do |part|
          token = part.token
          token.start >= (padding&.token&.end || start) && (comma ? token.punctuation == "," : token.text.start_with?(" ") && token.end > start)
        end
        raw = @source[start...(boundary&.token&.start || end_offset)].sub(/\A +/, "")
        value = raw.empty? || raw.include?("\n") || raw.length > 20 ? "…" : raw
        map ? "use `{#{key}: #{value}}` or `(#{key}=#{value})`" : "use `#{key}=#{value}`"
      end
      word = lambda do
        part = parts[index]
        error.call if !part || part.child || part.token.punctuation || part.token.text.start_with?(" ")
        index += 1
        part.token
      end
      entry = lambda do
        if (child = parts[index]&.child)
          index += 1
          next child
        end
        error.call(list ? LIST_COLON_HINT : arguments ? ARGUMENT_COLON_HINT : MAP_COLON_HINT) if punctuation.call == ":"
        first = word.call
        next first if !comma || first.text.start_with?('"')
        ending = first.end
        while index < parts.length && punctuation.call != ","
          if punctuation.call == ":"
            error.call(list ? LIST_COLON_HINT : arguments ? ARGUMENT_COLON_HINT : MAP_VALUE_COLON_HINT)
          end
          error.call(list || arguments ? nil : MISSING_COMMA_SPACE_HINT) if punctuation.call == "="
          error.call if parts[index].child || peek.call.start_with?('"')
          ending = word.call.end unless space.call
        end
        Token.new(first.start, ending, @text[first.start...ending])
      end
      result = list || arguments ? [] : {}
      named = false
      space.call
      while index < parts.length
        error.call(EMPTY_ENTRY_HINT) if punctuation.call == ","
        if list
          result << entry.call
          error.call(LIST_COLON_HINT) if punctuation.call == ":"
        elsif arguments
          part = parts[index]
          next_index = index + (parts[index + 1]&.token&.text&.start_with?(" ") ? 2 : 1)
          separator = parts[next_index]&.token&.punctuation
          error.call(pair_hint.call(part.token.text, parts[next_index].token, false)) if separator == ":" && !part.child && !part.token.punctuation
          if !part.child && separator == "="
            error.call("expected an argument key before the separator") if part.token.punctuation == "="
            previous = index
            index = next_index + 1
            error.call(SPACED_EQUALS_HINT) if next_index != previous + 1 || space.call
            name = part.token.text
            key = name.start_with?('"') ? Tacit.parse_json_string(name) : name
            result << [key, entry.call]
            named = true
          else
            error.call("positional argument after a named argument") if named
            result << [nil, entry.call]
            error.call(ARGUMENT_COLON_HINT) if punctuation.call == ":"
          end
        else
          error.call(MISSING_MAP_KEY_HINT) if ["=", ":"].include?(punctuation.call)
          name = word.call
          key = name.text.start_with?('"') ? Tacit.parse_json_string(name.text) : name.text
          error.call(nil, name) if result.key?(key)
          space.call
          unless punctuation.call == ":"
            error.call(pair_hint.call(name.text, parts[index].token, true), name) if punctuation.call == "="
            error.call(peek.call == ":" || result.empty? ? MAP_COLON_HINT : MAP_VALUE_SPACE_HINT, name)
          end
          index += 1
          separated = space.call
          error.call(MISSING_MAP_VALUE_HINT) if index == parts.length || punctuation.call == ","
          error.call(pair_hint.call(name.text, parts[index - 1].token, true), name) unless separated
          result[key] = entry.call
        end
        last = parts[index - 1]&.token&.text
        gap = space.call
        break if index == parts.length
        error.call(TRAILING_COMMA_HINT) if punctuation.call == "," && index + 1 == parts.length
        if comma
          error.call(list ? nil : MISSING_COMMA_SPACE_HINT) unless punctuation.call == ","
          index += 1
          error.call unless space.call
          error.call(TRAILING_COMMA_HINT) if index == parts.length
        elsif !gap
          missing_comma_space = !list && [":", "="].include?(punctuation.call) && last &&
                                !last.start_with?('"') && last.include?(",")
          error.call(missing_comma_space ? MISSING_COMMA_SPACE_HINT : nil)
        end
      end
      arguments ? Arguments.new(result) : result
    end
  end
end
