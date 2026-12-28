# frozen_string_literal: true

require "stringio"

RSpec.describe "Fonts made of pixels" do
  # Rows of # and . become a character of a BDF file.
  def character(code, *rows, advance: rows.first.to_s.length, x: 0, y: 0)
    width = rows.first.to_s.length
    digits = (width + 7) / 8 * 2
    bitmap = rows.map { |row| format("%0#{digits}X", row.tr("#.", "10").ljust(digits * 4, "0").to_i(2)) if width.positive? }
    ["STARTCHAR c#{code}", "ENCODING #{code}", "SWIDTH 500 0", "DWIDTH #{advance} 0", "BBX #{width} #{rows.length} #{x} #{y}", "BITMAP", *bitmap, "ENDCHAR"].join("\n") + "\n"
  end

  def load(*characters, head: "FONT_ASCENT 6\nFONT_DESCENT 2\n")
    Glyphic::BDF.load(StringIO.new("STARTFONT 2.1\n#{head}CHARS #{characters.length}\n#{characters.join}ENDFONT\n"))
  end

  def rows(glyph) = glyph.alpha.bytes.each_slice([glyph.width, 1].max).map { |row| row.map { |value| { 0 => ".", 255 => "#" }.fetch(value) }.join }

  it "keep the place, the width, and every pixel of their characters" do
    random = Random.new(3)
    shapes = [1, 5, 8, 9, 16, 17].to_h { |width| [width + 64, Array.new(width.clamp(2, 7)) { Array.new(width) { "#.".chars.sample(random: random) }.join }] }
    font = load(*shapes.map { |code, shape| character(code, *shape, advance: code - 60, x: code - 70, y: 70 - code) })
    shapes.each do |code, shape|
      glyph = font.glyph(code.chr)
      expect(rows(glyph)).to eq(shape)
      expect([glyph.width, glyph.height, glyph.advance, glyph.bearing_x, glyph.bearing_y]).to eq([shape.first.length, shape.length, code - 60, code - 70, 70 - code + shape.length])
    end
    expect([font.ascent, font.descent, font.line_height, font.skipped_glyphs]).to eq([6, 2, 8, 0])
  end

  it "show a question mark in place of other characters, or half a line of nothing" do
    mark = character(63, "##", "#.")
    expect(rows(load(mark, character(62, "#"), character(64, "#")).glyph("z"))).to eq(["##", "#."])
    glyph = load(character(62, "#"), character(64, "#")).glyph("z")
    expect([glyph.advance, glyph.bearing_x, glyph.bearing_y, glyph.width, glyph.height, glyph.alpha]).to eq([4, 0, 6, 0, 0, ""])
    box = Glyphic::Glyph.new(advance: 3, bearing_x: 0, bearing_y: 2, width: 1, height: 1, alpha: "\xFF".b)
    question = Glyphic::Glyph.new(advance: 5, bearing_x: 0, bearing_y: 2, width: 1, height: 1, alpha: "\xFF".b)
    expect(Glyphic::Font.new({ 63 => question }, line_height: 4, ascent: 3, fallback: box).glyph("z")).to equal(box)
  end

  it "find the characters of the Japanese standard in Unicode" do
    head = "FONT_ASCENT 6\nFONT_DESCENT 2\nCHARSET_REGISTRY \"JISX0208.1983\"\n"
    font = load(character(0x2422, "#"), character(0x467c, "##"), character(0x7e7e, "###"), character(0x2121, "####"), head: head)
    expect(["あ", "日", "\u3000"].map { |text| font.glyph(text).width }).to eq([1, 2, 4])
    expect([font.skipped_glyphs, font.glyph?("\u2422")]).to eq([1, false])
    expect(load(character(0x2422, "#")).glyph?("\u2422")).to be(true)
  end

  it "count the characters without a code" do
    font = load(character(-1, "#"), character(0, "##"), character(1, "###"), character(-1, "#"))
    expect(font.skipped_glyphs).to eq(2)
    expect(["\0", "\u0001"].map { |text| font.glyph(text).width }).to eq([2, 3])
    blank = load(character(32, advance: 3)).glyph(" ")
    expect([blank.advance, blank.width, blank.height]).to eq([3, 0, 0])
  end

  it "measure their characters when the file has no height for a line" do
    shapes = [character(65, "#", "#", "#", y: -1), character(66, "#", y: 3)]
    { "" => [4, 1], "FONT_ASCENT 0\nFONT_DESCENT 0\n" => [4, 1], "FONT_ASCENT 2\nFONT_DESCENT 2\n" => [2, 2], "FONT_ASCENT 1\nFONT_DESCENT 0\n" => [1, 0], "FONT_ASCENT 5\nFONT_DESCENT -5\n" => [4, 1] }.each do |head, heights|
      font = load(*shapes, head: head)
      expect([font.ascent, font.descent]).to eq(heights), head
    end
  end

  it "name what is wrong in a file" do
    expect { Glyphic::BDF.load(StringIO.new("FONT 2.1\n")) }.to raise_error(ArgumentError, "not a BDF font")
    expect { Glyphic::BDF.load(StringIO.new("")) }.to raise_error(ArgumentError, "not a BDF font")
    ["-1 1", "1 -1"].each { |size| expect { load(character(65, "#").sub("BBX 1 1", "BBX #{size}")) }.to raise_error(Glyphic::UnsupportedError, "invalid BDF glyph bounds") }
    letter = character(65, "#####")
    { "BBX 5 1 0 0" => %w[BBX\ a\ 1\ 0\ 0 BBX\ -1\ 1\ 0\ 0 BBX\ 5\ -1\ 0\ 0 BBX\ 5\ 1\ 0], "\nF8\n" => ["\nF\n", "\nG8\n", "\n"] }.each do |line, others|
      others.each { |other| expect { load(letter.sub(line, other)) }.to raise_error(Glyphic::UnsupportedError, /\Ainvalid BDF glyph (bounds|bitmap)\z/), other }
    end
    expect { load(letter.sub("ENDCHAR\n", "")) }.to raise_error(Glyphic::UnsupportedError, "invalid BDF glyph terminator")
    expect { load(letter.sub("DWIDTH 5", "DWIDTH x")) }.to raise_error(Glyphic::UnsupportedError, "invalid BDF glyph advance")
  end

  it "grow by a circle around each pixel" do
    random = Random.new(4)
    [[5, 4], [1, 1], [9, 2]].product([1, 2, 3, 5]).each do |(width, height), radius|
      alpha = Array.new(width * height) { [0, 0, random.rand(1..255)].sample(random: random) }
      glyph = Glyphic::Glyph.new(advance: width, bearing_x: 0, bearing_y: 0, width: width, height: height, alpha: alpha.pack("C*"))
      circle = (-radius..radius).to_a.product((-radius..radius).to_a).select { |x, y| x * x + y * y <= radius * (radius + 1) }
      grown = Array.new(height + radius * 2) do |y|
        Array.new(width + radius * 2) do |x|
          circle.map { |dx, dy| [x + dx - radius, y + dy - radius] }.filter_map { |column, row| alpha[row * width + column] if column.between?(0, width - 1) && row.between?(0, height - 1) }.max || 0
        end
      end
      expect(glyph.outline(radius).map(&:bytes)).to eq(grown)
    end
    empty = Glyphic::Glyph.new(advance: 3, bearing_x: 0, bearing_y: 0, width: 0, height: 0, alpha: "")
    expect(empty.outline(2)).to eq(["\0" * 4] * 4)
  end

  it "keep the shape of a glyph as bytes that nobody changes" do
    glyph = Glyphic::Glyph.new(advance: 1, bearing_x: 0, bearing_y: 1, width: 1, height: 1, alpha: +"é")
    expect([glyph.alpha.encoding, glyph.alpha.frozen?, glyph.alpha.bytesize]).to eq([Encoding::BINARY, true, 2])
    expect(Glyphic::Glyph.new(advance: 1, bearing_x: 0, bearing_y: 0, width: 0, height: 0).alpha).to eq("")
  end
end
