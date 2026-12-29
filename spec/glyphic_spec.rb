# frozen_string_literal: true

require "open3"
require "tmpdir"

RSpec.describe Glyphic do
  it "explains arguments of draw in the wrong order" do
    image = Tessel::Image.new(20, 20)
    expect { Glyphic.default.draw(image, "Hi", 2, 3) }.to raise_error(ArgumentError, 'draw needs an image, x, y, and a text, got "Hi" as x')
  end

  it "catches all of its errors by their base class" do
    [Glyphic::UnsupportedError].each do |kind|
      caught = begin
        raise kind, "message"
      rescue Glyphic::Error => error
        error
      end
      expect(caught).to be_a(kind).and be_a(ArgumentError)
    end
    expect(Glyphic::Error === ArgumentError.new).to be(false)
  end

  it "has a version number" do
    expect(Glyphic::VERSION).not_to be nil
  end

  it "describes a font without its glyphs" do
    expect(Glyphic.default.inspect).to eq("#<Glyphic::Font line_height=#{Glyphic.default.line_height}>")
  end

  it "draws text on a Tessel image" do
    image = Tessel::Image.new(80, 20)
    Glyphic.default.draw(image, 2, 2, "A0", color: "#ffffff")

    expect(image.bytes.bytes.any?(&:positive?)).to be(true)
  end

  it "loads BDF glyphs" do
    bdf = <<~BDF
      STARTFONT 2.1
      FONT_ASCENT 7
      FONT_DESCENT 2
      STARTCHAR A
      ENCODING 65
      DWIDTH 6 0
      BBX 3 3 0 0
      BITMAP
      E0
      A0
      E0
      ENDCHAR
      ENDFONT
    BDF
    path = File.join(Dir.tmpdir, "glyphic-test.bdf")
    File.write(path, bdf)

    font = Glyphic.load(path)

    expect(font.glyph?("A")).to be(true)
    expect(font.glyph("A").width).to eq(3)
  end

  it "measures the glyphs of BDF fonts without a height" do
    glyph = ->(code, bounds) { "STARTCHAR #{code}\nENCODING #{code}\nDWIDTH 6 0\nBBX #{bounds}\nBITMAP\nE0\nE0\nE0\nENDCHAR\n" }
    glyphs = glyph.call(65, "3 3 0 4") + glyph.call(66, "3 3 0 -2")
    ["", "FONT_ASCENT 0\nFONT_DESCENT 0\n"].each do |height|
      font = Glyphic::BDF.load("STARTFONT 2.1\n#{height}#{glyphs}ENDFONT\n")
      expect([font.line_height, font.ascent, font.descent]).to eq([9, 7, 2])
    end
    expect(Glyphic::BDF.load("STARTFONT 2.1\nENDFONT\n").line_height).to eq(0)
  end

  it "rejects incomplete BDF glyphs" do
    bdf = <<~BDF
      STARTFONT 2.1
      FONT_ASCENT 7
      STARTCHAR A
      ENCODING 65
      DWIDTH 6 0
      BBX 3 2 0 0
      BITMAP
      E0
      A0
      ENDCHAR
      ENDFONT
    BDF
    ["BBX 3 2 0 0\n", "BITMAP\n", "A0\n", "DWIDTH 6 0\n", "ENDCHAR\n"].each do |line|
      source = bdf.sub(line, "")
      expect { Glyphic::BDF.load(source) }.to raise_error(Glyphic::UnsupportedError, /invalid BDF glyph/)
    end
  end

  it "reports skipped BDF glyphs" do
    bdf = <<~BDF
      STARTFONT 2.1
      FONT_ASCENT 7
      FONT_DESCENT 2
      STARTCHAR missing
      DWIDTH 6 0
      BBX 1 1 0 0
      BITMAP
      80
      ENDCHAR
      ENDFONT
    BDF

    expect(Glyphic::BDF.load(bdf).skipped_glyphs).to eq(1)
  end

  it "rejects truncated TrueType table directories and table data" do
    header = "\0\1\0\0".b
    table = header + [1, 0, 0, 0].pack("n4") + "head" + [0, 500, 4].pack("N3")
    Dir.mktmpdir do |directory|
      path = File.join(directory, "broken.ttf")
      [header, table].each do |bytes|
        File.binwrite(path, bytes)
        expect { Glyphic.load(path) }.to raise_error(Glyphic::UnsupportedError, /invalid TrueType/)
      end
    end
  end

  it "reads a font file again only after it changed" do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "font.ttf")
      File.binwrite(path, ttf)
      allow(File).to receive(:binread).and_call_original
      fonts = [8, 16].map { |size| Glyphic.load(path, size: size) }
      expect(fonts.map { |font| font.text_width("A") }).to eq([8, 16])
      expect(File).to have_received(:binread).with(path).once

      File.binwrite(path, ttf(hmtx: [512, 0].pack("n2") * 3, name: "longer"))
      expect(Glyphic.load(path, size: 16).text_width("A")).to eq(8)
      expect(fonts.last.text_width("A")).to eq(16)
    end
  end

  it "rejects empty required TrueType tables" do
    tags = %w[head hhea maxp hmtx loca glyf cmap]
    offset = 12 + tags.length * 16
    bytes = "\0\1\0\0".b + [tags.length, 0, 0, 0].pack("n4")
    tags.each { |tag| bytes << tag << [0, offset, 0].pack("N3") }

    Dir.mktmpdir do |directory|
      path = File.join(directory, "empty-tables.ttf")
      File.binwrite(path, bytes)
      expect { Glyphic.load(path) }.to raise_error(Glyphic::UnsupportedError, /invalid TrueType/)
    end
  end

  it "uses one alpha byte per glyph pixel when drawing" do
    bdf = <<~BDF
      STARTFONT 2.1
      FONT_ASCENT 3
      FONT_DESCENT 0
      STARTCHAR A
      ENCODING 65
      DWIDTH 3 0
      BBX 3 3 0 0
      BITMAP
      E0
      A0
      E0
      ENDCHAR
      ENDFONT
    BDF
    path = File.join(Dir.tmpdir, "glyphic-mask-test.bdf")
    File.write(path, bdf)
    image = Tessel::Image.new(3, 3)
    Glyphic.load(path).draw(image, 0, 0, "A", color: "#ff0000")
    expect(image[0, 0]).to eq([255, 0, 0, 255])
    expect(image[1, 1]).to eq([0, 0, 0, 0])
    expect(image[2, 2]).to eq([255, 0, 0, 255])
  end

  it "measures trailing newlines consistently across chained fonts" do
    font = Glyphic.default
    expect(Glyphic::Chain.new(font).measure("A\n")).to eq(font.measure("A\n"))
  end

  it "uses readable built in bitmap patterns" do
    font = Glyphic.default

    expect(font.glyph("C").alpha.bytes.each_slice(5).to_a).to eq(
      ["01111", "10000", "10000", "10000", "10000", "10000", "01111"].map { |row| row.chars.map { |bit| bit == "1" ? 255 : 0 } }
    )
    expect(font.glyph("0").alpha.bytes.count(&:positive?)).to be > font.glyph("1").alpha.bytes.count(&:positive?)
  end

  context "with an outline" do
    let(:dot) { Glyphic::Glyph.new(advance: 3, bearing_x: 1, bearing_y: 2, width: 1, height: 1, alpha: "\xFF".b) }
    let(:font) { Glyphic::Font.new({ 46 => dot }, line_height: 4, ascent: 3) }

    def picture(image)
      image.bytes.unpack("N*").map { |pixel| { 0 => ".", 0xff0000ff => "o", 0xffffffff => "#" }.fetch(pixel, "?") }.each_slice(image.width).map(&:join)
    end

    it "surrounds each glyph without covering its neighbors" do
      expect(picture(font.render("..", padding: 1, outline: "#ff0000"))).to eq(%w[........ .oooooo. .o#oo#o. .oooooo. ........ ........])
      expect(picture(Glyphic::Chain.new(font).render("..", padding: 1, outline: "#ff0000"))).to eq(picture(font.render("..", padding: 1, outline: "#ff0000")))
    end

    it "rounds the corners of a wide outline" do
      expect(picture(font.render(".", padding: 2, outline: "#ff0000", outline_width: 2))).to eq(%w[....... ..ooo.. .ooooo. .oo#oo. .ooooo. ..ooo.. ....... .......])
    end

    it "draws the outlines of all lines below the text" do
      image = Tessel::Image.new(3, 5)
      font.draw_text_box(image, x: 0, y: 0, width: 3, text: ".\n.", line_spacing: 0.25, outline: "#ff0000")

      expect(picture(image)).to eq(%w[ooo o#o o#o ooo ...])
    end

    it "blends a translucent outline once where glyphs overlap" do
      image = Tessel::Image.new(8, 5, fill: "#000000")
      narrow = Glyphic::Glyph.new(**dot.to_h, advance: 2)
      Glyphic::Font.new({ 46 => narrow }, line_height: 4, ascent: 3).draw(image, 0, 0, "..", outline: "#ff000080")

      expect(Array.new(5) { |x| image[x, 0] }.uniq).to eq([[128, 0, 0, 255]])
    end

    it "underlines every line from its first to its last advance" do
      expect(picture(font.render("..\n.", underline: true, outline: "#ff0000", padding: 1))).to eq(
        %w[........ .oooooo. .o#oo#o. .oooooo. oooooooo o######o oo#ooooo .ooo.... ooooo... o###o...]
      )
      image = Tessel::Image.new(8, 9)
      font.draw_text_box(image, x: 1, y: 0, width: 6, text: "..\n.", align: :right, underline: true)
      expect(picture(image)).to eq(%w[........ ..#..#.. ........ ........ .######. .....#.. ........ ........ ....###.])
      expect(font.render("", underline: true).width).to eq(0)
    end

    it "clips to the image and draws on pixel surfaces" do
      image = Tessel::Image.new(2, 2)
      font.draw(image, -2, -2, ".", outline: "#ff0000")
      font.draw(image, 5_000_000_000, 0, ".", outline: "#ff0000")
      expect(picture(image)).to eq(%w[o. ..])

      surface = Struct.new(:width, :height, :pixels) do
        def get_pixel(x, y) = pixels[[x, y]]
        def set_pixel(x, y, color) = pixels[[x, y]] = color
      end.new(3, 3, {})
      font.draw(surface, 0, 0, ".", outline: "#ff0000")
      expect(surface.pixels.values.tally).to eq([255, 0, 0, 255] => 8, [255, 255, 255, 255] => 1)
    end

    it "rejects a width that is not a positive integer" do
      [0, -1, 1.5].each do |width|
        expect { font.draw(Tessel::Image.new(3, 3), 0, 0, ".", outline: "#ff0000", outline_width: width) }.to raise_error(ArgumentError, /outline_width/)
      end
    end
  end

  it "draws the letters of European languages and common signs with the built-in font" do
    font = Glyphic.default
    letters = "ÀÁÂÃÄÅÆÇÈÉÊËÌÍÎÏÐÑÒÓÔÕÖØÙÚÛÜÝÞßàáâãäåæçèéêëìíîïðñòóôõöøùúûüýþÿ" \
              "ĀāĂăĄąĆćĈĉĊċČčĎďĐđĒēĔĕĖėĘęĚěĜĝĞğĠġĢģĤĥĨĩĪīĬĭĮįİıĴĵĶķĹĺĻļĽľŁłŃńŅņŇň" \
              "ŌōŎŏŐőŒœŔŕŖŗŘřŚśŜŝŞşŠšŢţŤťŨũŪūŬŭŮůŰűŲųŴŵŶŷŸŹźŻżŽžȘșȚțẞ"
    signs = "\u00A0¡¢£¥§©«®°±²³µ·¹»½¿×÷‐–—‘’‚“”„•…‹›€←↑→↓−≤≥"
    expect((letters + signs).chars.reject { |character| font.glyph?(character) }).to be_empty
    expect((letters + signs).chars.map { |character| font.glyph(character) }).to all(have_attributes(width: 5, bearing_y: 7, height: be_between(7, 8)))
    rows = ->(character) { font.glyph(character).alpha.unpack("C*").each_slice(5).map { |row| row.map { |alpha| alpha.zero? ? "." : "#" }.join } }
    expect(rows.call("é")).to eq(%w[...#. ..#.. .###. #...# ##### #.... .###.])
    expect(rows.call("e\u0301".unicode_normalize)).to eq(rows.call("é"))
    expect(font.glyph("é").runs.first(4)).to eq([[3, 3, 0], [2, 2, 1], [1, 3, 2], [0, 0, 3]])
    expect(rows.call("Ç")).to eq([*rows.call("C"), "..#.."])
    # A capital letter gives up two of its rows for the accent.
    expect(rows.call("É")).to eq(%w[...#. ..#.. ##### #.... ####. #.... #####])
    expect(rows.call("Ñ").drop(2)).to eq(%w[#...# ##..# #.#.# #..## #...#])
  end

  it "breaks a line after a hyphen or a slash between letters, but not in dates, options, and numbers" do
    lines = ->(text, columns) { Glyphic::Layout.lines(text, Glyphic.default, width: columns * 6, wrap: :word) }
    expect(lines.call("a well-known and/or thing", 7)).to eq(["a well-", "known", "and/or", "thing"])
    expect(lines.call("a well-known and/or thing", 5)).to eq(["a", "well-", "known", "and/", "or", "thing"])
    expect(lines.call("on 2026-12-26 use --mock 1/2", 5)).to eq(["on", "2026-12-26", "use", "--mock", "1/2"])
  end

  it "draws white text by default through a font chain" do
    direct, chained = Array.new(2) { Tessel::Image.new(20, 12) }
    Glyphic.default.draw(direct, 1, 1, "Ab")
    Glyphic::Chain.new(Glyphic.default).draw(chained, 1, 1, "Ab")

    expect(chained.bytes).to eq(direct.bytes)
  end

  it "wraps words and renders chained fonts" do
    font = Glyphic.default
    lines = Glyphic::Layout.lines("AAAA BBBB", font, width: 20, wrap: :word)
    expect(lines).to eq(["AAAA", "BBBB"])

    image = Glyphic::Chain.new(font).render("A")
    expect(image.width).to be > 0
  end

  it "rasterizes composite TrueType glyphs" do
    simple = [1, 0, 0, 10, 10].pack("s>5") + [2, 0, 49, 51, 39, 10, 10, 10].pack("n2C6")
    composite = [-1, 0, 0, 20, 10].pack("s>5") + [35, 0, 0, 0, 3, 0, 10, 0].pack("n2s>2n2s>2")
    font = Glyphic::TrueType::Font.allocate
    font.instance_variable_set(:@reader, Glyphic::TrueType::Reader.allocate)
    font.instance_variable_set(:@size, 10.0)
    font.instance_variable_set(:@units_per_em, 10)
    font.instance_variable_set(:@metric_count, 1)
    font.instance_variable_set(:@hmtx, [10, 0].pack("n2"))
    font.instance_variable_set(:@loca_format, 1)
    font.instance_variable_set(:@loca, [0, simple.bytesize, simple.bytesize + composite.bytesize].pack("N3"))
    font.instance_variable_set(:@glyf, simple + composite)

    glyph = font.send(:build_glyph, 1)

    expect(glyph.width).to eq(20)
    expect(glyph.height).to eq(10)
    expect(glyph.alpha.bytes.count(&:positive?)).to be > 0
  end

  it "draws the shape that a TrueType font has for missing characters" do
    square = ttf_square
    font = load_ttf(size: 16, loca: Array.new(4) { |index| index * square.bytesize }.pack("N4"), glyf: square * 3)

    expect(font.glyph("日").height).to be_positive
    expect(font.glyph("日")).to equal(font.glyph("日"))
    expect(["\u3000", "\u0007"].map { |character| font.glyph(character).height }).to eq([0, 0])
  end

  it "keeps the thin lines of the box for missing characters" do
    # A line that is a third of a pixel high and lies between the centers of two rows.
    line = [1, 0, 0, 1024, 20].pack("s>5") + [3, 0].pack("n2") + [1, 1, 1, 1].pack("C4") + [0, 1024, 0, -1024, 0, 0, 20, 0].pack("s>8")
    font = load_ttf(size: 16, loca: Array.new(4) { |index| index * line.bytesize }.pack("N4"), glyf: line * 3)

    expect(font.glyph("日").alpha.bytes.uniq).to eq([255])
  end

  it "applies TrueType kerning in layout measurements" do
    font = Glyphic::TrueType::Font.allocate
    font.instance_variable_set(:@cmap, { 65 => 1, 86 => 2 })
    font.instance_variable_set(:@kern, { [1, 2] => -2 })
    font.instance_variable_set(:@size, 10.0)
    font.instance_variable_set(:@units_per_em, 10)
    font.instance_variable_set(:@glyph_cache, {})
    expect(font.kerning("A", "V")).to eq(-2.0)
  end

  it "flattens quadratic TrueType contours" do
    font = Glyphic::TrueType::Font.allocate
    font.instance_variable_set(:@size, 10.0)
    font.instance_variable_set(:@units_per_em, 10)

    points, ends = font.send(:flatten_contours, [[0, 0], [5, 10], [10, 0]], [1, 0, 1], [2])

    expect(points.length).to be > 3
    expect(ends).to eq([points.length - 1])
  end

  it "uses the nonzero winding rule for overlapping contours" do
    font = Glyphic::TrueType::Font.allocate
    alpha = font.send(
      :rasterize,
      [[0, 0], [10, 0], [10, 10], [0, 10], [3, 3], [7, 3], [7, 7], [3, 7]],
      [3, 7], 0, 0, 10, 10, 10, 10, 1.0
    )

    expect(alpha.getbyte(5 * 10 + 5)).to eq(255)
  end

  it "applies horizontal kerning pairs from a kern table" do
    pairs = [[1, 2, -512]]
    subtable = [0, 14 + pairs.length * 6, 1, pairs.length, 0, 0, 0].pack("n7") + pairs.flatten.pack("n2s>")
    font = load_ttf(kern: [0, 1].pack("n2") + subtable)

    expect(font.kerning("A", "B")).to eq(-5.0)
    expect(font.measure("AB")).to eq([15, 10])
  end

  it "applies horizontal kerning pairs from an Apple kern table" do
    subtable = [20, 0, 0, 1, 0, 0, 0, 1, 2, -512].pack("Nn8s>")

    expect(load_ttf(kern: [0x10000, 1].pack("N2") + subtable).kerning("A", "B")).to eq(-5.0)
    expect(load_ttf(kern: [0x10000, 1].pack("N2") + subtable.sub("\0\0\0\x14\0".b, "\0\0\0\x14\x80".b)).kerning("A", "B")).to eq(0)
  end

  it "applies kerning pairs from a GPOS table instead of the kern table" do
    kern = [0, 1, 0, 20, 1, 1, 0, 0, 0, 1, 2].pack("n11") + [-1024].pack("s>")
    font = load_ttf(kern: kern, GPOS: gpos([2, glyph_pairs]))

    expect(font.kerning("A", "B")).to eq(-5.0)
    expect(font.kerning("B", "A")).to eq(0)
    expect(font.kerning("A", "?")).to eq(0)
    expect(font.measure("AB")).to eq([15, 10])
    # Without a feature for kerning, the older table counts.
    expect(load_ttf(kern: kern, GPOS: gpos([2, glyph_pairs]).sub("kern", "mark")).kerning("A", "B")).to eq(-10)
  end

  it "applies kerning between glyph classes in a GPOS extension lookup" do
    coverage = [2, 1, 1, 2, 0].pack("n5")
    classes = [1, 2, 1, 1].pack("n4")
    pairs = [2, 24, 4, 0, 34, 34, 2, 2].pack("n8") + [0, 0, -256, 128].pack("s>4") + coverage + classes
    font = load_ttf(GPOS: gpos([9, [1, 2, 8].pack("n2N") + pairs]))

    expect(%w[AA AB BA BB].map { |pair| font.kerning(*pair.chars) }).to eq([0, 0, -2.5, 1.25])
  end

  it "draws fonts with damaged kerning tables without kerning" do
    table = gpos([2, glyph_pairs])

    (0..table.bytesize - 3).each do |length|
      expect(load_ttf(GPOS: table.byteslice(0, length)).kerning("A", "B")).to eq(0)
    end
    expect(load_ttf(kern: [0x10000, 0xffff_ffff, 0, 0, 0, 0, 0, 0].pack("N3n5")).text_width("AB")).to eq(20)
  end

  it "wraps by character" do
    expect(Glyphic::Layout.lines("AAAABB\nC", Glyphic.default, width: 12, wrap: :char)).to eq(%w[AA AA BB C])
  end

  it "has a distinct built-in glyph for every printable ASCII symbol" do
    symbols = [*" ".."~"]

    expect(symbols.map { |symbol| Glyphic.default.glyph?(symbol) }).to all(be(true))
    expect(%w[g x].map { |letter| Glyphic.default.glyph(letter).height }).to eq([8, 7])
    expect(symbols.map { |symbol| Glyphic.default.glyph(symbol).alpha }.uniq.length).to eq(symbols.length)
  end

  it "leaves text unwrapped in a text box without a wrap mode" do
    image = Tessel::Image.new(30, 9)
    expected = Glyphic.default.draw(Tessel::Image.new(30, 9), 0, 0, "AB CD")

    Glyphic.default.draw_text_box(image, x: 0, y: 0, width: 12, text: "AB CD", wrap: nil)

    expect(image.bytes).to eq(expected.bytes)
  end

  it "wraps Japanese text between characters but keeps punctuation with its neighbor" do
    font = Glyphic::Font.new({}, line_height: 2, ascent: 2)
    wrap = ->(text, width) { Glyphic::Layout.lines(text, font, width: width, wrap: :word) }

    expect(wrap.call("今日は、「晴れ」です。", 4)).to eq(%w[今日は、 「晴れ」 です。])
    expect(wrap.call("今日は、晴れ", 3)).to eq(%w[今日 は、晴 れ])
    expect(wrap.call("Rubyで描く word", 5)).to eq(["Rubyで", "描く", "word"])
  end

  it "keeps half-width and quotation marks off the start of a line in Japanese text" do
    font = Glyphic.default
    wrap = ->(text, width) { Glyphic::Layout.lines(text, font, width: width * 6, wrap: :word) }
    expect(wrap.call("すごい!本当?", 3)).to eq(%w[すご い!本 当?])
    expect(wrap.call("値は“高い”です", 3)).to eq(%w[値は “高 い”で す])
  end

  it "measures a paragraph as draw_text_box draws it" do
    font = Glyphic.default
    text = "HHH HHH HHH HHH\nHH"
    [font, Glyphic::Chain.new(font)].each do |renderer|
      expect(renderer.measure(text, width: 42)).to eq([42, 27])
      expect(renderer.measure(text, width: 30, wrap: :char, line_spacing: 1.5)).to eq([30, 50])

      image = Tessel::Image.new(60, 60)
      renderer.draw_text_box(image, x: 0, y: 0, width: 42, text: text, line_spacing: 1.5)
      height = renderer.measure(text, width: 42, line_spacing: 1.5).last
      drawn = (0...60).select { |y| (0...60).any? { |x| image[x, y].last.positive? } }
      expect(drawn.last).to eq(height - 1 - (font.line_height - 7))
    end
    expect(font.measure("", width: 42)).to eq([0, 0])
  end

  it "cuts text after a number of lines" do
    text = "one two three four five"
    letters = described_class.default
    font = described_class::Font.new((" ".."z").to_h { |character| [character.ord, letters.glyph(character)] }, line_height: 9, ascent: 7)

    expect(described_class::Layout.lines(text, letters, width: 48, wrap: :word, max_lines: 2)).to eq(["one two", "three…"])
    expect(described_class::Layout.lines(text, font, width: 48, wrap: :word, max_lines: 2)).to eq(["one two", "three..."])
    expect(described_class::Layout.lines(text, font, width: 48, wrap: :word, max_lines: 9)).to eq(["one two", "three", "four", "five"])
    expect(described_class::Layout.lines("a\nb\nc", font, max_lines: 2)).to eq(%w[a b...])
    expect(described_class::Layout.lines(text, font, width: 6, wrap: :word, max_lines: 1)).to eq(["..."])
    expect(font.measure(text, width: 48, max_lines: 2)).to eq([48, 18])
    expect { font.measure(text, width: 48, max_lines: 0) }.to raise_error(ArgumentError, /max_lines/)

    title = "aa bb cc dd ee\nff"
    expect(described_class::Layout.lines(title, font, width: 66, wrap: :word)).to eq(["aa bb cc dd", "ee", "ff"])
    expect(described_class::Layout.lines(title, font, width: 66, wrap: :word, balance: true)).to eq(["aa bb cc", "dd ee", "ff"])
    expect(described_class::Layout.lines(title, font, width: 66, wrap: :word, balance: true, max_lines: 2)).to eq(["aa bb cc dd", "ee..."])
    expect(font.measure(title, width: 66, balance: true)).to eq([48, 27])

    short = Tessel::Image.new(60, 40)
    expected = Tessel::Image.new(60, 40)
    font.draw_text_box(short, x: 2, y: 2, width: 48, text: text, max_lines: 2)
    font.draw(expected, 2, 2, "one two\nthree...")
    expect(short.bytes).to eq(expected.bytes)
  end

  it "joins combining marks and leaves out characters that have no shape" do
    glyphs = %w[か が e é a b].to_h { |character| [character.ord, described_class::Glyph.new(advance: 10, width: 0, height: 0)] }
    font = described_class::Font.new(glyphs, line_height: 10, ascent: 8)
    lines = ->(text, **options) { described_class::Layout.lines(text, font, **options) }

    expect(lines.call("か\u3099e\u0301")).to eq(["がé"])
    expect(lines.call("a\u0308")).to eq(["a\u0308"])
    expect(lines.call("\uFEFFa\uFE0F\u200Bb\u{E0100}\u00AD")).to eq(["ab"])
    expect(lines.call("aa\u200Bbb", width: 30, wrap: :word)).to eq(%w[aa bb])
    expect(lines.call("a\u200B \u200B\u200Bb", width: 50, wrap: :word)).to eq(["a b"])
    expect(lines.call("caf\xC3".b)).to eq(["caf\xC3".b])
  end

  it "breaks only the words that are wider than the box" do
    font = Glyphic.default
    text = "SEE HTTP://EXAMPLE.COM NOW"
    lines = ->(width, wrap) { Glyphic::Layout.lines(text, font, width: width * 6, wrap: wrap) }

    expect(lines.call(8, :break_word)).to eq(["SEE", "HTTP://E", "XAMPLE.C", "OM NOW"])
    expect(lines.call(18, :break_word)).to eq(lines.call(18, :word))
    expect(lines.call(0, :break_word)).to eq(text.delete(" ").chars)
    expect(font.measure(text, width: 48, wrap: :break_word)).to eq([48, 36])
    expect(font.measure(text, width: 48).first).to be > 48
  end

  it "draws a broken word inside the box" do
    text = "HTTP://EXAMPLE.COM"
    [Glyphic.default, Glyphic::Chain.new(Glyphic.default)].each do |font|
      image = Tessel::Image.new(120, 40)
      font.draw_text_box(image, x: 0, y: 0, width: 50, text: text, wrap: :break_word)

      expect((50...120).to_a.product((0...40).to_a).all? { |x, y| image[x, y].last.zero? }).to be(true)
      expect(image.bytes).to eq(font.draw(Tessel::Image.new(120, 40), 0, 0, "HTTP://E\nXAMPLE.C\nOM").bytes)
    end
  end

  it "explains an unknown wrap" do
    expect { Glyphic.default.measure("a", width: 9, wrap: :words) }.to raise_error(ArgumentError, "wrap must be :word, :break_word, :char, or nil, got :words")
    expect(Glyphic.default.measure("abcd", width: 12, wrap: "char")).to eq([12, 2 * Glyphic.default.line_height])
  end

  it "aligns text vertically in a box" do
    font = Glyphic.default
    _, text_height = font.measure("AB\nCD", line_spacing: 1.5)
    draw = lambda do |**options|
      font.draw_text_box(Tessel::Image.new(40, 60), x: 2, y: 3, width: 30, text: "AB\nCD", line_spacing: 1.5, **options).bytes
    end
    at = ->(y) { font.draw(Tessel::Image.new(40, 60), 2, y, "AB\nCD", line_spacing: 1.5).bytes }

    expect(draw.call(height: 50)).to eq(at.call(3))
    expect(draw.call(height: 50, valign: :middle)).to eq(at.call(3 + (50 - text_height) / 2))
    expect(draw.call(height: 50, valign: :bottom)).to eq(at.call(53 - text_height))
    expect { draw.call(valign: :middle) }.to raise_error(ArgumentError, /needs the height/)
    expect { draw.call(height: 50, valign: :center) }.to raise_error(ArgumentError, /:middle/)
    expect(font.draw_text_box(Tessel::Image.new(4, 4), x: 0, y: 0, width: 4, height: 4, text: "", valign: :middle).bytes).to eq("\0" * 64)
  end

  it "aligns lines to a position and inside of a rendered image" do
    font = Glyphic.default
    width = font.text_width("ABC")
    short = font.text_width("D")
    draw = ->(x, **options) { font.draw(Tessel::Image.new(60, 40), x, 2, "ABC\nD", line_spacing: 1.5, **options) }
    expected = lambda do |left, indent|
      Tessel::Image.new(60, 40).tap do |image|
        font.draw(image, left, 2, "ABC")
        font.draw(image, left + indent, 2 + (font.line_height * 1.5).round, "D")
      end
    end

    expect(draw.call(50, align: :right).bytes).to eq(expected.call(50 - width, width - short).bytes)
    middle = draw.call(30, align: :center)
    expect(middle.bytes).to eq(expected.call(30 + (-width / 2), (-short / 2) - (-width / 2)).bytes)
    rendered = font.render("ABC\nD", align: :right, line_spacing: 1.5)
    expect([rendered.width, rendered.height]).to eq(font.measure("ABC\nD", line_spacing: 1.5))
    expect(rendered.bytes).to eq(draw.call(50, align: :right).crop(50 - width, 2, rendered.width, rendered.height).bytes)
  end

  it "stretches the lines of a paragraph to both edges of the box, except the last one" do
    glyphs = "abc 文、".each_char.to_h { |character| [character.ord, described_class::Glyph.new(advance: 10, bearing_x: 0, bearing_y: 8, width: 10, height: 1, alpha: (character == " " ? "\0" : "\xFF").b.ljust(10, "\0"))] }
    font = described_class::Font.new(glyphs, line_height: 10, ascent: 8)
    # The first column of each letter in each line.
    starts = lambda do |text, width, **options|
      image = Tessel::Image.new(width + 5, 60)
      font.draw_text_box(image, x: 5, y: 0, width: width, text: text, align: :justify, **options)
      0.step(50, 10).map { |y| (0...image.width).select { |x| image[x, y].last.positive? } }.reject(&:empty?)
    end

    expect(starts.call("a b c abc", 60)).to eq([[5, 30, 55], [5, 15, 25]])
    expect(starts.call("a b c\nabc a\nb", 60)).to eq([[5, 25, 45], [5, 15, 25, 45], [5]])
    expect(starts.call("文文、文文文、", 45)).to eq([[5, 17, 28, 40], [5, 15, 25]])
    expect(starts.call("a b c a b c", 60, max_lines: 1).first.first(2)).to eq([5, 25])
    expect(starts.call("abc abc", 45)).to eq([[5, 15, 25], [5, 15, 25]])
    expect(starts.call("a b c abc", 51)).to eq([[5, 25, 46], [5, 15, 25]]).or eq([[5, 26, 46], [5, 15, 25]])
    expect(starts.call(" a b c", 40)).to eq([[15, 35], [5]])
    expect { font.draw(Tessel::Image.new(9, 9), 0, 0, "a", align: :justify) }.to raise_error(ArgumentError, /:justify in draw_text_box/)
  end

  it "names an option that does not exist" do
    font = Glyphic.default
    image = Tessel::Image.new(9, 9)

    expect { font.draw(image, 0, 0, "A", outlne: "red") }.to raise_error(ArgumentError, /outlne/)
    expect { font.render("A", outlne: "red") }.to raise_error(ArgumentError, /outlne/)
    expect { font.draw_text_box(image, x: 0, y: 0, width: 9, text: "A", align: :centre) }.to raise_error(ArgumentError, /align must be/)
  end

  describe "turned text" do
    let(:font) { described_class.default }

    # The rows of the image after a clockwise quarter turn.
    def quarter_turn(image)
      Array.new(image.width) { |x| Array.new(image.height) { |y| image[x, image.height - 1 - y] } }
    end

    def rows(image) = Array.new(image.height) { |y| Array.new(image.width) { |x| image[x, y] } }

    it "copies every pixel in quarter turns" do
      upright = font.render("Label\ngj", color: "#ff0000", outline: "#0000ff", padding: 1)
      right, down, left = [90, 180, -90].map { |angle| font.render("Label\ngj", color: "#ff0000", outline: "#0000ff", padding: 1, angle: angle) }

      expect(rows(right)).to eq(quarter_turn(upright))
      expect(rows(down)).to eq(quarter_turn(right))
      expect(rows(left)).to eq(quarter_turn(down))
    end

    it "turns around the given position" do
      image = Tessel::Image.new(40, 60)
      font.draw(image, 20, 30, "HHHH", angle: -90)
      drawn = rows(image).flat_map.with_index { |row, y| row.each_index.reject { |x| row[x][3].zero? }.map { |x| [x, y] } }

      expect(drawn.map(&:first).minmax).to eq([20, 26])
      expect(drawn.map(&:last).minmax).to eq([7, 29])
    end

    it "keeps the whole text and its weight at other angles" do
      weight = ->(image) { rows(image).flatten(1).sum { |pixel| pixel[3] } }
      expected = weight.call(font.render("Label"))

      [30, -45, 200.5].each do |angle|
        expect(weight.call(font.render("Label", angle: angle, padding: 1))).to be_within(expected * 0.03).of(expected)
      end
    end

    it "turns a text box with its alignment" do
      options = { width: 60, text: "one two three four", align: :right, color: "#ffffff" }
      upright = Tessel::Image.new(60, 40)
      font.draw_text_box(upright, x: 0, y: 0, **options)
      turned = Tessel::Image.new(40, 60)
      font.draw_text_box(turned, x: 40, y: 0, angle: 90, **options)

      expect(rows(turned)).to eq(quarter_turn(upright))
    end

    it "clips to the target and draws nothing outside it" do
      image = Tessel::Image.new(8, 8)
      font.draw(image, 4, 4, "clipped at every edge", angle: 200)
      expect(rows(image).flatten(1).any? { |pixel| pixel[3].positive? }).to be(true)

      blank = Tessel::Image.new(8, 8)
      font.draw(blank, 100, 100, "outside", angle: 10)
      expect(blank.bytes).to eq(Tessel::Image.new(8, 8).bytes)
      expect(font.draw(blank, 0, 0, "", angle: 10)).to equal(blank)
    end

    it "rejects an angle that is not a finite number" do
      ["90", nil, Float::NAN, Float::INFINITY].each do |angle|
        expect { font.render("A", angle: angle) }.to raise_error(ArgumentError, "angle must be a finite number of degrees")
      end
    end
  end

  it "does not insert blank lines when a run of spaces wraps" do
    expect(Glyphic::Layout.lines("AAA   BBB", Glyphic.default, width: 18, wrap: :word)).to eq(%w[AAA BBB])
    expect(Glyphic::Layout.lines("  AA\n\nB", Glyphic.default, width: 24, wrap: :word)).to eq(["  AA", "", "B"])
  end

  it "treats CRLF as a line break" do
    font = Glyphic.default
    expect(font.render("A\r\nB").bytes).to eq(font.render("A\nB").bytes)
  end

  it "loads BDF fonts with Latin-1 text in their properties" do
    bdf = "STARTFONT 2.1\nCOPYRIGHT \"\xA9 Andr\xE9\"\nFONT_ASCENT 1\nFONT_DESCENT 0\nSTARTCHAR A\nENCODING 65\nDWIDTH 1 0\nBBX 1 1 0 0\nBITMAP\n80\nENDCHAR\nENDFONT\n"
    Dir.mktmpdir do |directory|
      path = File.join(directory, "latin1.bdf")
      File.binwrite(path, bdf)
      expect(Glyphic.load(path).glyph("A").alpha).to eq("\xFF".b)
    end
    expect(Glyphic::BDF.load(bdf).glyph?("A")).to be(true)
  end

  it "rejects TrueType contours whose end points are not increasing" do
    glyph = [2, 0, 0, 1024, 1024].pack("s>5") + [3, 1, 0].pack("n3") + [1, 1, 1, 1].pack("C4") + "\0".b * 16

    expect { load_ttf(glyph: glyph).glyph("A") }.to raise_error(Glyphic::UnsupportedError, /invalid TrueType/)
  end

  it "reads character maps in the format for the first 65,536 characters" do
    # The last number of a segment, its first one, what to add, and the distance to a list of glyphs.
    segments = [[66, 65, -64, 0], [72, 70, -1, 6], [0x9001, 0x9000, 0x7001, 0], [0xffff, 0xffff, 1, 0]].transpose
    format4 = [4, 0, 0, 8, 0, 0, 0, *segments[0], 0, *segments[1]].pack("n*") + segments[2].pack("s>*") + [*segments[3], 2, 0, 3].pack("n*")
    format12 = ->(character) { [12, 0, 28, 0, 1, character, character, 1].pack("n2N6") }
    map = lambda do |*tables|
      offset = 4 + tables.length * 8
      records = tables.map { |platform, encoding, data| [platform, encoding, offset].pack("n2N").tap { offset += data.bytesize } }
      font = load_ttf(cmap: [0, tables.length].pack("n2") + records.join + tables.map(&:last).join, hmtx: [0, 0, 1024, 0, 2048, 0].pack("n6"))
      [*65..72, 0x9000, 0x9001, 0x9002].filter_map { |code| [code, font.glyph([code].pack("U")).advance / 10] if font.glyph?([code].pack("U")) }.to_h
    end

    expected = { 65 => 1, 66 => 2, 70 => 1, 72 => 2, 0x9000 => 1, 0x9001 => 2 }
    expect(map.call([3, 1, format4])).to eq(expected)
    # A map for all of Unicode comes first, then one for Windows.
    expect(map.call([0, 3, format12.call(67)], [1, 0, format12.call(68)], [3, 1, format4])).to eq(expected)
    expect(map.call([3, 1, format4], [3, 10, format12.call(67)])).to eq(67 => 1)
    expect(map.call([1, 0, format12.call(68)], [0, 3, format12.call(67)])).to eq(67 => 1)
    expect(map.call([3, 1, [6, 0].pack("n2")])).to eq({})
  end

  it "ignores character map ranges outside Unicode and the glyph table" do
    cmap = [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 28, 0, 1, 65, 0xffff_ffff, 1].pack("n2N6")
    font = load_ttf(cmap: cmap)

    expect(["A", "B", "C"].map { |character| font.glyph?(character) }).to eq([true, true, false])
  end

  it "rejects invalid TrueType sizes and units per em" do
    [0, -3, Float::NAN, Float::INFINITY].each { |size| expect { load_ttf(size: size) }.to raise_error(ArgumentError, /size/) }
    [0, 15, 16_385].each { |units| expect { load_ttf(units_per_em: units) }.to raise_error(Glyphic::UnsupportedError, /units per em/) }
  end

  it "renders partial coverage for antialiased TrueType glyphs" do
    glyph = [1, 256, 0, 1280, 512].pack("s>5") + [3, 0].pack("n2") + [1, 1, 1, 1].pack("C4") + [256, 1024, 0, -1024, 0, 0, 512, 0].pack("s>8")
    metrics = [1024, 256].pack("n2") * 3
    font = load_ttf(size: 2, glyph: glyph, antialias: true, hmtx: metrics)

    expect(font.glyph("A").to_h.slice(:bearing_x, :bearing_y, :width, :height)).to eq(bearing_x: 0, bearing_y: 1, width: 3, height: 1)
    expect(font.glyph("A").alpha.bytes).to eq([128, 255, 128])
    expect(load_ttf(size: 2, glyph: glyph, hmtx: metrics).glyph("A").alpha.bytes).to eq([255, 255])
    # Glyphs of the same size with other pixels differ, also before anything reads the pixels.
    lower = glyph.dup.tap { |data| data[22, 4] = [512, 512].pack("s>2") }
    expect(load_ttf(size: 2, glyph: glyph, antialias: true, hmtx: metrics).glyph("A")).to eq(font.glyph("A"))
    expect(load_ttf(size: 2, glyph: lower, antialias: true, hmtx: metrics).glyph("A")).not_to eq(font.glyph("A"))

    image = Tessel::Image.new(3, 2)
    font.draw(image, 0, 0, "A", color: "#ff0000")
    expect(3.times.map { |x| image[x, 1] }).to eq([[255, 0, 0, 128], [255, 0, 0, 255], [255, 0, 0, 128]])
  end

  it "places TrueType outlines at their left side bearing" do
    square = [1, 0, 0, 1024, 1024].pack("s>5") + [3, 0].pack("n2") + [1, 1, 1, 1].pack("C4") + [0, 1024, 0, -1024, 0, 0, 1024, 0].pack("s>8")
    composite = ->(flags) { [-1, 0, 0, 1024, 1024, flags, 1, 0].pack("s>5n3") }
    outlines = square + composite.call(2) + composite.call(0x202)
    offsets = [0, 0, square.bytesize, square.bytesize + 16, square.bytesize + 32]
    font = load_ttf(
      maxp: [1, 0, 4].pack("n3"), glyf: outlines, loca: offsets.pack("N5"), hmtx: [1024, 0, 1024, 205, 1024, 512].pack("n6") + [-1024].pack("s>"),
      cmap: [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 28, 0, 1, 65, 67, 1].pack("n2N6")
    )

    expect(%w[A B C].map { |character| font.glyph(character).bearing_x }).to eq([2, 5, 2])
  end

  it "loads a face from a TrueType collection" do
    first = ttf(base: 20, hmtx: [512, 0].pack("n2") * 3)
    collection = "ttcf".b + [0x10000, 2, 20, 20 + first.bytesize].pack("N4") + first + ttf(base: 20 + first.bytesize)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "fonts.ttc")
      File.binwrite(path, collection)

      expect(Glyphic.load(path, size: 10).text_width("A")).to eq(5)
      expect(Glyphic.load(path, size: 10, index: 1).text_width("A")).to eq(10)
      [-1, 2].each { |index| expect { Glyphic.load(path, index: index) }.to raise_error(ArgumentError, /font index/) }
      File.binwrite(path, collection.byteslice(0, 14))
      expect { Glyphic.load(path) }.to raise_error(Glyphic::UnsupportedError, /invalid TrueType/)
    end
  end

  it "loads WOFF fonts, whose tables are packed or not" do
    plain = ttf
    count = plain.unpack1("n", offset: 4)
    body = "".b
    directory = Array.new(count) do |index|
      tag, checksum, offset, length = plain.unpack("a4N3", offset: 12 + index * 16)
      table = plain.byteslice(offset, length)
      packed = [Zlib.deflate(table), table].min_by(&:bytesize)
      start = 44 + count * 20 + body.bytesize
      body << packed << "\0".b * (-packed.bytesize % 4)
      [tag, start, packed.bytesize, length, checksum].pack("a4N4")
    end.join
    header = ["wOFF", plain.byteslice(0, 4), 44 + directory.bytesize + body.bytesize, count, 0, plain.bytesize].pack("a4a4Nn2N") + "\0".b * 24
    woff = header + directory + body
    Dir.mktmpdir do |folder|
      fonts = { "a.ttf" => plain, "a.woff" => woff }.map { |name, bytes| File.join(folder, name).tap { |path| File.binwrite(path, bytes) } }
      expect(fonts.map { |path| Glyphic.load(path, size: 20).render("A").bytes }.uniq.length).to eq(1)
      expect(fonts.map { |path| Glyphic.load(path, size: 20).render("A").width }).to eq([20, 20])

      long = woff.dup.tap { |bytes| bytes[44 + 12, 4] = [1 << 30].pack("N") }
      { woff.byteslice(0, 20) => /truncated WOFF/, woff.byteslice(0, 60) => /truncated WOFF/, woff.byteslice(0, 44 + directory.bytesize + 5) => /damaged WOFF/, long => /damaged WOFF/, "wOF2abcdefg" => /WOFF2 fonts are not supported/ }.each do |bytes, message|
        File.binwrite(path = File.join(folder, "b.woff"), bytes)
        expect { Glyphic.load(path) }.to raise_error(Glyphic::UnsupportedError, message)
      end
    end
  end

  describe "variable fonts" do
    def size_and_advance(font, character) = font.glyph(character).to_h.values_at(:bearing_x, :width, :height, :advance)

    def variable_font(axes, **tables) = load_ttf(size: 16, axes: axes, fvar: fvar, gvar: gvar(["", wider, ""]), **tables)

    it "draws and measures text at a position between the styles" do
      expect(size_and_advance(variable_font(nil), "A")).to eq([0, 16, 16, 16])
      expect(size_and_advance(variable_font({ wght: 600 }), "A")).to eq([0, 20, 16, 18])
      expect(size_and_advance(variable_font({ "wght" => 800 }), "A")).to eq([0, 24, 16, 20])
      expect(size_and_advance(variable_font({ wght: 800 }), "B")).to eq([0, 16, 16, 16])
      expect(variable_font({ wght: 800 }).text_width("AB")).to eq(36)
    end

    it "bends an axis as the avar table says" do
      avar = [1, 0, 0, 1, 4, -16_384, -16_384, 0, 0, 8192, 4096, 16_384, 16_384].pack("n5s>8")

      expect(size_and_advance(variable_font({ wght: 600 }, avar: avar), "A")).to eq([0, 18, 16, 17])
    end

    it "applies shared points and a region around an intermediate style" do
      # Only the advance width changes, by 512 units at 600 and by nothing at 800.
      deltas = [1, 0, 5].pack("C3") + [0x40, 512, 0x80].pack("Cs>C")
      medium = [0x8001, 14, deltas.bytesize - 3, 0xc000, 8192, 0, 16_384].pack("n7") + deltas

      expect([400, 500, 600, 800].map { |weight| variable_font({ wght: weight }, gvar: gvar(["", medium, ""])).text_width("A") }).to eq([16, 20, 24, 16])
    end

    it "moves the components of a composite glyph" do
      square = ttf_square
      composite = [-1, 0, 0, 1024, 1024, 3, 1, 0, 0].pack("s>9")
      moved = one_tuple([0].pack("C") + [0x40, 512, 0x83, 0x84].pack("Cs>C2"))
      font = variable_font({ wght: 800 }, glyf: square + composite, loca: [0, 0, square.bytesize, square.bytesize + 18].pack("N4"), gvar: gvar(["", wider, moved]))

      expect(size_and_advance(font, "B")).to eq([8, 24, 16, 16])
    end

    it "places a composite glyph by the part that gives its metrics" do
      square = ttf_square
      composite = [-1, 0, 0, 1024, 1024, 3 | 512, 1, 0, 0].pack("s>9")
      # The part moves its origin by 128 units and its advance width by 256 more, and so does the whole.
      part = one_tuple([2, 1, 4, 1].pack("C4") + [0x41, 128, 384, 0x81].pack("Cs>2C"))
      whole = one_tuple([2, 1, 1, 1].pack("C4") + [0x41, 128, 384, 0x81].pack("Cs>2C"))
      font = variable_font({ wght: 800 }, glyf: square + composite, loca: [0, 0, square.bytesize, square.bytesize + 18].pack("N4"), gvar: gvar(["", part, whole]))

      expect(size_and_advance(font, "A")).to eq([-2, 16, 16, 20])
      expect(size_and_advance(font, "B")).to eq(size_and_advance(font, "A"))
    end

    it "names the axes and their limits when a value does not fit" do
      expect { variable_font({ wdth: 75 }) }.to raise_error(ArgumentError, /no axis wdth.*wght \(400\.0 to 800\.0\)/)
      [300, 900, Float::NAN, "bold", nil].each { |weight| expect { variable_font({ wght: weight }) }.to raise_error(ArgumentError, /wght must be/) }
      expect { variable_font(700) }.to raise_error(ArgumentError, /Hash/)
      expect { load_ttf(axes: { wght: 700 }) }.to raise_error(ArgumentError, /not variable/)
    end

    it "draws and measures CFF2 outlines at a position between the styles" do
      expect(size_and_advance(cff2_font(nil), "A")).to eq([0, 16, 16, 16])
      expect(size_and_advance(cff2_font({ wght: 600 }), "A")).to eq([0, 20, 16, 18])
      expect(size_and_advance(cff2_font({ wght: 800 }), "A")).to eq([0, 24, 16, 20])
      expect(size_and_advance(cff2_font({ wght: 800 }), "B")).to eq([0, 16, 16, 16])
      expect(size_and_advance(cff2_font({ wght: 800 }, HVAR: nil), "A")).to eq([0, 24, 16, 16])
      # A map can give several glyphs the same change.
      expect(cff2_font({ wght: 800 }, HVAR: hvar([0, 0, 1, 1].pack("C2nC"))).text_width("AB")).to eq(40)
    end

    it "rejects damaged CFF2 outlines" do
      [[cff_number(1), 16], [cff_number(0, 512, 9), 16], [cff_number(1), 15, cff_number(0, 512, 1), 16]].each do |charstring|
        expect { cff2_font({ wght: 800 }, glyph: charstring).glyph("A") }.to raise_error(Glyphic::UnsupportedError, /invalid/)
      end
      expect { cff2_font({ wght: 800 }, CFF2: cff2_table([[], [], []]).byteslice(0, 40)) }.to raise_error(Glyphic::UnsupportedError, /invalid/)
      expect { cff2_font({ wght: 800 }, HVAR: hvar.byteslice(0..-4)).glyph("A") }.to raise_error(Glyphic::UnsupportedError, /invalid/)
    end

    it "rejects damaged variation data" do
      expect { variable_font({ wght: 800 }, gvar: gvar(["", wider.byteslice(0..-3), ""])).glyph("A") }.to raise_error(Glyphic::UnsupportedError)
      expect { variable_font({ wght: 800 }, fvar: fvar.byteslice(0, 20)) }.to raise_error(Glyphic::UnsupportedError)
    end
  end

  describe ".system_font" do
    around do |example|
      home = ENV["HOME"]
      Dir.mktmpdir do |directory|
        ENV["HOME"] = directory
        FileUtils.mkdir_p(fonts)
        example.run
      ensure
        ENV["HOME"] = home
      end
    end

    let(:fonts) { File.expand_path("~/.local/share/fonts/nested") }

    # Each face has an advance width of its own, which tells the faces apart.
    def face(family, full_name, advance:, weight: 400, italic: false, platform: 3, base: 0, styles: {}, **tables)
      names = [[1, family], [4, full_name], *styles.keys.each_with_index.map { |style, index| [256 + index, style] }].map { |id, text| [id, platform == 1 ? text.b : text.encode("UTF-16BE").b] }
      offset = 0
      records = names.map do |id, text|
        [platform, platform == 1 ? 0 : 1, 0, id, text.bytesize, offset].pack("n6").tap { offset += text.bytesize }
      end
      name = [0, names.length, 6 + names.length * 12].pack("n3") + records.join + names.map(&:last).join
      style = [0, 0, weight, 5].pack("n4") + "\0" * 54 + [italic ? 1 : 0].pack("n")
      tables = { fvar: fvar(styles.values), gvar: gvar(["", wider, ""]), **tables } unless styles.empty?
      ttf(base: base, **{ name: name, "OS/2": style, hmtx: [advance, 0].pack("n2") * 3, **tables })
    end

    def advance(...) = Glyphic.system_font(...).text_width("A")

    it "loads an installed font by its full or family name" do
      File.binwrite("#{fonts}/a.ttf", face("Spec Sans", "Spec Sans Bold", advance: 100, weight: 700))
      File.binwrite("#{fonts}/b.ttf", face("Spec Sans", "Spec Sans Italic", advance: 200, italic: true))
      File.binwrite("#{fonts}/c.TTF", face("Spec Sans", "Spec Sans W4", advance: 300))
      File.binwrite("#{fonts}/d.ttf", face("Spec Mono", "Spec Mono", advance: 400, platform: 1))
      File.binwrite("#{fonts}/broken.otf", "OTTO\0\xFFgarbage".b)

      expect(advance("Spec Sans", size: 1024)).to eq(300)
      expect(advance("spec sans bold", size: 1024)).to eq(100)
      expect(advance("Not Installed", "Spec Mono", size: 1024)).to eq(400)
      expect { Glyphic.load("Not Installed") }.to raise_error(Glyphic::Error, /none of these fonts is installed: Not Installed/)
      ["missing.ttf", "fonts/missing"].each { |path| expect { Glyphic.load(path) }.to raise_error(Errno::ENOENT) }
      expect { Glyphic.system_font("Not Installed", "Missing") }.to raise_error(Glyphic::Error, /Not Installed, Missing/)
      expect { Glyphic.system_font }.to raise_error(ArgumentError, /name/)
    end

    it "loads the named styles of a variable font" do
      File.binwrite("#{fonts}/v.ttf", face("Spec Var", "Spec Var Light", advance: 1000, styles: { "Light" => 400, "Regular" => 500, "Bold" => 800 }))

      expect(["Spec Var Light", "Spec Var", "Spec Var Regular", "Spec Var Bold"].map { |name| advance(name, size: 1024) }).to eq([1000, 1064, 1064, 1256])
      expect(advance("Spec Var", size: 1024, axes: { wght: 600 })).to eq(1128)
    end

    it "lists the installed fonts, or those that have the characters of a text" do
      File.binwrite("#{fonts}/a.ttf", face("Spec Sans", "Spec Sans Bold", advance: 100))
      File.binwrite("#{fonts}/b.ttf", face("Hidden", ".Spec Hidden", advance: 100))
      File.binwrite("#{fonts}/c.ttf", face("Unreadable", "????", advance: 100, platform: 1))

      expect(Glyphic.system_fonts).to include("Spec Sans Bold")
      expect(Glyphic.system_fonts).not_to include(".Spec Hidden", "????")
      expect(Glyphic.system_fonts(text: "A A")).to include("Spec Sans Bold")
      expect(Glyphic.system_fonts(text: "Aあ")).not_to include("Spec Sans Bold")
    end

    it "leaves out damaged fonts, and damaged names" do
      File.binwrite("#{fonts}/a.ttf", face("Spec Sans", "Spec Sans", advance: 100))
      File.binwrite("#{fonts}/nameless.ttf", ttf)
      File.binwrite("#{fonts}/headless.ttf", face("Headless", "Headless", advance: 100, head: nil))
      File.binwrite("#{fonts}/mapless.ttf", face("Mapless", "Mapless", advance: 100, maxp: nil))
      ["\0\0".b, [0, 9, 114].pack("n3") + "\0".b * 80].each_with_index { |name, index| File.binwrite("#{fonts}/name#{index}.ttf", face("", "", advance: 100, name: name)) }
      # The first name lies behind the end of the table.
      name = [0, 3, 42, 3, 1, 0, 4, 2, 999, 3, 1, 0, 1, 2, 0, 3, 1, 0, 4, 2, 2].pack("n*") + "AB".encode("UTF-16BE").b
      File.binwrite("#{fonts}/place.ttf", face("", "", advance: 300, name: name))

      installed = Glyphic.system_fonts
      expect(installed).to include("Spec Sans", "Mapless", "B")
      expect(installed).not_to include("Headless", "", nil)
      expect(Glyphic.system_fonts(text: "A")).to include("Spec Sans", "B")
      expect(Glyphic.system_fonts(text: "A")).not_to include("Mapless")
      expect(advance("A", size: 1024)).to eq(300)
    end

    it "lists a font by its name for Windows rather than by the one for old Macintosh computers" do
      records = [[1, 0, 0, 4, 3, 0], [3, 1, 0, 4, 4, 3], [1, 0, 0, 1, 3, 0]]
      File.binwrite("#{fonts}/a.ttf", face("", "", advance: 100, name: [0, 3, 42].pack("n3") + records.flatten.pack("n*") + "Old".b + "明朝".encode("UTF-16BE").b))
      expect(Glyphic.system_fonts).to include("明朝")
      expect(Glyphic.system_fonts).not_to include("Old")
      expect(advance("old", size: 1024)).to eq(100)
    end

    it "takes the numbers of a named style for all axes" do
      # Both axes end a little away from a number with four digits.
      ends = { "AAAA" => [65_536, 65_536, 104_858], "BBBB" => [0, 0, 80_917] }
      # The number of the second axis would be too small for the first one.
      axes = [1, 0, 16, 2, 2, 20, 2, 12].pack("n8") + ends.map { |tag, values| [tag, *values, 0, 256].pack("a4N3n2") }.join + [256, 0, 104_858, 80_917, 257, 0, 104_858, 32_768].pack("n2N2n2N2")
      File.binwrite("#{fonts}/a.ttf", face("Two", "Two Plain", advance: 100, styles: { "Wide" => 400, "Half" => 400 }, fvar: axes, gvar: [1, 0, 2, 0, 0, 0, 1, 20].pack("n4Nn2N")))
      expect(["Two Wide", "Two Half"].map { |name| advance(name, size: 1024) }).to eq([100, 100])
    end

    it "prefers an upright face to an italic one, then the regular weight, and then the regular width" do
      # The other bits of the style stand for bold, an underline, and more.
      better_first = [[400, 5, 0], [400, 4, 0], [400, 3, 0], [401, 5, 0], [300, 5, 0], [600, 5, 32], [600, 7, 0], [400, 5, 1]]
      pairs = [*better_first.each_cons(2), [[400, 3, 0], [399, 5, 0]]].flat_map { |better, worse| [{ better => 100, worse => 200 }, { worse => 200, better => 100 }] }
      pairs.each_with_index do |pair, number|
        pair.each_with_index do |((weight, width, style), advance), index|
          table = [0, 0, weight, width].pack("n4") + "\xFF".b * 54 + [style].pack("n")
          File.binwrite("#{fonts}/#{number}#{index}.ttf", face("Pair #{number}", "Face #{number} #{index}", advance: advance, "OS/2": table))
        end
      end
      expect(pairs.each_index.map { |number| advance("Pair #{number}", size: 1024) }).to eq([100] * 16)
    end

    it "takes a font that does not name its style for an upright regular one" do
      { "a" => nil, "b" => [400, 5, 0], "c" => [400, 4, 0] }.each_with_index do |(file, style), index|
        style &&= [0, 0, *style.first(2)].pack("n4") + "\0".b * 56
        File.binwrite("#{fonts}/#{file}.ttf", face("Spec Sans", "Face #{index}", advance: 100 + index, "OS/2": style))
      end
      expect(advance("Spec Sans", size: 1024)).to eq(100)
    end

    it "selects the face of a collection" do
      first = face("明朝", "明朝 Light", advance: 100, weight: 300, base: 20)
      second = face("明朝", "明朝 Regular", advance: 200, base: 20 + first.bytesize)
      File.binwrite("#{fonts}/e.ttc", "ttcf".b + [0x10000, 2, 20, 20 + first.bytesize].pack("N4") + first + second)

      expect(advance("明朝", size: 1024)).to eq(200)
      expect(advance("明朝 Light", size: 1024)).to eq(100)
    end

    it "finds all faces of a large collection" do
      faces = (1..5).each_with_object([]) { |number, all| all << face("Set", "Set #{number}", advance: number * 100, base: 32 + all.sum(&:bytesize)) }
      File.binwrite("#{fonts}/f.ttc", "ttcf".b + [0x10000, 5, *faces.each_index.map { |index| 32 + faces.first(index).sum(&:bytesize) }].pack("N*") + faces.join)
      expect((1..5).map { |number| advance("Set #{number}", size: 1024) }).to eq([100, 200, 300, 400, 500])
    end
  end

  describe "the command" do
    def glyphic(*arguments, input: "")
      libraries = $LOAD_PATH.flat_map { |path| ["-I", path] }
      Open3.capture3(RbConfig.ruby, *libraries, File.expand_path("../exe/glyphic", __dir__), *arguments, stdin_data: input, binmode: true)
    end

    it "prints its version" do
      expect(glyphic("-v").first).to eq("#{Glyphic::VERSION}\n")
    end

    it "draws columns" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "text.png")
        output, error, status = glyphic("render", "ab", "-o", path, "--vertical", "--height", "100", "--padding", "0")
        expect([output, error, status.exitstatus]).to eq(["#{path}\n", "", 0])
        expect(Tessel.read(path)).to have_attributes(width: be < 40, height: be > 20)
        expect(glyphic("render", "ab", "-o", path, "--vertical", "--width", "9")[1]).to include("--vertical takes --height")
        expect(glyphic("render", "ab", "-o", path, "--height", "9")[1]).to include("--height needs --vertical")
      end
    end

    it "names a wrong font file and the image formats" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "notes.txt")
        File.write(path, "text")
        expect(glyphic("render", "a", "-o", "a.png", "--font", path)[1]).to eq("glyphic: unknown font format: #{path}\n")
        expect(glyphic("render", "a", "-o", path)[1]).to eq("glyphic: unknown image format: #{path}; use .png, .jpg, .svg, .bmp, or .ppm\n")
      end
    end

    it "writes outlines into an SVG file" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "text.svg")
        output, error, status = glyphic("render", "-", "-o", path, "--size", "20", "--padding", "3", "--color", "#ff000080", "--outline", "#0000ff", input: "|")
        expect([output, error, status.exitstatus]).to eq(["#{path}\n", "", 0])
        svg = File.read(path)
        expect(svg).to include('<rect width="100%" height="100%" fill="#ffffff"/>', 'translate(3 3) scale(2)', 'fill="none" stroke="#0000ff" stroke-width="2"', 'fill="#ff0000" fill-opacity="0.502"')
        expect(svg.scan(/d="M[^"]+Z"/).uniq.length).to eq(1)
      end
    end

    it "keeps the outline and high letters inside of the image" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "text.png")
        glyphic("render", "l", "-o", path, "--size", "9", "--padding", "0", "--outline", "#ff0000")
        plain = Glyphic.default.render("l", padding: 1, color: "#000000", outline: "#ff0000")
        expect(Tessel.read(path).bytes).to eq(Tessel::Image.new(plain.width, plain.height, fill: "#ffffff").blit(plain, 0, 0).bytes)
      end
    end

    it "draws a text into an image" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "text.png")
        output, error, status = glyphic("render", "Hi", "-o", path, "--color", "#ff0000", "--padding", "3")
        expect([output, error, status.exitstatus]).to eq(["#{path}\n", "", 0])
        image = Tessel::PNG.decode(File.binread(path))
        expect(image.bytes.unpack("N*").uniq).to eq([0xffffffff, 0xff0000ff])
      end
    end

    it "wraps the standard input to a width and writes to the standard output" do
      output, = glyphic("render", "-", "-o", "-", "--width", "120", "--padding", "0", "--size", "8", input: "several words that need more than one line\n")
      image = Tessel::PNG.decode(output)
      expect(image.width).to eq(120)
      expect(image.height).to be > Glyphic.default.line_height
    end

    it "explains wrong arguments in one line" do
      { ["render", "x"] => /-o/, ["render", " ", "-o", "x.png"] => /empty/, ["render", "x", "-o", "x.png", "--size", "0"] => /--size/,
        ["render", "x", "-o", "x.png", "--align", "justify"] => /--width/, ["fonts", "no such font"] => /no installed font/ }.each do |arguments, message|
        _, error, status = glyphic(*arguments)
        expect(error).to match(message)
        expect(error.lines.length).to eq(1)
        expect(status.exitstatus).to eq(1)
      end
    end

    it "names characters that the font does not have" do
      expect(glyphic("render", "日", "-o", "-")[1].force_encoding("UTF-8")).to include("has no 日")
    end
  end

  it "draws OpenType glyphs from CFF outlines" do
    # A 1024-unit square drawn through a local subroutine, and a shape whose left side is a cubic curve.
    square = [cff_number(0, 0), 21, cff_number(1024, 1024, -1024), cff_number(-107), 10, 14]
    curve = [cff_number(7, 1024, 0), 21, cff_number(1024), 7, cff_number(-1024, 0, 0, -1024, 1024, 0), 8, 14]
    font = load_otf([[14], square, curve], subroutines: [[6, 11]])

    expect(font.glyph("A").to_h.slice(:advance, :bearing_x, :bearing_y, :width, :height)).to eq(advance: 4, bearing_x: 0, bearing_y: 4, width: 4, height: 4)
    expect(font.glyph("A").alpha).to eq("\xFF".b * 16)
    expect(font.glyph("B").bearing_x).to eq(1)
    expect(font.glyph("B").alpha.bytes.each_slice(3).map { |row| row.map { |alpha| alpha / 255 } }).to eq([[0, 1, 1], [1, 1, 1], [1, 1, 1], [0, 1, 1]])
  end

  it "rejects malformed CFF outlines" do
    { [cff_number(1), 21, 14] => /charstring/, [cff_number(50), 10, 14] => /subroutine/, [cff_number(-107), 10, 14] => /nested/ }.each do |charstring, message|
      font = load_otf([[14], charstring, [14]], subroutines: [[cff_number(-107), 10]])
      expect { font.glyph("A") }.to raise_error(Glyphic::UnsupportedError, message)
    end
    expect { load_otf([[14]], cff: "\1\0\4".b) }.to raise_error(Glyphic::UnsupportedError, /invalid/)
  end

  it "gives chained fonts the same metrics as their fonts" do
    pairs = [0, 1, 0, 20, 1, 1, 0, 0, 0, 1, 2].pack("n11") + [-512].pack("s>")
    font = load_ttf(kern: pairs)
    chain = Glyphic::Chain.new(Glyphic::Font.new({}, line_height: 4, ascent: 3, descent: 1), font)

    expect(chain.text_width("AB")).to eq(font.text_width("AB"))
    expect(chain.descent).to eq([font.descent, 1].max)
  end

  # Glyphs 1 and 2 are 1024-unit squares mapped to "A" and "B", with a 1024-unit advance.
  def load_ttf(size: 10, units_per_em: 1024, glyph: nil, cmap: nil, antialias: false, axes: nil, **tables)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "font.ttf")
      File.binwrite(path, ttf(units_per_em:, glyph:, cmap:, **tables))
      return Glyphic.load(path, size:, antialias:, axes:)
    end
  end

  # A GPOS table with a kern feature that refers to one lookup of the given type.
  def gpos(lookup)
    type, subtable = lookup
    features = [1].pack("n") + "kern" + [8, 0, 1, 0].pack("n4")
    [1, 0, 0, 10, 10 + features.bytesize].pack("n5") + features + [1, 4, type, 0, 1, 8].pack("n6") + subtable
  end

  # A GSUB table with the numbers of the lookups of each feature, and with the type and the subtables of each lookup.
  def gsub(features, lookups)
    list = lambda do |items|
      offsets = items.each_with_object([2 + items.length * 2]) { |item, all| all << all.last + item.bytesize }
      [items.length, *offsets.first(items.length)].pack("n*") + items.join
    end
    lookups = list.call(lookups.map do |type, *tables|
      offsets = tables.each_with_object([6 + tables.length * 2]) { |table, all| all << all.last + table.bytesize }
      [type, 0, tables.length, *offsets.first(tables.length)].pack("n*") + tables.join
    end)
    bodies = features.map { |_, numbers| [0, numbers.length, *numbers].pack("n*") }
    position = 2 + features.length * 6
    records = features.zip(bodies).map { |(tag, _), body| [tag, position].pack("a4n").tap { position += body.bytesize } }
    features = [features.length].pack("n") + records.join + bodies.join
    [1, 0, 0, 10, 10 + features.bytesize].pack("n5") + features + lookups
  end

  # Puts a subtable of another type into a lookup for extensions, some bytes behind its head.
  def extension(type, table) = [1, type, 10].pack("n2N") + "\0\0".b + table

  # Moves glyph 2 by -512 units after glyph 1. Each record also holds a horizontal placement and a second value.
  it "keeps strokes that are thinner than a pixel" do
    points = [[0, 512], [128, 512], [128, 256], [60, 256], [60, 0], [40, 0], [40, 256], [0, 256]]
    pixels = lambda do |outline|
      steps = outline.transpose.map { |values| values.each_with_index.map { |value, index| index.zero? ? value : value - values[index - 1] } }
      bounds = outline.transpose.map(&:minmax).transpose.flatten
      glyph = load_ttf(size: 16, glyph: [1, *bounds].pack("s>5") + [7, 0].pack("n2") + [1].pack("C") * 8 + steps.flatten.pack("s>*")).glyph("A")
      glyph.alpha.bytes.each_slice(glyph.width).to_a
    end
    expect(pixels.call(points)).to eq([[255, 255]] * 4 + [[255, 0]] * 4)
    expect(pixels.call(points.map(&:reverse))).to eq([[0] * 4 + [255] * 4, [255] * 8])
  end

  def glyph_pairs
    [1, 12, 5, 4, 1, 18, 1, 1, 1, 1, 2, 7, -512, 9].pack("n11s>3")
  end

  # A weight axis from 400 to 800, and a named style for each given weight.
  def fvar(styles = [])
    styles = styles.each_with_index.map { |weight, index| [256 + index, 0, weight << 16].pack("n2N") }
    [1, 0, 16, 2, 1, 20, styles.length, 8].pack("n8") + "wght" + [400 << 16, 400 << 16, 800 << 16, 0, 255].pack("N3n2") + styles.join
  end

  def gvar(glyphs)
    offsets = glyphs.each_with_object([0]) { |glyph, result| result << result.last + glyph.bytesize }
    [1, 0, 1, 0, 0, glyphs.length, 1, 20 + offsets.length * 4].pack("n4Nn2N") + offsets.pack("N*") + glyphs.join
  end

  # Variation data that applies fully at the maximum of the axis.
  def one_tuple(deltas) = [1, 10, deltas.bytesize, 0xa000, 16_384].pack("n5") + deltas

  # Moves the right edge of a square by 512 units and its advance width by 256. Two corners are left to interpolation.
  def wider = one_tuple([3, 2, 1, 2, 2].pack("C5") + [0x42, 512, 0, 256, 0x82].pack("Cs>3C"))

  def load_otf(charstrings, subroutines: [], cff: nil, size: 4, **tables)
    strings = charstrings.map { |codes| codes.flatten.pack("C*") }
    font = ttf("CFF ": cff || cff_table(strings, subroutines.map { |codes| codes.flatten.pack("C*") }), loca: nil, glyf: nil, **tables)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "font.otf")
      File.binwrite(path, "OTTO".b + font.byteslice(4..))
      return Glyphic.load(path, size: size)
    end
  end

  def cff_table(charstrings, subroutines)
    head = [1, 0, 4, 1].pack("C4") + cff_index(["Test"])
    glyphs = cff_index(charstrings)
    private_dictionary = [cff_number(4), 19].flatten.pack("C*")
    top = lambda do |start|
      operators = [cff_number(start), 17, cff_number(private_dictionary.bytesize, start + glyphs.bytesize), 18]
      cff_index([operators.flatten.pack("C*")]) + cff_index([]) * 2
    end
    head + top.call(head.bytesize + top.call(0).bytesize) + glyphs + private_dictionary + cff_index(subroutines)
  end

  # Glyph 1 is a square whose right edge moves by 512 units in the bold style, and glyph 2 always stays the same.
  def cff2_font(axes, glyph: nil, **tables)
    square = [cff_number(0, 0), 21, cff_number(1024), 6, cff_number(1024), 7, cff_number(-1024), 6]
    glyph ||= [cff_number(0, 0), 21, cff_number(1024, 512, 1), 16, 6, cff_number(1024), 7, cff_number(-1024, -512, 1), 16, 6]
    load_ttf(size: 16, axes: axes, fvar: fvar, glyf: nil, loca: nil, CFF2: cff2_table([[], glyph, square]), HVAR: hvar, **tables)
  end

  def cff2_table(charstrings)
    strings = charstrings.map { |codes| codes.flatten.pack("C*") }
    # The count of a CFF2 index has four bytes.
    glyphs = "\0\0".b + cff_index(strings)
    fonts = "\0\0".b + cff_index([[cff_number(0, 0), 18].flatten.pack("C*")])
    store = variation_store([])
    start = 5 + 18 + 4
    top = [cff_number(start), 17, cff_number(start + glyphs.bytesize), 12, 36, cff_number(start + glyphs.bytesize + fonts.bytesize), 24].flatten.pack("C*")
    [2, 0, 5, 18].pack("C3n") + top.ljust(18, "\0") + "\0\0\0\0".b + glyphs + fonts + [store.bytesize].pack("n") + store
  end

  # The advance width of glyph 1 grows by 256 units.
  def hvar(map = nil)
    store = variation_store([0, 256, 0])
    [1, 0, 20, map ? 20 + store.bytesize : 0, 0, 0].pack("n2N4") + store + map.to_s
  end

  # One region that applies fully at the maximum of the axis.
  def variation_store(changes)
    [1, 12, 1, 22].pack("nNnN") + [1, 1, 0, 16_384, 16_384].pack("n5") + [changes.length, 1, 1, 0].pack("n4") + changes.pack("s>*")
  end

  def cff_index(items)
    return "\0\0".b if items.empty?

    offsets = items.each_with_object([1]) { |item, result| result << result.last + item.bytesize }
    [items.length, 2].pack("nC") + offsets.pack("n*") + items.join.b
  end

  def cff_number(*values)
    values.flat_map { |value| [28, *[value].pack("s>").bytes] }
  end

  def ttf_square = [1, 0, 0, 1024, 1024].pack("s>5") + [3, 0].pack("n2") + [1, 1, 1, 1].pack("C4") + [0, 1024, 0, -1024, 0, 0, 1024, 0].pack("s>8")

  def ttf(units_per_em: 1024, glyph: nil, cmap: nil, base: 0, **tables)
    glyph ||= ttf_square
    glyph += "\0".b if glyph.bytesize.odd?
    tables = {
      head: "\0".b * 18 + [units_per_em].pack("n") + "\0".b * 30 + [1, 0].pack("n2"),
      hhea: [1, 0, units_per_em, 0].pack("n2s>2") + "\0".b * 26 + [3].pack("n"),
      maxp: [1, 0, 3].pack("n3"),
      hmtx: [1024, 0].pack("n2") * 3,
      loca: [0, 0, glyph.bytesize, glyph.bytesize * 2].pack("N4"),
      glyf: glyph * 2,
      cmap: cmap || [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 28, 0, 1, 65, 66, 1].pack("n2N6")
    }.merge(tables).compact
    offset = base + 12 + tables.length * 16
    directory = "\0\1\0\0".b + [tables.length, 0, 0, 0].pack("n4")
    tables.each do |tag, data|
      directory << tag.to_s << [0, offset, data.bytesize].pack("N3")
      offset += data.bytesize
    end
    directory + tables.values.join
  end

  describe "the outlines of a font file" do
    # At this size, a unit of the font is a pixel.
    def outlines(font, character = "A") = font.draw(Glyphic::Contours.new, 0, 0, character).to_a.map { |points| points.map { |x, y| [x.round(6), -(y - font.ascent).round(6)] } }

    # A glyph with the points of its contours, each with its place and whether it lies on the curve. The short form leaves
    # out what repeats, and writes small steps in one byte.
    def simple_glyph(contours, short: false, instructions: "")
      points = contours.flatten(1)
      flags = points.map { |_, _, on| on == false ? 0 : 1 }
      steps = [0, 1].map { |axis| points.map { |point| point[axis] }.then { |values| [values[0], *values.each_cons(2).map { |one, other| other - one }] } }
      data = steps.each_with_index.map do |values, axis|
        values.each_with_index.map do |step, index|
          next [step].pack("s>") if !short || step.abs > 255

          flags[index] |= (step.zero? ? 16 : step.positive? ? 18 : 2) << axis
          step.zero? ? "" : [step.abs].pack("C")
        end.join
      end
      flags = short ? flags.chunk_while { |one, other| one == other }.flat_map { |run| run.length > 1 ? [run[0] | 8, run.length - 1] : run } : flags
      ends = contours.map(&:length).each_with_object([]) { |length, all| all << (all.last || -1) + length }
      bounds = points.map { |point| point.first(2) }.transpose.map(&:minmax).transpose.flatten
      [contours.length, *bounds].pack("s>5") + [*ends, instructions.bytesize].pack("n*") + instructions + flags.pack("C*") + data.join
    end

    # A font whose first glyphs are the given ones. They start where their left side bearing says, which is their left edge.
    def load_glyphs(*glyphs, size: 1024, **options)
      glyphs = glyphs.map { |glyph| glyph.bytesize.odd? ? "#{glyph}\0" : glyph }
      offsets = glyphs.each_with_object([0, 0]) { |glyph, all| all << all.last + glyph.bytesize }
      bearings = glyphs.flat_map { |glyph| [1024, glyph.unpack1("x2s>")] }
      cmap = [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 28, 0, 1, 65, 64 + glyphs.length, 1].pack("n2N6")
      load_ttf(size: size, glyf: glyphs.join, loca: offsets.pack("N*"), maxp: [1, 0, glyphs.length + 1].pack("n3"),
               hhea: [1, 0, 1024, 0].pack("n2s>2") + "\0" * 26 + [glyphs.length + 1].pack("n"), hmtx: [1024, 0, *bearings].pack("ns>" * (glyphs.length + 1)), cmap: cmap, **options)
    end

    # The parts of a line at a height that lie inside of the outline, where contours in the same direction add up.
    def spans(contours, height)
      crossings = contours.flat_map { |points| [*points, points.first].each_cons(2).filter_map { |(ax, ay), (bx, by)| [ax + (height - ay) * (bx - ax).fdiv(by - ay), by <=> ay] if (ay > height) != (by > height) } }
      # Contours turn around the space between two crossings as often as the crossings before it say.
      turns = 0
      ends = crossings.sort.flat_map { |x, turn| before = turns; [(x if before.zero?), (x if (turns += turn).zero?)].compact }
      ends.each_slice(2).to_a
    end

    def random_contours(random)
      Array.new(random.rand(1..3)) do
        left, bottom, width, height = Array.new(2) { random.rand(-700..700) } + Array.new(2) { random.rand(40..900) }
        Array.new(random.rand(3..6)) { [left + random.rand(0..width), bottom + random.rand(0..height)] }
      end
    end

    it "fill the pixels whose middle they cover, and one pixel of each thin part" do
      random = Random.new(12)
      60.times do
        contours = random_contours(random)
        # At these sizes, no edge lies exactly on the middle of a pixel, where it could go either way.
        size = [27.7, 19.3, 41.9, 8.3].sample(random: random)
        scale = size / 1024.0
        (left, right), (bottom, top) = contours.flatten(1).transpose.map(&:minmax)
        next if left == right || bottom == top

        width, height = [((right - left) * scale).ceil, 1].max, [((top - bottom) * scale).ceil, 1].max
        filled = Array.new(height) { [0] * width }
        fill = lambda do |ranges, count, &set|
          ranges.each do |from, to|
            middles = (0...count).select { |place| place + 0.5 >= from && place + 0.5 < to }
            (middles.empty? ? [((from + to) / 2).floor.clamp(0, count - 1)] : middles).each(&set)
          end
        end
        height.times { |y| fill.call(spans(contours, top - (y + 0.5) / scale).map { |ends| ends.map { |x| (x - left) * scale } }, width) { |x| filled[y][x] = 255 } }
        sideways = contours.map { |points| points.map { |x, y| [y, x] } }
        width.times { |x| fill.call(spans(sideways, left + (x + 0.5) / scale).map { |ends| ends.map { |y| (top - y) * scale }.reverse }, height) { |y| filled[y][x] = 255 } }
        glyph = load_glyphs(simple_glyph(contours), size: size).glyph("A")
        expect([glyph.width, glyph.height, glyph.bearing_x, glyph.bearing_y]).to eq([width, height, (left * scale).floor, (top * scale).ceil])
        expect(glyph.alpha.bytes.each_slice(width).to_a).to eq(filled)
      end
    end

    it "cover each pixel by the part of eight lines that lies inside" do
      random = Random.new(13)
      40.times do
        contours = random_contours(random)
        size = [27.7, 19.3, 41.9, 8.3].sample(random: random)
        scale = size / 1024.0
        (left, right), (bottom, top) = contours.flatten(1).transpose.map(&:minmax)
        left, right, bottom, top = (left * scale).floor, (right * scale).ceil, (bottom * scale).floor, (top * scale).ceil
        glyph = load_glyphs(simple_glyph(contours), size: size, antialias: true).glyph("A")
        width, height = [right - left, 1].max, [top - bottom, 1].max
        expect([glyph.width, glyph.height, glyph.bearing_x, glyph.bearing_y]).to eq([width, height, left, top])
        covered = Array.new(height) do |y|
          parts = Array.new(8) { |line| spans(contours, (top - y - (line + 0.5) / 8) / scale) }.flatten(1)
          Array.new(width) { |x| parts.sum { |from, to| ([to * scale - left, x + 1].min - [from * scale - left, x].max).clamp(0, 1) } * 255 / 8.0 }
        end
        glyph.alpha.bytes.zip(covered.flatten) { |one, other| expect(one).to be_within(0.51).of(other) }
      end
    end

    it "stand at their bearing, also those that share the width of the last long entry" do
      square = simple_glyph([[[7, 0], [7, 8], [15, 8], [15, 0]]])
      metrics = ->(count, bytes) { { hhea: [1, 0, 900, -301].pack("n2s>2") + "\0" * 26 + [count].pack("n"), hmtx: bytes } }
      font = load_glyphs(square, square, square, square, **metrics.call(2, [50, 0, 60, 1, 2, -3, 4].pack("ns>ns>*")))
      expect(%w[A B C D].map { |character| font.glyph(character).to_h.values_at(:advance, :bearing_x, :width) }).to eq([[60, 1, 8], [60, 2, 8], [60, -3, 8], [60, 4, 8]])
      expect([font.ascent, font.descent, font.line_height]).to eq([900, 301, 1201])
      # Without a bearing, a glyph stays where its points are.
      short = load_glyphs(square, square, **metrics.call(2, [50, 0, 60, 1].pack("n4")))
      expect(%w[A B].map { |character| short.glyph(character).bearing_x }).to eq([1, 7])
      half = load_glyphs(square, size: 511.5, **metrics.call(2, [50, 0, 60, 1].pack("n4")))
      expect([half.ascent, half.descent, half.line_height]).to eq([450, 151, 600])
    end

    it "show a box for characters that the font does not have" do
      box = simple_glyph([[[0, 0], [0, 9], [7, 9], [7, 0]], [[0.4, 0.4], [6.6, 0.4], [6.6, 8.6], [0.4, 8.6]].map { |point| point.map(&:round) }])
      font = load_ttf(size: 1024, glyf: box, loca: [0, box.bytesize, box.bytesize, box.bytesize].pack("N4"))
      missing = font.glyph("z")
      expect([missing.width, missing.height, missing.alpha.bytes.uniq - [0, 255]]).to eq([7, 9, []])
      expect(font.glyph("A").to_h.slice(:advance, :bearing_x, :bearing_y, :width, :height, :alpha)).to eq(advance: 1024, bearing_x: 0, bearing_y: 0, width: 0, height: 0, alpha: "")
      # At a small size, the lines of the box have pixels all the same.
      small = load_ttf(size: 300, glyf: box, loca: [0, box.bytesize, box.bytesize, box.bytesize].pack("N4")).glyph("z")
      expect([small.advance, small.alpha.bytes.uniq - [0, 255]]).to eq([300, []])
    end

    it "have at least one pixel, and contours with three points" do
      upright, level = [[[5, 0], [5, 9], [5, 4]]], [[[2, 6], [9, 6], [4, 6]]]
      expect([upright, level].map { |contours| load_glyphs(simple_glyph(contours)).glyph("A").to_h.values_at(:width, :height) }).to eq([[1, 9], [7, 1]])
      expect(outlines(load_glyphs(simple_glyph([[[0, 0], [9, 9]], [[0, 0], [0, 4], [4, 4]], [[1, 1], [5, 1]]])))).to eq([[[0, 0], [0, 4], [4, 4]]])
    end

    it "stay inside of the file" do
      Dir.mktmpdir do |directory|
        path = File.join(directory, "font.ttf")
        read = lambda do |bytes|
          File.binwrite(path, bytes)
          Glyphic.load(path, size: 16).glyph("A").width
        end
        tables = [0, 1, 0, 0].pack("C4")
        directory_of = ->(count, *records) { tables + [count, 0, 0, 0].pack("n4") + records.map { |tag, offset, length| [tag, 0, offset, length].pack("a4N3") }.join }
        wrong = "invalid TrueType table directory"
        [tables, directory_of.call(0)[0, 11], directory_of.call(1, ["head", 0, 0])[0, 27], directory_of.call(2, ["head", 0, 0])].each { |bytes| expect { read.call(bytes) }.to raise_error(Glyphic::UnsupportedError, wrong) }
        # These end exactly behind the directory, so only their tables are missing.
        [directory_of.call(0), directory_of.call(1, ["maxp", 28, 0])].each { |bytes| expect { read.call(bytes) }.to raise_error(Glyphic::UnsupportedError) { |error| expect(error.message).not_to include("invalid TrueType table") } }
        [[29, 0], [28, 1], [0, 29], [27, 2]].each { |offset, length| expect { read.call(directory_of.call(1, ["head", offset, length])) }.to raise_error(Glyphic::UnsupportedError, "invalid TrueType table data") }
        expect(read.call(ttf)).to eq(16)
      end
    end

    it "have 16 to 16384 units for the size of the font" do
      { 16 => 64, 16_384 => 1 }.each { |units, width| expect(load_ttf(size: 16, units_per_em: units, hmtx: [units, 0].pack("n2") * 3).text_width("A")).to eq(16), width.to_s }
      [15, 16_385].each { |units| expect { load_ttf(units_per_em: units) }.to raise_error(Glyphic::UnsupportedError, "invalid TrueType units per em") }
    end

    it "leave out only points that lie on the line between their neighbors" do
      thin = ->(*points) { Glyphic::Contours.thin(points) }
      expect(thin.call([0, 0], [5, 0.005], [10, 0], [10, 10])).to eq([[0, 0], [10, 0], [10, 10]])
      expect(thin.call([0, 0], [5, 0.02], [10, 0], [10, 10]).length).to eq(4)
      # A tip beyond the next point counts by its distance from that point, or from the last one if both are the same.
      expect(thin.call([100, 100], [110.005, 100], [110, 100], [100, 90])).to eq([[100, 100], [110, 100], [100, 90]])
      expect(thin.call([100, 100], [110.02, 100], [110, 100], [100, 90]).length).to eq(4)
      expect(thin.call([100, 100], [100, 103], [100, 100], [90, 100]).length).to eq(4)
    end

    it "are read from the long and the short form of the points" do
      contours = [[[-20, 5], [-20, 45], [30, 45], [30, 25], [10, 25], [10, 5]], [[40, 0], [40, 300], [345, 300], [345, 299], [41, 299], [41, 1]]]
      [{}, { short: true }, { short: true, instructions: "\1\2\3" }].each do |form|
        expect(outlines(load_glyphs(simple_glyph(contours, **form)))).to eq(contours), form.inspect
      end
      # The positions of the glyphs can have two bytes, which count pairs.
      square, line = [[[0, 0], [0, 8], [8, 8], [8, 0]]], [[[2, 0], [2, 9], [3, 9], [3, 0]]]
      glyphs = [square, line].map { |points| simple_glyph(points).then { |glyph| glyph.bytesize.odd? ? "#{glyph}\0" : glyph } }
      half = load_glyphs(*glyphs, head: "\0" * 18 + [1024].pack("n") + "\0" * 32, loca: [0, 0, glyphs[0].bytesize / 2, glyphs.sum(&:bytesize) / 2].pack("n4"))
      expect([outlines(half, "A"), outlines(half, "B")]).to eq([square, line])
    end

    it "follow the curves between the points" do
      # Points off the curve have a point on it between them, which a font can leave out. A contour can start anywhere.
      explicit = [[0, 0], [0, 40, false], [40, 40], [60, 40, false], [80, 20], [100, 0, false], [60, -20], [20, -40, false]]
      implicit = explicit.values_at(0, 1, 2, 3, 5, 7)
      curves = [[[0, 0], [0, 40], [40, 40]], [[40, 40], [60, 40], [80, 20]], [[80, 20], [100, 0], [60, -20]], [[60, -20], [20, -40], [0, 0]]]
      samples = curves.flat_map do |points|
        (0..40).map { |step| [0, 1].map { |axis| a, b, c = points.map { |point| point[axis] }; t = step / 40.0; a * (1 - t)**2 + 2 * b * t * (1 - t) + c * t * t } }
      end
      distance = lambda do |(x, y), line|
        line.each_cons(2).reject { |one, other| one == other }.map do |(ax, ay), (bx, by)|
          along = (((x - ax) * (bx - ax) + (y - ay) * (by - ay)) / ((bx - ax)**2 + (by - ay)**2)).clamp(0, 1)
          Math.hypot(x - ax - along * (bx - ax), y - ay - along * (by - ay))
        end.min
      end
      follow = lambda do |outline|
        closed = outline + outline.first(1)
        outline.all? { |point| distance.call(point, samples) < 0.1 } && samples.all? { |point| distance.call(point, closed) < 0.1 }
      end

      wanted = outlines(load_glyphs(simple_glyph([explicit])))[0]
      expect(follow.call(wanted)).to be(true)
      expect(wanted.length).to be_between(100, 1200)
      # Smaller curves need fewer points.
      expect(outlines(load_glyphs(simple_glyph([explicit]), size: 102.4))[0].length).to be_between(wanted.length / 5, wanted.length / 2)
      6.times { |start| expect(follow.call(outlines(load_glyphs(simple_glyph([implicit.rotate(start)])))[0])).to be(true), "from point #{start}" }
      two = outlines(load_glyphs(simple_glyph([[[200, 0], [200, 9], [209, 0]], implicit, [[300, 0], [300, 9], [309, 0]]])))
      expect(two.map(&:length)).to eq([3, outlines(load_glyphs(simple_glyph([implicit])))[0].length, 3])
    end

    it "put the parts of a glyph together" do
      part = [[2, 1], [2, 11], [22, 11]]
      other = [[0, 0], [0, 5], [5, 0]]
      half = ->(value) { (value * 16_384).round }
      # The flags, the glyph, how it is moved, its matrix, and the matrix in the full form.
      cases = {
        [2, [30, -7], [], [1, 0, 0, 1]] => [30, -7], [3, [300, -200], [], [1, 0, 0, 1]] => [300, -200], [2 | 8, [3, 4], [0.5], [0.5, 0, 0, 0.5]] => [3, 4],
        [3 | 64, [3, 4], [1.5, -0.5], [1.5, 0, 0, -0.5]] => [3, 4], [2 | 128, [3, 4], [0.5, 0.25, -1, 1.5], [0.5, 0.25, -1, 1.5]] => [3, 4],
        # The third point of the part goes to the second point before it.
        [0, [1, 2], [], [1, 0, 0, 1]] => [0 - 22, 5 - 11], [1 | 8, [1, 2], [0.5], [0.5, 0, 0, 0.5]] => [0 - 11, 5 - 5.5]
      }
      cases.each do |(flags, arguments, scales, (a, b, c, d)), (dx, dy)|
        transformed = part.map { |x, y| [x * a + y * c + dx, x * b + y * d + dy] }
        packed = arguments.pack(flags.anybits?(1) ? "s>2" : "c2")
        records = [2 | 32, 2, 0, 0].pack("n2c2") + [flags | 32, 1].pack("n2") + packed + scales.map(&half).pack("s>*") + [3, 2, 400, 0].pack("n2s>2")
        left = [other, transformed, other.map { |x, y| [x + 400, y] }].flatten(1).map(&:first).min
        font = load_glyphs(simple_glyph([part]), simple_glyph([other]), [-1, left.round, 0, 0, 0].pack("s>5") + records)
        expect(outlines(font, "C")).to eq([other, transformed, other.map { |x, y| [x + 400, y] }]), flags.to_s
      end

      endless = [-1, 0, 0, 0, 0, 2, 1, 0].pack("s>5n2n")
      expect { load_glyphs(endless).glyph("A") }.to raise_error(Glyphic::UnsupportedError, /cyclic/)
      [[1, 9], [9, 1]].each do |arguments|
        broken = [-1, 0, 0, 0, 0].pack("s>5") + [2 | 32, 1, 0, 0].pack("n2c2") + [0, 1, *arguments].pack("n2c2")
        expect { load_glyphs(simple_glyph([part]), broken).glyph("B") }.to raise_error(Glyphic::UnsupportedError, /point index/)
      end
    end

    it "are the same for every way to write them in CFF" do
      n = ->(*values) { cff_number(*values) }
      drawing = ->(*code) { outlines(load_otf([[14], code + [14], [14]], size: 1024)) }
      move = [n.(3, 4), 21]
      curve = ->(*values) { [n.(*values), 8] }
      line = ->(*values) { [n.(*values), 5] }
      close = line.(0, -9)
      {
        # Lines
        [n.(5, 6, -7), 6] => [line.(5, 0), line.(0, 6), line.(-7, 0)],
        [n.(5, 6, -7), 7] => [line.(0, 5), line.(6, 0), line.(0, -7)],
        [n.(5, 6, -7, 8), 5] => [line.(5, 6), line.(-7, 8)],
        # Curves, and curves with a line
        [n.(1, 9, 8, 7, 6, -5, 9, 1, 7, 2, 6, 3), 8] => [curve.(1, 9, 8, 7, 6, -5), curve.(9, 1, 7, 2, 6, 3)],
        [n.(1, 9, 8, 7, 6, -5, 4, -20), 24] => [curve.(1, 9, 8, 7, 6, -5), line.(4, -20)],
        [n.(4, -20, 1, 9, 8, 7, 6, -5), 25] => [line.(4, -20), curve.(1, 9, 8, 7, 6, -5)],
        # Curves that start and end in the direction of an axis
        [n.(9, 8, 7, 6, 5, 4, 3, 2), 26] => [curve.(0, 9, 8, 7, 0, 6), curve.(0, 5, 4, 3, 0, 2)],
        [n.(1, 9, 8, 7, 6, 5, 4, 3, 2), 26] => [curve.(1, 9, 8, 7, 0, 6), curve.(0, 5, 4, 3, 0, 2)],
        [n.(9, 8, 7, 6, 5, 4, 3, 2), 27] => [curve.(9, 0, 8, 7, 6, 0), curve.(5, 0, 4, 3, 2, 0)],
        [n.(1, 9, 8, 7, 6, 5, 4, 3, 2), 27] => [curve.(9, 1, 8, 7, 6, 0), curve.(5, 0, 4, 3, 2, 0)],
        [n.(9, 8, 7, 6, 5, 4, 3, 2), 30] => [curve.(0, 9, 8, 7, 6, 0), curve.(5, 0, 4, 3, 0, 2)],
        [n.(9, 8, 7, 6, 5, 4, 3, 2, 1), 30] => [curve.(0, 9, 8, 7, 6, 0), curve.(5, 0, 4, 3, 1, 2)],
        [n.(9, 8, 7, 6, 5), 31] => [curve.(9, 0, 8, 7, 5, 6)],
        [n.(9, 8, 7, 6, 5, 4, 3, 2), 31] => [curve.(9, 0, 8, 7, 0, 6), curve.(0, 5, 4, 3, 2, 0)],
        # Two curves that make a flat bow
        [n.(9, 8, 7, 6, 5, 4, 3), 12, 34] => [curve.(9, 0, 8, 7, 6, 0), curve.(5, 0, 4, -7, 3, 0)],
        [n.(9, 1, 8, 7, 6, 5, 4, -2, 3), 12, 36] => [curve.(9, 1, 8, 7, 6, 0), curve.(5, 0, 4, -2, 3, -6)],
        [n.(9, 1, 8, 7, 6, 2, 5, 3, 4, -2, 3, 1, 50), 12, 35] => [curve.(9, 1, 8, 7, 6, 2), curve.(5, 3, 4, -2, 3, 1)],
        [n.(9, 1, 8, 7, 6, 2, 5, 3, 4, -2, 3), 12, 37] => [curve.(9, 1, 8, 7, 6, 2), curve.(5, 3, 4, -2, 3, -11)],
        [n.(1, 9, 7, 8, 2, 6, 3, 5, -2, 4, 3), 12, 37] => [curve.(1, 9, 7, 8, 2, 6), curve.(3, 5, -2, 4, -11, 3)],
        # Numbers in one, two, three, and five bytes
        [139 + 100, 139 - 100, 5] => [line.(100, -100)],
        [247, 0, 250, 255, 5] => [line.(108, 1131)],
        [251, 0, 254, 255, 5] => [line.(-108, -1131)],
        [255, 0, 5, 0, 0, 255, 255, 250, 0, 0, 5] => [line.(5, -6)],
        # Hints, and masks with a bit for each of them
        [n.(1, 2), 1, n.(1, 2, 3, 4), 3, n.(*[1] * 10), 23, 19, 21, line.(5, 6), 20, 21, line.(7, 8)] => [line.(5, 6), line.(7, 8)],
        [n.(1, 2), 18, n.(*[1] * 16), 19, 21, 21, line.(5, 6)] => [line.(5, 6)]
      }.each do |code, basic|
        wanted = drawing.(move, basic, close)
        expect(wanted[0].length).to be >= 3
        expect(drawing.(move, code, close)).to eq(wanted), code.inspect
      end

      triangle = [line.(9, 0), line.(0, 9)]
      # The number in front of the first move belongs to the width of the glyph. A move ends a contour.
      [[n.(3, 4), 21], [n.(77, 3, 4), 21], [n.(3), 22, n.(4), 4], [n.(77, 3), 22, n.(4), 4], [n.(77, 4), 4, n.(3), 22]].each do |start|
        expect(drawing.(start, triangle, n.(50, 0), 21, triangle)).to eq([[[3, 4], [12, 4], [12, 13]], [[62, 13], [71, 13], [71, 22]]])
      end
      expect { drawing.(move, 9) }.to raise_error(Glyphic::UnsupportedError, /operator 9/)
      expect { drawing.(move, n.(1, 2, 3), 5) }.to raise_error(Glyphic::UnsupportedError, /invalid CFF charstring/)
    end

    it "are smooth where CFF fonts have curves" do
      # A curve from the origin to (90, 0) that rises to three quarters of 80.
      points = outlines(load_otf([[14], [cff_number(0, 0), 21, cff_number(0, 80, 90, 0, 0, -80), 8, 14], [14]], size: 1024))[0]
      expect(points.length).to be_between(50, 500)
      expect(points.map(&:last).max).to be_within(0.01).of(60)
      # The place on the curve follows from the horizontal position 90 * (3 * t * t - 2 * t * t * t).
      points.each do |x, y|
        t = (0.0..1.0).bsearch { |value| 90 * (3 * value**2 - 2 * value**3) >= x } || 1
        expect(y).to be_within(0.1).of(240 * t * (1 - t))
      end
    end

    it "use the subroutines of all sizes" do
      line = ->(length) { [cff_number(length), 6, 11] }
      up = [cff_number(9), 7]
      [[3, 107], [1239, 107], [1240, 1131]].each do |count, bias|
        subroutines = Array.new(count) { [11] }
        subroutines[2] = line.call(9)
        subroutines[count - 1] = line.call(7)
        first = [cff_number(0, 0), 21, cff_number(2 - bias), 10, up, 14]
        last = [cff_number(0, 0), 21, cff_number(count - 1 - bias), 10, up, 14]
        font = load_otf([[14], first, last], subroutines: subroutines, size: 1024)
        expect(outlines(font, "A")).to eq([[[0, 0], [count == 3 ? 7 : 9, 0], [count == 3 ? 7 : 9, 9]]])
        expect(outlines(font, "B")).to eq([[[0, 0], [7, 0], [7, 9]]])
      end
      # A glyph can end in a subroutine. Ten of them can call each other.
      chain = Array.new(12) { |index| [cff_number(index + 1 - 107), 10, 11] }
      chain[9] = [cff_number(9), 6, up, 14]
      font = load_otf([[14], [cff_number(0, 0), 21, cff_number(-107), 10, cff_number(5), 6, 14], [14]], subroutines: chain, size: 1024)
      expect(outlines(font)).to eq([[[0, 0], [9, 0], [9, 9]]])
      deep = load_otf([[14], [cff_number(-107), 10, 14], [14]], subroutines: [*Array.new(11) { |index| [cff_number(index + 1 - 107), 10, 11] }, [11]], size: 1024)
      expect { deep.glyph("A") }.to raise_error(Glyphic::UnsupportedError, /nested too deeply/)
      [-108, 2 - 107].each do |number|
        expect { load_otf([[14], [cff_number(number), 10, 14], [14]], subroutines: [[11], [11]], size: 1024).glyph("A") }.to raise_error(Glyphic::UnsupportedError, /subroutine/)
      end
    end
  end

  describe Glyphic::Contours do
    let(:contours) { described_class.new }

    def bounds = contours.to_a.flatten(1).transpose.map(&:minmax)

    it "collects the letters of a font at the places of their pixels" do
      font = load_ttf(size: 16)
      expect(font.draw(contours, 3, 5, "AB")).to equal(contours)

      expect(contours.map(&:sort)).to eq([3, 19].map { |x| [[x, 5], [x, 21], [x + 16, 5], [x + 16, 21]] })
      expect(contours.svg_path).to eq("M3 21L19 21L19 5L3 5ZM19 21L35 21L35 5L19 5Z")
    end

    it "follows boxes, turns, underlines, and variable fonts" do
      font = load_ttf(size: 16)
      font.draw_text_box(contours, x: 10, y: 0, width: 40, text: "A A A", align: :right)
      expect(bounds).to eq([[10, 50], [0, 32]])

      turned = described_class.new
      font.draw(turned, 0, 0, "AB", angle: 90)
      expect(turned.to_a.flatten(1).transpose.map(&:minmax)).to eq([[-16, 0], [0, 32]])
      expect(font.draw(described_class.new, 0, 0, "A", underline: true).count).to eq(2)

      bold = load_ttf(size: 16, axes: { wght: 800 }, fvar: fvar, gvar: gvar(["", wider, ""]))
      expect(bold.draw(described_class.new, 0, 0, "A").first.map(&:first).max).to eq(24)
    end

    it "places outlines by their left side bearing, and turns them around a point" do
      font = load_ttf(size: 16, hmtx: [1024, 0, 2048, 256, 1024, 0].pack("n6"))
      expect(font.draw(described_class.new, 3, 5, "A").first.sort).to eq([[7, 5], [7, 21], [23, 5], [23, 21]])
      font.draw(contours, 3, 5, "A", angle: 30)
      cosine, sine = Math.cos(Math::PI / 6), Math.sin(Math::PI / 6)
      expected = [[4, 0], [4, 16], [20, 0], [20, 16]].map { |x, y| [3 + x * cosine - y * sine, 5 + x * sine + y * cosine] }
      contours.first.sort.zip(expected.sort) { |point, wanted| point.zip(wanted) { |one, other| expect(one).to be_within(1e-9).of(other) } }
      expect(contours.svg_path).to match(/\AM(-?\d+(\.\d{1,3})? -?\d+(\.\d{1,3})?L?){4}Z\z/)
      expect(contours.svg_path.scan(/[-\d.]+/).map(&:to_f)).to eq(contours.first.flatten.map { |value| value.round(3) })
      expect(contours.each).to be_a(Enumerator)
      expect(contours.each { nil }).to equal(contours)
    end

    it "keeps the tips of lines that run back" do
      # A tip beyond the end of the line to the next point, and one before its start.
      { [[0, 0], [1024, 0], [512, 0], [512, 512], [0, 512]] => [0, 16], [[256, 0], [0, 0], [512, 0], [512, 512], [256, 512]] => [0, 8] }.each do |outline, limits|
        steps = outline.transpose.map { |values| [values[0], *values.each_cons(2).map { |one, other| other - one }] }
        glyph = [1, *outline.transpose.map(&:min), *outline.transpose.map(&:max)].pack("s>5") + [4, 0].pack("n2") + [1].pack("C") * 5 + steps.flatten.pack("s>*")
        points = load_ttf(size: 16, glyph: glyph).draw(described_class.new, 0, 0, "A").first
        expect([points.map(&:first).minmax, points.length]).to eq([limits, 5])
      end
    end

    it "keeps curves within a hundredth of a pixel, with few points" do
      # A circle whose points all lie off the curve.
      corners = [1, 0, 0, 1024, 1024].pack("s>5") + [3, 0].pack("n2") + [0, 0, 0, 0].pack("C4") + [0, 1024, 0, -1024, 0, 0, 1024, 0].pack("s>8")
      load_ttf(size: 100, glyph: corners).draw(contours, 0, 0, "A")
      # Four parabolas in place of the quarters of a circle.
      distances = contours.first.map { |x, y| Math.hypot(x - 50, y - 50) }

      expect(contours.count).to eq(1)
      expect(contours.first.length).to be_between(100, 200)
      expect(distances).to all(be_between(49.99, 53.1))
    end

    it "makes rectangles of bitmap fonts" do
      image = Tessel::Image.new(40, 12)
      Glyphic.default.draw(image, 1, 2, "Hi!")
      Glyphic.default.draw(contours, 1, 2, "Hi!")
      covered = contours.flat_map do |points|
        (left, right), (top, bottom) = points.transpose.map(&:minmax)
        [*left...right].product([*top...bottom])
      end

      expect(covered).to match_array([*0...40].product([*0...12]).select { |x, y| image[x, y][3].positive? })
      expect(contours.count).to be < 12
    end

    it "explains what has no outlines" do
      picture = Glyphic::Glyph.new(advance: 1, bearing_x: 0, bearing_y: 1, width: 1, height: 1, image: Tessel::Image.new(1, 1))
      emoji = Glyphic::Font.new({ 65 => picture }, line_height: 1, ascent: 1)

      expect { emoji.draw(contours, 0, 0, "A") }.to raise_error(Glyphic::UnsupportedError, /emoji/)
      expect { Glyphic.default.draw(contours, 0, 0, "A", outline: "#000") }.to raise_error(ArgumentError, /outline:/)
    end
  end

  describe "vertical text" do
    # Full-width squares with a hole for each side, so that a turned letter differs, and half-width ones for ASCII.
    let(:font) do
      block = ->(width, height, advance) { Glyphic::Glyph.new(width: width, height: height, bearing_x: 0, bearing_y: height, advance: advance, alpha: "\xFF".b * (width * height)) }
      glyphs = "\u3042\u5B57\u3001".chars.to_h { |character| [character.ord, block.(character == "\u3001" ? 2 : 10, character == "\u3001" ? 2 : 8, 10)] }
      glyphs.update((0x21..0x7E).to_h { |codepoint| [codepoint, block.(3, 6, 5)] })
      Glyphic::Font.new(glyphs, line_height: 10, ascent: 9)
    end

    def rows(image) = Array.new(image.height) { |y| Array.new(image.width) { |x| image[x, y][3].positive? ? "#" : "." }.join }

    def box(image)
      rows = rows(image)
      lines = rows.each_index.select { |y| rows[y].include?("#") }
      columns = (0...image.width).select { |x| rows.any? { |row| row[x] == "#" } }
      [columns.min, lines.min, columns.max, lines.max]
    end

    it "sets columns from right to left and breaks them at a height" do
      expect(font.measure_vertical("\u3042\u3042\u3042\n\u5B57")).to eq([20, 30])
      expect(font.measure_vertical("\u3042" * 5, height: 25)).to eq([30, 20])
      expect(font.measure_vertical("\u3042\u3042\n\u3042", line_spacing: 1.5)).to eq([25, 20])
      expect(font.measure_vertical("\u3042\u3042\u3001", height: 20)).to eq([20, 20])
      expect(font.measure_vertical("")).to eq([0, 0])
      image = Tessel::Image.new(40, 40)
      font.draw_vertical(image, 40, 0, "\u3042\u3042\n\u5B57", height: 40, align: :bottom)
      expect([image[35, 25][3], image[35, 5][3], image[25, 35][3], image[25, 25][3], image[15, 35][3]]).to eq([255, 0, 255, 0, 0])
      expect { font.draw_vertical(image, 0, 0, "a", align: :left) }.to raise_error(ArgumentError, /:top, :middle, or :bottom/)
    end

    it "lays words on their side, and keeps short numbers and commas upright" do
      # The top of a letter points to the right.
      expect(box(font.render_vertical("ab"))).to eq([1, 0, 6, 7])
      expect(font.measure_vertical("ab\u3042")).to eq([10, 20])
      expect(font.measure_vertical("\u3042" "12" "\u3042")).to eq([10, 30])
      expect(box(font.render_vertical("12"))).to eq([0, 3, 7, 8])
      expect(font.measure_vertical("\u3042" "123" "\u3042!?")).to eq([10, 45])
      expect(box(font.render_vertical("\u3001"))).to eq([6, 1, 7, 2])
    end

    it "spaces characters, and draws an outline below all of them" do
      expect(font.with_letter_spacing(3).measure_vertical("\u3042\u3042")).to eq([10, 23])
      image = font.render_vertical("\u3042a", padding: 1, color: "#ff0000", outline: "#0000ff")
      expect(image.bytes.unpack("N*").tally).to match(0 => anything, 0xff0000ff => 80 + 18, 0x0000ffff => be > 40)
    end

    it "leaves room between the parts of a column and around it" do
      glyphs = { "\u3042" => 10, "1" => 5, "2" => 5, "!" => 3, "a" => 5 }.to_h do |character, advance|
        [character.ord, Glyphic::Glyph.new(width: advance - 2, height: 4, bearing_x: 1, bearing_y: 6, advance: advance, alpha: "\xFF".b * (advance - 2) * 4)]
      end
      narrow = Glyphic::Font.new(glyphs, line_height: 10, ascent: 8)
      image = narrow.with_letter_spacing(3).render_vertical("\u3042\u3042a", padding: 2)
      expect([image.width, image.height]).to eq([10 + 4, 10 + 3 + 10 + 3 + 5 + 4])
      apart = Tessel::Image.new(image.width, image.height)
      [["\u3042", 2], ["\u3042", 15], ["a", 28]].each { |text, y| narrow.draw_vertical(apart, 12, y, text) }
      expect(rows(image)).to eq(rows(apart))

      # Each short number has the shape of its own characters.
      groups = narrow.render_vertical("12\u304212\u3042!!\u30421")
      parts = [["12", 0], ["\u3042", 10], ["12", 20], ["\u3042", 30], ["!!", 40], ["\u3042", 50], ["1", 60]]
      apart = Tessel::Image.new(10, 70)
      parts.each { |text, y| narrow.draw_vertical(apart, 10, y, text) }
      expect(rows(groups)).to eq(rows(apart))
      expect(rows(narrow.render_vertical("!!"))).not_to eq(rows(narrow.render_vertical("12")))
      expect(narrow.measure_vertical("12".encode("US-ASCII"))).to eq([10, 10])
      # Voicing marks join their letter where the font has the result.
      voiced = Glyphic::Font.new({ 0x304B => narrow.glyph("a"), 0x304C => narrow.glyph("1") }, line_height: 10, ascent: 8)
      expect(rows(voiced.render_vertical("\u304B\u3099"))).to eq(rows(voiced.render_vertical("\u304C")))

      # A column that is lower than the given height ends at its last character.
      expect(narrow.render_vertical("\u3042", height: 35, align: :bottom).height).to eq(10)
      # A font without Japanese letters has cells as high as its lines.
      plain = Glyphic::Font.new({ 0x61 => narrow.glyph("a") }, line_height: 12, ascent: 8)
      expect(plain.measure_vertical("\u5B57\u5B57")).to eq([12, 24])
    end

    it "moves letters on their side as in a line" do
      kern = [0, 1, 0, 20, 1, 1, 0, 0, 0, 1, 2].pack("n11") + [-512].pack("s>")
      font = load_ttf(kern: kern)
      # Letters do not move towards upright characters.
      mixed = load_ttf(kern: kern, cmap: [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 40, 0, 2, 0x41, 0x41, 1, 0x3042, 0x3042, 2].pack("n2N*"))
      expect([mixed.text_width("A\u3042"), mixed.measure_vertical("A\u3042")[1]]).to eq([15, 20])
      expect(font.text_width("AB")).to eq(15)
      expect(font.measure_vertical("AB")).to eq([font.line_height, 15])
      expect(font.measure_vertical("A\u5B57B")).to eq([font.line_height, 20 + font.line_height])
    end

    it "finds the vertical shapes in all lookups of the feature" do
      bracket = [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 28, 0, 1, 0x300C, 0x300D, 1].pack("n2N6")
      # The glyphs 0, 1, and 2 have different widths. A coverage lists the glyphs, and a distance or a list the new ones.
      distance = ->(glyphs, change) { [1, 6, change, 1, glyphs.length, *glyphs].pack("n*") }
      list = ->(glyphs) { [2, 6 + glyphs.length * 2, glyphs.length, *glyphs.values, 1, glyphs.length, *glyphs.keys].pack("n*") }
      other = [1, 1].pack("n2")
      {
        [{ "vert" => [0] }, [[1, distance.call([1, 2], 0xFFFF)]]] => [0, 1],
        [{ "vert" => [0] }, [[1, list.call({ 1 => 2, 2 => 0 })]]] => [2, 0],
        [{ "kern" => [0], "liga" => [0], "vert" => [2, 1] }, [[1, distance.call([1, 2], 0xFFFF)], [1, list.call({ 1 => 0, 2 => 0 })], [1, list.call({ 1 => 2 })]]] => [2, 0],
        [{ "vert" => [0] }, [[1, list.call({ 1 => 2 }), list.call({ 1 => 0, 2 => 1 })]]] => [2, 1],
        [{ "vert" => [0, 1] }, [[4, other], [7, extension(1, list.call({ 1 => 2, 2 => 1 }))]]] => [2, 1],
        [{ "vert" => [0] }, [[7, extension(4, other), extension(1, distance.call([2], 0xFFFE))]]] => [nil, 0]
      }.each do |(features, lookups), glyphs|
        font = load_ttf(size: 8, cmap: bracket, hmtx: [0, 0, 1024, 0, 2048, 0].pack("n6"), GSUB: gsub(features, lookups))
        expect(["\u300C", "\u300D"].map { |character| font.vertical_glyph(character)&.advance&./(8) }).to eq(glyphs)
      end
    end

    it "takes the shapes of the font for vertical text" do
      bracket = [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 28, 0, 1, 0x300C, 0x300C, 1].pack("n2N6")
      substitutions = { "a list" => [2, 8, 1, 2, 1, 1, 1], "a distance" => [1, 6, 1, 1, 1, 1], "nothing" => [1, 6, 1, 1, 1, 2] }
      substitutions.each do |name, table|
        gsub = [1, 0, 0, 10, 24, 1].pack("n6") + "vert" + [8, 0, 1, 0, 1, 4, 1, 0, 1, 8, *table].pack("n*")
        font = load_ttf(size: 8, cmap: bracket, GSUB: gsub)
        expect(font.vertical_glyph("\u300C").nil?).to eq(name == "nothing"), name
        expect(load_ttf(size: 8, cmap: bracket, GSUB: gsub.byteslice(0..-3)).vertical_glyph("\u300C")).to be_nil
      end
      form = Glyphic::Font.new({ 0xFE41 => font.glyph("a") }, line_height: 10, ascent: 9)
      expect(Glyphic::Chain.new(form).vertical_glyph("\u300C")).to be_nil
      expect(form.vertical_glyph("\u300C")).to eq(font.glyph("a"))
    end
  end

  describe "text from right to left" do
    let(:font) do
      codepoints = [*0x20..0x7E, *0x5D0..0x5EA, *0x5B0..0x5BC, *0x600..0x6FF, *0xFB50..0xFBFF, *0xFC5E..0xFC62, *0xFE80..0xFEFC]
      glyphs = codepoints.to_h { |codepoint| [codepoint, Glyphic::Glyph.new(width: 4, height: 1, bearing_x: 0, bearing_y: 1, advance: 6, alpha: "\xFF".b * 4)] }
      Glyphic::Font.new(glyphs, line_height: 10, ascent: 8)
    end

    def drawn(text, **options) = Glyphic::Layout.paragraphs(text, font, **options).flatten

    it "joins Arabic letters by their place in the word" do
      expect(drawn("\u0628\u0628\u0628 \u0628")).to eq(["\uFE8F \uFE90\uFE92\uFE91"])
      # Alef and hamza do not join the next letter, and nothing joins hamza.
      expect(drawn("\u0628\u0627\u0628\u0621")).to eq(["\uFE80\uFE8F\uFE8E\uFE91"])
      # Persian writes the parts of a word apart with a character that has no width.
      expect(drawn("\u0645\u06CC\u200C\u062E")).to eq(["\uFEA5\uFBFD\uFEE3"])
      # Lam and alef are one letter, and a shadda takes its vowel.
      expect(drawn("\u0628\u0644\u0627")).to eq(["\uFEFC\uFE91"])
      expect(drawn("\u0628\u064E\u0651")).to eq(["\uFE8F\uFC60"])
    end

    it "keeps letters without a joined shape in the font" do
      plain = Glyphic::Font.new({ 0x628 => font.glyph("\u0628") }, line_height: 10, ascent: 8)
      expect(Glyphic::Layout.lines("\u0628\u0628", plain)).to eq(["\u0628\u0628"])
    end

    it "keeps numbers and words in other scripts in their direction" do
      expect(drawn("\u05D0\u05D1 12 (ab c) \u05D2")).to eq(["\u05D2 (ab c) 12 \u05D1\u05D0"])
      expect(drawn("ab \u05D0\u05D1, \u05D2 (x)")).to eq(["ab \u05D2 ,\u05D1\u05D0 (x)"])
      expect(drawn("ab \u05D0 12.5%")).to eq(["ab 12.5% \u05D0"])
      expect(drawn("plain (text) 1, 2")).to eq(["plain (text) 1, 2"])
    end

    it "keeps the signs of a number with it, as the rules of Unicode tell" do
      {
        "\u05D0 1,234.5 \u05D1" => "\u05D1 1,234.5 \u05D0",
        "\u05D0 1, 2 \u05D1" => "\u05D1 2 ,1 \u05D0",
        "\u05D0 1+2 \u05D1" => "\u05D1 1+2 \u05D0",
        "\u05D0 1++2 \u05D1" => "\u05D1 2++1 \u05D0",
        "\u05D0 $50 \u05D1" => "\u05D1 $50 \u05D0",
        "\u05D0 50%% \u05D1" => "\u05D1 50%% \u05D0",
        "\u05D0 % \u05D1" => "\u05D1 % \u05D0",
        "+1 \u05D0 2" => "2 \u05D0 1+",
        "ab \u05D0 1,2 (3)" => "ab (3) 1,2 \u05D0",
        "\u05D0 ab 1+2 " => " ab 1+2 \u05D0",
        # Behind Arabic letters, only a separator belongs to a number.
        "\u0627 1,2" => "1,2 \uFE8D",
        "\u0627 1+2" => "2+1 \uFE8D",
        "\u0627 50%" => "%50 \uFE8D",
        "\u0627 \u0661\u066C\u0662" => "\u0661\u066C\u0662 \uFE8D"
      }.each { |text, line| expect(drawn(text)).to eq([line]) }
    end

    it "pairs brackets that Unicode has twice" do
      expect(drawn("\u05D0 a\u2329b\u3009")).to eq(["a\u2329b\u3009 \u05D0"])
      expect(drawn("\u05D0 \u2329\u05D1\u232A")).to eq(["\u2329\u05D1\u232A \u05D0"])
      # A line with 64 open brackets has no pairs.
      expect(drawn("\u05D0 #{"(" * 63}a(b)")).to eq(["(a(b#{")" * 63} \u05D0"])
    end

    it "breaks lines before it turns them, by the direction of the paragraph" do
      expect(drawn("\u05D0\u05D0 ab \u05D1\u05D1", width: 30, wrap: :word)).to eq(["ab \u05D0\u05D0", "\u05D1\u05D1"])
      expect(drawn("\u05D0\u05D0\nab \u05D1!", max_lines: 2)).to eq(["\u05D0\u05D0", "ab \u05D1!"])
      expect(drawn("\u05D0\u05D0 ab. \u05D1\u05D1", width: 36, wrap: :word, max_lines: 1)).to eq(["...\u05D0\u05D0"])
    end

    it "draws lines that were broken before like the whole text" do
      text = "\u05D0\u05D0 ab (\u0628\u0644\u0627) \u05D1\u05D1"
      lines = Glyphic::Layout.lines(text, font, width: 36, wrap: :word)
      expect(lines.map { |line| drawn(line) }).to eq(drawn(text, width: 36, wrap: :word).map { |line| [line] })
      expect(drawn("\u200Fab \u05D0")).to eq(["\u05D0 ab"])
    end

    it "puts a vowel in the middle of its letter without moving the next one" do
      image = Tessel::Image.new(20, 10)
      font.draw(image, 0, 0, "\u05D0\u05B8\u05D1")
      expect(font.text_width("\u05D0\u05B8\u05D1")).to eq(12)
      expect((0...20).select { |x| image[x, 7][3].positive? }).to eq([0, 1, 2, 3, 6, 7, 8, 9])
      # The mark keeps its own height.
      letter, mark = [[0, 6], [5, 1]].map { |bearing, width| Glyphic::Glyph.new(advance: 6, bearing_x: 0, bearing_y: bearing, width: width, height: 1, alpha: "\xFF".b * width) }
      image = Glyphic::Font.new({ 0x05D0 => letter, 0x05B8 => mark }, line_height: 12, ascent: 8).render("\u05D0\u05B8")
      expect((0...12).select { |y| (0...image.width).any? { |x| image[x, y][3].positive? } }).to eq([3, 8])
    end
  end

  describe "color emoji" do
    # The left half is red and the right half a translucent blue.
    let(:picture) { Tessel::Image.from_rgba(8, 8, ([255, 0, 0, 255] * 4 + [0, 0, 255, 128] * 4).pack("C*") * 8) }
    let(:png) { Tessel::PNG.encode(picture) }

    def sbix(*glyphs, pixels: 8)
      offsets = glyphs.each_with_object([4 + (glyphs.length + 1) * 4]) { |glyph, all| all << all.last + glyph.bytesize }
      [1, 1, 1, 12].pack("n2N2") + [pixels, 72].pack("n2") + offsets.pack("N*") + glyphs.join
    end

    def apple(left, bottom, type, data) = [left, bottom].pack("s>2") + type + data

    # One strike of 8 pixels with one table for glyph 1.
    def google(index_format, image_format, index, data)
      strike = [56, 0, 1, 0].pack("N4") + "\0".b * 24 + [1, 1, 8, 8, 32, 1].pack("n2C4")
      { CBLC: [3, 0, 1].pack("n2N") + strike + [1, 1, 8, index_format, image_format, 4].pack("n2Nn2N") + index, CBDT: [3, 0].pack("n2") + data }
    end

    it "draws the images of an sbix table in the size of the font" do
      font = load_ttf(size: 4, sbix: sbix("", apple(2, -2, "png ", png), apple(0, 0, "dupe", [1].pack("n"))))
      glyph = font.glyph("A")
      expect(glyph.to_h.slice(:advance, :bearing_x, :bearing_y, :width, :height)).to eq(advance: 4, bearing_x: 1, bearing_y: 3, width: 4, height: 4)
      expect(glyph.alpha).to eq([255, 255, 128, 128].pack("C*") * 4)
      expect(font.glyph("B").image.bytes).to eq(glyph.image.bytes)

      image = font.draw(Tessel::Image.new(8, 8, fill: "#ffffff"), 0, 0, "A", color: "#00ff00")
      expect([image[1, 1], image[4, 4], image[0, 1], image[5, 1]]).to eq([[255, 0, 0, 255], [127, 127, 255, 255], [255] * 4, [255] * 4])
      expect(font.render("A", color: "#00ff0080").bytes.unpack("C*").each_slice(4).to_a).to include([255, 0, 0, 128])
    end

    it "takes the smallest images that are not smaller than the font" do
      strikes = { 0 => "#ffffff", 16 => "#0000ff", 8 => "#00ff00", 32 => "#ff0000" }.map do |pixels, color|
        sbix("", apple(0, 0, "png ", Tessel::PNG.encode(Tessel::Image.new([pixels, 1].max, [pixels, 1].max, fill: color))), pixels: pixels).byteslice(12..)
      end
      offsets = strikes.each_with_object([8 + strikes.length * 4]) { |strike, all| all << all.last + strike.bytesize }
      table = [1, 1, strikes.length, *offsets.first(strikes.length)].pack("n2N*") + strikes.join
      colors = [4, 8, 9, 16, 17, 40].to_h do |size|
        glyph = load_ttf(size: size, sbix: table).glyph("A")
        expect([glyph.width, glyph.height]).to eq([size, size])
        [size, glyph.image[0, 0].first(3)]
      end
      green, blue, red = [0, 255, 0], [0, 0, 255], [255, 0, 0]
      expect(colors).to eq(4 => green, 8 => green, 9 => blue, 16 => blue, 17 => red, 40 => red)
    end

    it "averages the pixels of images that it makes smaller" do
      random = Random.new(1)
      [[8, 5], [1, 8]].each do |width, height|
        source = Array.new(height) { Array.new(width) { [*Array.new(3) { random.rand(256) }, [0, 100, 255].sample(random: random)] } }
        png = Tessel::PNG.encode(Tessel::Image.from_rgba(width, height, source.flatten.pack("C*")))
        image = load_ttf(size: 3, sbix: sbix("", apple(0, 0, "png ", png))).glyph("A").image
        columns, lines = [(width * 3 / 8.0).round, 1].max, (height * 3 / 8.0).round
        expect([image.width, image.height]).to eq([columns, lines])
        # Every pixel is cut into parts that fit into both images.
        lines.times.to_a.product(columns.times.to_a) do |y, x|
          parts = height.times.to_a.product(width.times.to_a).map { |down, right| source[(y * height + down) / lines][(x * width + right) / columns] }
          opacity = parts.sum(&:last)
          expected = opacity.zero? ? [0] * 4 : [*(0..2).map { |channel| parts.sum { |part| part[channel] * part[3] }.quo(opacity).round }, opacity.quo(parts.length).round]
          expect(image[x, y].zip(expected).map { |one, other| (one - other).abs }.max).to be <= (opacity.zero? ? 0 : 1), "#{image[x, y]} is not #{expected}"
        end
      end
    end

    it "places images as the font says, and leaves out what is no image" do
      place = ->(left, bottom) { load_ttf(size: 8, sbix: sbix("", apple(left, bottom, "png ", png))).glyph("A").to_h.values_at(:bearing_x, :bearing_y) }
      expect([[0, 0], [0, 2], [2, 0]].map { |place_of| place.call(*place_of) }).to eq([[0, 7], [0, 10], [2, 8]])
      nothing = { "a copy of no glyph" => apple(0, 0, "dupe", [3].pack("n")), "another format" => apple(0, 0, "jpg ", png), "no data" => apple(0, 0, "png ", "") }
      nothing.each { |name, data| expect(load_ttf(size: 8, sbix: sbix("", data, apple(0, 0, "png ", png))).glyph("A").image).to be_nil, name }
      # The outline of a glyph stands in for an image that is missing. Without outlines, nothing is left but the width.
      expect(load_ttf(size: 8, sbix: sbix("", "", apple(0, 0, "png ", png))).glyph("A").to_h.values_at(:width, :height, :bearing_y)).to eq([8, 8, 8])
      bare = load_ttf(size: 8, glyf: nil, loca: nil, sbix: sbix("", "", apple(0, 0, "png ", png)))
      expect(bare.glyph("A").to_h.slice(:advance, :bearing_x, :bearing_y, :width, :height, :alpha)).to eq(advance: 8, bearing_x: 0, bearing_y: 0, width: 0, height: 0, alpha: "")
      # Without the images, the index means nothing.
      expect(load_ttf(size: 8, CBLC: "x").glyph("A").width).to eq(8)
    end

    it "mirrors the image of another glyph" do
      font = load_ttf(size: 8, sbix: sbix("", apple(0, 0, "png ", png), apple(0, 0, "flip", [1].pack("n"))))
      expect(font.glyph("B").image.bytes).to eq(([0, 0, 255, 128] * 4 + [255, 0, 0, 255] * 4).pack("C*") * 8)
      endless = load_ttf(size: 8, sbix: sbix("", apple(0, 0, "flip", [2].pack("n")), apple(0, 0, "flip", [1].pack("n"))))
      expect(endless.glyph("A").image).to be_nil
    end

    # A font with three glyphs whose second one stands for the emoji and whose third one for a joined emoji.
    def joined(codepoints, **tables)
      groups = codepoints.sort.map { |codepoint| [codepoint, codepoint, 1] }
      cmap = [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 16 + groups.length * 12, 0, groups.length, *groups.flatten].pack("n2N*")
      load_ttf(size: 8, cmap: cmap, sbix: sbix("", apple(0, 0, "png ", png), apple(1, 1, "png ", png)), **tables)
    end

    def named(name) = { post: [0x20000].pack("N") + "\0".b * 28 + [3, 0, 1, 258].pack("n4") + [name.length].pack("C") + name }

    it "joins the characters of flags, skin tones, and professions by the names of the glyphs" do
      { "u1F1EF_u1F1F5" => "\u{1F1EF}\u{1F1F5}", "u1F44D.3" => "\u{1F44D}\u{1F3FD}", "u0031_u20E3" => "1\uFE0F\u20E3",
        "u1F469_u1F680.0" => "\u{1F469}\u200D\u{1F680}", "u1F3C3.2.W.u27A1" => "\u{1F3C3}\u{1F3FC}\u200D\u2640\uFE0F\u200D\u27A1\uFE0F" }.each do |name, text|
        font = joined(text.codepoints.uniq, **named(name))
        expect(font.text_width(text)).to eq(8), name
        expect(font.render(text).bytes).to eq(font.render(Glyphic::Layout.lines(text, font).join).bytes)
        expect(font.measure("#{text} #{text}", width: 12)).to eq([8, font.line_height * 2])
        chain = Glyphic::Chain.new(Glyphic.default, font)
        expect(chain.text_width("a#{text}")).to eq(Glyphic.default.text_width("a") + 8), name
      end
    end

    it "finds names in any order, and only in tables that have them" do
      text = "\u2640\u{1F3FD}"
      post = ->(version, numbers, names) { [version].pack("N") + "\0".b * 28 + [3, *numbers].pack("n*") + names.map { |name| [name.length].pack("C") + name }.join }
      names = ["other", "u2640.3", "u27A1.3"]
      { [0x20000, [0, 257, 259]] => 2, [0x20000, [0, 259, 257]] => 1, [0x20000, [259, 0, 260]] => 0, [0x30000, [0, 259, 257]] => nil, [0x20000, [1, 2, 257]] => nil }.each do |(version, numbers), glyph|
        font = joined(text.codepoints, post: post.call(version, numbers, names), hmtx: [4096, 0, 1024, 0, 3072, 0].pack("n6"))
        # Without the name, both characters keep glyph 1.
        expect(font.text_width(text)).to eq({ 0 => 32, 1 => 8, 2 => 24, nil => 16 }.fetch(glyph)), "#{version} #{numbers}"
      end
      arrow = "\u27A1\u{1F3FD}"
      expect(joined(arrow.codepoints, post: post.call(0x20000, [0, 0, 260], names), hmtx: [0, 0, 1024, 0, 3072, 0].pack("n6")).text_width(arrow)).to eq(24)
    end

    it "leaves a single character with a variation as it is, and reads names that are all of the standard ones" do
      rocket = "\u{1F680}"
      font = joined([0x1F680, 0xFE0F], **named("u1F680"))
      expect(font.join_emoji("a#{rocket}\uFE0F")).to eq("a#{rocket}\uFE0F")
      # A walking person that faces to the right.
      walk = "\u{1F6B6}\u200D\u27A1\uFE0F"
      expect(joined(walk.codepoints.uniq, **named("u1F6B6.0.u27A1")).text_width(walk)).to eq(8)
      standard = joined([0x1F6B6, 0x27A1], post: [0x20000].pack("N") + "\0" * 28 + [3, 0, 1, 2].pack("n4"))
      expect(standard.text_width("\u{1F6B6}")).to eq(8)
      expect(standard.join_emoji(walk)).to eq(walk.delete("\u200D"))
    end

    it "finds ligatures in all lookups" do
      # The glyphs 1 and 2 become one or the other.
      ligature = ->(result) { [1, 8, 1, 14, 1, 1, 1, 1, 4, result, 2, 2].pack("n*") }
      text = "\u{1F44D}\u{1F3FD}"
      wrong = [1, 6, 1, 1, 1, 1].pack("n*")
      {
        [[1, wrong], [4, ligature.call(2)]] => 16, [[4, ligature.call(1), ligature.call(2)]] => 8, [[4, ligature.call(2)], [4, ligature.call(1)]] => 16,
        [[7, extension(1, wrong), extension(4, ligature.call(2))]] => 16
      }.each do |lookups, width|
        font = joined(text.codepoints.reverse, GSUB: gsub({ "ccmp" => [0] }, lookups), hmtx: [0, 0, 1024, 0, 2048, 0].pack("n6"),
                                               cmap: [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 40, 0, 2, 0x1F3FD, 0x1F3FD, 2, 0x1F44D, 0x1F44D, 1].pack("n2N9"))
        expect(font.text_width(text)).to eq(width)
      end
    end

    it "joins characters by the ligatures of the font, and shows the members of an unknown group" do
      woman, rocket, joiner = 0x1F469, 0x1F680, 0x200D
      ligatures = [1, 8, 1, 14, 1, 1, 1, 1, 4, 2, 3, 1, 1].pack("n*")
      gsub = [1, 0, 0, 0, 10].pack("n5") + [1, 4, 4, 0, 1, 8].pack("n6") + ligatures
      font = joined([woman, rocket, joiner], GSUB: gsub)
      expect(font.text_width([woman, joiner, rocket].pack("U*"))).to eq(8)
      expect(font.text_width([woman, joiner, rocket, joiner, woman].pack("U*"))).to eq(24)
      expect(joined([woman, rocket, joiner], GSUB: gsub.byteslice(0..-3)).text_width([woman, joiner, rocket].pack("U*"))).to eq(16)
    end

    it "sets images without a position a little below the baseline, as macOS does" do
      font = load_ttf(size: 8, sbix: sbix("", apple(0, 0, "png ", png), ""))
      expect(font.glyph("A").bearing_y).to eq(7)
      expect(font.glyph("B").image).to be_nil
    end

    it "turns and outlines emoji" do
      font = load_ttf(size: 8, sbix: sbix("", apple(0, 0, "png ", png), ""))
      turned = font.render("A", angle: 90).crop(1, 0, 7, 8)
      expect([turned[3, 0], turned[3, 7]]).to eq([[255, 0, 0, 255], [0, 0, 255, 128]])
      faded = [254, 128].map { |opacity| font.render("A", color: [0, 0, 0, opacity]).bytes.unpack("x3C" * 64).max }
      expect(faded).to eq([254, 128])
      expect(font.draw(Tessel::Image.new(12, 12), 500, 500, "A", angle: 30).bytes).to eq("\0" * 576)
      outlined = font.draw(Tessel::Image.new(12, 12), 2, 2, "A", outline: "#00ff00")
      expect([outlined[1, 5], outlined[2, 5]]).to eq([[0, 255, 0, 255], [255, 0, 0, 255]])
    end

    it "draws the images of a CBDT table without outlines" do
      small = [8, 8, 1, 6, 8].pack("C2c2C")
      big = small + "\0" * 3
      image = [png.bytesize].pack("N") + png
      size = image.bytesize + 5
      {
        [1, 17] => [[0, size].pack("N2"), small + image],
        [3, 17] => [[0, size].pack("n2"), small + image],
        [1, 18] => [[0, size + 3].pack("N2"), big + image],
        [4, 17] => [[1, 1, 0, 2, size].pack("Nn4"), small + image],
        [2, 19] => [[size - 5].pack("N") + big, image],
        [5, 19] => [[size - 5].pack("N") + big + [1, 1].pack("Nn"), image]
      }.each do |(index_format, image_format), (index, data)|
        font = load_ttf(size: 8, glyf: nil, loca: nil, **google(index_format, image_format, index, data))
        expect(font.glyph("A").to_h.slice(:bearing_x, :bearing_y)).to eq(bearing_x: 1, bearing_y: 6)
        expect(font.glyph("A").image.bytes).to eq(picture.bytes)
        expect(font.glyph("B").to_h.slice(:advance, :width, :image)).to eq(advance: 8, width: 0, image: nil)
      end
    end

    it "finds the images of all glyphs in several tables of a CBDT font" do
      pictures = ["#ff0000", "#00ff00"].map { |color| Tessel::PNG.encode(Tessel::Image.new(8, 8, fill: color)) }
      longest = pictures.map(&:bytesize).max
      images = pictures.map { |data| [data.bytesize].pack("N") + data.ljust(longest, "\0".b) }
      metrics = [[8, 8, 1, 6, 8], [8, 8, 2, 7, 8]].map { |values| values.pack("C2c2C") }
      small = metrics.zip(images).map(&:join)
      size = small[0].bytesize
      big = metrics[0] + "\0" * 3
      # The index of a strike lists tables for the glyphs 0, and 1 to 2. The data starts at an odd place.
      build = lambda do |format, image_format, body, data|
        tables = [[0, 0, 16, 1, 2, 24].pack("n2Nn2N"), [1, 17, 0].pack("n2N"), [format, image_format, 9].pack("n2N") + body].join
        strike = ->(pixels, start) { [start, tables.bytesize, 2, 0].pack("N4") + "\0".b * 24 + [0, 2, 1, pixels, 32, 1].pack("n2C4") }
        records = [strike.call(0, 0), strike.call(8, 8 + 48 * 3), strike.call(20, 0)]
        { CBLC: [3, 0, 3].pack("n2N") + records.join + tables, CBDT: "\0".b * 9 + data }
      end
      both = [[1, 6], [2, 7]]
      {
        [1, 17, [0, size, size * 2].pack("N3"), small.join] => both,
        [3, 17, [0, size, size * 2].pack("n3"), small.join] => both,
        [4, 17, [2, 1, 0, 2, size, 3, size * 2].pack("Nn6"), small.join] => both,
        [2, 19, [images[0].bytesize].pack("N") + big, images.join] => [[1, 6]] * 2,
        [5, 19, [images[0].bytesize].pack("N") + big + [2, 1, 2].pack("Nn2"), images.join] => [[1, 6]] * 2
      }.each do |arguments, places|
        font = load_ttf(size: 8, glyf: nil, loca: nil, **build.call(*arguments))
        glyphs = ["A", "B"].map { |character| font.glyph(character) }
        expect(glyphs.map { |glyph| [glyph.bearing_x, glyph.bearing_y] }).to eq(places), arguments.first(2).inspect
        expect(glyphs.map { |glyph| glyph.image[7, 7] }).to eq([[255, 0, 0, 255], [0, 255, 0, 255]])
      end
      # No data, a format without a place for the data, one without metrics, and one that is no PNG.
      [[1, 17, [0, 0, size].pack("N3")], [9, 17, "\0" * 12], [1, 19, [0, size, size * 2].pack("N3")], [1, 1, [0, size, size * 2].pack("N3")]].each do |arguments|
        expect(load_ttf(size: 8, glyf: nil, loca: nil, **build.call(*arguments, small.join)).glyph("A").image).to be_nil
      end
    end

    it "loads several fonts as a chain" do
      Dir.mktmpdir do |directory|
        paths = [{ cmap: [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 28, 0, 1, 66, 66, 2].pack("n2N6") }, { sbix: sbix("", apple(0, 0, "png ", png), "") }].each_with_index.map do |tables, index|
          File.join(directory, "#{index}.ttf").tap { |path| File.binwrite(path, ttf(**tables)) }
        end
        font = Glyphic.load(paths, size: 8)
        expect(font).to be_a(Glyphic::Chain)
        expect("AB".each_char.map { |character| !font.glyph(character).image.nil? }).to eq([true, false])
      end
      expect { Glyphic.load([]) }.to raise_error(ArgumentError, /at least one font/)
    end

    it "leaves out skin tones, which it cannot join to the emoji" do
      font = load_ttf(size: 8)
      expect(font.text_width("\u{1F44D}\u{1F3FD}")).to eq(font.text_width("\u{1F44D}"))
    end

    it "rejects damaged images" do
      ["png ", "dupe"].each { |type| expect { load_ttf(size: 8, sbix: sbix("", apple(0, 0, type, "x"), "")).glyph("A") }.to raise_error(Glyphic::UnsupportedError) }
      expect { load_ttf(size: 8, sbix: sbix("", apple(0, 0, "png ", png.byteslice(0, 40)), "")).glyph("A") }.to raise_error(Glyphic::UnsupportedError, /image/)
      expect { load_ttf(sbix: [1, 1, 0].pack("n2N")) }.to raise_error(Glyphic::UnsupportedError, /no color images/)
    end
  end

  it "adds space between characters when it measures, wraps, and draws" do
    [Glyphic.default, Glyphic::Chain.new(Glyphic.default)].each do |font|
      wide = font.with_letter_spacing(3)
      width = font.text_width("ABC")
      expect([wide.text_width("ABC"), wide.text_width("A"), font.text_width("ABC")]).to eq([width + 6, font.text_width("A"), width])
      expect(wide.with_letter_spacing(-1).text_width("ABC")).to eq(width - 2)
      expect(wide.kerning("e", "\u0301")).to eq(0)

      image = wide.render("ABC")
      apart = Tessel::Image.new(image.width, image.height)
      "ABC".each_char.with_index { |character, index| font.draw(apart, index * (font.text_width("A") + 3), 0, character) }
      expect(image.bytes).to eq(apart.bytes)

      %i[word break_word char].each do |wrap|
        text = "AB CD EF ABCDEFG"
        (30..90).each do |box|
          lines = Glyphic::Layout.lines(text, wide, width: box, wrap: wrap)
          fitting = lines.reject { |line| wrap == :word && !line.include?(" ") }
          expect(fitting.map { |line| wide.text_width(line.rstrip) }.max.to_i).to be <= box
        end
      end
    end
    [nil, "2", Float::NAN].each { |pixels| expect { Glyphic.default.with_letter_spacing(pixels) }.to raise_error(ArgumentError, /letter spacing/) }
  end
end
