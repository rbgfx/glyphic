# frozen_string_literal: true

module Glyphic
  # Reads numbers from the tables of a font file, and rejects positions behind their end.
  module Slices
    def slice(data, offset, length)
      part = data&.byteslice(offset, length) if offset >= 0 && length >= 0
      raise UnsupportedError, "invalid TrueType table data" unless part && part.bytesize == length

      part
    end

    def u16(data, offset) = slice(data, offset, 2).unpack1("n")
    def i16(data, offset) = slice(data, offset, 2).unpack1("s>")
    def u32(data, offset) = slice(data, offset, 4).unpack1("N")
  end
  private_constant :Slices

  # Reads the "cmap" table, which tells the glyph of each character.
  class CharacterMap
    include Slices

    def initialize(data, glyph_count)
      @data = data
      @glyph_count = glyph_count
    end

    # Maps codepoints to numbers of glyphs.
    def to_h
      data = @data
      records = u16(data, 2).times.map do |index|
        platform, encoding, offset = slice(data, 4 + index * 8, 8).unpack("n2N")
        [platform, encoding, offset]
      end
      selected = records.sort_by { |platform, encoding, _| platform == 3 && encoding == 10 ? 0 : platform == 3 && encoding == 1 ? 1 : platform.zero? ? 2 : 3 }.find { |_, _, offset| [4, 12].include?(u16(data, offset)) }
      return {} unless selected
      format = u16(data, selected[2])
      subtable = slice(data, selected[2], data.bytesize - selected[2])
      format == 12 ? segments12(subtable) : segments4(subtable)
    end

    private

    def segments12(data)
      result = {}
      next_code = 0
      u32(data, 12).times do |index|
        start_code, end_code, start_glyph = slice(data, 16 + index * 12, 12).unpack("N3")
        last = [end_code, 0x10ffff, start_code + @glyph_count - start_glyph - 1].min
        ([start_code, next_code].max..last).each { |code| result[code] = start_glyph + code - start_code }
        next_code = [next_code, last + 1].max
      end
      result
    end

    def segments4(data)
      segments = u16(data, 6) / 2
      end_codes = slice(data, 14, segments * 2).unpack("n*")
      start_offset = 16 + segments * 2
      start_codes = slice(data, start_offset, segments * 2).unpack("n*")
      delta_offset = start_offset + segments * 2
      deltas = slice(data, delta_offset, segments * 2).unpack("s>*")
      range_offset = delta_offset + segments * 2
      offsets = slice(data, range_offset, segments * 2).unpack("n*")
      result = {}
      end_codes.each_index do |segment|
        (start_codes[segment]..end_codes[segment]).each do |code|
          next if code == 0xffff
          glyph = if offsets[segment].zero?
            (code + deltas[segment]) & 0xffff
          else
            address = range_offset + segment * 2 + offsets[segment] + (code - start_codes[segment]) * 2
            value = u16(data, address)
            value.zero? ? 0 : (value + deltas[segment]) & 0xffff
          end
          result[code] = glyph if glyph.positive?
        end
      end
      result
    end
  end
  private_constant :CharacterMap
end
