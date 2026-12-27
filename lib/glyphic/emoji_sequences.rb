# frozen_string_literal: true

module Glyphic
  # Finds the glyphs of emoji that consist of several characters, such as flags, families, and skin tones.
  class EmojiSequences
    # A joined emoji takes the place of its characters as one character in a plane that Unicode does not use.
    FIRST = 0x50000
    JOINER, VARIATION, FEMALE, MALE, RIGHT = 0x200D, 0xFE0F, 0x2640, 0x2642, 0x27A1
    SKIN_TONES = (0x1F3FB..0x1F3FF)
    LIGATURES, EXTENSION = 4, 7
    private_constant :JOINER, :VARIATION, :FEMALE, :MALE, :RIGHT, :SKIN_TONES, :LIGATURES, :EXTENSION

    # Returns the number of a glyph that #join put into a text.
    def self.glyph(codepoint) = (codepoint - FIRST if codepoint&.between?(FIRST, FIRST + 0xFFFF))

    def initialize(reader, cmap)
      @reader = reader
      @cmap = cmap
      @ligatures = reader.tables.key?("GSUB") ? read_ligatures(reader.tables["GSUB"]) : {}
      @names = reader.tables.key?("post") ? read_names(reader.tables["post"]) : {}
    end

    def join(text)
      text.gsub(/\X/) do |cluster|
        next cluster if cluster.length == 1

        joined = character(cluster.codepoints)
        next joined if joined

        # A font without the whole group can have its members.
        cluster.split([JOINER].pack("U")).map { |part| character(part.codepoints) || part }.join
      end
    end

    private

    def character(codepoints)
      codepoints -= [VARIATION]
      return if codepoints.length < 2

      glyph = @ligatures[codepoints.map { |codepoint| @cmap[codepoint] }] || named(codepoints)
      [FIRST + glyph].pack("U") if glyph
    end

    # The font of macOS names its glyphs after their characters, then the skin tones from 0 to 5, then W or M, and then the
    # direction.
    def named(codepoints)
      tones, rest = (codepoints - [JOINER]).partition { |codepoint| SKIN_TONES.cover?(codepoint) }
      direction = ".u27A1" if rest.length > 1 && rest.last == RIGHT
      rest = rest[0...-1] if direction
      gender = { FEMALE => ".W", MALE => ".M" }[rest.last] if rest.length > 1
      rest = rest[0...-1] if gender
      name = rest.map { |codepoint| format("u%04X", codepoint) }.join("_")
      tone = tones.empty? ? ["", ".0"] : [".#{tones.map { |codepoint| codepoint - SKIN_TONES.first + 1 }.join}"]
      tone.filter_map { |suffix| @names["#{name}#{suffix}#{gender}#{direction}"] }.first
    end

    def read_names(data)
      return {} unless @reader.u32(data, 0) == 0x20000

      numbers = @reader.slice(data, 34, @reader.u16(data, 32) * 2).unpack("n*")
      position = 34 + numbers.length * 2
      names = Array.new([numbers.max.to_i - 257, 0].max) do
        length = @reader.slice(data, position, 1).ord
        position += 1 + length
        @reader.slice(data, position - length, length)
      end
      # The first 258 names belong to letters and signs.
      numbers.each_with_index.filter_map { |number, glyph| [names[number - 258], glyph] if number > 257 }.to_h
    end

    # Maps the glyphs of each sequence to the glyph that replaces them.
    def read_ligatures(data)
      list = @reader.u16(data, 8)
      offsets(data, list).flat_map { |lookup| offsets(data, list + lookup + 4).map { |table| [@reader.u16(data, list + lookup), list + lookup + table] } }.each_with_object({}) do |(type, table), ligatures|
        type, table = @reader.u16(data, table + 2), table + @reader.u32(data, table + 4) if type == EXTENSION
        next unless type == LIGATURES

        firsts = covered(data, table + @reader.u16(data, table + 2))
        offsets(data, table + 4).zip(firsts) do |set, first|
          offsets(data, table + set).each do |ligature|
            glyph, length = @reader.slice(data, table + set + ligature, 4).unpack("n2")
            ligatures[[first, *@reader.slice(data, table + set + ligature + 4, (length - 1) * 2).unpack("n*")]] ||= glyph
          end
        end
      end
    end

    def covered(data, offset)
      return offsets(data, offset + 2) if @reader.u16(data, offset) == 1

      Array.new(@reader.u16(data, offset + 2)) { |index| @reader.slice(data, offset + 4 + index * 6, 4).unpack("n2") }.flat_map { |first, last| (first..last).to_a }
    end

    # Reads an array that follows its length.
    def offsets(data, position) = @reader.slice(data, position + 2, @reader.u16(data, position) * 2).unpack("n*")
  end
  private_constant :EmojiSequences
end
