# frozen_string_literal: true

module Tacit
  class Bracketed
    WORD = /[^[:space:]"\[\]{},:=\x00-\x1f\x7f]+/
    TOKEN = /\G(?:[ \t\r\n]+|#{JSON_STRING_TOKEN}|[\[\]{}=,:]|#{WORD})/
    WHITESPACE = /\A[ \t\r\n]+\z/

    def self.dump(value, separator = "equals")
      case value
      when Array
        "[" + value.map { |item| dump(item, separator) }.join(" ") + "]"
      when Hash
        glue = separator == "space" ? " " : "="
        entries = value.map do |key, child|
          name = key.match?(/\A#{WORD}\z/) ? key : JSON.generate(key)
          name + glue + dump(child, separator)
        end
        "{" + entries.join(" ") + "}"
      when String
        value.match?(/\A#{WORD}\z/) && !value.match?(NUM) && !value.match?(/\A-?0[0-9]/) &&
          !%w[true false null].include?(value) ? value : JSON.generate(value)
      else
        JSON.generate(value)
      end
    end

    def self.end_at(text, start = 0)
      return unless text[start] == "[" || text[start] == "{"

      parser = new(text, nil, exact_numbers: true, start: start)
      parser.parse(complete: false)
      parser.offset
    rescue Error
      nil
    end

    def self.complete?(text)
      finish = end_at(text)
      finish && text[finish..].match?(/\A[ \t\r\n]*\z/)
    end

    attr_reader :offset

    def initialize(text, line, exact_numbers: false, start: 0)
      @text = text
      @line = line
      @offset = @start = start
      @exact_numbers = exact_numbers
    end

    def parse(complete: true)
      advance
      invalid unless @token == "[" || @token == "{"
      result = value
      invalid if complete && !@text[@offset..].match?(/\A[ \t\r\n]*\z/)
      result
    rescue JSON::ParserError
      invalid
    end

    private

    def invalid(hint = nil)
      line = "line #{@line}: " if @line
      raise Error, "#{line}invalid bracketed Tacit at offset #{@offset - @start} of the bracketed value#{": #{hint}" if hint}"
    end

    def advance
      @token_start = @offset
      match = TOKEN.match(@text, @offset)
      invalid if !match && @offset < @text.length
      @token = match&.[](0)
      @offset = match.end(0) if match
    end

    def space
      return false unless @token&.match?(WHITESPACE)

      advance
      true
    end

    def separator(close)
      spaced = space
      if @token == ","
        advance
        space
        invalid("expected an entry after the comma") if @token == close
      elsif !spaced && @token != close
        reject_unexpected
      end
    end

    def reject_unexpected
      if @token == ":"
        @offset = @token_start
        invalid("Quote values containing a colon, such as URLs")
      end
      invalid("separate entries with a space or a comma")
    end

    def word
      token = @token
      reject_unexpected unless token && (token.start_with?('"') || token.match?(/\A#{WORD}\z/))
      advance
      token
    end

    def value(parent = false)
      if (@token == "[" || @token == "{") &&
         (json = Tacit.json_container_at(@text, @token_start, exact_numbers: @exact_numbers))
        result, @offset = json
        advance if parent
        return result
      end
      case @token
      when "[" then list(parent)
      when "{" then map(parent)
      else
        token = word
        return JsonNumber.from_token(token) if @exact_numbers && token.match?(NUM)

        token.start_with?('"') || token.match?(NUM) || %w[true false null].include?(token) ? JSON.parse(token) : token
      end
    end

    def list(parent)
      advance
      space
      items = []
      until @token == "]"
        items << value(true)
        separator("]")
      end
      advance if parent
      items
    end

    def map(parent)
      advance
      space
      entries = {}
      style = nil
      until @token == "}"
        token = word
        key = token.start_with?('"') ? JSON.parse(token) : token
        spaced = space
        explicit = @token == "=" || @token == ":"
        mode = explicit ? :explicit : :space
        if (style && style != mode) || entries.key?(key) || (!explicit && !spaced)
          invalid("use : or = between a key and its value, and quote keys containing a colon")
        end
        style = mode
        if explicit
          advance
          space
        end
        entries[key] = value(true)
        separator("}")
      end
      advance if parent
      entries
    end
  end
end
