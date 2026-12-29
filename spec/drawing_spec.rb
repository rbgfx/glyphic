# frozen_string_literal: true

# Draws text of small fonts, and compares the pixels with plain rules.
RSpec.describe "The drawing of text" do
  include FontFiles

  let(:random) { Random.new(3) }

  # A glyph with the given points, each with a place on the grid and whether the outline goes through it.
  def simple_glyph(*contours, bounds: nil, repeat: false)
    points = contours.flatten(1)
    bounds ||= points.map { |x, y, _| [x, y] }.transpose.map(&:minmax).transpose.flatten
    ends = contours.each_with_object([]) { |contour, all| all << (all.last || -1) + contour.length }
    flags = points.map { |_, _, off| off ? 0 : 1 }
    flags = repeat ? flags.slice_when { |one, other| one != other }.flat_map { |run| run.length > 1 ? [run[0] | 8, run.length - 1] : run } : flags
    steps = [0, 1].map { |axis| [0, *points.map { |point| point[axis] }].each_cons(2).map { |one, other| other - one }.pack("s>*") }
    [contours.length, *bounds].pack("s>5") + ends.pack("n*") + "\0\0".b + flags.pack("C*") + steps.join
  end

  # The letters from "A" on have the given glyphs. The number of units is the size of the font divided by `scale`.
  def load_glyphs(*glyphs, bearings: nil, scale: 1, units: 1024, antialias: false, **tables)
    glyphs = glyphs.map { |glyph| glyph.bytesize.odd? ? "#{glyph}\0".b : glyph }
    starts = glyphs.each_with_object([0, 0]) { |glyph, all| all << all.last + glyph.bytesize }
    bearings ||= glyphs.map { |glyph| glyph.unpack("x2s>")[0] unless glyph.empty? }.map(&:to_i)
    hmtx = [500, 0, *bearings.flat_map { |bearing| [500, bearing] }].pack("ns>" * (bearings.length + 1))
    head = "\0".b * 18 + [units].pack("n") + "\0".b * 30 + [1, 0].pack("n2")
    load_font(glyph_count: glyphs.length + 1, loca: starts.pack("N*"), glyf: glyphs.join, hmtx: hmtx, head: head, size: units * scale, antialias: antialias, **tables)
  end

  def rows(glyph) = glyph.alpha.bytes.each_slice(glyph.width).to_a

  def contours(font, character = "A") = font.glyph(character).contours

  # A font whose letters from "a" on have random pixels.
  def random_font(sizes, advance: nil, kinds: (0..255))
    glyphs = sizes.each_with_index.to_h do |(width, height, left, top), index|
      alpha = Array.new(width * height) { random.rand(kinds) }.pack("C*")
      [97 + index, Glyphic::Glyph.new(width: width, height: height, bearing_x: left || 0, bearing_y: top || height, advance: advance || width + 1, alpha: alpha)]
    end
    Glyphic::Font.new(glyphs, line_height: 12, ascent: 9, descent: 3)
  end

  describe "with outlines of a TrueType font" do
    # Points between two that lie off the outline, and then many points on each curve.
    def smooth(contour)
      full = contour.zip(contour.rotate).flat_map { |(x, y, off), (right, below, off_too)| off && off_too ? [[x, y, off], [(x + right) / 2.0, (y + below) / 2.0]] : [[x, y, off]] }
      full = full.rotate(full.index { |_, _, off| !off })
      points = full.zip(full.rotate, full.rotate(2)).flat_map do |(x, y, off), (xb, yb, control), (xc, yc)|
        next [] if off
        next [[x, y]] unless control

        (0...400).map { |step| (step / 400.0).then { |t| [(1 - t)**2 * x + 2 * t * (1 - t) * xb + t * t * xc, (1 - t)**2 * y + 2 * t * (1 - t) * yb + t * t * yc] } }
      end
      points.map { |x, y| [x, -y] }
    end

    def measures(points)
      pairs = points.zip(points.rotate)
      [pairs.sum { |(x, y), (right, below)| Math.hypot(right - x, below - y) }, pairs.sum { |(x, y), (right, below)| (x * below) - (right * y) } / 2]
    end

    it "follows all lines and curves once, wherever a contour starts" do
      shape = [[0, 0], [300, 40], [420, 200, true], [500, 330], [480, 500, true], [200, 620, true], [150, 400], [60, 380], [-90, 200, true]]
      # All points of the second one lie off the outline.
      [shape, [[0, 0, true], [400, 0, true], [500, 300, true], [0, 400, true]]].each do |contour|
        contour.each_index do |start|
          [false, true].each do |repeat|
            drawn = contours(load_glyphs(simple_glyph(contour.rotate(start), repeat: repeat)))
            expect(drawn.length).to eq(1)
            length, area = measures(drawn[0])
            wanted_length, wanted_area = measures(smooth(contour))
            expect([length, area]).to match([be_within(1).of(wanted_length), be_within(wanted_area.abs * 0.001).of(wanted_area)]), start.to_s
          end
        end
      end
    end

    it "leaves out contours without an area" do
      square = [[0, 0], [0, 100], [100, 100], [100, 0]]
      expect(contours(load_glyphs(simple_glyph([[5, 5], [50, 50]], square))).length).to eq(1)
    end

    it "gives lines at least one pixel, and spaces no size" do
      [false, true].each do |antialias|
        font = load_glyphs(simple_glyph([[0, 100], [300, 100]]), simple_glyph([[100, 0], [100, 300]]), "", antialias: antialias)
        expect(%w[A B].map { |character| font.glyph(character).to_h.values_at(:width, :height) }).to eq([[300, 1], [1, 300]])
        expect(font.glyph("C").to_h.values_at(:advance, :width, :height, :bearing_x, :bearing_y)).to eq([500, 0, 0, 0, 0])
      end
    end

    it "covers a pixel if its center is inside, on the left, or at the top of the outline" do
      # The lower half is four pixels wide, and the edges of the upper half go through the centers of pixels.
      step = simple_glyph([[0, 0], [0, 20], [5, 20], [5, 40], [25, 40], [25, 20], [40, 20], [40, 0]])
      expect(rows(load_glyphs(step, scale: 0.1, units: 100).glyph("A"))).to eq([[255, 255, 0, 0]] * 2 + [[255] * 4] * 2)
      # The corners on both sides lie on the center of a row.
      hexagon = simple_glyph([[0, 25], [20, 50], [40, 50], [60, 25], [40, 0], [20, 0]])
      expect(rows(load_glyphs(hexagon, scale: 0.1, units: 100).glyph("A"))[2]).to eq([255] * 6)
    end

    it "has the same shape at a size far above the grid of the font" do
      shape = [[0, 0], [2, 12], [9, 12], [7, 5], [14, 4], [14, 0]]
      [false, true].each do |antialias|
        large = load_glyphs(simple_glyph(shape), scale: 4, units: 16, antialias: antialias)
        same = load_glyphs(simple_glyph(shape.map { |point| point.map { |value| value * 4 } }), units: 64, antialias: antialias)
        expect(rows(large.glyph("A"))).to eq(rows(same.glyph("A")))
        expect(large.glyph("A").advance).to eq(2000)
      end
    end

    it "places a composite glyph by the bearing of the part that says so" do
      square = simple_glyph([[0, 0], [0, 100], [100, 100], [100, 0]])
      composite = ->(flags) { [-1, 0, 0, 0, 0].pack("s>5") + [flags, 1, 0, 0].pack("n2s>2") }
      # The offsets are whole words, and flag 512 names the part.
      font = load_glyphs(square, composite.call(3), composite.call(3 | 512), bearings: [30, 70, 90])
      expect(%w[A B C].map { |character| font.glyph(character).bearing_x }).to eq([30, 70, 30])
    end

    it "joins the parts of a glyph at points of parts that were moved, turned, and joined before" do
      shape = [[0, 0], [0, 100], [60, 140, true], [130, 100], [100, 0]]
      half = 8192
      parts = [
        # Moved by a distance.
        [[2 | 32 | 1, 1, 50, 70], []],
        # The point 4 of this turned one meets the point 3 of the first.
        [[128 | 32, 1, 3, 4], [half, half, -half, half]],
        # The point 2 of this one meets the point 1 of the second, which is number 6.
        [[0, 1, 6, 2], []]
      ]
      data = parts.map { |(flags, index, *numbers), turn| [flags, index].pack("n2") + numbers.pack(flags.anybits?(1) ? "s>2" : "C2") + turn.pack("s>*") }.join
      font = load_glyphs(simple_glyph(shape), [-1, 0, 0, 0, 0].pack("s>5") + data, bearings: [0, 0])
      plain = shape.map { |x, y, _| [x, y] }
      first = plain.map { |x, y| [x + 50, y + 70] }
      turned = plain.map { |x, y| [(x - y) / 2.0, (x + y) / 2.0] }
      second = turned.map { |x, y| [x + first[3][0] - turned[4][0], y + first[3][1] - turned[4][1]] }
      third = plain.map { |x, y| [x + second[1][0] - plain[2][0], y + second[1][1] - plain[2][1]] }
      corners = [first, second, third].map { |points| points.values_at(0, 1, 3, 4) }
      drawn = contours(font, "B")
      expect(drawn.length).to eq(3)
      # The bearing of the glyph moves all of them in the same way.
      left = drawn[0][0][0] - corners[0][0][0]
      corners.zip(drawn).each do |wanted, points|
        wanted.each { |x, y| expect(points.map { |right, below| Math.hypot(right - left - x, below + y) }.min).to be < 0.01 }
      end
    end

    it "refuses damaged tables with a reason" do
      expect { load_glyphs([2, 0, 0, 9, 9, 1, 1, 0].pack("n8") + "\0".b * 20).glyph("A") }.to raise_error(Glyphic::UnsupportedError, "invalid TrueType contour end points")
      expect { load_font(glyf: nil, loca: nil) }.to raise_error(Glyphic::UnsupportedError)
      file = lambda do |bytes, index = 0|
        Dir.mktmpdir do |directory|
          path = File.join(directory, "font.ttf")
          File.binwrite(path, bytes)
          Glyphic.load(path, index: index)
        end
      end
      entry = ->(offset, length) { "\0\1\0\0".b + [1, 0, 0, 0].pack("n4") + ["head", 0, offset, length].pack("a4N3") }
      [entry.call(999, 0), entry.call(28, 1), entry.call(20, 9)].each { |bytes| expect { file.call(bytes) }.to raise_error(Glyphic::UnsupportedError, "invalid TrueType table data") }
      collection = "ttcf".b + [0x10000, 3, 24, 24, 24].pack("N5")
      expect { file.call(collection) }.to raise_error(Glyphic::UnsupportedError, "invalid TrueType table directory")
      expect { file.call(collection + "\0\1\0\0".b + [1, 0, 0, 0].pack("n4") + "head") }.to raise_error(Glyphic::UnsupportedError, "invalid TrueType table directory")
      expect { file.call(collection[0...-1]) }.to raise_error(Glyphic::UnsupportedError, "invalid TrueType collection")
      expect { file.call(collection, 3) }.to raise_error(ArgumentError, "font index must be between 0 and 2")
    end

    it "is 16 pixels high without a size" do
      expect(load_font(size: nil).glyph("A").advance).to eq((500 * 16 / 1024.0).round)
    end
  end

  describe "at the edges of an image" do
    let(:font) { random_font([[5, 7], [4, 9, -1, 8], [6, 6, 2, 5], [1, 1, 0, 9]]) }

    it "shows the same part of a text as a larger image" do
      [{}, { outline: "#00ff00", outline_width: 2 }, { angle: 30 }, { angle: 200, outline: "#00ff00" }, { underline: true }].each do |options|
        [[-9, 3], [12, 3], [3, -6], [3, 9], [-20, -9], [-60, 4], [40, 4], [4, 40], [4, -40]].each do |x, y|
          small = Tessel::Image.new(20, 14, fill: "#203040")
          large = Tessel::Image.new(220, 214, fill: "#203040")
          font.draw(small, x, y, "abcdab", color: "#ff0000a0", **options)
          font.draw(large, x + 100, y + 100, "abcdab", color: "#ff0000a0", **options)
          expect(small == large.crop(100, 100, 20, 14)).to be(true), [options, x, y].inspect
        end
      end
    end

    it "mixes the four nearest pixels of a turned glyph" do
      glyph = font.glyph("a")
      { 30 => [30, 25], 77.5 => [31, 30], -140 => [28, 27] }.each do |angle, (x, y)|
        image = Tessel::Image.new(60, 60)
        font.draw(image, x, y, "a", color: "#ffffff", angle: angle)
        turn = angle * Math::PI / 180
        value = ->(column, row) { column.between?(0, 4) && row.between?(0, 6) ? glyph.alpha.getbyte(row * 5 + column) : 0 }
        wanted = (0...60).flat_map do |row|
          (0...60).map do |column|
            right, down = column + 0.5 - x, row + 0.5 - y
            # The top of the glyph lies two pixels below the top of the line.
            across = right * Math.cos(turn) + down * Math.sin(turn) - 0.5
            along = down * Math.cos(turn) - right * Math.sin(turn) - 2.5
            left, top = across.floor, along.floor
            [[left, 1 - (across - left)], [left + 1, across - left]].product([[top, 1 - (along - top)], [top + 1, along - top]]).sum { |(a, share), (b, part)| value.call(a, b) * share * part }.round
          end
        end
        expect(image.bytes.unpack("x3C" * 3600)).to eq(wanted), angle.to_s
      end
    end

    it "sets the pixels of other surfaces that are covered by a half or more" do
      surface = Class.new do
        attr_reader :pixels
        def width = 9
        def height = 12
        def get_pixel(*) = nil
        def set_pixel(x, y, color) = (@pixels ||= {})[[x, y]] = color
      end
      alpha = [0, 127, 128, 129, 1, 255]
      font = Glyphic::Font.new({ 97 => Glyphic::Glyph.new(width: 3, height: 2, bearing_x: 1, bearing_y: 4, advance: 4, alpha: alpha.pack("C*")) }, line_height: 8, ascent: 6)
      target = surface.new
      font.draw(target, 2, 1, "a", color: "#ff0000")
      expect(target.pixels).to eq([5, 3] => [255, 0, 0, 255], [3, 4] => [255, 0, 0, 255], [5, 4] => [255, 0, 0, 255])

      # A picture sets its own colors in the same way.
      picture = Tessel::Image.new(3, 2)
      colors = alpha.each_with_index.map { |value, index| [index * 40, 9, 200, value] }
      colors.each_with_index { |color, index| picture[index % 3, index / 3] = color }
      emoji = Glyphic::Glyph.new(width: 3, height: 2, bearing_x: 1, bearing_y: 4, advance: 4, alpha: alpha.pack("C*"), image: picture)
      target = surface.new
      Glyphic::Font.new({ 97 => emoji }, line_height: 8, ascent: 6).draw(target, 2, 1, "a")
      expect(target.pixels.transform_values { |color| Tessel::Color.pack(color).bytes }).to eq([5, 3] => colors[2], [3, 4] => colors[3], [5, 4] => colors[5])
    end

    it "keeps the colors of a turned and faded picture" do
      picture = Tessel::Image.new(4, 3)
      12.times { |index| picture[index % 4, index / 4] = [random.rand(256), random.rand(256), random.rand(256), [0, 60, 128, 255][index % 4]] }
      glyph = Glyphic::Glyph.new(width: 4, height: 3, bearing_x: 0, bearing_y: 3, advance: 5, alpha: "\xFF".b * 12, image: picture)
      font = Glyphic::Font.new({ 97 => glyph }, line_height: 3, ascent: 3)
      plain, turned, faded = [{}, { angle: 90 }, { color: "#ffffff80" }].map { |options| Tessel::Image.new(20, 20).tap { |image| font.draw(image, 8, 8, "a", **options) } }
      12.times do |index|
        x, y = index % 4, index / 4
        color = plain[8 + x, 8 + y]
        expect(color).to eq(picture[x, y][3].zero? ? [0, 0, 0, 0] : picture[x, y])
        expect(turned[7 - y, 8 + x].zip(color).map { |one, other| (one - other).abs }.max).to be <= (color[3] == 60 ? 5 : 2)
        expect(faded[8 + x, 8 + y]).to eq(color[3].zero? ? color : [*color.first(3), color[3] * 128 / 255])
      end
      expect(turned.bytes.unpack("x3C" * 400).sum).to eq(plain.bytes.unpack("x3C" * 400).sum)
    end

    it "draws a line below the text that grows with the font" do
      glyph = Glyphic::Glyph.new(width: 0, height: 0, bearing_x: 0, bearing_y: 0, advance: 10, alpha: "")
      heights = [9, 26, 27, 60].map do |line_height|
        image = Tessel::Image.new(30, 90)
        Glyphic::Font.new({ 97 => glyph }, line_height: line_height, ascent: line_height).draw(image, 5, 0, "aa", underline: true)
        covered = image.bytes.unpack("x3C" * 2700).each_slice(30).select { |row| row.any?(&:positive?) }
        expect(covered.uniq).to eq([[0] * 5 + [255] * 20 + [0] * 5])
        covered.length
      end
      expect(heights).to eq([1, 1, 2, 3])
    end
  end

  describe "in lines" do
    # Pairs of letters with a distance of their own, in a font with letters that are 500 pixels wide.
    def kerned(pairs, **tables)
      pairs = pairs.sort.map { |(left, right), move| [left.ord - 64, right.ord - 64, move] }
      load_font(glyph_count: 60, kern: [0, 1, 0, 14 + pairs.length * 6, 1, pairs.length, 0, 0, 0].pack("n9") + pairs.flatten.pack("n2s>" * pairs.length), **tables)
    end

    def lines(text, font, **options) = Glyphic::Layout.lines(text, font, **options)

    it "counts the distance of the letters where a line could break" do
      font = kerned({ %w[B C] => -100, %w[A C] => 300, %w[B D] => 300 })
      expect(lines("ABC", font, width: 1400, wrap: :char)).to eq(["ABC"])
      expect(lines("ABCD", font, width: 1399, wrap: :char)).to eq(%w[AB CD])
      # A line can also break beside a character of another script.
      wide = kerned({}, cmap: [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 40, 0, 2, 65, 122, 1, 0x3042, 0x3042, 2].pack("n2N9"))
      expect(lines("Aあ B", wide, width: 1000, wrap: :word)).to eq(["Aあ", "B"])
      hyphen = kerned({ ["o", "p"] => -100, ["n", "p"] => 300, ["o", "q"] => 300 }, cmap: [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 40, 0, 2, 45, 45, 47, 65, 122, 1].pack("n2N9"))
      expect(lines("n-pq", hyphen, width: 1900, wrap: :word)).to eq(["n-pq"])
      expect(lines("n-pq", hyphen, width: 1899, wrap: :word)).to eq(["n-", "pq"])
    end

    it "keeps empty lines at the end, and no spaces before the dots of a cut text" do
      font = load_font
      expect(lines("A\n\n", font)).to eq(["A", "", ""])
      expect(lines("A  \nB", font, max_lines: 1)).to eq(["A..."])
    end

    it "balances a text that needs exactly the lines that it may have" do
      font = load_font
      text = "A A A A A A A"
      expect(lines(text, font, width: 5600, wrap: :word)).to eq(["A A A A A A", "A"])
      [nil, 2].each { |count| expect(lines(text, font, width: 5600, wrap: :word, balance: true, max_lines: count)).to eq(["A A A A", "A A A"]) }
    end

    it "does not push the words of a line together that is too long" do
      font = random_font([[5, 7], [4, 7]])
      boxes = %w[left justify].map do |align|
        image = Tessel::Image.new(60, 40)
        # The spaces at the start belong to the line too.
        font.draw_text_box(image, x: 0, y: 0, width: 10, text: "a\u00A0b\u00A0a b", align: align)
        image
      end
      expect(boxes[0] == boxes[1]).to be(true)
      expect(Glyphic::Layout.stretch("   ", font, 99)).to be_nil
      expect(Glyphic::Layout.stretch("a b", font, font.text_width("a b"))).to be_nil
    end

    it "has no distance between characters of different fonts" do
      chain = Glyphic::Chain.new(kerned({ %w[A B] => -100 }), random_font([[5, 7]]))
      expect([chain.kerning("A", "B"), chain.kerning("A", "a"), chain.kerning("a", "A"), chain.kerning("☃", "A"), chain.kerning("☃", "☃")]).to eq([-100, 0, 0, 0, 0])
    end

    it "puts marks of another width in the middle of a letter" do
      glyph = ->(width) { Glyphic::Glyph.new(width: width, height: 1, bearing_x: 0, bearing_y: 1, advance: 8, alpha: "\xFF".b * width) }
      font = Glyphic::Font.new({ 0x5D0 => glyph.call(7), 0x5B8 => glyph.call(3), 0x5B0 => glyph.call(9) }, line_height: 4, ascent: 2)
      { "\u05B8" => [2, 3], "\u05B0" => [-1, 9] }.each do |mark, (start, width)|
        target = Glyphic::Contours.new
        font.draw(target, 10, 0, "\u05D0#{mark}")
        expect(target.to_a.map { |points| points.map(&:first).minmax }).to eq([[10, 17], [10 + start, 10 + start + width]])
      end
    end
  end

  it "stands in the middle of columns, which lie next to each other from the right to the left" do
    font = load_glyphs(simple_glyph([[20, 0], [20, 400], [320, 400], [320, 0]]), size: 1024)
    # Characters of the font as wide ones, so that they stand upright.
    wide = Glyphic::Font.new({ 0x3042 => font.glyph("A"), 0x3044 => font.glyph("A") }, line_height: 1024, ascent: 800)
    places = lambda do |text, **options|
      target = Glyphic::Contours.new
      wide.draw_vertical(target, 5000, 100, text, **options)
      target.to_a.map { |points| points.transpose.map(&:min) }
    end
    one = places.call("あ")[0]
    expect(one[0]).to eq(5000 - 512 - 250 + 20)
    two = places.call("ああ\nあ", line_spacing: 2)
    advance = two[1][1] - two[0][1]
    expect(two).to eq([one, [one[0], one[1] + advance], [one[0] - 2048, one[1]]])
    { top: 0, middle: 1, bottom: 2 }.each { |align, half| expect(places.call("ああ\nあ", align: align)[2][1]).to eq(one[1] + advance * half / 2) }
  end

  it "takes the height of a pixel font from its glyphs only if the font names none" do
    { [4, 6] => [10, 4], [1, 0] => [1, 1], [0, 0] => [5, 3], [0, -3] => [5, 3] }.each do |(ascent, descent), wanted|
      font = Glyphic::BDF.load(<<~BDF)
        STARTFONT 2.1
        FONT_ASCENT #{ascent}
        FONT_DESCENT #{descent}
        STARTCHAR A
        ENCODING 65
        DWIDTH 8 0
        BBX 8 5 0 -2
        BITMAP
        FF
        FF
        FF
        FF
        FF
        ENDCHAR
        ENDFONT
      BDF
      expect([font.line_height, font.ascent]).to eq(wanted)
    end
  end
end
