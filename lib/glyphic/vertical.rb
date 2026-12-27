# frozen_string_literal: true

module Glyphic
  # Text in columns from top to bottom, which follow each other from right to left.
  module Vertical
    # Fonts draw commas, brackets, and the long vowel sign in another way there. Characters of their own have some of these shapes.
    FORMS = "、。，：；！？…「」『』（）｛｝〔〕［］【】《》〈〉—–".chars.zip("︑︒︐︓︔︕︖︙﹁﹂﹃﹄︵︶︷︸︹︺﹇﹈︻︼︽︾︿﹀︱︲".chars).to_h.freeze
    private_constant :FORMS

    # The text starts at the right edge `x` and at the top `y`. With `height`, columns break there.
    def draw_vertical(target, x, y, text, color: [255, 255, 255, 255], height: nil, align: :top, line_spacing: 1.0, **options)
      Renderer.draw_columns(self, target, x, y, text, color: color, height: height, align: align, line_spacing: line_spacing, **options)
    end

    def measure_vertical(text, height: nil, line_spacing: 1.0)
      columns, face = VerticalFace.columns(text, self, height)
      return [0, 0] if columns.empty?

      [(line_height * line_spacing * (columns.length - 1)).round + line_height, columns.map { |column| Layout.width(column, face) }.max.ceil]
    end

    def render_vertical(text, color: [255, 255, 255, 255], padding: 0, height: nil, line_spacing: 1.0, **options)
      width, length = measure_vertical(text, height: height, line_spacing: line_spacing)
      image = Tessel::Image.new(width + padding * 2, length + padding * 2)
      draw_vertical(image, width + padding, padding, text, color: color, height: height && length, line_spacing: line_spacing, **options)
    end

    # The shape of a character between other characters above and below it, or nil if the font has none.
    def vertical_glyph(character)
      form = FORMS[character]
      glyph(form) if form && glyph?(form)
    end
  end
  private_constant :Vertical

  # Measures characters from top to bottom, so that Layout can break columns like lines.
  class VerticalFace
    UPRIGHT = '\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}\p{Bopomofo}\u203B\u2460-\u24FF\u25A0-\u27BF\u3000-\u303F\u30FB\u30FC\u3200-\u33FF\uFE10-\uFE4F' \
              '\uFF01-\uFFE6\u{1F000}-\u{1FAFF}\u{50000}-\u{6FFFF}'
    STANDING = /[#{UPRIGHT}]/
    # These lie on their side if the font has no other shape for them.
    TURNING = /[「」『』（）｛｝〔〕［］【】《》〈〉ー〜～：；＝－｜]/
    # Short numbers and marks such as "!?" stand side by side in one place, unless they belong to a word.
    GROUP = /(?<![^\s#{UPRIGHT}])(?:\d{1,2}|[!?]{2})(?![^\s#{UPRIGHT}])/
    # Takes the place of a group in the text, in a plane that Unicode does not use.
    FIRST_GROUP = 0x60000
    Cell = Struct.new(:advance)
    private_constant :UPRIGHT, :STANDING, :TURNING, :GROUP, :FIRST_GROUP, :Cell

    # Returns the columns, and the face that knows how to read them.
    def self.columns(text, font, height)
      face = new(font)
      [Layout.paragraphs(face.group(text.to_s), face, width: height, wrap: :break_word).flatten, face]
    end

    attr_reader :size

    def initialize(font)
      @font = font
      @size = font.glyph?("\u3042") ? font.glyph("\u3042").advance : font.line_height
      @cell = Cell.new(@size)
      @groups = []
      @sideways = Hash.new { |known, character| known[character] = !character.match?(STANDING) || (character.match?(TURNING) && !font.vertical_glyph(character)) }
    end

    def group(text)
      return text unless text.encoding == Encoding::UTF_8

      text.gsub(GROUP) do |characters|
        @groups |= [characters]
        [FIRST_GROUP + @groups.index(characters)].pack("U")
      end
    end

    def glyph?(character) = @font.glyph?(character)
    def glyph(character) = @sideways[character] ? @font.glyph(character) : @cell
    def join_emoji(text) = @font.join_emoji(text)

    def kerning(left, right)
      @sideways[left] && @sideways[right] ? @font.kerning(left, right) : @font.letter_spacing
    end

    # Yields the parts of a column that lie on their side, and each other character, with the distance from its start.
    def each_part(column)
      top = 0
      previous = nil
      column.each_char.slice_when { |first, second| !(@sideways[first] && @sideways[second]) }.each do |characters|
        top += kerning(previous, characters[0]) if previous
        part = characters.join
        yield @groups[part.ord - FIRST_GROUP] || part, top, @sideways[characters[0]]
        top += Layout.width(part, self)
        previous = characters[-1]
      end
    end
  end
  private_constant :VerticalFace

  # Reads the glyphs for vertical text from the "GSUB" table of an OpenType font.
  module VerticalGlyphs
    SINGLE, EXTENSION = 1, 7
    private_constant :SINGLE, :EXTENSION

    module_function

    # Maps each glyph to the one that replaces it.
    def read(reader)
      data = reader.tables.fetch("GSUB")
      features, lookups = reader.slice(data, 6, 4).unpack("n2")
      tables = Array.new(reader.u16(data, features)) { |index| reader.slice(data, features + 2 + index * 6, 6).unpack("a4n") }
                    .filter_map { |tag, offset| features + offset + 2 if tag == "vert" }
      tables.flat_map { |table| reader.offsets(data, table) }.uniq.each_with_object({}) do |index, glyphs|
        lookup = lookups + reader.offsets(data, lookups)[index].to_i
        reader.offsets(data, lookup + 4).each do |offset|
          type, table = reader.u16(data, lookup), lookup + offset
          type, table = reader.u16(data, table + 2), table + reader.u32(data, table + 4) if type == EXTENSION
          next unless type == SINGLE

          format, coverage, delta = reader.slice(data, table, 6).unpack("n3")
          from = reader.coverage(data, table + coverage)
          to = format == 1 ? from.map { |glyph| (glyph + delta) & 0xFFFF } : reader.offsets(data, table + 4)
          glyphs.merge!(from.zip(to).to_h) { |_, first, _| first }
        end
      end
    end
  end
  private_constant :VerticalGlyphs
end
