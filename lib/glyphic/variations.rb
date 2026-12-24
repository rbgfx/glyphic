# frozen_string_literal: true

module Glyphic
  # Moves the points of the TrueType outlines in a variable font, using its "fvar", "avar", and "gvar" tables.
  class Variations
    # Positions on an axis count in units of 1/16384, from -1 at the minimum over 0 at the default to 1 at the maximum.
    ONE = 16_384
    PHANTOM_POINTS = 4
    private_constant :ONE, :PHANTOM_POINTS

    def initialize(reader, values)
      @reader = reader
      raise ArgumentError, "axes must be a Hash such as { wght: 700 }" unless values.is_a?(Hash)
      raise ArgumentError, "the font is not variable and has no axes" unless reader.tables.key?("fvar")

      values = values.transform_keys(&:to_s)
      axes = read_axes(reader.tables["fvar"])
      unknown = values.keys - axes.map(&:first)
      unless unknown.empty?
        known = axes.map { |tag, low, _, high| "#{tag} (#{low} to #{high})" }
        raise ArgumentError, "the font has no axis #{unknown.join(", ")}, only #{known.join(", ")}"
      end

      @location = axes.map { |tag, *range| normalize(tag, values.fetch(tag, range[1]), *range) }
      remap(reader.tables["avar"]) if reader.tables.key?("avar")
      raise UnsupportedError, "variable fonts with CFF2 outlines are not supported" unless reader.tables.key?("glyf")

      @gvar = reader.tables.fetch("gvar")
      axis_count, shared_count, shared_offset, @glyph_count, flags, @data_offset = reader.slice(@gvar, 4, 16).unpack("n2Nn2N")
      raise UnsupportedError, "invalid gvar table" unless axis_count == axes.length

      @long_offsets = flags.anybits?(1)
      @shared_peaks = regions(@gvar, shared_offset, shared_count)
    end

    # Returns the horizontal and vertical movement of each point and then of the four phantom points. The first two
    # phantom points are the origin and the advance width. A composite glyph has one point per component and no contours.
    def deltas(glyph, points, end_points)
      sums = Array.new(points.length + PHANTOM_POINTS) { [0, 0] }
      data = glyph_data(glyph)
      return sums if data.empty?

      tuples, cursor = @reader.slice(data, 0, 4).unpack("n2")
      shared_numbers, cursor = point_numbers(data, cursor) if tuples.anybits?(0x8000)
      header = 4
      (tuples & 0xfff).times do
        size, flags = @reader.slice(data, header, 4).unpack("n2")
        own_regions = regions(data, header + 4, flags[15] + flags[14] * 2)
        header += 4 + own_regions.length * @location.length * 2
        peak = flags.anybits?(0x8000) ? own_regions.shift : @shared_peaks[flags & 0xfff]
        raise UnsupportedError, "invalid gvar table" unless peak

        strength = strength(peak, *own_regions)
        if strength.positive?
          numbers, position = flags.anybits?(0x2000) ? point_numbers(data, cursor) : [shared_numbers, cursor]
          moves = read_moves(data, position, numbers || sums.each_index.to_a)
          interpolate(moves, points, end_points) if numbers
          moves.each do |number, (x, y)|
            next unless (sum = sums[number])

            sum[0] += x * strength
            sum[1] += y * strength
          end
        end
        cursor += size
      end
      sums
    end

    private

    def read_axes(fvar)
      offset, _, count, size = @reader.slice(fvar, 4, 8).unpack("n4")
      Array.new(count) do |index|
        tag, *range = @reader.slice(fvar, offset + index * size, 16).unpack("a4l>3")
        [tag, *range.map { |value| (value / 65_536.0).round(4) }]
      end
    end

    def normalize(tag, value, low, default, high)
      unless value.is_a?(Numeric) && value.real? && (low..high).cover?(value)
        raise ArgumentError, "#{tag} must be a number from #{low} to #{high}"
      end
      return 0 if value == default

      ((value - default) * ONE / (value < default ? default - low : high - default)).round
    end

    def remap(avar)
      raise UnsupportedError, "avar version 2 is not supported" unless @reader.u16(avar, 0) == 1

      cursor = 8
      @location = @location.first(@reader.u16(avar, 6)).map do |position|
        count = @reader.u16(avar, cursor)
        pairs = @reader.slice(avar, cursor + 2, count * 4).unpack("s>*").each_slice(2).to_a
        cursor += 2 + count * 4
        following = pairs.index { |from, _| from >= position }
        next position unless following

        from, to = pairs[following]
        next to if from == position || following.zero?

        previous_from, previous_to = pairs[following - 1]
        (previous_to + (to - previous_to) * (position - previous_from).fdiv(from - previous_from)).round
      end + @location.drop(@reader.u16(avar, 6))
    end

    def regions(data, offset, count)
      @reader.slice(data, offset, count * @location.length * 2).unpack("s>*").each_slice(@location.length).to_a
    end

    def glyph_data(glyph)
      return "" if glyph >= @glyph_count

      start, finish = @long_offsets ? @reader.slice(@gvar, 20 + glyph * 4, 8).unpack("N2") : @reader.slice(@gvar, 20 + glyph * 2, 4).unpack("n2").map { |value| value * 2 }
      @reader.slice(@gvar, @data_offset + start, finish - start)
    end

    # Returns how much of a tuple applies: all of it at its peak, and nothing outside its region.
    def strength(peak, first = nil, last = nil)
      @location.each_with_index.reduce(1) do |product, (position, axis)|
        top = peak[axis]
        next product if top.zero? || position == top

        low = first ? first[axis] : [top, 0].min
        high = last ? last[axis] : [top, 0].max
        next product if low > top || top > high || (low.negative? && high.positive?)
        return 0 if position <= low || position >= high

        product * (position < top ? (position - low).fdiv(top - low) : (high - position).fdiv(high - top))
      end
    end

    # Returns nil in place of the numbers when they cover all points.
    def point_numbers(data, cursor)
      count = @reader.slice(data, cursor, 1).getbyte(0)
      cursor += 1
      return [nil, cursor] if count.zero?

      if count > 127
        count = (count & 127) << 8 | @reader.slice(data, cursor, 1).getbyte(0)
        cursor += 1
      end
      steps = []
      while steps.length < count
        control = @reader.slice(data, cursor, 1).getbyte(0)
        size = control > 127 ? 2 : 1
        length = (control & 127) + 1
        steps.concat(@reader.slice(data, cursor + 1, length * size).unpack(size == 2 ? "n*" : "C*"))
        cursor += 1 + length * size
      end
      number = 0
      [steps.first(count).map { |step| number += step }, cursor]
    end

    def read_moves(data, cursor, numbers)
      values = []
      while values.length < numbers.length * 2
        control = @reader.slice(data, cursor, 1).getbyte(0)
        length = (control & 63) + 1
        size = control > 127 ? 0 : control[6] + 1
        values.concat(size.zero? ? [0] * length : @reader.slice(data, cursor + 1, length * size).unpack(size == 2 ? "s>*" : "c*"))
        cursor += 1 + length * size
      end
      numbers.zip(values.first(numbers.length).zip(values.drop(numbers.length))).to_h
    end

    # The points of a contour that a tuple does not list follow the nearest listed points before and after them.
    def interpolate(moves, points, end_points)
      start = 0
      end_points.each do |finish|
        listed = (start..finish).select { |number| moves.key?(number) }
        listed.zip(listed.rotate) do |before, after|
          number = before
          until (number = number == finish ? start : number + 1) == after
            moves[number] = [0, 1].map do |axis|
              follow(points[number][axis], [points[before][axis], moves[before][axis]], [points[after][axis], moves[after][axis]])
            end
          end
        end
        start = finish + 1
      end
    end

    def follow(position, *neighbors)
      (low, low_move), (high, high_move) = neighbors.sort_by(&:first)
      return low_move == high_move ? low_move : 0 if low == high
      return low_move if position <= low
      return high_move if position >= high

      low_move + (high_move - low_move) * (position - low).fdiv(high - low)
    end
  end
end
