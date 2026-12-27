# frozen_string_literal: true

module Glyphic
  # A target for `draw`, `draw_text_box`, and `draw_vertical` that collects the outlines of the letters in place of
  # pixels. Each one is a closed list of points, in pixels from the top left corner. A point is inside of a letter if the
  # outlines wind around it, so holes run in the other direction.
  class Contours
    include Enumerable

    # Leaves out points that lie this close to the line between their neighbors, in pixels.
    TOLERANCE = 0.01
    private_constant :TOLERANCE

    def initialize
      @contours = []
    end

    def each(&block)
      return enum_for unless block

      @contours.each(&block)
      self
    end

    # The data of an SVG path, for its attribute `d`.
    def svg_path
      map { |points| "M#{points.map { |point| point.map { |value| number(value) }.join(" ") }.join("L")}Z" }.join
    end

    # Takes glyphs with the places of their top left corners, and the cosine, the sine, and the center of a turn.
    def add(glyphs, turn = nil)
      cosine, sine, pivot_x, pivot_y = turn
      glyphs.each do |glyph, left, top|
        x, y = left - glyph.bearing_x, top + glyph.bearing_y
        glyph.contours.each do |points|
          points = points.map { |right, down| [x + right, y + down] }
          points = points.map { |right, down| turn_point(right - pivot_x, down - pivot_y, cosine, sine, pivot_x, pivot_y) } if turn
          @contours << points
        end
      end
      self
    end

    def self.thin(points)
      kept = [points.first]
      skipped = []
      points.each_cons(2) do |point, following|
        next if point.equal?(points.first)

        skipped << point
        next if skipped.all? { |between| distance(between, kept.last, following) <= TOLERANCE }

        kept << point
        skipped.clear
      end
      points.length > 1 ? kept << points.last : kept
    end

    def self.distance(point, first, last)
      across, down = last[0] - first[0], last[1] - first[1]
      length = Math.hypot(across, down)
      right, below = point[0] - first[0], point[1] - first[1]
      along = length.zero? ? -1 : (right * across + below * down) / length
      # A point beyond the ends is a tip.
      return Math.hypot(right, below) if along.negative?
      return Math.hypot(point[0] - last[0], point[1] - last[1]) if along > length

      (right * down - below * across).abs / length
    end
    private_class_method :distance

    private

    def turn_point(right, down, cosine, sine, pivot_x, pivot_y)
      [right * cosine - down * sine + pivot_x, right * sine + down * cosine + pivot_y]
    end

    def number(value)
      rounded = value.to_f.round(3)
      rounded == rounded.to_i ? rounded.to_i : rounded
    end
  end
end
