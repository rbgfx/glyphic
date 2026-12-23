# frozen_string_literal: true

module Glyphic
  # Reads pair kerning from the "GPOS" table of an OpenType font.
  class GPOS
    PAIR_ADJUSTMENT = 2
    EXTENSION = 9
    X_ADVANCE = 4
    private_constant :PAIR_ADJUSTMENT, :EXTENSION, :X_ADVANCE

    # The arrays hold the size of one pair record and the position of the first glyph's advance in it.
    GlyphPairs = Struct.new(:offset, :coverage, :record_size, :advance, :pair_sets)
    ClassPairs = Struct.new(:offset, :coverage, :record_size, :advance, :first_classes, :second_classes, :second_count)
    private_constant :GlyphPairs, :ClassPairs

    def initialize(reader)
      @reader = reader
      @data = reader.tables.fetch("GPOS")
      lookup_list = u16(8)
      @lookups = kerning_lookups.map { |index| pair_subtables(lookup_list + u16(lookup_list + 2 + index * 2)) }.reject(&:empty?)
    end

    def empty? = @lookups.empty?

    # A font can repeat the pairs of one script in the lookup of another, so only the first match counts.
    def [](pair)
      left, right = pair
      return unless left && right

      @lookups.each do |subtables|
        value = lookup(subtables, left, right)
        return value if value&.nonzero?
      end
      nil
    rescue UnsupportedError
      nil
    end

    private

    def lookup(subtables, left, right)
      subtables.each do |subtable|
        next unless (position = subtable.coverage[left])

        value = subtable.is_a?(GlyphPairs) ? glyph_pair(subtable, position, right) : class_pair(subtable, left, right)
        return value if value
      end
      nil
    end

    def glyph_pair(subtable, position, right)
      pairs = subtable.pair_sets[position] ||= begin
        offset = subtable.offset + u16(subtable.offset + 10 + position * 2)
        Array.new(u16(offset)) do |index|
          record = offset + 2 + index * subtable.record_size
          [u16(record), @reader.i16(@data, record + 2 + subtable.advance)]
        end.to_h
      end
      pairs[right]
    end

    def class_pair(subtable, left, right)
      second_class = subtable.second_classes.fetch(right, 0)
      return unless second_class < subtable.second_count

      index = subtable.first_classes.fetch(left, 0) * subtable.second_count + second_class
      @reader.i16(@data, subtable.offset + 16 + index * subtable.record_size + subtable.advance)
    end

    def kerning_lookups
      list = u16(6)
      Array.new(u16(list)) { |index| @reader.slice(@data, list + 2 + index * 6, 6).unpack("a4n") }
        .filter_map { |tag, offset| u16s(list + offset + 2) if tag == "kern" }.flatten.uniq.sort
    end

    def pair_subtables(lookup)
      u16s(lookup + 4).filter_map do |offset|
        type = u16(lookup)
        subtable = lookup + offset
        if type == EXTENSION
          type = u16(subtable + 2)
          subtable += @reader.u32(@data, subtable + 4)
        end
        pair_subtable(subtable) if type == PAIR_ADJUSTMENT
      end
    end

    def pair_subtable(offset)
      format, coverage, first_format, second_format = @reader.slice(@data, offset, 8).unpack("n4")
      return unless first_format.anybits?(X_ADVANCE)

      coverage = coverage(offset + coverage)
      advance = value_size(first_format & (X_ADVANCE - 1))
      values_size = value_size(first_format) + value_size(second_format)
      case format
      when 1 then GlyphPairs.new(offset, coverage, values_size + 2, advance, {})
      when 2
        first_classes, second_classes, _, second_count = @reader.slice(@data, offset + 8, 8).unpack("n4")
        ClassPairs.new(offset, coverage, values_size, advance, classes(offset + first_classes), classes(offset + second_classes), second_count)
      end
    end

    def value_size(format) = format.digits(2).sum * 2

    # Maps each covered glyph to its position.
    def coverage(offset)
      return u16s(offset + 2).each_with_index.to_h if u16(offset) == 1

      ranges(offset + 2) { |glyph, first, position| position + glyph - first }
    end

    # Maps each glyph to its class. Glyphs that are not listed have class 0.
    def classes(offset)
      return u16s(offset + 4).each_with_index.to_h { |value, index| [u16(offset + 2) + index, value] } if u16(offset) == 1

      ranges(offset + 2) { |_, _, value| value }
    end

    def ranges(offset)
      result = {}
      next_glyph = 0
      Array.new(u16(offset)) { |index| @reader.slice(@data, offset + 2 + index * 6, 6).unpack("n3") }.each do |first, last, value|
        ([first, next_glyph].max..last).each { |glyph| result[glyph] = yield(glyph, first, value) }
        next_glyph = [next_glyph, last + 1].max
      end
      result
    end

    def u16(offset) = @reader.u16(@data, offset)

    # Reads an array that follows its length.
    def u16s(offset) = @reader.slice(@data, offset + 2, u16(offset) * 2).unpack("n*")
  end
end
