# frozen_string_literal: true

require "tessel"
require "weakref"
require "zlib"

require_relative "glyphic/version"
require_relative "glyphic/cff"
require_relative "glyphic/character_map"
require_relative "glyphic/color_glyphs"
require_relative "glyphic/contours"
require_relative "glyphic/emoji_sequences"
require_relative "glyphic/gpos"
require_relative "glyphic/latin"
require_relative "glyphic/right_to_left"
require_relative "glyphic/system_fonts"
require_relative "glyphic/variations"
require_relative "glyphic/vertical"

module Glyphic
  class Error < StandardError
    # These errors are kinds of ArgumentError, and `rescue Error` catches them too.
    def self.===(error) = super || (equal?(Error) && UnsupportedError === error)
  end
  class UnsupportedError < ArgumentError; end

  # A coverage bitmap that is drawn but is not a glyph of a font.
  Mask = Struct.new(:width, :height, :alpha) do
    def bytes = alpha
  end
  private_constant :Mask

  # The coverage of each pixel, found the first time that a caller asks for it, because widths and outlines do not need it.
  class Pixels
    def initialize(&draw)
      @draw = draw
    end

    def to_str
      @bytes ||= @draw.call.freeze
      @draw = nil
      @bytes
    end

    def ==(other) = to_str == other.to_str
    alias eql? ==

    def hash = to_str.hash
  end
  private_constant :Pixels

  # `image` holds the colors of an emoji, and `alpha` its shape.
  Glyph = Struct.new(:advance, :bearing_x, :bearing_y, :width, :height, :alpha, :runs, :image, keyword_init: true) do
    def initialize(contours: nil, **attributes)
      super(**attributes)
      self.alpha = String(self[:alpha] || "").b.freeze unless self[:alpha].is_a?(Pixels)
      @outlines = {}
      @contours = contours
      freeze
    end

    remove_method :alpha
    def alpha = self[:alpha].to_str

    def bytes = alpha

    remove_method :runs
    # Finds the covered parts of each row the first time that a caller asks for them, because `draw` does not.
    def runs = self[:runs] || (@outlines[:runs] ||= build_runs)

    # Returns the closed outlines of the glyph as lists of points, in pixels to the right of its origin and below it.
    # Those of a glyph that has only pixels are rectangles.
    def contours
      raise UnsupportedError, "a color emoji is a picture without outlines" if image

      @outlines[:contours] ||= (@contours ? @contours.call : pixel_contours).freeze
    end

    # Returns the rows of the glyph after it grows by `radius` pixels on each side.
    def outline(radius)
      @outlines[radius] ||= build_outline(radius).freeze
    end

    private

    # Equal parts of neighboring rows become one rectangle.
    def pixel_contours
      runs.group_by { |first, last, _| [first, last] }.flat_map do |(first, last), parts|
        left, right = bearing_x + first, bearing_x + last + 1
        parts.map(&:last).slice_when { |row, following| following > row + 1 }.map do |rows|
          top, bottom = rows.first - bearing_y, rows.last + 1 - bearing_y
          [[left, top], [right, top], [right, bottom], [left, bottom]]
        end
      end
    end

    # Each pixel takes the highest coverage inside the circle around it.
    def build_outline(radius)
      blank = [0] * (width + radius * 2)
      margin = [0] * radius
      rows = Array.new(height) { |y| margin + alpha.byteslice(y * width, width).bytes + margin }
      spread = Hash.new do |cache, reach|
        side = [0] * reach
        cache[reach] = rows.map { |row| reach.zero? ? row : (side + row + side).each_cons(reach * 2 + 1).map(&:max) }
      end
      reaches = (-radius..radius).map { |offset| Integer.sqrt(radius * (radius + 1) - offset * offset) }
      Array.new(height + radius * 2) do |y|
        covering = reaches.each_with_index.filter_map do |reach, index|
          source = y - index
          spread[reach][source] if source.between?(0, height - 1)
        end
        (covering.empty? ? blank : covering.transpose.map(&:max)).pack("C*")
      end
    end

    def build_runs
      rows = []
      (0...height).each do |y|
        row = alpha.byteslice(y * width, width)
        stop = 0
        while (start = row.index(/[^\0]/n, stop))
          stop = row.index("\0", start) || width
          rows << [start, stop - 1, y]
        end
      end
      rows.freeze
    end
  end

  # Measuring, wrapping, and drawing all place characters with `kerning`, so the space is added there.
  module LetterSpacing
    def kerning(left, right)
      right.match?(/\A\p{M}/) ? super : super + @letter_spacing
    end
  end
  private_constant :LetterSpacing

  module Spaceable
    # Returns a copy of the font with extra space between characters. A negative number moves them closer.
    def with_letter_spacing(pixels)
      raise ArgumentError, "letter spacing must be a finite number of pixels" unless pixels.is_a?(Numeric) && pixels.real? && pixels.to_f.finite?

      font = dup.extend(LetterSpacing)
      font.instance_variable_set(:@letter_spacing, pixels)
      font
    end

    def letter_spacing = @letter_spacing || 0
  end
  private_constant :Spaceable

  class Font
    include Spaceable
    include Vertical

    attr_reader :line_height, :ascent, :descent

    def initialize(glyphs, line_height:, ascent:, descent: 0, fallback: nil, skipped_glyphs: 0)
      @glyphs = glyphs
      @line_height = line_height
      @ascent = ascent
      @descent = descent
      @fallback = fallback
      @skipped_glyphs = skipped_glyphs
    end

    attr_reader :skipped_glyphs

    # The default output would hold every glyph, or the whole font file.
    def inspect = "#<#{self.class} line_height=#{line_height}>"

    def glyph?(character)
      @glyphs.key?(character.to_s.codepoints.first)
    end

    def glyph(character)
      @glyphs[character.to_s.codepoints.first] || @fallback || @glyphs[63] || blank_glyph
    end

    def measure(text, width: nil, wrap: :word, line_spacing: 1.0, max_lines: nil, balance: false)
      Layout.size(text, self, width: width, wrap: wrap, line_spacing: line_spacing, max_lines: max_lines, balance: balance)
    end

    def text_width(text)
      measure(text)[0]
    end

    def kerning(_left, _right)
      0
    end

    # Replaces each emoji of several characters with one that stands for its glyph.
    def join_emoji(text) = text

    def draw(target, x, y, text, color: [255, 255, 255, 255], baseline: false, **options)
      Renderer.draw(self, target, x, y, text, color: color, baseline: baseline, **options)
    end

    def draw_text_box(target, x:, y:, width:, text:, color: [255, 255, 255, 255], align: :left, wrap: :word, line_spacing: 1.0, **options)
      Renderer.draw_box(self, target, x: x, y: y, width: width, text: text, color: color, align: align, wrap: wrap, line_spacing: line_spacing, **options)
    end

    def render(text, color: [255, 255, 255, 255], padding: 0, **options)
      Renderer.render(self, text, color: color, padding: padding, **options)
    end

    private

    def blank_glyph
      @blank_glyph ||= Glyph.new(advance: line_height / 2, bearing_x: 0, bearing_y: ascent, width: 0, height: 0, alpha: "".b)
    end
  end

  module BDF
    module_function

    def load(source)
      text = if source.respond_to?(:read)
        source.read
      elsif source.is_a?(String) && source.b.lstrip.start_with?("STARTFONT")
        source
      else
        File.binread(source)
      end
      lines = text.b.lines.map(&:strip)
      raise ArgumentError, "not a BDF font" unless lines.first&.start_with?("STARTFONT")

      ascent = lines.find { |line| line.start_with?("FONT_ASCENT") }&.split&.last.to_i
      descent = lines.find { |line| line.start_with?("FONT_DESCENT") }&.split&.last.to_i
      registry = lines.find { |line| line.start_with?("CHARSET_REGISTRY") }&.split(" ", 2)&.last.to_s.delete('"')
      glyphs = {}
      skipped = 0
      index = 0
      while index < lines.length
        unless lines[index].start_with?("STARTCHAR")
          index += 1
          next
        end
        block = []
        index += 1
        while index < lines.length && lines[index] != "ENDCHAR"
          block << lines[index]
          index += 1
        end
        raise UnsupportedError, "invalid BDF glyph terminator" unless lines[index] == "ENDCHAR"

        encoded = block.find { |line| line.start_with?("ENCODING") }&.split&.last
        code = encoded&.to_i
        if code && code >= 0
          code = jis_to_unicode(code) if registry.start_with?("JISX0208")
          if code
            advance = block.find { |line| line.start_with?("DWIDTH ") }&.split&.[](1)
            raise UnsupportedError, "invalid BDF glyph advance" unless advance&.match?(/\A-?\d+\z/)

            glyph = parse_glyph(block, advance: advance.to_i)
            glyphs[code] = glyph
          else
            skipped += 1
          end
        else
          skipped += 1
        end
        index += 1
      end
      if ascent + descent <= 0
        # The bounding box of such fonts is often wrong too, so measure the glyphs.
        ascent = glyphs.each_value.map(&:bearing_y).push(0).max
        descent = glyphs.each_value.map { |glyph| glyph.height - glyph.bearing_y }.push(0).max
      end
      Font.new(glyphs, line_height: ascent + descent, ascent: ascent, descent: descent, skipped_glyphs: skipped)
    end

    def parse_glyph(block, advance:)
      bbx = block.find { |line| line.start_with?("BBX ") }&.split&.drop(1)&.map { |value| Integer(value, exception: false) }
      raise UnsupportedError, "invalid BDF glyph bounds" unless bbx&.length == 4 && bbx.all? && bbx[0] >= 0 && bbx[1] >= 0

      width, height, offset_x, offset_y = bbx
      bitmap_start = block.index("BITMAP")
      raise UnsupportedError, "invalid BDF glyph bitmap" unless bitmap_start

      rows = block[(bitmap_start + 1), height].to_a
      raise UnsupportedError, "invalid BDF glyph bitmap" unless rows.length == height && rows.all? { |row| row.match?(/\A[0-9A-Fa-f]*\z/) && row.length * 4 >= width }

      alpha = rows.map do |line|
        value = line.to_i(16)
        (0...width).map { |x| (value & (1 << ([line.length * 4, width].max - x - 1))).positive? ? 255 : 0 }
      end.flatten.pack("C*")
      Glyph.new(advance: advance, bearing_x: offset_x, bearing_y: offset_y + height, width: width, height: height, alpha: alpha)
    end
    private_class_method :parse_glyph

    def jis_to_unicode(code)
      bytes = [(code >> 8) + 0x80, (code & 0xff) + 0x80].pack("C2")
      bytes.force_encoding("EUC-JP").encode("UTF-8").codepoints.first
    rescue EncodingError
      nil
    end
    private_class_method :jis_to_unicode
  end

  module TrueType
    module_function

    class Reader
      include Slices

      attr_reader :bytes, :tables

      def initialize(bytes, directory = 0)
        @bytes = bytes.b
        @tables = {}
        raise UnsupportedError, "invalid TrueType table directory" unless @bytes.bytesize >= directory + 12

        count = @bytes.byteslice(directory + 4, 2).unpack1("n")
        raise UnsupportedError, "invalid TrueType table directory" if directory + 12 + count * 16 > @bytes.bytesize

        count.times do |index|
          tag, _checksum, offset, length = @bytes.byteslice(directory + 12 + index * 16, 16).unpack("a4N3")
          raise UnsupportedError, "invalid TrueType table data" if offset > @bytes.bytesize || length > @bytes.bytesize - offset

          @tables[tag] = @bytes.byteslice(offset, length)
        end
      end

      # Reads an array that follows its length.
      def offsets(data, position) = slice(data, position + 2, u16(data, position) * 2).unpack("n*")

      # The glyphs that a table of an OpenType feature applies to.
      def coverage(data, offset)
        return offsets(data, offset + 2) if u16(data, offset) == 1

        Array.new(u16(data, offset + 2)) { |index| slice(data, offset + 4 + index * 6, 4).unpack("n2") }.flat_map { |first, last| (first..last).to_a }
      end
    end

    class Font < Glyphic::Font
      VERTICAL_SAMPLES = 8
      private_constant :VERTICAL_SAMPLES

      def initialize(reader, size, antialias: false, axes: nil)
        @reader = reader
        @antialias = antialias
        @size = size.to_f
        raise ArgumentError, "size must be a positive number" unless @size.positive? && @size.finite?

        @head = reader.tables.fetch("head")
        @hhea = reader.tables.fetch("hhea")
        @maxp = reader.tables.fetch("maxp")
        @hmtx = reader.tables.fetch("hmtx")
        @units_per_em = reader.u16(@head, 18)
        raise UnsupportedError, "invalid TrueType units per em" unless @units_per_em.between?(16, 16_384)

        @variations = Variations.new(reader, axes) if axes
        @glyph_count = reader.u16(@maxp, 4)
        @color_glyphs = ColorGlyphs.of(reader, @size, @glyph_count)

        if reader.tables.key?("CFF ") || reader.tables.key?("CFF2")
          @cff = CFF.new(reader, tolerance: 0.25 * @units_per_em / @size, variations: @variations)
          @advances = AdvanceVariations.new(reader, @variations) if @variations && reader.tables.key?("HVAR")
        elsif @color_glyphs.nil? || reader.tables.key?("glyf")
          @loca = reader.tables.fetch("loca")
          @glyf = reader.tables.fetch("glyf")
          @loca_format = reader.i16(@head, 50)
        end
        @metric_count = reader.u16(@hhea, 34)
        @cmap = CharacterMap.new(reader.tables.fetch("cmap"), @glyph_count).to_h
        @emoji_sequences = build_emoji_sequences if @color_glyphs
        @kern = build_kerning
        ascent = reader.i16(@hhea, 4) * @size / @units_per_em
        descent = -reader.i16(@hhea, 6) * @size / @units_per_em
        super({}, line_height: (ascent + descent).ceil, ascent: ascent.ceil, descent: descent.ceil)
      end

      def glyph?(character)
        !index_of(character.to_s.codepoints.first).nil?
      end

      def join_emoji(text) = @emoji_sequences ? @emoji_sequences.join(text) : text

      def glyph(character)
        codepoint = character.to_s.codepoints.first
        index = index_of(codepoint)
        return super if index.nil? && character.to_s.match?(/\A(?:[[:space:]]|[[:cntrl:]])/)
        @glyph_cache ||= {}
        glyph = @glyph_cache.delete(codepoint) || build_glyph(index || 0)
        @glyph_cache[codepoint] = glyph
        @glyph_cache.shift if @glyph_cache.length > 2048
        glyph
      end

      def vertical_glyph(character)
        index = vertical_glyphs[index_of(character.codepoints.first)]
        index ? (@vertical_cache ||= {})[index] ||= build_glyph(index) : super
      end

      def kerning(left, right)
        return 0 unless @kern
        left_index = @cmap[left.to_s.codepoints.first]
        right_index = @cmap[right.to_s.codepoints.first]
        (@kern[[left_index, right_index]] || 0) * @size / @units_per_em
      end

      private

      def index_of(codepoint) = @cmap[codepoint] || (EmojiSequences.glyph(codepoint) if @emoji_sequences)

      def vertical_glyphs
        @vertical_glyphs ||= @reader.tables.key?("GSUB") ? VerticalGlyphs.read(@reader) : {}
      rescue UnsupportedError
        @vertical_glyphs = {}
      end

      # Without this data, a flag appears as two letters.
      def build_emoji_sequences
        EmojiSequences.new(@reader, @cmap)
      rescue UnsupportedError
        nil
      end

      # A font whose kerning data is damaged is still usable without it.
      def build_kerning
        gpos = GPOS.new(@reader) if @reader.tables.key?("GPOS")
        return gpos unless gpos.nil? || gpos.empty?

        build_kern(@reader.tables["kern"]) if @reader.tables.key?("kern")
      rescue UnsupportedError
        nil
      end

      def build_kern(data)
        # Apple fonts use version 1, which has a longer header and other coverage bits.
        apple = @reader.u16(data, 0) == 1
        header = apple ? 8 : 6
        pairs = {}
        offset = apple ? 8 : 4
        (apple ? @reader.u32(data, 4) : @reader.u16(data, 2)).times do
          length = apple ? @reader.u32(data, offset) : @reader.u16(data, offset + 2)
          coverage = @reader.u16(data, offset + 4)
          if apple ? coverage & 0xe0ff == 0 : coverage & 0xff07 == 1
            base = offset + header
            @reader.u16(data, base).times do |index|
              left, right, value = @reader.slice(data, base + 8 + index * 6, 6).unpack("n2s>")
              pairs[[left, right]] = value
            end
          end
          break if length < header

          offset += length
        end
        pairs
      end

      def build_glyph(index)
        advance = if index < @metric_count
          @reader.u16(@hmtx, index * 4)
        else
          @reader.u16(@hmtx, (@metric_count - 1) * 4)
        end
        scale = @size / @units_per_em
        if @color_glyphs
          color = @color_glyphs.find(index)
          return color_glyph(color, (advance * scale).round) if color || (@cff.nil? && @glyf.nil?)
        end
        points, end_points, x_min, y_min, x_max, y_max, growth = placed_outline(index)
        advance += growth if @variations
        return Glyph.new(advance: (advance * scale).round, bearing_x: 0, bearing_y: 0, width: 0, height: 0, alpha: "".b) if points.empty?
        # Few callers need them, so they are read again then.
        contours = -> { glyph_contours(index) }
        if @antialias || index.zero?
          glyph = antialiased_glyph(points, end_points, x_min, y_min, x_max, y_max, scale, (advance * scale).round, contours)
          # The thin lines of the box for missing characters can lie between the centers of pixels.
          return @antialias ? glyph : Glyph.new(**glyph.to_h, alpha: Pixels.new { glyph.alpha.tr("^\0", "\xFF".b) }, contours: contours)
        end

        width = [(x_max - x_min) * scale, 1].max.ceil
        height = [(y_max - y_min) * scale, 1].max.ceil
        alpha = Pixels.new { rasterize(points, end_points, x_min, y_min, x_max, y_max, width, height, scale) }
        Glyph.new(advance: (advance * scale).round, bearing_x: (x_min * scale).floor, bearing_y: (y_max * scale).ceil, width: width, height: height, alpha: alpha, contours: contours)
      end

      # Returns the points of a glyph at their place, the last one of each contour, the bounds, and the growth of the advance width.
      def placed_outline(index)
        points, end_points, x_min, y_min, x_max, y_max, _, (placed_by, origin, growth) = @cff ? cff_outline(index) : outline(index, [])
        shift = @cff || points.empty? ? 0 : bearing_shift(placed_by) - origin
        return [points, end_points, x_min, y_min, x_max, y_max, growth] if shift.zero?

        [points.map { |x, y| [x + shift, y] }, end_points, x_min + shift, y_min, x_max + shift, y_max, growth]
      end

      def glyph_contours(index)
        points, end_points = placed_outline(index)
        scale = @size / @units_per_em
        [-1, *end_points].each_cons(2).filter_map do |before, last|
          contour = Contours.thin(points[before + 1..last].map { |x, y| [x * scale, -y * scale] })
          contour if contour.length > 2
        end
      end

      # A font without outlines has no image for some characters, such as the space.
      def color_glyph(color, advance)
        return Glyph.new(advance: advance, bearing_x: 0, bearing_y: 0, width: 0, height: 0) unless color

        image = color.image
        alpha = image.bytes.unpack("x3C" * (image.width * image.height)).pack("C*")
        Glyph.new(advance: advance, bearing_x: color.left, bearing_y: color.top, width: image.width, height: image.height, alpha: alpha, image: image)
      end

      # The left side bearing places an outline, which can be stored at another horizontal position.
      def bearing_shift(index)
        position = index < @metric_count ? index * 4 + 2 : @metric_count * 4 + (index - @metric_count) * 2
        bearing = @hmtx.byteslice(position, 2)&.unpack1("s>")
        bearing ? bearing - @reader.i16(@glyf, glyph_offset(index) + 2) : 0
      end

      # Returns the points of the selected style, and their placement: the glyph whose bearing places them, the movement of
      # its origin, and the growth of the advance width.
      def vary(index, points, end_points)
        return [points, [index, 0, 0]] unless @variations

        *moves, left, right, _, _ = @variations.deltas(index, points, end_points)
        [points.zip(moves).map { |(x, y), (dx, dy)| [x + dx, y + dy] }, [index, left[0], right[0] - left[0]]]
      end

      def cff_outline(index)
        points, end_points = @cff.outline(index)
        x_values = points.map(&:first)
        y_values = points.map(&:last)
        [points, end_points, x_values.min, y_values.min, x_values.max, y_values.max, nil, [index, 0, @advances ? @advances.growth(index) : 0]]
      end

      def outline(index, stack)
        raise UnsupportedError, "cyclic TrueType composite glyph" if stack.include?(index)

        offset = glyph_offset(index)
        finish = glyph_offset(index + 1)
        return [[], [], 0, 0, 0, 0, [], vary(index, [], []).last] if finish <= offset

        glyph = @reader.slice(@glyf, offset, finish - offset)
        contours = @reader.i16(glyph, 0)
        return composite_outline(index, glyph, stack) if contours.negative?

        end_points = @reader.slice(glyph, 10, contours * 2).unpack("n*")
        raise UnsupportedError, "invalid TrueType contour end points" unless end_points.each_cons(2).all? { |left, right| left < right }

        point_count = end_points.last.to_i + 1
        cursor = 10 + contours * 2
        instruction_length = @reader.u16(glyph, cursor)
        cursor += 2 + instruction_length
        flags = []
        while flags.length < point_count
          flag = @reader.slice(glyph, cursor, 1).getbyte(0)
          cursor += 1
          repeat = flag.anybits?(8) ? @reader.slice(glyph, cursor, 1).getbyte(0).tap { cursor += 1 } : 0
          flags.concat([flag] * (repeat + 1))
        end
        xs = read_coordinates(glyph, flags, cursor, point_count, horizontal: true)
        ys = read_coordinates(glyph, flags, xs[1], point_count, horizontal: false)
        raw_points, placement = vary(index, xs[0].zip(ys[0]), end_points)
        bounds = @reader.slice(glyph, 2, 8).unpack("s>4")
        bounds = raw_points.transpose.map(&:minmax).transpose.flatten if @variations && point_count.positive?
        points, flattened_end_points = flatten_contours(raw_points, flags, end_points)
        [points, flattened_end_points, *bounds, raw_points, placement]
      end

      def glyph_offset(index)
        if @loca_format.zero?
          @reader.u16(@loca, index * 2) * 2
        else
          @reader.u32(@loca, index * 4)
        end
      end

      def read_components(glyph)
        components = []
        cursor = 10
        loop do
          flags, component_index = @reader.slice(glyph, cursor, 4).unpack("n2")
          words = flags.anybits?(1)
          # Distances have a sign, and the numbers of points have none.
          types = flags.anybits?(2) ? %w[c2 s>2] : %w[C2 n2]
          arguments = @reader.slice(glyph, cursor + 4, words ? 4 : 2).unpack(types[words ? 1 : 0])
          cursor += words ? 8 : 6
          components << [flags, component_index, arguments, component_transform(glyph, flags, cursor)]
          cursor += transform_size(flags)
          return components unless flags.anybits?(32)
        end
      end

      def composite_outline(index, glyph, stack)
        points = []
        reference_points = []
        end_points = []
        components = read_components(glyph)
        offsets, placement = vary(index, components.map { |flags, _, arguments| flags.anybits?(2) ? arguments : [0, 0] }, [])
        components.zip(offsets) do |(flags, component_index, (arg1, arg2), (a, b, c, d)), (dx, dy)|
          component = outline(component_index, stack + [index])
          placement = [*component[7].first(2), placement.last] if flags.anybits?(512)
          component_points = component[0]
          transformed = component_points.map { |x, y| [x * a + y * c, x * b + y * d] }
          transformed_reference = component[6].map { |x, y| [x * a + y * c, x * b + y * d] }
          if flags.anybits?(2)
            transformed.map! { |x, y| [x + dx, y + dy] }
            transformed_reference.map! { |x, y| [x + dx, y + dy] }
          else
            parent = reference_points[arg1]
            child = transformed_reference[arg2]
            raise UnsupportedError, "invalid TrueType composite point index" unless parent && child
            offset_x = parent[0] - child[0]
            offset_y = parent[1] - child[1]
            transformed.map! { |x, y| [x + offset_x, y + offset_y] }
            transformed_reference.map! { |x, y| [x + offset_x, y + offset_y] }
          end
          point_offset = points.length
          points.concat(transformed)
          reference_points.concat(transformed_reference)
          end_points.concat(component[1].map { |endpoint| endpoint + point_offset })
        end
        x_values = points.map(&:first)
        y_values = points.map(&:last)
        [points, end_points, x_values.min.to_i, y_values.min.to_i, x_values.max.to_i, y_values.max.to_i, reference_points, placement]
      end

      def flatten_contours(points, flags, end_points)
        flattened = []
        flattened_end_points = []
        start = 0
        end_points.each do |finish|
          contour = points[start..finish]
          contour_flags = flags[start..finish]
          count = contour.length
          if contour_flags.first.anybits?(1)
            current = contour.first
            index = 1 % count
            processed = 1
          elsif contour_flags.last.anybits?(1)
            current = contour.last
            index = 0
            processed = 1
          else
            current = midpoint(contour.last, contour.first)
            index = 0
            processed = 0
          end
          outline = [current]
          loop do
            point = contour[index]
            if contour_flags[index].anybits?(1)
              outline << point unless point == outline.last
              current = point
              index = (index + 1) % count
              processed += 1
            else
              following_index = (index + 1) % count
              following = contour[following_index]
              if contour_flags[following_index].anybits?(1)
                append_quadratic(outline, current, point, following)
                current = following
                index = (index + 2) % count
                processed += 2
              else
                implied = midpoint(point, following)
                append_quadratic(outline, current, point, implied)
                current = implied
                index = following_index
                processed += 1
              end
            end
            break if processed >= count
          end
          flattened.concat(outline)
          flattened_end_points << flattened.length - 1
          start = finish + 1
        end
        [flattened, flattened_end_points]
      end

      def append_quadratic(outline, first, control, last)
        length = Math.hypot(control[0] - first[0], control[1] - first[1]) + Math.hypot(last[0] - control[0], last[1] - control[1])
        steps = [(length * @size / @units_per_em / 0.25).ceil, 1].max
        (1..steps).each do |step|
          amount = step.to_f / steps
          inverse = 1 - amount
          outline << [inverse * inverse * first[0] + 2 * inverse * amount * control[0] + amount * amount * last[0], inverse * inverse * first[1] + 2 * inverse * amount * control[1] + amount * amount * last[1]]
        end
      end

      def midpoint(first, second)
        [(first[0] + second[0]) / 2.0, (first[1] + second[1]) / 2.0]
      end

      def component_transform(glyph, flags, cursor)
        if flags.anybits?(128)
          @reader.slice(glyph, cursor, 8).unpack("s>4").map { |value| value / 16_384.0 }
        elsif flags.anybits?(64)
          x, y = @reader.slice(glyph, cursor, 4).unpack("s>2").map { |value| value / 16_384.0 }
          [x, 0, 0, y]
        elsif flags.anybits?(8)
          scale = @reader.i16(glyph, cursor) / 16_384.0
          [scale, 0, 0, scale]
        else
          [1, 0, 0, 1]
        end
      end

      def transform_size(flags)
        return 8 if flags.anybits?(128)
        return 4 if flags.anybits?(64)
        flags.anybits?(8) ? 2 : 0
      end

      def read_coordinates(glyph, flags, cursor, count, horizontal:)
        values = []
        previous = 0
        count.times do |index|
          flag = flags[index]
          short = horizontal ? flag.anybits?(2) : flag.anybits?(4)
          same = horizontal ? flag.anybits?(16) : flag.anybits?(32)
          if short
            delta = @reader.slice(glyph, cursor, 1).getbyte(0)
            cursor += 1
            delta = -delta if !same
          elsif same
            delta = 0
          else
            delta = @reader.slice(glyph, cursor, 2).unpack1("s>")
            cursor += 2
          end
          previous += delta
          values << previous
        end
        [values, cursor]
      end

      def rasterize(points, end_points, x_min, y_min, x_max, y_max, width, height, scale)
        alpha = "\0".b * (width * height)
        columns = (0...width).map { |column| x_min + (column + 0.5) / scale }
        each_span(points, end_points, y_max, height, scale) do |row, left, right|
          first = columns.bsearch_index { |x| x >= left } || width
          count = (columns.bsearch_index { |x| x >= right } || width) - first
          # A stroke between the centers of two pixels still gets the nearer one, or thin parts of letters disappear.
          first, count = (((left + right) / 2 - x_min) * scale).floor.clamp(0, width - 1), 1 unless count.positive?
          alpha[row * width + first, count] = "\xFF".b * count
        end
        # Horizontal strokes can lie between two rows in the same way, so look at each column from the side.
        each_span(points.map { |x, y| [-y, -x] }, end_points, -x_min, width, scale) do |column, top, bottom|
          top, bottom = (top + y_max) * scale, (bottom + y_max) * scale
          next if (top - 0.5).ceil < (bottom - 0.5).ceil

          alpha.setbyte(((top + bottom) / 2).floor.clamp(0, height - 1) * width + column, 255)
        end
        alpha
      end

      # Aligns the bitmap to the pixel grid so that every glyph shares the same baseline.
      def antialiased_glyph(points, end_points, x_min, y_min, x_max, y_max, scale, advance, contours)
        left = (x_min * scale).floor
        top = (y_max * scale).ceil
        width = [(x_max * scale).ceil - left, 1].max
        height = [top - (y_min * scale).floor, 1].max
        alpha = Pixels.new { antialias(points, end_points, left, top, width, height, scale) }
        Glyph.new(advance: advance, bearing_x: left, bearing_y: top, width: width, height: height, alpha: alpha, contours: contours)
      end

      def antialias(points, end_points, left, top, width, height, scale)
        # Spans that cover a pixel in its full width are counted where they start and end, and added up at the end.
        coverage = Array.new(width * height, 0.0)
        changes = Array.new(width * height + 1, 0)
        each_span(points, end_points, top / scale, height * VERTICAL_SAMPLES, scale * VERTICAL_SAMPLES) do |line, start, finish|
          start = (start * scale - left).clamp(0, width)
          finish = (finish * scale - left).clamp(0, width)
          row = line / VERTICAL_SAMPLES * width
          first = start.floor
          last = finish.floor
          if first == last
            coverage[row + first] += finish - start if finish > start
            next
          end
          coverage[row + first] += first + 1 - start
          coverage[row + last] += finish - last if finish > last
          changes[row + first + 1] += 1
          changes[row + last] -= 1
        end
        full = 0
        coverage.each_with_index.map do |value, index|
          full += changes[index]
          ((value + full) * 255 / VERTICAL_SAMPLES).round.clamp(0, 255)
        end.pack("C*")
      end

      # Yields the horizontal spans inside the outline, using the nonzero winding rule, for each scanline center.
      def each_span(points, end_points, y_max, lines, lines_per_unit)
        crossings = Array.new(lines) { [] }
        start = 0
        end_points.each do |finish|
          (start..finish).each do |index|
            x1, y1 = points[index]
            x2, y2 = points[index == finish ? start : index + 1]
            next if y1 == y2

            direction = y2 > y1 ? 1 : -1
            top = ((y_max - (y2 > y1 ? y2 : y1)) * lines_per_unit - 0.5).floor.clamp(0, lines)
            bottom = ((y_max - (y2 > y1 ? y1 : y2)) * lines_per_unit - 0.5).ceil.clamp(-1, lines - 1)
            top.upto(bottom) do |line|
              y = y_max - (line + 0.5) / lines_per_unit
              crossings[line] << [(x2 - x1) * (y - y1) / (y2 - y1) + x1, direction] if (y1 > y) != (y2 > y)
            end
          end
          start = finish + 1
        end
        crossings.each_with_index do |line_crossings, line|
          winding = 0
          left = nil
          line_crossings.sort_by(&:first).each do |x, direction|
            left = x if winding.zero?
            winding += direction
            yield line, left, x if winding.zero?
          end
        end
      end
    end

    def load(path, size: 16, antialias: false, index: 0, axes: nil)
      Font.new(reader(path, index), size, antialias: antialias, axes: axes)
    rescue KeyError => error
      raise UnsupportedError, "TrueType font is missing required table: #{error.message}"
    end

    # The sizes of a font share its file, which can have hundreds of megabytes, for as long as one of them is in use.
    def reader(path, index)
      stat = File.stat(path)
      key = [File.expand_path(path), stat.mtime, stat.size, index]
      # Other threads can load fonts at the same time, so that no hash changes here.
      @readers = (@readers || {}).select { |_, reference| reference.weakref_alive? }
      shared = @readers[key]
      return shared.__getobj__ if shared

      bytes = File.binread(path)
      bytes = unwrap(bytes) if bytes.start_with?("wOFF")
      directory = bytes.start_with?("ttcf") ? collection_directory(bytes, index) : 0
      Reader.new(bytes, directory).tap { |reader| @readers = @readers.merge(key => WeakRef.new(reader)) }
    rescue WeakRef::RefError
      retry
    end
    private_class_method :reader

    # A WOFF file holds the tables of a TrueType or OpenType font, each compressed on its own.
    def unwrap(bytes)
      raise UnsupportedError, "truncated WOFF font" if bytes.bytesize < 44

      count = bytes.unpack1("n", offset: 12)
      raise UnsupportedError, "truncated WOFF font" if bytes.bytesize < 44 + count * 20

      offset = 12 + count * 16
      tables = Array.new(count) do |index|
        tag, start, packed, length, checksum = bytes.unpack("a4N4", offset: 44 + index * 20)
        table = bytes.byteslice(start, packed).to_s
        table = inflate(table, length) if packed < length
        raise UnsupportedError, "damaged WOFF font" unless table.bytesize == length

        entry = [tag, checksum, offset, length].pack("a4N3")
        table += "\0".b * (-length % 4)
        offset += table.bytesize
        [entry, table]
      end
      [bytes.byteslice(4, 4), count, 0, 0, 0].pack("a4n4") + tables.map(&:first).join + tables.map(&:last).join
    end
    private_class_method :unwrap

    # Stops at the length that the file names, because a small file could otherwise fill the memory.
    def inflate(bytes, length)
      table = "".b
      stream = Zlib::Inflate.new
      stream.inflate(bytes) do |part|
        table << part
        break if table.bytesize > length
      end
      table
    rescue Zlib::Error
      raise UnsupportedError, "damaged WOFF font"
    ensure
      stream&.close
    end
    private_class_method :inflate

    def collection_directory(bytes, index)
      count = bytes.byteslice(8, 4).to_s.unpack1("N")
      raise UnsupportedError, "invalid TrueType collection" unless count && bytes.bytesize >= 12 + count * 4
      raise ArgumentError, "font index must be between 0 and #{count - 1}" unless index.is_a?(Integer) && index.between?(0, count - 1)

      bytes.unpack1("N", offset: 12 + index * 4)
    end
    private_class_method :collection_directory
  end

  module Layout
    # Chinese and Japanese text has no spaces, so a line can break beside any character that is not listed here.
    IDEOGRAPHIC = '(?:\p{Han}|[\p{Hiragana}\p{Katakana}\u3000-\u303F\u30FB\u30FC\uFF00-\uFF65])'
    NO_LINE_START = '、。，．・：；？！）」』】〕〉》］｝ー々ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶゝゞヽヾ〜～…‥％”’｡｣､･ｰﾞﾟ\)\]\}!?,.:;%'
    NO_LINE_END = '（「『【〔〈《［｛“‘｢\(\[\{'
    # Between letters, a line can also break after a hyphen or a slash, but not within a date or before an option.
    WORD_BREAK = /(?<=[\s\u200B])|(?=\s)|(?<=[\p{L}\p{N}][-\/\u2010\u2013\u2014])(?=\p{L})|(?:(?<=#{IDEOGRAPHIC})|(?=#{IDEOGRAPHIC}))(?<![#{NO_LINE_END}])(?![#{NO_LINE_START}])/
    # Fonts have no shape for these characters, or a visible one that is not meant for the reader.
    INVISIBLE = /[\u00AD\u200C-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u2069\uFE00-\uFE0F\uFEFF\u{E0100}-\u{E01EF}]/
    # A skin tone that the font cannot join would be a square after the hand or face.
    SKIN_TONE = /(?<=\p{Emoji_Modifier_Base})\p{Emoji_Modifier}/
    # Justified text gets wider between words, and beside Chinese and Japanese characters.
    STRETCH = /(?<=\s)(?=\S)|(?<=#{IDEOGRAPHIC})(?=\S)|(?<=\S)(?=#{IDEOGRAPHIC})/
    private_constant :IDEOGRAPHIC, :NO_LINE_START, :NO_LINE_END, :WORD_BREAK, :INVISIBLE, :SKIN_TONE, :STRETCH

    module_function

    def size(text, font, width:, wrap:, line_spacing:, max_lines: nil, balance: false)
      lines = paragraphs(text, font, width: width, wrap: wrap, max_lines: max_lines, balance: balance).flatten
      return [0, 0] if lines.empty?

      [lines.map { |line| width(line, font) }.max.ceil, (font.line_height * line_spacing * (lines.length - 1)).round + font.line_height]
    end

    def width(text, font)
      previous = nil
      marks = right_to_left?(text)
      text.each_char.sum do |character|
        next 0 if marks && character.match?(RightToLeft::MARK)

        advance = font.glyph(character).advance + (previous ? font.kerning(previous, character) : 0)
        previous = character
        advance
      end
    end

    def right_to_left?(text) = !text.ascii_only? && text.encoding == Encoding::UTF_8 && text.match?(RightToLeft::ANY)

    # The lines in the order in which they are read, so that they can be drawn as a text of their own.
    def lines(text, font, **options) = paragraphs(text, font, drawn: false, **options).flatten

    # The positions of the characters in a line that can move to the right, and how far each moves on from the last.
    def stretch(line, font, width)
      space = width - width(line, font)
      start = line.index(/\S/)
      return if space <= 0 || start.nil?

      positions = line.to_enum(:scan, STRETCH).map { Regexp.last_match.begin(0) }.select { |position| position > start }
      [positions, space.fdiv(positions.length)] if positions.any?
    end

    # The lines of each paragraph, from left to right as they are drawn. Text that is cut ends in a paragraph of one line.
    def paragraphs(text, font, drawn: true, width: nil, wrap: nil, tab_width: 4, max_lines: nil, balance: false)
      raise ArgumentError, "max_lines must be a positive integer" unless max_lines.nil? || (max_lines.is_a?(Integer) && max_lines.positive?)

      raise ArgumentError, "wrap must be :word, :break_word, :char, or nil, got #{wrap.inspect}" unless wrap.nil? || %i[word break_word char].include?(wrap.to_sym)

      words = width && %i[word break_word].include?(wrap&.to_sym)
      raws = text.to_s.split(/\r?\n/, -1)
      paragraphs = raws.map do |raw|
        expanded = visible(raw, font, words ? "" : "\u200B").gsub("\t", " " * tab_width)
        next [expanded] unless width && wrap
        next break_characters(expanded, font, width) unless words

        chunks = expanded.split(WORD_BREAK).map { |chunk| chunk.delete("\u200B") }.reject(&:empty?)
        chunks = chunks.flat_map { |chunk| break_characters(chunk, font, width) } if wrap.to_sym == :break_word
        balance ? [chunks, wrap_chunks(chunks, font, width)] : wrap_chunks(chunks, font, width)
      end
      if words && balance
        fits = max_lines.nil? || paragraphs.sum { |_, wrapped| wrapped.length } <= max_lines
        paragraphs.map! { |chunks, wrapped| fits ? balance_chunks(chunks, wrapped, font, width) : wrapped }
      end
      sides = raws.zip(paragraphs).flat_map { |raw, lines| [RightToLeft.paragraph?(raw)] * lines.length } if right_to_left?(text.to_s)
      if max_lines && paragraphs.sum(&:length) > max_lines
        rest = max_lines - 1
        kept = paragraphs.map { |lines| lines.first(rest).tap { |first| rest -= first.length } }
        paragraphs = [*kept.reject(&:empty?), [shorten(paragraphs.flatten[max_lines - 1], font, width)]]
      end
      return paragraphs unless sides

      paragraphs.map { |lines| lines.map { |line| drawn ? RightToLeft.reorder(line, sides.shift) : RightToLeft.mark(line, sides.shift) } }
    end

    def wrap_chunks(chunks, font, width)
      result = []
      current = +""
      current_width = 0
      continued = false
      chunks.each do |chunk|
        chunk_width = Layout.width(chunk, font)
        gap = current.empty? ? 0 : font.kerning(current[-1], chunk[0])
        if !current.empty? && current_width + gap + chunk_width > width
          result << current.rstrip
          current = chunk.lstrip
          current_width = current.length == chunk.length ? chunk_width : Layout.width(current, font)
          continued = true
        elsif !(continued && current.empty? && chunk.strip.empty?)
          current_width += gap + chunk_width
          current << chunk
        end
      end
      continued && current.empty? ? result : result << current
    end
    private_class_method :wrap_chunks

    # The narrowest width that needs no more lines makes them about equally long.
    def balance_chunks(chunks, wrapped, font, width)
      return wrapped if wrapped.length < 2

      narrowest = (1..width.ceil).bsearch { |limit| wrap_chunks(chunks, font, limit).length <= wrapped.length }
      narrowest && narrowest < width ? wrap_chunks(chunks, font, narrowest) : wrapped
    end
    private_class_method :balance_chunks

    # macOS writes some file names with separate accents and voicing marks.
    def visible(text, font, unwanted)
      return text if text.ascii_only? || text.encoding != Encoding::UTF_8

      RightToLeft.join(font.join_emoji(text.delete(unwanted)), font).gsub(INVISIBLE, "").gsub(SKIN_TONE, "").gsub(/\p{^M}\p{M}+/) do |cluster|
        joined = cluster.unicode_normalize(:nfc)
        joined.each_char.all? { |character| font.glyph?(character) } ? joined : cluster
      end
    end
    private_class_method :visible

    def shorten(line, font, width)
      dots = font.glyph?("…") ? "…" : "..."
      line = line.rstrip
      line = line.chop.rstrip while width && !line.empty? && Layout.width(line + dots, font) > width
      line + dots
    end
    private_class_method :shorten

    def break_characters(text, font, width)
      result = []
      current = +""
      current_width = 0
      text.each_char do |character|
        advance = Layout.width(character, font)
        gap = current.empty? ? 0 : font.kerning(current[-1], character)
        if !current.empty? && current_width + gap + advance > width
          result << current
          current = +""
          current_width = gap = 0
        end
        current_width += gap + advance
        current << character
      end
      result << current
    end
    private_class_method :break_characters
  end

  module Renderer
    module_function

    # Each line starts at x, ends there with align: :right, or has its middle there with :center.
    def draw(font, target, x, y, text, color:, align: :left, baseline: false, line_spacing: 1.0, **options)
      raise ArgumentError, "draw needs an image, x, y, and a text, got #{x.inspect} as x" unless x.is_a?(Numeric)

      lines = Layout.paragraphs(text, font).flatten.each_with_index.map do |line, index|
        [line, x + indent(align, -Layout.width(line, font)), (font.line_height * line_spacing * index).round]
      end
      draw_lines(font, target, lines, Integer(y), pivot: [x, y], color: color, baseline: baseline, **options)
    end

    # The image has the size of the text, or of the box around it when it is turned.
    def render(font, text, color:, padding:, angle: 0, align: :left, line_spacing: 1.0, **options)
      width, height = font.measure(text, line_spacing: line_spacing)
      cosine, sine = direction(angle)
      columns = [0, width * cosine, -height * sine, width * cosine - height * sine].minmax
      rows = [0, width * sine, height * cosine, width * sine + height * cosine].minmax
      left, right = columns.first.floor, columns.last.ceil
      top, bottom = rows.first.floor, rows.last.ceil
      image = Tessel::Image.new(right - left + padding * 2, bottom - top + padding * 2)
      x, y = padding - left, padding - top
      lines = Layout.paragraphs(text, font).flatten.each_with_index.map do |line, index|
        [line, x + indent(align, width - Layout.width(line, font)), (font.line_height * line_spacing * index).round]
      end
      draw_lines(font, image, lines, y, pivot: [x, y], color: color, angle: angle, **options)
    end

    def draw_box(font, target, x:, y:, width:, text:, color:, align:, wrap:, line_spacing:, height: nil, valign: :top, max_lines: nil, balance: false, **options)
      raise ArgumentError, "valign must be :top, :middle, or :bottom" unless %i[top middle bottom].include?(valign)
      raise ArgumentError, "valign: #{valign.inspect} needs the height: of the box" if valign != :top && height.nil?

      pivot = [x, y]

      paragraphs = Layout.paragraphs(text, font, width: width, wrap: wrap, max_lines: max_lines, balance: balance)
      justify = align.to_s == "justify"
      # The last line of a paragraph keeps its length.
      lines = paragraphs.flat_map { |lines| lines.each_with_index.map { |line, index| [line, justify && index < lines.length - 1] } }
      lines = lines.each_with_index.map do |(line, stretched), index|
        left = justify ? x : x + indent(align, width - Layout.width(line, font))
        [line, left, (font.line_height * line_spacing * index).round, *(Layout.stretch(line, font, width) if stretched)]
      end
      unless valign == :top || lines.empty?
        space = height - lines.last[2] - font.line_height
        y += valign == :middle ? space / 2 : space
      end
      draw_lines(font, target, lines, y, pivot: pivot, color: color, **options)
    end

    # How far a line starts to the right when this much space is left.
    def indent(align, space)
      case align.to_s
      when "left" then 0
      when "center" then space / 2
      when "right" then space
      else raise ArgumentError, "align must be :left, :center, or :right, or :justify in draw_text_box"
      end
    end
    private_class_method :indent

    # Each line is its text, its x position, its distance from `y`, and what Layout.stretch returns. The text turns around `pivot`.
    def draw_lines(font, target, lines, y, pivot:, color:, baseline: false, outline: nil, outline_width: 1, underline: false, angle: 0)
      turn = [*direction(angle), *pivot.map { |coordinate| Integer(coordinate) }] unless (angle % 360).zero?
      glyphs = lines.flat_map do |line, x, line_y, stretched, gap|
        cursor = Integer(x)
        top = Integer(y + line_y) + (baseline ? 0 : font.ascent)
        previous = base = nil
        marks = Layout.right_to_left?(line)
        placed = line.each_char.with_index.map do |character, index|
          glyph = font.glyph(character)
          # A vowel or another mark goes to the middle of its letter.
          next [glyph, base[0] + (base[1] - glyph.width) / 2, top - glyph.bearing_y] if marks && base && character.match?(RightToLeft::MARK)

          cursor += font.kerning(previous, character) if previous
          cursor += gap if stretched&.include?(index)
          left = (cursor + glyph.bearing_x).round
          cursor += glyph.advance
          previous = character
          base = [left, glyph.width]
          [glyph, left, top - glyph.bearing_y]
        end
        underline && cursor.round > x ? [[line_glyph(font, cursor.round - Integer(x)), Integer(x), top + thickness(font)], *placed] : placed
      end
      paint(target, glyphs, turn, color: color, outline: outline, outline_width: outline_width)
    end
    private_class_method :draw_lines

    # Each column is a line of the text. Characters stand in the middle of it, and words of other scripts lie on their side.
    def draw_columns(font, target, x, y, text, color:, height:, align:, line_spacing:, outline: nil, outline_width: 1)
      raise ArgumentError, "align must be :top, :middle, or :bottom" unless %i[top middle bottom].include?(align)

      columns, face = VerticalFace.columns(text, font, height)
      lengths = columns.map { |column| Layout.width(column, face) }
      # The place of the baseline in the square of a Chinese or Japanese character.
      ascent = (face.size * 0.88).round
      glyphs = []
      sideways = []
      columns.each_with_index do |column, index|
        middle = x - font.line_height / 2.0 - (font.line_height * line_spacing * index).round
        space = (height || lengths.max) - lengths[index]
        top = y + { top: 0, middle: space / 2, bottom: space }[align]
        face.each_part(column) do |part, distance, turned|
          start = (top + distance).round
          next sideways << [part, (middle + face.size / 2.0).round - ascent, start] if turned

          cursor = middle - (part.length > 1 ? Layout.width(part, font) : (font.vertical_glyph(part) || font.glyph(part)).advance) / 2.0
          part.each_char do |character|
            glyph = font.vertical_glyph(character)
            # Commas and full stops stand at the top right, also in a font without a shape for that.
            shift = glyph || !"、。，．".include?(character) ? 0 : (face.size * 0.6).round
            glyph ||= font.glyph(character)
            glyphs << [glyph, (cursor + glyph.bearing_x).round + shift, start + ascent - glyph.bearing_y - shift]
            cursor += glyph.advance
          end
        end
      end
      # All outlines come first, so that none covers a neighbor.
      edge = { color: outline, outline: outline, outline_width: outline_width } if outline
      [edge, { color: color }].compact.each do |style|
        paint(target, glyphs, nil, **style)
        sideways.each { |part, left, top| draw_lines(font, target, [[part, left, 0]], top, pivot: [left, top], baseline: true, angle: 90, **style) }
      end
      target
    end

    def paint(target, glyphs, turn, color:, outline: nil, outline_width: 1)
      if target.is_a?(Contours)
        raise ArgumentError, "Glyphic::Contours takes no outline:; draw its lines instead" if outline

        return target.add(glyphs, turn)
      end
      if outline
        raise ArgumentError, "outline_width must be a positive integer" unless outline_width.is_a?(Integer) && outline_width.positive?

        draw_merged(target, glyphs, outline, outline_width, turn)
      end
      images, glyphs = glyphs.partition { |glyph, _, _| glyph.image }
      if turn
        draw_merged(target, glyphs, color, 0, turn)
      else
        glyphs.each { |glyph, left, top| draw_glyph(target, glyph, left, top, color) }
      end
      images.each { |glyph, left, top| draw_image(target, glyph.image, left, top, Tessel::Color.pack(color).getbyte(3), turn) }
      target
    end
    private_class_method :paint

    # Emoji keep their colors, and take only the opacity of the text.
    def draw_image(target, image, x, y, opacity, turn)
      pixels = image.bytes.unpack("C*").each_slice(4)
      if turn
        # The colors of transparent pixels must not mix into their neighbors.
        channels = pixels.map { |*color, alpha| [*color.map { |value| (value * alpha / 255.0).round }, alpha] }.transpose
        turned = channels.map { |values| turn_mask(Mask.new(image.width, image.height, values.pack("C*")), x, y, turn, target) }
        return unless turned.first

        mask, x, y = turned.first
        pixels = turned.map { |channel, _, _| channel.alpha.bytes }.transpose.map do |*color, alpha|
          [*color.map { |value| alpha.zero? ? 0 : [value * 255 / alpha, 255].min }, alpha]
        end
        image = Tessel::Image.from_rgba(mask.width, mask.height, pixels.flatten.pack("C*"))
      end
      if opacity < 255
        faded = pixels.flat_map { |*color, alpha| [*color, alpha * opacity / 255] }
        image = Tessel::Image.from_rgba(image.width, image.height, faded.pack("C*"))
      end
      return target.blit(image, x, y) if target.is_a?(Tessel::Image)

      image.height.times do |row|
        image.width.times do |column|
          color = image[column, row]
          target.set_pixel(x + column, y + row, color) if color.last >= 128
        end
      end
    end
    private_class_method :draw_image

    # Fonts name their own thickness, but it is about this one.
    def thickness(font) = [(font.line_height / 18.0).round, 1].max
    private_class_method :thickness

    # An underline is one more glyph, so that outlines and turned text include it.
    def line_glyph(font, width)
      height = thickness(font)
      Glyph.new(advance: 0, bearing_x: 0, bearing_y: 0, width: width, height: height, alpha: "\xFF".b * (width * height))
    end
    private_class_method :line_glyph

    # Returns the cosine and the sine, which are exact for quarter turns.
    def direction(angle)
      raise ArgumentError, "angle must be a finite number of degrees" unless angle.is_a?(Numeric) && angle.real? && angle.to_f.finite?

      case angle % 360
      when 0 then [1, 0]
      when 90 then [0, 1]
      when 180 then [-1, 0]
      when 270 then [0, -1]
      else [Math.cos(angle * Math::PI / 180), Math.sin(angle * Math::PI / 180)]
      end
    end
    private_class_method :direction

    # Merges the glyphs, grown by `radius`, first, so that a translucent color has the same strength where they overlap.
    def draw_merged(target, glyphs, color, radius, turn)
      glyphs = glyphs.reject { |glyph, _, _| glyph.width.zero? || glyph.height.zero? }
      return if glyphs.empty?

      left = glyphs.map { |_, x, _| x }.min - radius
      top = glyphs.map { |_, _, y| y }.min - radius
      right = glyphs.map { |glyph, x, _| x + glyph.width }.max + radius
      bottom = glyphs.map { |glyph, _, y| y + glyph.height }.max + radius
      left, top, right, bottom = [left, 0].max, [top, 0].max, [right, target.width].min, [bottom, target.height].min unless turn
      width, height = right - left, bottom - top
      return unless width.positive? && height.positive?

      mask = Mask.new(width, height, "\0".b * (width * height))
      glyphs.each do |glyph, x, y|
        first = [left - x + radius, 0].max
        length = [right - x + radius, glyph.width + radius * 2].min - first
        next unless length.positive?

        glyph.outline(radius).each_with_index do |row, index|
          line = y - radius + index - top
          next unless line.between?(0, height - 1)

          position = line * width + x - radius + first - left
          merged = mask.alpha.byteslice(position, length).bytes.zip(row.byteslice(first, length).bytes).map(&:max)
          mask.alpha[position, length] = merged.pack("C*")
        end
      end
      mask, left, top = turn_mask(mask, left, top, turn, target) if turn
      draw_glyph(target, mask, left, top, color) if mask
    end
    private_class_method :draw_merged

    # Samples the mask between its four nearest pixels. A quarter turn meets their centers and copies them.
    def turn_mask(mask, left, top, (cosine, sine, pivot_x, pivot_y), target)
      left -= pivot_x
      top -= pivot_y
      corners = [left, left + mask.width].product([top, top + mask.height])
      columns = corners.map { |x, y| x * cosine - y * sine + pivot_x }.minmax
      rows = corners.map { |x, y| x * sine + y * cosine + pivot_y }.minmax
      first_x, last_x = [columns[0].floor - 1, 0].max, [columns[1].ceil + 1, target.width].min
      first_y, last_y = [rows[0].floor - 1, 0].max, [rows[1].ceil + 1, target.height].min
      return unless first_x < last_x && first_y < last_y

      # An empty border gives every sample four neighbors.
      stride = mask.width + 2
      blank = [0] * stride
      source = blank + Array.new(mask.height) { |row| [0, *mask.alpha.byteslice(row * mask.width, mask.width).bytes, 0] }.flatten + blank
      columns = 0..mask.width
      rows = 0..mask.height
      alpha = (first_y...last_y).flat_map do |y|
        down = y + 0.5 - pivot_y
        (first_x...last_x).map do |x|
          right = x + 0.5 - pivot_x
          source_x = right * cosine + down * sine - left + 0.5
          source_y = down * cosine - right * sine - top + 0.5
          column = source_x.floor
          row = source_y.floor
          next 0 unless columns.cover?(column) && rows.cover?(row)

          position = row * stride + column
          share_x = source_x - column
          share_y = source_y - row
          upper = source[position] * (1 - share_x) + source[position + 1] * share_x
          lower = source[position + stride] * (1 - share_x) + source[position + stride + 1] * share_x
          (upper * (1 - share_y) + lower * share_y).round
        end
      end
      [Mask.new(last_x - first_x, last_y - first_y, alpha.pack("C*")), first_x, first_y]
    end
    private_class_method :turn_mask

    def draw_glyph(target, glyph, x, y, color)
      if target.is_a?(Tessel::Image)
        target.blit_mask(glyph, x, y, color)
      elsif target.respond_to?(:get_pixel) && target.respond_to?(:set_pixel)
        packed = Tessel::Color.pack(color).unpack("C4")
        glyph.height.times do |row|
          glyph.width.times do |column|
            alpha = glyph.alpha.getbyte(row * glyph.width + column)
            next if alpha < 128
            target.set_pixel(x + column, y + row, packed)
          end
        end
      else
        raise TypeError, "target must be a Tessel::Image or pixel surface"
      end
    end
    private_class_method :draw_glyph
  end

  class Chain
    include Spaceable
    include Vertical

    def initialize(*fonts)
      raise ArgumentError, "at least one font is required" if fonts.empty?

      @fonts = fonts
      @line_height = fonts.map(&:line_height).max
      @ascent = fonts.map(&:ascent).max
    end

    attr_reader :line_height, :ascent

    def descent
      @fonts.map(&:descent).max
    end

    def glyph?(character)
      @fonts.any? { |font| font.glyph?(character) }
    end

    def glyph(character)
      @fonts.find { |font| font.glyph?(character) }&.glyph(character) || @fonts.first.glyph(character)
    end

    def vertical_glyph(character)
      @fonts.find { |font| font.glyph?(character) }&.vertical_glyph(character)
    end

    # Only the first emoji font would find the glyphs again.
    def join_emoji(text)
      @fonts.each do |font|
        joined = font.join_emoji(text)
        return joined unless joined == text
      end
      text
    end

    def kerning(left, right)
      font = @fonts.find { |candidate| candidate.glyph?(left) }
      font && font.equal?(@fonts.find { |candidate| candidate.glyph?(right) }) ? font.kerning(left, right) : 0
    end

    def draw(target, x, y, text, color: [255, 255, 255, 255], **options)
      Renderer.draw(self, target, x, y, text, color: color, **options)
    end

    def measure(text, width: nil, wrap: :word, line_spacing: 1.0, max_lines: nil, balance: false)
      Layout.size(text, self, width: width, wrap: wrap, line_spacing: line_spacing, max_lines: max_lines, balance: balance)
    end

    def text_width(text)
      measure(text)[0]
    end

    def draw_text_box(target, x:, y:, width:, text:, color: [255, 255, 255, 255], align: :left, wrap: :word, line_spacing: 1.0, **options)
      Renderer.draw_box(self, target, x: x, y: y, width: width, text: text, color: color, align: align, wrap: wrap, line_spacing: line_spacing, **options)
    end

    def render(text, color: [255, 255, 255, 255], padding: 0, **options)
      Renderer.render(self, text, color: color, padding: padding, **options)
    end
  end

  module_function

  # Loads a font file, or an installed font by its name. Several of them become a Chain.
  def load(path, size: nil, antialias: false, index: 0, axes: nil)
    return Chain.new(*path.map { |font| load(font, size: size, antialias: antialias, index: index, axes: axes) }) if path.is_a?(Array)
    return system_font(path, size: size, antialias: antialias, axes: axes) unless path.to_s.match?(%r{[/\\]|\.\w+\z}) || File.exist?(path)

    signature = File.binread(path, 9).to_s
    if signature.start_with?("STARTFONT")
      BDF.load(path)
    elsif signature.start_with?("\x00\x01\x00\x00", "true", "ttcf", "OTTO", "wOFF")
      TrueType.load(path, size: size || 16, antialias: antialias, index: index, axes: axes)
    elsif signature.start_with?("wOF2")
      raise UnsupportedError, "WOFF2 fonts are not supported; use the .woff or .ttf file of the font: #{path}"
    else
      raise UnsupportedError, "unknown font format: #{path}"
    end
  end

  # Loads the first of the named fonts that is installed on this computer.
  def system_font(*names, **options)
    raise ArgumentError, "at least one font name is required" if names.empty?

    names.each do |name|
      path, index, style = SystemFonts.find(name)
      next unless path

      axes = options[:axes]
      axes = style.merge((axes || {}).transform_keys(&:to_s)) if style && (axes.nil? || axes.is_a?(Hash))
      return load(path, index: index, **options, axes: axes)
    end
    raise Error, "none of these fonts is installed: #{names.join(", ")}"
  end

  # The full names of the installed fonts, or only of those that have all characters of a text.
  def system_fonts(text: nil)
    characters = text.to_s.unicode_normalize.gsub(/[\p{C}\p{M}\s]/, "").chars.uniq
    # The names of fonts that a system keeps for itself start with a period, and some fonts have a ? for each letter.
    faces = SystemFonts.faces.reject { |face| face.title.to_s.match?(/\A(?:\.|\?*\z)/) }
    if characters.any?
      faces = faces.select { |face| SystemFonts.characters?(face, characters.map(&:ord)) }
    end
    faces.map(&:title).uniq.sort
  end

  def default
    @default ||= Builtin.font
  end

  module Builtin
    module_function

    def font
      patterns = {
        " " => ["00000", "00000", "00000", "00000", "00000", "00000", "00000"],
        "?" => ["11110", "00001", "00010", "00100", "00100", "00000", "00100"],
        "!" => ["00100", "00100", "00100", "00100", "00100", "00000", "00100"],
        "." => ["00000", "00000", "00000", "00000", "00000", "00110", "00110"],
        ":" => ["00000", "00110", "00110", "00000", "00110", "00110", "00000"],
        "-" => ["00000", "00000", "00000", "11111", "00000", "00000", "00000"],
        "_" => ["00000", "00000", "00000", "00000", "00000", "00000", "11111"]
      }
      patterns.merge!(
        "A" => %w[01110 10001 10001 11111 10001 10001 10001],
        "B" => %w[11110 10001 10001 11110 10001 10001 11110],
        "C" => %w[01111 10000 10000 10000 10000 10000 01111],
        "D" => %w[11110 10001 10001 10001 10001 10001 11110],
        "E" => %w[11111 10000 10000 11110 10000 10000 11111],
        "F" => %w[11111 10000 10000 11110 10000 10000 10000],
        "G" => %w[01111 10000 10000 10111 10001 10001 01111],
        "H" => %w[10001 10001 10001 11111 10001 10001 10001],
        "I" => %w[11111 00100 00100 00100 00100 00100 11111],
        "J" => %w[00111 00010 00010 00010 00010 10010 01100],
        "K" => %w[10001 10010 10100 11000 10100 10010 10001],
        "L" => %w[10000 10000 10000 10000 10000 10000 11111],
        "M" => %w[10001 11011 10101 10101 10001 10001 10001],
        "N" => %w[10001 11001 10101 10011 10001 10001 10001],
        "O" => %w[01110 10001 10001 10001 10001 10001 01110],
        "P" => %w[11110 10001 10001 11110 10000 10000 10000],
        "Q" => %w[01110 10001 10001 10001 10101 10010 01101],
        "R" => %w[11110 10001 10001 11110 10100 10010 10001],
        "S" => %w[01111 10000 10000 01110 00001 00001 11110],
        "T" => %w[11111 00100 00100 00100 00100 00100 00100],
        "U" => %w[10001 10001 10001 10001 10001 10001 01110],
        "V" => %w[10001 10001 10001 10001 10001 01010 00100],
        "W" => %w[10001 10001 10001 10101 10101 10101 01010],
        "X" => %w[10001 10001 01010 00100 01010 10001 10001],
        "Y" => %w[10001 10001 01010 00100 00100 00100 00100],
        "Z" => %w[11111 00001 00010 00100 01000 10000 11111]
      )
      # The letters with eight rows reach below the baseline.
      patterns.merge!(
        "a" => %w[00000 00000 01110 00001 01111 10001 01111],
        "b" => %w[10000 10000 11110 10001 10001 10001 11110],
        "c" => %w[00000 00000 01111 10000 10000 10000 01111],
        "d" => %w[00001 00001 01111 10001 10001 10001 01111],
        "e" => %w[00000 00000 01110 10001 11111 10000 01110],
        "f" => %w[00110 01001 01000 11100 01000 01000 01000],
        "g" => %w[00000 00000 01111 10001 10001 01111 00001 01110],
        "h" => %w[10000 10000 10110 11001 10001 10001 10001],
        "i" => %w[00100 00000 01100 00100 00100 00100 01110],
        "j" => %w[00010 00000 00110 00010 00010 00010 10010 01100],
        "k" => %w[10000 10000 10010 10100 11000 10100 10010],
        "l" => %w[01100 00100 00100 00100 00100 00100 01110],
        "m" => %w[00000 00000 11010 10101 10101 10101 10101],
        "n" => %w[00000 00000 10110 11001 10001 10001 10001],
        "o" => %w[00000 00000 01110 10001 10001 10001 01110],
        "p" => %w[00000 00000 11110 10001 10001 11110 10000 10000],
        "q" => %w[00000 00000 01111 10001 10001 01111 00001 00001],
        "r" => %w[00000 00000 10110 11001 10000 10000 10000],
        "s" => %w[00000 00000 01111 10000 01110 00001 11110],
        "t" => %w[01000 01000 11100 01000 01000 01001 00110],
        "u" => %w[00000 00000 10001 10001 10001 10011 01101],
        "v" => %w[00000 00000 10001 10001 10001 01010 00100],
        "w" => %w[00000 00000 10001 10001 10101 10101 01010],
        "x" => %w[00000 00000 10001 01010 00100 01010 10001],
        "y" => %w[00000 00000 10001 10001 10001 01111 00001 01110],
        "z" => %w[00000 00000 11111 00010 00100 01000 11111]
      )
      patterns.merge!(
        "0" => %w[01110 10001 10011 10101 11001 10001 01110],
        "1" => %w[00100 01100 00100 00100 00100 00100 01110],
        "2" => %w[01110 10001 00001 00010 00100 01000 11111],
        "3" => %w[11110 00001 00001 01110 00001 00001 11110],
        "4" => %w[00010 00110 01010 10010 11111 00010 00010],
        "5" => %w[11111 10000 10000 11110 00001 00001 11110],
        "6" => %w[01110 10000 10000 11110 10001 10001 01110],
        "7" => %w[11111 00001 00010 00100 01000 01000 01000],
        "8" => %w[01110 10001 10001 01110 10001 10001 01110],
        "9" => %w[01110 10001 10001 01111 00001 00001 01110]
      )
      patterns.merge!(
        '"' => %w[01010 01010 01010 00000 00000 00000 00000],
        "#" => %w[01010 01010 11111 01010 11111 01010 01010],
        "$" => %w[00100 01111 10100 01110 00101 11110 00100],
        "%" => %w[11000 11001 00010 00100 01000 10011 00011],
        "&" => %w[01100 10010 10100 01000 10101 10010 01101],
        "'" => %w[00100 00100 00100 00000 00000 00000 00000],
        "(" => %w[00010 00100 01000 01000 01000 00100 00010],
        ")" => %w[01000 00100 00010 00010 00010 00100 01000],
        "*" => %w[00000 00100 10101 01110 10101 00100 00000],
        "+" => %w[00000 00100 00100 11111 00100 00100 00000],
        "," => %w[00000 00000 00000 00000 00110 00100 01000],
        "/" => %w[00000 00001 00010 00100 01000 10000 00000],
        ";" => %w[00000 00110 00110 00000 00110 00100 01000],
        "<" => %w[00010 00100 01000 10000 01000 00100 00010],
        "=" => %w[00000 00000 11111 00000 11111 00000 00000],
        ">" => %w[01000 00100 00010 00001 00010 00100 01000],
        "@" => %w[01110 10001 00001 01101 10101 10101 01110],
        "[" => %w[01110 01000 01000 01000 01000 01000 01110],
        "\\" => %w[00000 10000 01000 00100 00010 00001 00000],
        "]" => %w[01110 00010 00010 00010 00010 00010 01110],
        "^" => %w[00100 01010 10001 00000 00000 00000 00000],
        "`" => %w[01000 00100 00010 00000 00000 00000 00000],
        "{" => %w[00010 00100 00100 01000 00100 00100 00010],
        "|" => %w[00100 00100 00100 00100 00100 00100 00100],
        "}" => %w[01000 00100 00100 00010 00100 00100 01000],
        "~" => %w[00000 00000 01000 10101 00010 00000 00000]
      )
      glyphs = Latin.add_to(patterns).transform_keys(&:ord).transform_values do |rows|
        alpha = rows.join.b.tr("01", "\x00\xFF".b)
        Glyph.new(advance: 6, bearing_x: 0, bearing_y: 7, width: 5, height: rows.length, alpha: alpha)
      end
      Font.new(glyphs, line_height: 9, ascent: 7)
    end
  end
end
