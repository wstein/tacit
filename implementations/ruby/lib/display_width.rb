# frozen_string_literal: true

require_relative "generated_width"

module Tacit
  module DisplayWidth
    def self.measure(text)
      total = 0
      last = 0
      base = nil
      join_next = false
      regional = false
      keycap_state = 0
      previous = -1

      text.each_codepoint do |point|
        indicator = point.between?(0x1f1e6, 0x1f1ff)
        keycap = point == 0x20e3 && keycap_state.positive?
        keycap_base = point == 0x23 || point == 0x2a || point.between?(0x30, 0x39)

        if point == 0xfe0e || point == 0xfe0f || keycap
          if last.positive? && (point != 0xfe0f || contains?(GeneratedWidth::EMOJI_CHARACTER, previous))
            adjusted = point == 0xfe0e ? 1 : 2
            total += adjusted - last
            last = adjusted
          end
        elsif !contains?(GeneratedWidth::ZERO, point) &&
            !(contains?(GeneratedWidth::MODIFIER, point) && contains?(GeneratedWidth::MODIFIER_BASE, previous))
          last = if (join_next && contains?(GeneratedWidth::PICTOGRAPHIC, point)) || (regional && indicator)
            0
          elsif contains?(GeneratedWidth::SPACING, point)
            1
          elsif indicator || contains?(GeneratedWidth::EMOJI, point) || contains?(GeneratedWidth::WIDE, point)
            2
          else
            1
          end
          total += last
          base = point
        end

        previous = point
        join_next = point == 0x200d && !base.nil?
        regional = indicator && !regional
        keycap_state = if keycap_base
          1
        elsif point == 0xfe0f && keycap_state == 1
          2
        else
          0
        end
      end
      total
    end

    def self.contains?(ranges, point)
      ranges.bsearch { |range| range.end >= point }&.cover?(point)
    end
    private_class_method :contains?
  end
end
