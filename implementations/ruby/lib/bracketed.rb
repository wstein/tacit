# frozen_string_literal: true

module Tacit
  class Bracketed
    WORD = /[^[:space:]"\[\]{},:=\x00-\x1f\x7f]+/
    TOKEN = /\G(?: +|#{JSON_STRING_TOKEN}|[\[\]{}=]|#{WORD})/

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

    def initialize(text, line, exact_numbers: false)
      @text = text
      @line = line
      @offset = 0
      @exact_numbers = exact_numbers
    end

    def parse
      advance
      result = value
      invalid if @token
      result
    rescue JSON::ParserError
      invalid
    end

    private

    def invalid(hint = nil)
      raise Error, "line #{@line}: invalid bracketed Tacit at offset #{@offset}#{": #{hint}" if hint}"
    end

    def advance
      match = TOKEN.match(@text, @offset)
      if !match && @offset < @text.length
        case @text[@offset]
        when "," then invalid("separate entries with spaces")
        when ":" then invalid("separate map keys and values with = or a space. Quote keys and values containing a colon")
        else invalid
        end
      end
      @token = match&.[](0)
      @offset = match.end(0) if match
    end

    def space
      return false unless @token&.start_with?(" ")
      advance
      true
    end

    def word
      token = @token
      invalid unless token && (token.start_with?('"') || token.match?(/\A#{WORD}\z/))
      advance
      token
    end

    def value
      case @token
      when "[" then list
      when "{" then map
      else
        token = word
        return JsonNumber.from_token(token) if @exact_numbers && token.match?(NUM)

        token.start_with?('"') || token.match?(NUM) || %w[true false null].include?(token) ? JSON.parse(token) : token
      end
    end

    def list
      advance
      space
      items = []
      until @token == "]"
        items << value
        invalid unless space || @token == "]"
      end
      advance
      items
    end

    def map
      advance
      space
      entries = {}
      style = nil
      until @token == "}"
        token = word
        key = token.start_with?('"') ? JSON.parse(token) : token
        separator = @token == "=" ? :equals : :space
        invalid if (style && style != separator) || entries.key?(key)
        style = separator
        if separator == :equals
          advance
        else
          invalid unless space
        end
        entries[key] = value
        invalid unless space || @token == "}"
      end
      advance
      entries
    end
  end
end
