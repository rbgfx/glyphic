# frozen_string_literal: true

module Glyphic
  # Reads the glyphs that emoji fonts store as PNG images: in the "sbix" table of Apple, or in the "CBDT" table of Google.
  class ColorGlyphs
    Placed = Struct.new(:image, :left, :top)
    # The bytes of the small and the big glyph metrics.
    SMALL, BIG = 5, 8
    private_constant :Placed, :SMALL, :BIG

    # Returns nil for a font without such images.
    def self.of(reader, size, glyph_count)
      new(reader, size, glyph_count) if reader.tables.key?("sbix") || (reader.tables.key?("CBLC") && reader.tables.key?("CBDT"))
    end

    def initialize(reader, size, glyph_count)
      @reader = reader
      @glyph_count = glyph_count
      @apple = reader.tables["sbix"]
      @index = reader.tables["CBLC"]
      strikes = @apple ? apple_strikes : google_strikes
      raise UnsupportedError, "the font has no color images" if strikes.empty?

      # Shrinking the next larger images looks better than enlarging smaller ones.
      @pixels, @strike = strikes.select { |pixels, _| pixels >= size }.min_by(&:first) || strikes.max_by(&:first)
      @scale = size.fdiv(@pixels)
    end

    # Returns an image in the size of the font, and its position from the origin of the glyph, or nil.
    def find(glyph)
      png, left, top, mirrored = @apple ? apple(glyph) : google(glyph)
      return unless png

      image = shrink(Tessel::PNG.decode(png))
      Placed.new(mirrored ? mirror(image) : image, (left * @scale).round, (top * @scale).round)
    rescue Tessel::DecodeError, Tessel::UnsupportedError, Tessel::LimitError => error
      raise UnsupportedError, "invalid image in the font: #{error.message}"
    end

    private

    def apple_strikes
      count = @reader.u32(@apple, 4)
      @reader.slice(@apple, 8, count * 4).unpack("N*").map { |offset| [@reader.u16(@apple, offset), offset] }.reject { |pixels, _| pixels.zero? }
    end

    # Some glyphs are copies or mirror images of others.
    def apple(glyph, copied: false)
      return if glyph >= @glyph_count

      first, last = @reader.slice(@apple, @strike + 4 + glyph * 4, 8).unpack("N2")
      return if last - first <= 8

      left, bottom, type = @reader.slice(@apple, @strike + first, 8).unpack("s>2a4")
      data = @reader.slice(@apple, @strike + first + 8, last - first - 8)
      if %w[dupe flip].include?(type)
        original = apple(@reader.u16(data, 0), copied: true) unless copied
        return original && [*original, type == "flip"]
      end
      return unless type == "png "

      # The font of macOS stores no position, and macOS draws it an eighth of its size below the baseline.
      bottom = -@pixels / 8.0 if left.zero? && bottom.zero?
      [data, left, bottom + @reader.u32(data, 20)]
    end

    def google_strikes
      Array.new(@reader.u32(@index, 4)) { |number| [@reader.slice(@index, 8 + number * 48, 48).getbyte(45), 8 + number * 48] }.reject { |pixels, _| pixels.zero? }
    end

    def google(glyph)
      tables, _, count = @reader.slice(@index, @strike, 12).unpack("N3")
      first, offset = Array.new(count) { |number| @reader.slice(@index, tables + number * 8, 8).unpack("n2N") }.find { |low, high, _| glyph.between?(low, high) }&.values_at(0, 2)
      return unless offset

      table = tables + offset
      format, image_format, base = @reader.slice(@index, table, 8).unpack("n2N")
      start, metrics = locate(format, table + 8, glyph, glyph - first)
      return unless start

      data = @reader.tables["CBDT"]
      metrics_size = { 17 => SMALL, 18 => BIG, 19 => 0 }[image_format]
      return unless metrics_size

      metrics = @reader.slice(data, base + start, metrics_size) unless metrics_size.zero?
      return unless metrics

      length = @reader.u32(data, base + start + metrics_size)
      left, top = metrics.unpack("x2c2")
      [@reader.slice(data, base + start + metrics_size + 4, length), left, top]
    end

    # Returns the position of the data of a glyph, and the metrics that all glyphs of the table share.
    def locate(format, position, glyph, number)
      case format
      when 1, 3
        size, type = format == 1 ? [4, "N2"] : [2, "n2"]
        start, stop = @reader.slice(@index, position + number * size, size * 2).unpack(type)
        [start] if stop > start
      when 2
        [@reader.u32(@index, position) * number, @reader.slice(@index, position + 4, BIG)]
      when 4
        pairs = @reader.slice(@index, position + 4, @reader.u32(@index, position) * 4).unpack("n*").each_slice(2)
        start = pairs.find { |candidate, _| candidate == glyph }&.last
        [start] if start
      when 5
        numbers = @reader.slice(@index, position + 4 + BIG + 4, @reader.u32(@index, position + 4 + BIG) * 2).unpack("n*")
        place = numbers.index(glyph)
        [@reader.u32(@index, position) * place, @reader.slice(@index, position + 4, BIG)] if place
      end
    end

    def mirror(image)
      rows = image.bytes.unpack("L*").each_slice(image.width).flat_map(&:reverse)
      Tessel::Image.from_rgba(image.width, image.height, rows.pack("L*"))
    end

    # Averages all pixels that fall into a new one. Transparent pixels must not add their color.
    def shrink(image)
      width, height = [image.width, image.height].map { |length| [(length * @scale).round, 1].max }
      return image if width == image.width && height == image.height

      channels = image.bytes.unpack("C*").each_slice(4).map { |red, green, blue, alpha| [red * alpha, green * alpha, blue * alpha, alpha] }.transpose
      channels = channels.map { |values| average(average(values.each_slice(image.width).to_a, height).transpose, width).transpose.flatten(1) }
      bytes = channels.transpose.flat_map do |red, green, blue, alpha|
        alpha.zero? ? [0, 0, 0, 0] : [(red / alpha).round, (green / alpha).round, (blue / alpha).round, alpha.round]
      end
      Tessel::Image.from_rgba(width, height, bytes.pack("C*"))
    end

    # Returns `count` rows that evenly cover the given ones.
    def average(rows, count)
      step = rows.length.fdiv(count)
      Array.new(count) do |index|
        from, to = index * step, [(index + 1) * step, rows.length].min
        covered = (from.floor...to.ceil).map { |row| [rows[row], ([row + 1, to].min - [row, from].max) / step] }
        covered.map { |row, share| row.map { |value| value * share } }.transpose.map(&:sum)
      end
    end
  end
  private_constant :ColorGlyphs
end
