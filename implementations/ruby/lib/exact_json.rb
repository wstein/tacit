# frozen_string_literal: true

require "strscan"

module Tacit
  class JsonNumber < Numeric
    attr_reader :source

    def initialize(source)
      raise ArgumentError, "invalid JSON number" unless NUM.match?(source)

      @source = source.dup.freeze
      freeze
    end

    def self.from_token(token)
      token == "-0" || token.match?(/[.eE]/) ? new(token) : Integer(token, 10)
    end

    def integral?
      mantissa, exponent = source.downcase.split("e", 2)
      fraction = mantissa.split(".", 2)[1] || ""
      digits = mantissa.delete("-.")
      return true unless digits.match?(/[1-9]/)

      trailing_zeros = digits[/0*\z/].length
      (exponent || "0").to_i >= fraction.length - trailing_zeros
    end

    def to_json(*) = source
  end

  # Preserve numeric tokens while leaving string unescaping to Ruby's JSON codec.
  class ExactJson
    NUMBER = /-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?/

    def initialize(source)
      @scanner = StringScanner.new(source)
    end

    def parse
      result = value(0)
      whitespace
      invalid unless @scanner.eos?
      result
    end

    private

    def invalid
      raise JSON::ParserError, "invalid JSON at byte #{@scanner.pos}"
    end

    def whitespace
      @scanner.skip(/[ \t\r\n]*/)
    end

    def consume(token)
      whitespace
      @scanner.scan(token)
    end

    def value(depth)
      invalid if depth > 100
      whitespace
      return JSON.parse(string) if @scanner.peek(1) == '"'
      return object(depth + 1) if @scanner.scan("{")
      return array(depth + 1) if @scanner.scan("[")
      return nil if @scanner.scan("null")
      return true if @scanner.scan("true")
      return false if @scanner.scan("false")

      token = @scanner.scan(NUMBER)
      invalid unless token
      JsonNumber.from_token(token)
    end

    def string
      whitespace
      @scanner.scan(JSON_STRING_TOKEN) || invalid
    end

    def object(depth)
      result = {}
      return result if consume("}")
      loop do
        key = JSON.parse(string)
        invalid if result.key?(key) || !consume(":")
        result[key] = value(depth)
        break unless consume(",")
      end
      invalid unless consume("}")
      result
    end

    def array(depth)
      result = []
      return result if consume("]")
      loop do
        result << value(depth)
        break unless consume(",")
      end
      invalid unless consume("]")
      result
    end
  end

  private_constant :ExactJson

  def self.parse_json(text)
    ExactJson.new(text).parse
  end
end
