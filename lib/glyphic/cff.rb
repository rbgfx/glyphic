# frozen_string_literal: true

module Glyphic
  # Reads glyph outlines from the "CFF " or "CFF2" table of an OpenType font. CFF2 is the format of variable fonts, whose
  # charstrings hold numbers for the default style and what to add to them in other styles.
  class CFF
    SUBROUTINE_DEPTH = 10
    private_constant :SUBROUTINE_DEPTH

    Index = Struct.new(:reader, :data, :offset, :count, :offset_size, :finish) do
      def [](position)
        first, last = [position, position + 1].map { |entry| entry_offset(entry) }
        reader.slice(data, first, last - first)
      end

      def entry_offset(entry)
        base = offset + 3 + (count + 1) * offset_size - 1
        base + reader.slice(data, offset + 3 + entry * offset_size, offset_size).each_byte.inject { |sum, byte| sum << 8 | byte }
      end
    end
    private_constant :Index

    # `tolerance` is the length of a flattened curve segment in font units.
    def initialize(reader, tolerance:, variations: nil)
      @reader = reader
      @variable = !reader.tables.key?("CFF ")
      @data = reader.tables.fetch(@variable ? "CFF2" : "CFF ")
      @tolerance = tolerance
      top = @variable ? read_variable_header(variations) : read_header
      @charstrings = index(offset_operand(top, 17))
      if top.key?(1236)
        font_dictionaries = index(offset_operand(top, 1236))
        @privates = Array.new(font_dictionaries.count) { |entry| read_private(dictionary(font_dictionaries[entry])) }
        @font_select = font_select(offset_operand(top, 1237)) if @privates.length > 1
      else
        @privates = [read_private(top)]
      end
    end

    # Returns the flattened points of a glyph and the index of the last point in each contour.
    def outline(glyph)
      raise UnsupportedError, "invalid CFF glyph index" unless glyph < @charstrings.count

      @points = []
      @end_points = []
      @x = @y = 0
      @stack = []
      @stems = 0
      subroutines, @variation_data = @privates[@font_select ? @font_select.call(glyph) : 0]
      run(@charstrings[glyph], subroutines, 0)
      close_contour
      [@points, @end_points]
    end

    private

    # Both read the parts that all glyphs share, and return the top dictionary.
    def read_header
      names = index(@reader.slice(@data, 2, 1).getbyte(0))
      fonts = index(names.finish)
      strings = index(fonts.finish)
      @global_subroutines = index(strings.finish)
      top = dictionary(fonts[0])
      raise UnsupportedError, "unsupported CFF charstring type" unless top.fetch(1206, [2]).first == 2

      top
    end

    def read_variable_header(variations)
      start, size = @reader.slice(@data, 2, 3).unpack("Cn")
      @global_subroutines = index(start + size)
      top = dictionary(@reader.slice(@data, start, size))
      @store = VariationStore.new(@reader, @data, offset_operand(top, 24) + 2, variations) if top.key?(24)
      top
    end

    def index(offset)
      count = @variable ? @reader.u32(@data, offset) : @reader.u16(@data, offset)
      # The count of CFF2 is two bytes longer, and the rest is the same.
      offset += 2 if @variable
      return Index.new(@reader, @data, offset, 0, 1, offset + 2) if count.zero?

      result = Index.new(@reader, @data, offset, count, @reader.slice(@data, offset + 2, 1).getbyte(0))
      raise UnsupportedError, "invalid CFF index" unless result.offset_size.between?(1, 4)

      result.finish = result.entry_offset(count)
      result
    end

    def dictionary(bytes)
      entries = {}
      operands = []
      cursor = 0
      while cursor < bytes.bytesize
        byte = bytes.getbyte(cursor)
        cursor += 1
        case byte
        when 0..24
          if byte == 12
            byte = 1200 + @reader.slice(bytes, cursor, 1).getbyte(0)
            cursor += 1
          end
          entries[byte] = operands
          operands = []
        when 29
          operands << @reader.slice(bytes, cursor, 4).unpack1("l>")
          cursor += 4
        when 30
          # No operator that is read here takes a real number.
          cursor += 1 until @reader.slice(bytes, cursor, 1).getbyte(0) & 15 == 15
          cursor += 1
          operands << 0.0
        else
          value, cursor = integer(bytes, byte, cursor)
          operands << value
        end
      end
      entries
    end

    def integer(bytes, byte, cursor)
      case byte
      when 28 then [@reader.i16(bytes, cursor), cursor + 2]
      when 32..246 then [byte - 139, cursor]
      when 247..250 then [(byte - 247) * 256 + @reader.slice(bytes, cursor, 1).getbyte(0) + 108, cursor + 1]
      when 251..254 then [(251 - byte) * 256 - @reader.slice(bytes, cursor, 1).getbyte(0) - 108, cursor + 1]
      else raise UnsupportedError, "invalid CFF number"
      end
    end

    def offset_operand(dictionary, operator)
      offset = dictionary[operator]&.last
      raise UnsupportedError, "invalid CFF dictionary" unless offset.is_a?(Integer)

      offset
    end

    # Returns the local subroutines, and the number of the variation data that blends use at the start of a glyph.
    def read_private(dictionary)
      size, offset = dictionary[18]
      return [nil, 0] unless size.is_a?(Integer) && offset.is_a?(Integer)

      private_dictionary = dictionary(@reader.slice(@data, offset, size))
      [(index(offset + offset_operand(private_dictionary, 19)) if private_dictionary.key?(19)), private_dictionary[22]&.last || 0]
    end

    def font_select(offset)
      case @reader.slice(@data, offset, 1).getbyte(0)
      when 0 then ->(glyph) { @reader.slice(@data, offset + 1 + glyph, 1).getbyte(0) }
      when 3 then font_ranges(@reader.slice(@data, offset + 3, @reader.u16(@data, offset + 1) * 3).unpack("nC" * @reader.u16(@data, offset + 1)))
      when 4 then font_ranges(@reader.slice(@data, offset + 5, @reader.u32(@data, offset + 1) * 6).unpack("Nn" * @reader.u32(@data, offset + 1)))
      else raise UnsupportedError, "unsupported CFF font selection"
      end
    end

    # Each range starts with its first glyph and ends before the next one.
    def font_ranges(values)
      raise UnsupportedError, "invalid CFF font selection" if values.empty?

      ranges = values.each_slice(2).to_a
      ->(glyph) { ranges[(ranges.bsearch_index { |first, _| first > glyph } || ranges.length) - 1].last }
    end

    # Returns true when the charstring reaches endchar.
    def run(code, subroutines, depth)
      raise UnsupportedError, "CFF subroutines are nested too deeply" if depth > SUBROUTINE_DEPTH

      cursor = 0
      while cursor < code.bytesize
        byte = code.getbyte(cursor)
        cursor += 1
        case byte
        when 28, 32..254
          value, cursor = integer(code, byte, cursor)
          @stack << value
        when 255
          @stack << @reader.slice(code, cursor, 4).unpack1("l>") / 65_536.0
          cursor += 4
        when 10 then return true if run(subroutine(subroutines), subroutines, depth + 1)
        when 29 then return true if run(subroutine(@global_subroutines), subroutines, depth + 1)
        when 11 then return false
        when 14 then return true
        when 15 then @variation_data = @stack.pop
        when 16 then blend
        when 1, 3, 18, 23, 19, 20
          @stems += @stack.length / 2
          @stack.clear
          cursor += (@stems + 7) / 8 if [19, 20].include?(byte)
        else
          if byte == 12
            byte = 1200 + @reader.slice(code, cursor, 1).getbyte(0)
            cursor += 1
          end
          draw(byte)
          @stack.clear
        end
      end
      false
    end

    # Replaces numbers of the default style, which are followed by the changes of each number, with those of the chosen style.
    def blend
      count = @stack.pop
      raise UnsupportedError, "invalid CFF charstring" unless @store && count.is_a?(Integer) && count.positive?

      strengths = @store.strengths(@variation_data)
      size = strengths.length
      raise UnsupportedError, "invalid CFF charstring" if @stack.length < count * (size + 1)

      changes = @stack.pop(count * size)
      @stack.pop(count).each_with_index do |value, number|
        strengths.each_with_index { |strength, region| value += changes[number * size + region] * strength }
        @stack << value
      end
    end

    def subroutine(index)
      raise UnsupportedError, "invalid CFF subroutine" unless index && @stack.last.is_a?(Integer)

      bias = index.count < 1240 ? 107 : index.count < 33_900 ? 1131 : 32_768
      number = @stack.pop + bias
      raise UnsupportedError, "invalid CFF subroutine" unless number.between?(0, index.count - 1)

      index[number]
    end

    def draw(operator)
      case operator
      when 21 then move(*arguments(2))
      when 22 then move(*arguments(1), 0)
      when 4 then move(0, *arguments(1))
      when 5 then groups(@stack, 2).each { |dx, dy| line(dx, dy) }
      when 6 then @stack.each_with_index { |delta, position| position.even? ? line(delta, 0) : line(0, delta) }
      when 7 then @stack.each_with_index { |delta, position| position.even? ? line(0, delta) : line(delta, 0) }
      when 8 then groups(@stack, 6).each { |values| curve(*values) }
      when 24
        last = arguments(2)
        groups(@stack[0...-2], 6).each { |values| curve(*values) }
        line(*last)
      when 25
        last = arguments(6)
        groups(@stack[0...-6], 2).each { |dx, dy| line(dx, dy) }
        curve(*last)
      when 26
        dx = @stack.length.odd? ? @stack.shift : 0
        groups(@stack, 4).each { |ya, xb, yb, yc| curve(dx, ya, xb, yb, 0, yc); dx = 0 }
      when 27
        dy = @stack.length.odd? ? @stack.shift : 0
        groups(@stack, 4).each { |xa, xb, yb, xc| curve(xa, dy, xb, yb, xc, 0); dy = 0 }
      when 30, 31 then alternating_curves(operator == 31)
      when 1234
        x1, x2, y2, x3, x4, x5, x6 = arguments(7)
        curve(x1, 0, x2, y2, x3, 0)
        curve(x4, 0, x5, -y2, x6, 0)
      when 1235 then groups(arguments(13).first(12), 6).each { |values| curve(*values) }
      when 1236
        x1, y1, x2, y2, x3, x4, x5, y5, x6 = arguments(9)
        curve(x1, y1, x2, y2, x3, 0)
        curve(x4, 0, x5, y5, x6, -(y1 + y2 + y5))
      when 1237
        *values, last = arguments(11)
        dx = values.each_slice(2).sum(&:first)
        dy = values.each_slice(2).sum(&:last)
        curve(*values.first(6))
        curve(*values.last(4), *(dx.abs > dy.abs ? [last, -dy] : [-dx, last]))
      else raise UnsupportedError, "unsupported CFF operator #{operator}"
      end
    end

    def alternating_curves(horizontal)
      last = @stack.length % 4 == 1 ? @stack.pop : 0
      curves = groups(@stack, 4)
      curves.each_with_index do |(first, xb, yb, final), position|
        extra = position == curves.length - 1 ? last : 0
        horizontal ? curve(first, 0, xb, yb, extra, final) : curve(0, first, xb, yb, final, extra)
        horizontal = !horizontal
      end
    end

    # The first operator of a glyph can have an extra width argument below its own arguments.
    def arguments(count)
      raise UnsupportedError, "invalid CFF charstring" if @stack.length < count

      @stack.last(count)
    end

    def groups(values, size)
      raise UnsupportedError, "invalid CFF charstring" unless (values.length % size).zero?

      values.each_slice(size).to_a
    end

    def move(dx, dy)
      close_contour
      @x += dx
      @y += dy
      @points << [@x, @y]
    end

    def close_contour
      last = @points.length - 1
      @end_points << last if last > @end_points.fetch(-1, -1)
    end

    def line(dx, dy)
      @x += dx
      @y += dy
      @points << [@x, @y]
    end

    def curve(dxa, dya, dxb, dyb, dxc, dyc)
      x0, y0 = @x, @y
      xa, ya = x0 + dxa, y0 + dya
      xb, yb = xa + dxb, ya + dyb
      @x, @y = xb + dxc, yb + dyc
      steps = [((Math.hypot(dxa, dya) + Math.hypot(dxb, dyb) + Math.hypot(dxc, dyc)) / @tolerance).ceil, 1].max
      (1...steps).each do |step|
        t = step.to_f / steps
        u = 1 - t
        a, b, c, d = u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t
        @points << [a * x0 + b * xa + c * xb + d * @x, a * y0 + b * ya + c * yb + d * @y]
      end
      @points << [@x, @y]
    end
  end
end
