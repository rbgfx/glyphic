# frozen_string_literal: true

RSpec.describe "Text from right to left" do
  # The bidirectional classes of UAX #9 for one character each: L, R, AL (A), EN (E), AN (N), ES (S), CS (C), ET (T), NSM (M), and neutral ones (O).
  classes = {
    "a" => "L", "\u05D0" => "R", "\u06D4" => "A", "1" => "E", "\u0661" => "N", "+" => "S", "," => "C", "%" => "T", "\u05B0" => "M",
    "!" => "O", " " => "O", "(" => "O", ")" => "O", "[" => "O", "]" => "O"
  }.freeze

  let(:font) do
    glyph = Glyphic::Glyph.new(width: 4, height: 1, bearing_x: 0, bearing_y: 1, advance: 6, alpha: "\xFF".b * 4)
    Glyphic::Font.new([*0x20..0x7E, *0x590..0x6FF, *0xFB50..0xFBFF, *0xFC5E..0xFC62, *0xFE80..0xFEFC].to_h { |codepoint| [codepoint, glyph] }, line_height: 10, ascent: 8)
  end

  define_method(:classes) { classes }

  def drawn(text) = Glyphic::Layout.paragraphs(text, font).flatten.join

  # The level of each character by the rules W1 to L1 as they are written, on a string with one letter for each class.
  def levels(text)
    original = text.each_char.map { |character| classes.fetch(character) }.join
    base = original[/[LRA]/].to_s.match?(/[RA]/) ? 1 : 0
    side = %w[L R][base]
    types = "#{side}#{original}#{side}"
    nil while types.sub!(/(.)M/, '\1\1')
    nil while types.sub!(/(A[^LRAE]*)E/, '\1N')
    types = types.tr("A", "R").gsub(/(?<=E)[SC](?=E)/, "E").gsub(/(?<=N)C(?=N)/, "N").gsub(/T+(?=E)|(?<=E)T+/) { |run| "E" * run.length }.tr("STC", "O")
    nil while types.sub!(/(L[^LRE]*)E/, '\1L')
    pairs(text, types).each do |first, last|
      inside, before = [types[first + 1...last], types[0...first]].map { |part| part.tr("EN", "R").delete("O") }
      next if inside.empty?

      [first, last].each do |index|
        length = 1 + original[index..][/\AM*/].length
        types[index, length] = (inside.include?(side) ? side : before[-1]) * length
      end
    end
    types = types.gsub(/(?<=L)O+(?=L)/) { |run| "L" * run.length }.gsub(/(?<=[REN])O+(?=[REN])/) { |run| "R" * run.length }.tr("O", side)
    result = types[1..-2].each_char.map { |type| { "L" => base * 2, "R" => 1 }.fetch(type, 2) }
    result.fill(base, text.rstrip.length)
  end

  # The places of brackets that belong together, by the rule BD16.
  def pairs(text, types)
    open = []
    found = []
    text.each_char.with_index(1) do |character, index|
      if types[index] != "O" then next
      elsif (close = { "(" => ")", "[" => "]" }[character]) then open << [close, index]
      elsif (place = open.rindex { |wanted, _| wanted == character })
        found << [open[place][1], index]
        open = open.first(place)
      end
    end
    found.sort
  end

  # The rules L2 to L4: turns the runs of each level, puts marks behind their letters again, and mirrors brackets.
  def visual(text)
    characters = text.chars.zip(levels(text))
    2.downto(1) do |level|
      characters = characters.chunk_while { |one, other| (one[1] >= level) == (other[1] >= level) }.flat_map { |run| run[0][1] >= level ? run.reverse : run }
    end
    # Only the marks that were turned are in front of their letters.
    line = characters.map { |character, level| level == 1 ? character.tr("()[]\u05B0", ")(][m") : character }.join
    line.gsub(/m+[^m]/, &:reverse).tr("m", "\u05B0")
  end

  it "orders the characters of a line as the bidirectional algorithm of Unicode does" do
    signs = classes.keys
    random = Random.new(1)
    short = (1..2).flat_map { |length| signs.repeated_permutation(length).to_a }
    long = Array.new(2_500) { Array.new(random.rand(3..12)) { signs.sample(random: random) } }
    # Brackets around letters are rare in random text.
    nested = Array.new(1_500) do
      part = -> { Array.new(random.rand(0..2)) { signs.sample(random: random) } }
      [part.call, "(", part.call, "[", part.call, "]", part.call, ")", part.call]
    end
    texts = [*short, *long, *nested].map(&:join)
    lines = Glyphic::Layout.paragraphs(texts.join("\n"), font).flatten
    wrong = texts.zip(lines).reject { |text, line| line == visual(text) }
    expect(wrong.first(5).map { |text, line| [text, line, visual(text)] }).to eq([])
  end

  it "takes the shape of each Arabic letter for its place in the word" do
    # The first shape of each letter in the blocks for presentation forms, and the number of shapes: alone, last, first, and in the middle.
    blocks = {
      0xFE80 => { 1 => [0x621], 2 => [*0x622..0x625, 0x627, 0x629, *0x62F..0x632, 0x648, 0x649], 4 => [0x626, 0x628, *0x62A..0x62E, *0x633..0x63A, *0x641..0x647, 0x64A] },
      0xFB50 => { 2 => [0x671] }, 0xFB52 => { 4 => [0x67B, 0x67E, 0x680, 0x67A, 0x67F, 0x679, 0x6A4, 0x6A6, 0x684, 0x683, 0x686, 0x687] },
      0xFB82 => { 2 => [0x68D, 0x68C, 0x68E, 0x688, 0x698, 0x691] }, 0xFB8E => { 4 => [0x6A9, 0x6AF, 0x6B3, 0x6B1] }, 0xFB9E => { 2 => [0x6BA] },
      0xFBA0 => { 4 => [0x6BB] }, 0xFBA4 => { 2 => [0x6C0] }, 0xFBA6 => { 4 => [0x6C1, 0x6BE] }, 0xFBAE => { 2 => [0x6D2, 0x6D3] }, 0xFBD3 => { 4 => [0x6AD] },
      0xFBD7 => { 2 => [0x6C7, 0x6C6, 0x6C8] }, 0xFBDE => { 2 => [0x6CB, 0x6C5, 0x6C9] }, 0xFBE4 => { 4 => [0x6D0] }, 0xFBFC => { 4 => [0x6CC] }
    }
    shapes = blocks.flat_map do |start, letters|
      counts = letters.flat_map { |count, codepoints| codepoints.map { |codepoint| [codepoint, count] } }
      counts = counts.sort if start == 0xFE80
      counts.map { |codepoint, count| [codepoint, [*start...(start += count)]] }
    end.to_h
    # Alef maksura has its last two shapes in another block.
    shapes[0x649] += [0xFBE8, 0xFBE9]
    beh = shapes.fetch(0x628)
    expected = shapes.to_h do |codepoint, (alone, last, first, middle)|
      joins = !last.nil?
      [codepoint, [[alone], [last || alone, beh[joins ? 2 : 0]], [beh[first ? 1 : 0], first || alone], [beh[first ? 1 : 0], middle || last || alone, beh[joins ? 2 : 0]]]]
    end
    words = shapes.to_h do |codepoint, _|
      [codepoint, [[codepoint], [0x628, codepoint], [codepoint, 0x628], [0x628, codepoint, 0x628]].map { |word| drawn(word.pack("U*")).codepoints }]
    end
    expect(words).to eq(expected)
  end

  it "joins letters across marks, lines without a gap, and joiners" do
    beh, fatha = "\u0628", "\u064E"
    expect(drawn("#{beh}#{fatha}#{beh}")).to eq("\uFE90\uFE91#{fatha}")
    expect(["\u0640", "\u200D"].map { |joiner| drawn("#{beh}#{joiner}#{beh}")[0] + drawn("#{beh}#{joiner}#{beh}")[-1] }).to eq(["\uFE90\uFE91"] * 2)
    # A mark between lam and alef follows the letter that both become, which joins the one before it.
    lam_alef = { "\u0622" => 0xFEF5, "\u0623" => 0xFEF7, "\u0625" => 0xFEF9, "\u0627" => 0xFEFB }
    lam_alef.each do |alef, shape|
      expect(drawn("\u0644#{fatha}#{alef}#{beh}").codepoints).to eq([0xFE8F, shape, 0x64E])
      expect(drawn("#{beh}\u0644#{alef}").codepoints).to eq([shape + 1, 0xFE91])
    end
    vowels = { "\u064C" => 0xFC5E, "\u064D" => 0xFC5F, "\u064E" => 0xFC60, "\u064F" => 0xFC61, "\u0650" => 0xFC62 }
    vowels.each { |vowel, shape| expect(["#{beh}#{vowel}\u0651", "#{beh}\u0651#{vowel}"].map { |text| drawn(text).codepoints }).to eq([[0xFE8F, shape]] * 2) }
    # Marks of both letters come together in any order when lam and alef become one. The last shape of the block is one of theirs.
    expect(drawn("#{beh}\u0644\u0651\u0627#{fatha}").codepoints).to eq([0xFEFC, 0xFC60, 0xFE91])
  end

  it "keeps the side of a paragraph for a line that starts with a letter of the other direction" do
    alef = "\u05D0"
    lines = ->(text) { Glyphic::Layout.paragraphs(text, font, drawn: false, width: 24, wrap: :word).flatten }
    expect(lines.call("#{alef}#{alef} ab#{alef}")).to eq(["#{alef}#{alef}", "\u200Fab#{alef}"])
    expect(lines.call("ab #{alef}#{alef}c")).to eq(["ab", "\u200E#{alef}#{alef}c"])
  end

  it "ignores all brackets of a line with more than 63 open ones" do
    { 63 => true, 64 => false }.each do |count, paired|
      line = drawn("a\u05D0#{"(" * count}\u05D1#{")" * count}c")
      expect(line).to eq(paired ? "a#{"(" * count}\u05D1#{")" * count}\u05D0c" : "a\u05D1#{")" * count}\u05D0#{")" * count}c"), count.to_s
    end
  end

  it "keeps letters and marks apart if the font has no shape for both" do
    glyph = font.glyph("a")
    plain = Glyphic::Font.new([0x628, 0x644, 0x627, 0x64E, 0x651, 0xFEDF, 0xFE8E, 0xFEFB].to_h { |codepoint| [codepoint, glyph] }, line_height: 10, ascent: 8)
    line = ->(text) { Glyphic::Layout.paragraphs(text, plain).flatten.join.codepoints }
    expect(line.call("\u0644\u0627")).to eq([0xFE8E, 0xFEDF])
    expect(line.call("\u0628\u064E\u0651")).to eq([0x628, 0x64E, 0x651])
  end
end
