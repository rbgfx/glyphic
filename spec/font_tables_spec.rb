# frozen_string_literal: true

# Writes tables with random contents in all of their forms, and compares fonts with the plain numbers behind the tables.
RSpec.describe "The tables of font files" do
  let(:random) { Random.new(7) }

  include FontFiles

  describe "for kerning" do
    # Glyphs with their numbers, in one of the two forms: a list, or ranges.
    def coverage(glyphs)
      return [1, glyphs.length, *glyphs].pack("n*") if random.rand(2).zero?

      ranges = glyphs.each_with_index.slice_when { |(one, _), (other, _)| other != one + 1 }.map { |run| [run.first[0], run.last[0], run.first[1]] }
      [2, ranges.length, *ranges.flatten].pack("n*")
    end

    def classes(classes)
      first, last = classes.keys.minmax
      return [1, first, last - first + 1, *(first..last).map { |glyph| classes.fetch(glyph, 0) }].pack("n*") if random.rand(2).zero?

      ranges = classes.sort.slice_when { |(one, a), (other, b)| other != one + 1 || a != b }.map { |run| [run.first[0], run.last[0], run.first[1]] }
      [2, ranges.length, *ranges.flatten].pack("n*")
    end

    # The advance is the third number of a value, after the two of its place. Other numbers must not count.
    def value(format, advance) = 8.times.filter_map { |bit| bit == 2 ? advance : random.rand(1..99) if format[bit] == 1 }.pack("s>*")

    # Pairs that move glyphs in other ways only.
    def other_pairs
      first = [1, 2, 3, 0x13].sample(random: random)
      records = Array.new(16) { value(first, 0) }.join
      [with_offsets([coverage([*1..30]), classes({ 1 => 1 }), classes({ 1 => 1 })], 16 + records.bytesize) { |offsets| [2, offsets[0], first, 0, *offsets.drop(1), 4, 4].pack("n*") + records }, ->(*) {}]
    end

    def formats = [[4, 5, 6, 7, 0x54].sample(random: random), [0, 1, 4, 0x1f].sample(random: random)]

    # Returns the subtable, and what it says about a pair: a number, or nil when the next subtable decides.
    def pairs_of_glyphs
      sets = (1..30).to_a.sample(6, random: random).sort.to_h { |left| [left, (1..30).to_a.sample(5, random: random).sort.to_h { |right| [right, random.rand(-300..300)] }] }
      first, second = formats
      bodies = sets.values.map { |set| [set.length].pack("n") + set.map { |right, move| [right].pack("n") + value(first, move) + value(second, 77) }.join }
      table = with_offsets([coverage(sets.keys), *bodies], 10 + sets.length * 2) { |offset, *others| [1, offset, first, second, sets.length, *others].pack("n*") }
      [table, ->(left, right) { sets.dig(left, right) }]
    end

    def pairs_of_classes
      # Class 4 has no numbers.
      lefts, rights = [3, 4].map { |most| (1..30).to_a.sample(12, random: random).to_h { |glyph| [glyph, random.rand(1..most)] } }
      covered = (lefts.keys + (1..30).to_a.sample(3, random: random)).uniq.sort
      moves = Array.new(4) { Array.new(4) { [0, random.rand(-300..300)].sample(random: random) } }
      first, second = formats
      records = moves.flatten.map { |move| value(first, move) + value(second, 77) }.join
      table = with_offsets([coverage(covered), classes(lefts), classes(rights)], 16 + records.bytesize) { |offsets| [2, offsets[0], first, second, *offsets.drop(1), 4, 4].pack("n*") + records }
      [table, ->(left, right) { moves[lefts.fetch(left, 0)][rights.fetch(right, 0)] if covered.include?(left) && right }]
    end

    def lookup(tables, extension)
      tables = tables.map { |table| [1, 2, 8].pack("n2N") + table } if extension
      with_offsets(tables, 6 + tables.length * 2) { |offsets| [extension ? 9 : 2, 0, tables.length, *offsets].pack("n*") }
    end

    it "move the second glyph of a pair, from the first lookup that moves it" do
      8.times do
        lookups = Array.new(4) { |index| [Array.new(random.rand(1..3)) { [-> { pairs_of_glyphs }, -> { pairs_of_classes }, -> { other_pairs }].sample(random: random).call }, index.odd?] }
        # Another feature uses the first lookup, and two features for kerning the others, in any order.
        used = { "case" => [0], "kern" => [3, 1], "mark" => [0], "kern " => [2, 1] }.map { |tag, numbers| [tag[0, 4], [0, numbers.length, *numbers].pack("n*")] }
        features = with_offsets(used.map(&:last), 2 + used.length * 6) { |offsets| [used.length].pack("n") + used.zip(offsets).map { |(tag, _), offset| [tag, offset].pack("a4n") }.join }
        list = lookups.map { |tables, extension| lookup(tables.map(&:first), extension) }
        list = with_offsets(list, 2 + list.length * 2) { |offsets| [list.length, *offsets].pack("n*") }
        font = load_font(GPOS: with_offsets([features, list], 10) { |offsets| [1, 0, 0, *offsets].pack("n5") })

        (1..31).to_a.product((1..31).to_a).each do |left, right|
          wanted = lookups.drop(1).lazy.map { |tables, _| tables.lazy.map { |_, rule| rule.call(left, right) }.reject(&:nil?).first }.find { |move| move&.nonzero? } || 0
          expect(font.kerning([64 + left].pack("U"), [64 + right].pack("U"))).to eq(wanted), "#{left} #{right}"
        end
        # A character without a glyph has no pairs.
        expect((1..31).flat_map { |left| [font.kerning([64 + left].pack("U"), "!"), font.kerning("!", [64 + left].pack("U"))] }.uniq).to eq([0])
      end
    end

    it "move glyphs by the pairs of all horizontal parts of a kern table" do
      # Vertical parts, minimums, parts across the line, and other forms do not count.
      parts = [[1, [[1, 2, -30], [2, 3, 40]]], [0, [[1, 3, 9]]], [3, [[1, 4, 9]]], [5, [[1, 5, 9]]], [0x201, [[1, 6, 9]]], [0x101, [[1, 6, 9]]], [1, [[3, 1, -50]]]]
      windows = parts.map { |coverage, pairs| [0, 14 + pairs.length * 6, coverage, pairs.length, 0, 0, 0].pack("n7") + pairs.flatten.pack("n2s>" * pairs.length) }
      apple = parts.map { |coverage, pairs| [16 + pairs.length * 6, { 1 => 0, 0 => 0x8000, 3 => 0x4000, 5 => 0x2000, 0x201 => 2, 0x101 => 1 }.fetch(coverage), 0, pairs.length, 0, 0, 0].pack("Nn6") + pairs.flatten.pack("n2s>" * pairs.length) }
      # One more part has nothing behind its header.
      [[0, parts.length + 1, 0, 6, 0].pack("n5") + windows.join, [0x10000, parts.length + 1, 8, 0x80000000].pack("N4") + apple.join].each do |table|
        font = load_font(kern: table)
        moves = (1..6).to_a.product((1..6).to_a).to_h { |left, right| [[left, right], font.kerning([64 + left].pack("U"), [64 + right].pack("U"))] }
        expect(moves.reject { |_, move| move.zero? }).to eq([1, 2] => -30, [2, 3] => 40, [3, 1] => -50)
      end
    end
  end

  describe "for characters" do
    def cmap(*tables) = with_offsets(tables.map(&:last), 4 + tables.length * 8) { |offsets| [0, tables.length].pack("n2") + tables.zip(offsets).map { |(platform, encoding, _), offset| [platform, encoding, offset].pack("n2N") }.join }

    def segments12(*groups) = [12, 0, 16 + groups.length * 12, 0, groups.length, *groups.flatten].pack("n2N*")

    # Segments that add a number to each character.
    def segments4(*segments)
      first, last, move = segments.transpose
      count = segments.length
      [4, 16 + count * 8, 0, count * 2, 0, 0, 0, *last, 0, *first, *move.map { |number| number & 0xffff }, *[0] * count].pack("n*")
    end

    # The advance of each glyph is its number.
    def numbers(font, *codepoints) = codepoints.map { |codepoint| [codepoint].pack("U").then { |character| font.glyph(character).advance if font.glyph?(character) } }

    def load(*tables) = load_font(cmap: cmap(*tables), hmtx: (0...40).flat_map { |glyph| [glyph, 0] }.pack("n*"))

    it "takes the first of the groups that overlap, from the first to the last character of Unicode" do
      font = load([3, 10, segments12([0, 0, 9], [65, 70, 1], [68, 72, 20], [73, 74, 30], [0x10fffe, 0x110005, 11])])
      expect(numbers(font, 0, *64..75, 0x10fffe, 0x10ffff)).to eq([9, nil, *1..6, 23, 24, 30, 31, nil, 11, 12])
    end

    it "prefers the table with all characters, then the one for Windows, then any for Unicode" do
      tables = { [3, 10] => 1, [3, 1] => 2, [0, 3] => 3, [3, 0] => 4, [1, 1] => 5 }.map { |(platform, encoding), glyph| [platform, encoding, segments12([65, 65, glyph])] }
      3.times { |left_out| expect(numbers(load(*tables.drop(left_out).reverse), 65)).to eq([left_out + 1]) }
    end

    it "leaves out the last character of the short form, which only ends the list" do
      font = load([3, 1, segments4([65, 70, -60], [0xfffd, 0xffff, 40 - 0xffff])])
      expect(numbers(font, 64, 65, 70, 71, 0xfffd, 0xfffe, 0xffff)).to eq([nil, 5, 10, nil, 38, 39, nil])
    end
  end

  # Random sequences of emoji in two lookups, with and without a table for extensions.
  it "join the glyphs of a sequence, by the first ligature that has all of them" do
    6.times do |round|
      ligatures = Array.new(2) do
        (1..10).to_a.sample(4, random: random).sort.to_h do |first|
          # Glyph 11 joins the others.
          [first, Array.new(3) { [Array.new(random.rand(1..3)) { [11, random.rand(1..10)] }.flatten, random.rand(20..39)] }]
        end
      end
      tables = ligatures.map do |sets|
        bodies = sets.values.map { |set| with_offsets(set.map { |rest, glyph| [glyph, rest.length + 1, *rest].pack("n*") }, 2 + set.length * 2) { |offsets| [set.length, *offsets].pack("n*") } }
        glyphs = sets.keys
        cover = round.odd? ? [1, glyphs.length, *glyphs] : [2, glyphs.length, *glyphs.each_with_index.flat_map { |glyph, index| [glyph, glyph, index] }]
        with_offsets([*bodies, cover.pack("n*")], 6 + sets.length * 2) { |*offsets| offsets.flatten.then { |list| [1, list.last, sets.length, *list[0...-1]].pack("n*") } }
      end
      lookups = tables.each_with_index.map do |table, index|
        table = [1, 4, 8].pack("n2N") + table if index == round % 3
        [index == round % 3 ? 7 : 4, 0, 1, 8].pack("n4") + table
      end
      list = with_offsets(lookups, 2 + lookups.length * 2) { |offsets| [lookups.length, *offsets].pack("n*") }
      font = load_font(GSUB: [1, 0, 0, 0, 10].pack("n5") + list, sbix: [1, 0, 1, 12, 8, 72, *[168] * 41].pack("n2N2n2N*"), hmtx: (0...40).flat_map { |glyph| [glyph, 0] }.pack("n*"),
                       cmap: [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 40, 0, 2, 0x200D, 0x200D, 11, 0x1F600, 0x1F609, 1].pack("n2N*"))
      ligatures.each { |sets| sets.each { |first, set| set.each do |rest, _|
        glyphs = [first, *rest]
        wanted = ligatures.lazy.filter_map { |all| all[first]&.assoc(rest)&.last }.first
        expect(font.text_width(glyphs.map { |glyph| glyph == 11 ? 0x200D : 0x1F5FF + glyph }.pack("U*"))).to eq(wanted)
      end } }
    end
  end

  describe "for the styles of a variable font" do
    def axes_of_font = { "wght" => [100, 400, 900], "wdth" => [50, 100, 200] }

    def fvar = [1, 0, 16, 2, 2, 20, 0, 12].pack("n8") + axes_of_font.map { |tag, values| [tag, *values.map { |value| value << 16 }, 0, 256].pack("a4N3n2") }.join

    # From -1 at the minimum to 1 at the maximum.
    def place(axes)
      axes_of_font.map { |tag, (low, middle, high)| axes.fetch(tag, middle).then { |value| ((value - middle) / (value < middle ? middle - low : high - middle).to_f * 16_384).round / 16_384.0 } }
    end

    def fixed(numbers) = numbers.map { |number| (number * 16_384).round }.pack("s>*")

    # The first, highest, and last place of a change on each axis, also in forms that do not count.
    def region
      Array.new(2) do
        peak = [0, 1, -1, 0.5, -0.25].sample(random: random)
        case random.rand(4)
        when 0 then [-1, peak, 1]
        when 1 then [peak - 0.25, peak, peak + 0.25].map { |number| number.clamp(-1, 1) }
        when 2 then [0.75, peak, 0.25]
        else [[peak, 0].min, peak, [peak, 0].max]
        end
      end
    end

    def strength(region, place)
      region.zip(place).reduce(1.0) do |product, ((first, peak, last), value)|
        next product if peak.zero? || first > peak || peak > last || (first.negative? && last.positive?) || value == peak
        next 0.0 if value <= first || value >= last

        product * (value < peak ? (value - first) / (peak - first) : (last - value) / (last - peak))
      end
    end

    def positions = [{ "wght" => 400 }, { "wght" => 900, "wdth" => 200 }, { "wght" => 100 }, { "wght" => 650, "wdth" => 75 }, { "wdth" => 163.5, "wght" => 333 }, { "wght" => 550, "wdth" => 130 }, { "wght" => 283, "wdth" => 80 }]

    # Numbers of points as steps in one or two bytes, and movements as nothing, one, or two bytes.
    def packed_points(numbers, most = 50)
      steps = [0, *numbers].each_cons(2).map { |one, other| other - one }
      count = numbers.length > 127 ? [numbers.length | 0x8000].pack("n") : [numbers.length].pack("C")
      count + steps.each_slice(most).map { |run| run.max > 255 || (most == 50 && random.rand(2).zero?) ? [run.length - 1 | 128, *run].pack("Cn*") : [run.length - 1, *run].pack("C*") }.join
    end

    def packed_moves(moves)
      moves.chunk_while { |one, other| one.zero? == other.zero? && one.abs / 128 == other.abs / 128 }.flat_map { |run| run.each_slice(64).to_a }.map do |run|
        next [run.length - 1 | 128].pack("C") if run.all?(&:zero?)

        run.all? { |move| move.between?(-128, 127) } ? [run.length - 1, *run].pack("Cc*") : [run.length - 1 | 64, *run].pack("Cs>*")
      end.join
    end

    # Points without a movement of their own follow the listed ones next to them on the contour.
    def follow(points, contours, listed)
      contours.each_with_object(listed.dup) do |contour, all|
        known = contour.select { |number| listed.key?(number) }
        next if known.empty?

        (contour - known).each do |number|
          before = known.select { |other| other < number }.max || known.max
          after = known.select { |other| other > number }.min || known.min
          all[number] = [0, 1].map do |axis|
            (low, low_move), (high, high_move) = [before, after].map { |other| [points[other][axis], listed[other][axis]] }.sort
            value = points[number][axis]
            next low_move == high_move ? low_move : 0 if low == high
            next low_move if value <= low
            next high_move if value >= high

            low_move + ((high_move - low_move) * (value - low) / (high - low).to_f)
          end
        end
      end
    end

    # Two rows of points, so far apart that none of them ever lies on the line between its neighbors.
    def zigzag(count, top) = Array.new(count) { |index| [index * 6 + random.rand(3), (index.odd? ? top : top - 5000) + random.rand(20)] }

    it "move the points and the width of a glyph" do
      [4, 9, 150].each_with_index do |count, round|
        contours = [(0...count).to_a, (count...count + 5).to_a]
        points = zigzag(count, 4000) + zigzag(5, 3000)
        total = points.length + 4
        shared_peaks = [[1.0, 0.0], [0.0, -1.0], [0.5, 1.0]]
        shared = (0...total).to_a.sample([total / 2, 130].min + round, random: random).sort
        changes = Array.new(6) do |index|
          around = region
          # Without a region of its own, a change goes from the default to its highest place, which many glyphs can share.
          own = index % 3 != 0
          around = shared_peaks[index / 2].map { |peak| [[peak, 0].min, peak, [peak, 0].max] } unless own
          around = around.map { |_, peak, _| [[peak, 0].min, peak, [peak, 0].max] } if index == 1
          numbers = [nil, shared, (0...total).to_a.sample(random.rand(1..total), random: random).sort][index % 3]
          moves = (numbers || (0...total).to_a).to_h { |number| [number, Array.new(2) { [0, random.rand(-100..100), random.rand(-400..400)].sample(random: random) }] }
          [around, own ? nil : index / 2, index == 1 ? false : own, numbers, moves]
        end
        data = changes.map do |_, _, _, numbers, moves|
          (numbers == shared ? "" : numbers ? packed_points(numbers) : "\0") + moves.values.transpose.map { |values| packed_moves(values) }.join
        end
        heads = changes.zip(data).map do |(around, common, between, numbers, _), body|
          flags = (common || 0x8000) | (between ? 0x4000 : 0) | (numbers == shared ? 0 : 0x2000)
          [body.bytesize, flags].pack("n2") + (common ? "" : fixed(around.map { |_, peak, _| peak })) + (between ? fixed(around.map(&:first)) + fixed(around.map(&:last)) : "")
        end.join
        variations = [changes.length | 0x8000, 4 + heads.bytesize].pack("n2") + heads + packed_points(shared) + data.join
        variations += "\0" if variations.bytesize.odd?
        peaks = fixed(shared_peaks.flatten)
        long = round.odd?
        offsets = [0, 0, variations.bytesize, variations.bytesize]
        offsets = long ? offsets.pack("N*") : offsets.map { |offset| offset / 2 }.pack("n*")
        gvar = [1, 0, 2, 3, 20 + offsets.bytesize, 3, long ? 1 : 0, 20 + offsets.bytesize + peaks.bytesize].pack("n4Nn2N") + offsets + peaks + variations

        steps = points.transpose.map { |values| [values[0], *values.each_cons(2).map { |one, other| other - one }].pack("s>*") }
        glyph = [2, *points.transpose.map(&:minmax).transpose.flatten].pack("s>5") + [count - 1, count + 4, 0].pack("n3") + "\1" * points.length + steps.join
        glyph += "\0" if glyph.bytesize.odd?
        left = points.map(&:first).min
        positions.each do |axes|
          font = load_font(axes: axes, fvar: fvar, gvar: gvar, glyf: glyph, loca: [0, 0, *[glyph.bytesize] * 39].pack("N*"), hmtx: [900, 0, 900, left].pack("n4") + [500, 0].pack("n2") * 38)
          moved = Array.new(total) { [0, 0] }
          changes.each do |around, _, _, _, moves|
            strength = strength(around, place(axes))
            all = follow(points, contours, moves)
            moved = moved.each_with_index.map { |sum, number| sum.zip(all.fetch(number, [0, 0])).map { |a, b| a + (b * strength) } }
          end
          origin = moved[points.length][0]
          wanted = points.zip(moved).map { |(x, y), (dx, dy)| [x + dx - origin, y + dy] }
          drawn = font.draw(Glyphic::Contours.new, 0, 0, "A").to_a
          expect(drawn.map(&:length)).to eq([count, 5])
          expect(drawn.flatten.zip(wanted.flat_map { |x, y| [x, font.ascent - y] }).map { |a, b| (a - b).abs }.max).to be < 0.001
          expect(font.glyph("A").advance).to eq((900 + moved[points.length + 1][0] - origin).round)
        end
      end
    end

    # Changes for places in lists. Each list names the regions of its columns, and its first columns can hold larger numbers.
    def store(regions, lists)
      bodies = lists.map do |list|
        large = list[:large] ? "l>" : "s>"
        small = list[:large] ? "s>" : "c"
        rows = list[:rows].map { |row| row.first(list[:words]).pack("#{large}*") + row.drop(list[:words]).pack("#{small}*") }
        [rows.length, list[:words] | (list[:large] ? 0x8000 : 0), list[:regions].length, *list[:regions]].pack("n*") + rows.join
      end
      with_offsets([[regions[0].length, regions.length].pack("n2") + regions.map { |around| fixed(around.flatten) }.join, *bodies], 8 + lists.length * 4) do |first, *offsets|
        [1, first, lists.length, *offsets].pack("nNnN*")
      end
    end

    def some_lists(rows)
      [[false, 1], [true, 2], [false, 0], [true, 0], [false, 3]].map do |large, words|
        regions = (0..4).to_a.sample(3, random: random)
        limits = Array.new(3) { |column| [large, column < words] }.map { |big, word| big ? (word ? 70_000 : 300) : (word ? 300 : 120) }
        { large: large, words: words, regions: regions, rows: Array.new(rows) { limits.map { |limit| random.rand(-limit..limit) } } }
      end
    end

    def change(regions, list, row, axes) = list[:regions].zip(list[:rows][row]).sum { |region, move| strength(regions[region], place(axes)) * move }

    # The smallest possible CFF2 table, for fonts whose advance widths matter.
    def empty_cff2(glyphs = 40)
      strings = [glyphs, 1].pack("NC") + "\1" * (glyphs + 1)
      top = [29, 30, 17, 29, 30 + strings.bytesize, 12, 36].pack("CNCCNC2")
      [2, 0, 5, top.bytesize].pack("C3n") + top.ljust(21, "\0") + "\0" * 4 + strings + [1, 1, 1, 4, 139, 139, 18].pack("NC6")
    end

    it "change the widths of glyphs by the numbers in a list, or by a map" do
      regions = Array.new(5) { region }
      lists = some_lists(40).map { |list| { **list, rows: list[:rows].map { |row| row.map { |move| move % 400 } }, words: 3 } }
      data = store(regions, lists)
      maps = [nil, [0, 1, 7], [1, 1, 6], [0, 2, 11], [1, 4, 16]].map do |form, size, bits|
        next unless form

        # The last entry counts for all glyphs behind it, and a pair of the largest numbers for no change.
        entries = Array.new(30) { |glyph| [glyph % (size == 1 ? 2 : 5), (glyph * 7) % 40] }
        entries[4] = [0xffff, 0xffff] if size == 4
        [entries, [form, size - 1 << 4 | bits - 1].pack("C2") + [entries.length].pack(form.zero? ? "n" : "N") + entries.map { |list, row| [list << bits | row].pack("N")[-size..] }.join]
      end
      positions.zip(maps.cycle).each do |axes, (entries, map)|
        font = load_font(axes: axes, fvar: fvar, glyf: nil, loca: nil, CFF2: empty_cff2, HVAR: [1, 0, 20, map ? 20 + data.bytesize : 0, 0, 0].pack("n2N4") + data + map.to_s)
        wanted = (1..39).map do |glyph|
          list, row = entries ? entries[[glyph, 29].min] : [0, glyph]
          (500 + (list == 0xffff ? 0 : change(regions, lists[list], row, axes))).round
        end
        expect((1..39).map { |glyph| font.glyph([64 + glyph].pack("U")).advance }).to eq(wanted)
      end
    end

    it "go through the places that an avar table gives them" do
      # From a place on the axis to another one. The second axis is not in the table.
      bends = [[-1, -1], [-0.5, -0.75], [0, 0], [0.25, 0.75], [0.5, 0.8], [1, 1]]
      avar = [1, 0, 0, 1, bends.length].pack("n5") + fixed(bends.flatten)
      around = [[[0, 1, 1], [0, 0, 0]], [[-1, -1, 0], [0, 0, 0]], [[0, 0, 0], [0, 1, 1]]]
      list = { large: false, words: 3, regions: [0, 1, 2], rows: [[10_000, 5000, 1000]] * 40 }
      { 400 => 0, 525 => 7500, 650 => 8000, 900 => 10_000, 775 => 9000, 462.5 => 3750, 250 => 3750, 100 => 5000, 325 => 1875 }.each do |weight, wanted|
        font = load_font(axes: { wght: weight, wdth: 150 }, fvar: fvar, avar: avar, glyf: nil, loca: nil, CFF2: empty_cff2, HVAR: [1, 0, 20, 0, 0, 0].pack("n2N4") + store(around, [list]))
        expect(font.glyph("A").advance).to be_within(1).of(500 + 500 + wanted), weight.to_s
      end
    end

    def index(items)
      size = [2, 3, 4].sample(random: random)
      offsets = items.each_with_object([1]) { |item, all| all << all.last + item.bytesize }
      [items.length].pack("N") + (items.empty? ? "" : [size].pack("C") + offsets.map { |offset| [offset].pack("N")[-size..] }.join) + items.join
    end

    def number(value)
      return [255, (value * 65_536).round].pack("Cl>") unless value.to_i == value
      return [value + 139].pack("C") if value.abs <= 107

      value.abs <= 1131 ? [(value.positive? ? 247 : 251) + (value.abs - 108 >> 8), value.abs - 108 & 255].pack("C2") : [28, value].pack("Cs>")
    end

    it "blend the outlines of CFF2 glyphs with the data and the subroutines of their part of the font" do
      regions = Array.new(5) { region }
      lists = some_lists(1)
      # Two values, two that change, and then what is added to them for each region.
      line = lambda do |values, moves, operator|
        values.map { |value| number(value) }.join + moves.flatten.map { |move| number(move) }.join + number(moves.length) + [16, operator].pack("C2")
      end
      pick = Array.new(40) { random.rand(3) }
      defaults = [0, 3, 1]
      glyphs = Array.new(40) do |glyph|
        own = glyph % 4 == 3 ? 4 : nil
        start, corner = [700, 5000].map { |limit| Array.new(2) { random.rand(-limit..limit) } }
        moves, others = Array.new(2) { Array.new(2) { Array.new(3) { random.rand(-900..900) } } }
        { list: own || defaults[pick[glyph]], start: start, moves: moves, corner: [corner[0], corner[1] + 0.25], others: others,
          code: (own ? number(own) + "\x0f".b : "") + line.call(start, moves, 21) + line.call([5, 3000, *[corner[0], corner[1] + 0.25]], others, 5) + number(-107) + "\x0a".b + number(-107) + "\x1d".b }
      end
      # Each part has a subroutine for a step to the right, and the font has one for a step down.
      steps = [2000, 2500, 3100]
      privates = steps.zip(defaults).map do |step, list|
        head = number(list) + "\x16".b
        head + number(head.bytesize + 2) + "\x13".b + index([number(step) + "\x06".b])
      end
      ranges = pick.each_with_index.chunk_while { |(one, _), (other, _)| one == other }.map { |run| run.first.reverse }
      selects = [[0, *pick].pack("C*"), [3, ranges.length, *ranges.flatten, 40].pack("Cn#{"nC" * ranges.length}n"), [4, ranges.length, *ranges.flatten, 40].pack("CN#{"Nn" * ranges.length}N")]
      variations = store(regions, lists).then { |data| [data.bytesize].pack("n") + data }

      selects.zip(positions.rotate(1)).each do |select, axes|
        shared = index([number(-1500) + "\x07".b])
        parts = [index(glyphs.map { |glyph| glyph[:code] }), select, variations, *privates]
        head = 5 + 26 + shared.bytesize
        offsets = parts.each_with_object([head]) { |part, all| all << all.last + part.bytesize }
        # The private data ends before its subroutines, which follow it.
        fonts = index(privates.each_with_index.map { |data, part| [29, data.index("\x13".b) + 1, 29, offsets[3 + part], 18].pack("CNCNC") })
        top = [29, offsets[0], 17, 29, offsets[1], 12, 37, 29, offsets[2], 24, 29, offsets.last, 12, 36].pack("CNCCNC2CNCCNC2")
        table = [2, 0, 5, 26].pack("C3n") + top + shared + parts.join + fonts
        font = load_font(axes: axes, fvar: fvar, glyf: nil, loca: nil, CFF2: table)
        glyphs.each_with_index.drop(1).each do |glyph, number|
          strengths = lists[glyph[:list]][:regions].map { |region| strength(regions[region], place(axes)) }
          x, y = glyph[:start].zip(glyph[:moves]).map { |value, moves| value + moves.zip(strengths).sum { |move, strength| move * strength } }
          across, down = glyph[:corner].zip(glyph[:others]).map { |value, moves| value + moves.zip(strengths).sum { |move, strength| move * strength } }
          points = [[x, y], [x + 5, y + 3000]]
          points << [points.last[0] + across, points.last[1] + down]
          points << [points.last[0] + steps[pick[number]], points.last[1]]
          points << [points.last[0], points.last[1] - 1500]
          drawn = font.draw(Glyphic::Contours.new, 0, 0, [64 + number].pack("U")).to_a
          expect(drawn.map(&:length)).to eq([5])
          expect(drawn[0].flatten.zip(points.flat_map { |left, top| [left, font.ascent - top] }).map { |one, other| (one - other).abs }.max).to be < 0.001
        end
      end
    end

    # A CFF2 table with a glyph after ".notdef", without private data, and with one change at the maximum of both axes.
    def cff2(code, globals: [], region: [[0, 1, 1], [0, 0, 0]])
      variations = store([region], [{ large: false, words: 1, regions: [0], rows: [[0]] }]).then { |data| [data.bytesize].pack("n") + data }
      parts = [index(["", code]), index([""]), variations]
      shared = index(globals)
      starts = parts.each_with_object([5 + 19 + shared.bytesize]) { |part, all| all << all.last + part.bytesize }
      [2, 0, 5, 19].pack("C3n") + [29, starts[0], 17, 29, starts[1], 12, 36, 29, starts[2], 24].pack("CNCCNC2CNC") + shared + parts.join
    end

    def load_cff2(...) = load_font(axes: { wght: 900 }, fvar: fvar, glyf: nil, loca: nil, CFF2: cff2(...))

    it "use the first data and whole subroutines for CFF2 glyphs of a font without private data" do
      # The subroutine ends with a number in five bytes, and the glyph draws with it.
      code = number(10) + number(20) + number(100) + number(200) + number(2) + [16, 21].pack("C2") + number(-107) + "\x1d\x06".b + number(9) + "\x07".b
      font = load_cff2(code, globals: [number(7.5)])
      expect(font.glyph("A").advance).to eq(500)
      expect(font.draw(Glyphic::Contours.new, 0, 0, "A").to_a).to eq([[[110, 580], [117.5, 580], [117.5, 571]]])
    end

    it "refuse blends without enough whole numbers, and regions of other axes" do
      blends = [number(5) + number(1), number(5) + number(0), number(5) + number(6) + number(1.5), ""]
      blends.each { |code| expect { load_cff2(code + "\x10".b).glyph("A") }.to raise_error(Glyphic::UnsupportedError, "invalid CFF charstring"), code.inspect }
      expect { load_cff2("", region: [[0, 1, 1]]).glyph("A") }.to raise_error(Glyphic::UnsupportedError, "invalid font variations")
    end

    it "refuse a gvar table of a font with other axes, or without a place for a change" do
      gvar = ->(axes, glyph) { [1, 0, axes, 0, 28, 2, 1, 32].pack("n4Nn2N") + [0, 0, glyph.bytesize].pack("N3") + glyph }
      glyph = [1, 0, 0, 0, 0, 0, 0].pack("n7") + "\1\0\0\0\0\0".b
      load = ->(table) { load_font(axes: { wght: 900 }, fvar: fvar, gvar: table, glyf: glyph, loca: [0, 0, *[20] * 39].pack("N*")).glyph("A") }
      expect { load.call(gvar.call(1, "")) }.to raise_error(Glyphic::UnsupportedError, "invalid gvar table")
      expect { load.call(gvar.call(2, [1, 8, 0, 3].pack("n4"))) }.to raise_error(Glyphic::UnsupportedError, "invalid gvar table")
    end

    it "bend each axis by its own part of an avar table" do
      bends = [[[-1, -1], [0, 0], [0.5, 0.25], [1, 1]], [[-1, -1], [0, 0], [0.5, 0.75], [1, 1]]]
      avar = [1, 0, 0, 2].pack("n4") + bends.map { |pairs| [pairs.length].pack("n") + fixed(pairs.flatten) }.join
      list = { large: false, words: 2, regions: [0, 1], rows: [[1000, 10_000]] * 40 }
      table = [1, 0, 20, 0, 0, 0].pack("n2N4") + store([[[0, 1, 1], [0, 0, 0]], [[0, 0, 0], [0, 1, 1]]], [list])
      load = ->(data) { load_font(axes: { wght: 650, wdth: 150 }, fvar: fvar, avar: data, glyf: nil, loca: nil, CFF2: empty_cff2, HVAR: table) }
      expect(load.call(avar).glyph("A").advance).to eq(500 + 250 + 7500)
      expect { load.call([2].pack("n") + avar.byteslice(2..)) }.to raise_error(Glyphic::UnsupportedError, "avar version 2 is not supported")
    end

    it "move many listed points, with numbers in one or two bytes" do
      [1, 126, 127, 128, 129, 300].each do |listed|
        # The first contour has the listed points, and the last one stays.
        first = listed == 300 ? 300 : 0
        points = zigzag(first + listed + 2, 4000) + zigzag(4, 3000)
        numbers = (first...first + listed).to_a
        moves = [numbers.map { |number| number % 100 + 1 }, numbers.map { |number| -(number % 50) - 200 }]
        [false, true].each do |shared|
          body = moves.map { |values| packed_moves(values) }.join
          # Runs are up to 128 numbers long.
          body = packed_points(numbers, 128) + body unless shared
          # The second of the shared places counts.
          head = [body.bytesize, shared ? 1 : 0x2001].pack("n2")
          variations = [shared ? 0x8001 : 1, 4 + head.bytesize].pack("n2") + head + (shared ? packed_points(numbers) : "") + body
          offsets = [0, 0, variations.bytesize].pack("N*")
          gvar = [1, 0, 2, 2, 32, 2, 1, 40].pack("n4Nn2N") + offsets + fixed([-1, 0, 1, 0]) + variations
          steps = points.transpose.map { |values| [values[0], *values.each_cons(2).map { |one, other| other - one }].pack("s>*") }
          glyph = [2, 0, 0, 0, 0].pack("s>5") + [points.length - 5, points.length - 1, 0].pack("n3") + "\1" * points.length + steps.join
          font = load_font(glyph_count: 2, axes: { wght: 900 }, fvar: fvar, gvar: gvar, glyf: glyph, loca: [0, 0, glyph.bytesize].pack("N*"))

          moved = follow(points, [(0...points.length - 4).to_a], numbers.zip(moves.transpose).to_h)
          wanted = points.each_with_index.map { |point, number| point.zip(moved.fetch(number, [0, 0])).map(&:sum) }
          drawn = font.draw(Glyphic::Contours.new, 0, 0, "A").to_a
          expect(drawn.map(&:length)).to eq([points.length - 4, 4])
          expect(drawn.flatten.zip(wanted.flat_map { |x, y| [x, font.ascent - y] }).map { |one, other| (one - other).abs }.max).to be < 0.001, "#{listed} #{shared}"
        end
      end
    end

    it "keep an axis without places in the avar table, and refuse numbers of changes that are not there" do
      list = { large: false, words: 2, regions: [0, 1], rows: [[1000, 10_000]] * 2 }
      changes = store([[[0, 1, 1], [0, 0, 0]], [[0, 0, 0], [0, 1, 1]]], [list])
      load = lambda do |data = changes, map = nil, **tables|
        table = [1, 0, 20, map ? 20 + data.bytesize : 0, 0, 0].pack("n2N4") + data + map.to_s
        load_font(axes: { wght: 650, wdth: 150 }, fvar: fvar, glyf: nil, loca: nil, CFF2: empty_cff2, HVAR: table, **tables).glyph("A").advance
      end
      avar = [1, 0, 0, 2, 0, 3].pack("n6") + fixed([-1, -1, 0, 0, 1, 0.5])
      expect([load.call, load.call(avar: avar)]).to eq([500 + 500 + 5000, 500 + 500 + 2500])

      invalid = [Glyphic::UnsupportedError, "invalid font variations"]
      expect { load.call([2].pack("n") + changes.byteslice(2..)) }.to raise_error(*invalid)
      expect { load.call(changes.sub([2, 2, 2, 0, 1].pack("n5"), [1, 2, 2, 0, 1].pack("n5"))) }.to raise_error(*invalid)
      expect { load.call(changes.sub([2, 2, 2, 0, 1].pack("n5"), [2, 3, 2, 0, 1].pack("n5"))) }.to raise_error(*invalid)
      # One of 65535 lists is not the sign for no change.
      map = ->(*pairs) { [0, 3 << 4 | 15, pairs.length].pack("C2n") + pairs.flatten.pack("n*") }
      expect(load.call(changes, map.call([0, 0], [0xffff, 0xffff]))).to eq(500)
      expect(load.call(changes, map.call)).to eq(500)
      [[0xffff, 0], [0, 0xffff]].each { |pair| expect { load.call(changes, map.call([0, 0], pair)) }.to raise_error(*invalid) }
      # A glyph asks for a list before the first one.
      code = number(-1) + "\x0f".b + number(10) + number(20) + number(1) + number(1) + number(2) + [16, 21].pack("C2")
      expect { load_cff2(code).glyph("A") }.to raise_error(*invalid)
    end

    it "take the numbers of an axis with four digits, also if the default is one of its ends" do
      # 1.6 and 1.2347 are a little larger or smaller in the font.
      ends = { "AAAA" => [65_536, 65_536, 104_858], "BBBB" => [0, 80_917, 80_917] }
      fvar = [1, 0, 16, 2, 2, 20, 0, 12].pack("n8") + ends.map { |tag, values| [tag, *values, 0, 256].pack("a4N3n2") }.join
      load = ->(axes) { load_font(axes: axes, fvar: fvar, glyf: nil, loca: nil, CFF2: empty_cff2) }
      expect(load.call({ AAAA: 1.6, BBBB: 1.2347 }).glyph("A").advance).to eq(500)
      expect(load.call({ AAAA: 1, BBBB: 0 }).glyph("A").advance).to eq(500)
      expect { load.call({ AAAA: 1.61 }) }.to raise_error(ArgumentError, "AAAA must be a number from 1.0 to 1.6")
      expect { load.call({ BBBB: 1.2348 }) }.to raise_error(ArgumentError, "BBBB must be a number from 0.0 to 1.2347")
    end
  end

  describe "for outlines of a CFF table" do
    def list(items, size = 2)
      return "\0\0".b if items.empty?

      offsets = items.each_with_object([1]) { |item, all| all << all.last + item.bytesize }
      [items.length, size].pack("nC") + offsets.map { |offset| [offset].pack("N")[-size..] }.join + items.join
    end

    def number(value) = [28, value].pack("Cs>")

    # Each part of the font has private data with its subroutines. A font with a choice of them has it as a list.
    def cff(glyphs, globals: [], locals: [nil], select: nil, top: "", private_operands: nil, last: "")
      parts = [list(glyphs), *locals.flat_map { |codes| codes ? [number(4) + "\x13".b, list(codes)] : ["", ""] }]
      build = lambda do |start|
        starts = parts.each_with_object([start]) { |part, all| all << all.last + part.bytesize }
        privates = starts.drop(1).each_slice(2).first(locals.length).zip(locals).map { |(place, _), codes| codes ? [29, 4, 29, place, 18].pack("CNCNC") : private_operands.to_s.b }
        fonts = list(privates)
        choice = select ? [29, starts.last, 12, 36, 29, starts.last + fonts.bytesize, 12, 37].pack("CNC2CNC2") : privates[0]
        choice = [29, starts.last, 12, 36].pack("CNC2") if select == ""
        [[29, starts[0], 17].pack("CNC") + choice + top, parts.join + fonts + select.to_s.b]
      end
      head = [1, 0, 4, 1].pack("C4") + list(["Test"])
      rest = list([]) + list(globals)
      start = head.bytesize + list([build.call(0)[0]]).bytesize + rest.bytesize
      top_bytes, body = build.call(start)
      head + list([top_bytes]) + rest + body + last
    end

    def draw(table, character = "A") = load_font(glyph_count: 4, glyf: nil, loca: nil, "CFF ": table).draw(Glyphic::Contours.new, 0, 0, character).to_a.map { |points| points.map { |x, y| [x, 800 - y] } }

    def refuse(message, *arguments, **options) = expect { draw(cff(*arguments, **options)) }.to(raise_error(Glyphic::UnsupportedError, message))

    let(:start) { number(10) + number(20) + "\x15".b }
    let(:triangle) { start + number(30) + "\x06".b + number(40) + "\x07".b }
    let(:corners) { [[10, 20], [40, 20], [40, 60]] }

    it "read the subroutines that all glyphs share" do
      call = number(-107) + "\x1d".b
      expect(draw(cff(["", start + call + number(40) + "\x07".b], globals: [number(30) + "\x06\x0b".b]))).to eq([corners])
      # A glyph can also end in a subroutine.
      expect(draw(cff(["", start + call + number(99) + "\x07".b], globals: [number(30) + "\x06".b + number(40) + "\x07\x0e".b]))).to eq([corners])
      refuse(/nested/, ["", call], globals: [call])
    end

    it "read each whole number in its shortest form" do
      [[140, 1], [32, -107], [246, 107], [[247, 0], 108], [[250, 255], 1131], [[251, 0], -108], [[254, 255], -1131]].each do |bytes, value|
        expect(draw(cff(["", start + [*bytes].pack("C*") + "\x06".b + number(40) + "\x07".b]))).to eq([[[10, 20], [10 + value, 20], [10 + value, 60]]]), value.to_s
      end
    end

    it "end a glyph in a subroutine of another one" do
      last = number(30) + "\x06".b + number(40) + "\x07\x0e".b
      { locals: "\x0a".b, globals: "\x1d".b }.each do |kind, call|
        codes = [number(-106) + call + number(99) + "\x07".b, last]
        glyph = start + number(-107) + call + number(99) + "\x07".b
        expect(draw(cff(["", glyph], kind => (kind == :locals ? [codes] : codes)))).to eq([corners]), kind.to_s
      end
    end

    it "go through ten subroutines, but not through more" do
      chain = ->(count) { Array.new(count) { |index| number(index - 106) + "\x0a".b }[0...-1] + [number(30) + "\x06".b + number(40) + "\x07".b] }
      code = start + number(-107) + "\x0a".b
      expect(draw(cff(["", code], locals: [chain.call(10)]))).to eq([corners])
      refuse(/nested/, ["", code], locals: [chain.call(11)])
      shared = ->(count) { chain.call(count).each_with_index.map { |bytes, index| index < count - 1 ? bytes[0...-1] + "\x1d".b : bytes } }
      code = start + number(-107) + "\x1d".b
      expect(draw(cff(["", code], globals: shared.call(10)))).to eq([corners])
      refuse(/nested/, ["", code], globals: shared.call(11))
    end

    it "count subroutines from the middle of long lists" do
      { 33_899 => 1131, 33_900 => 32_768 }.each do |count, middle|
        locals = [Array.new(count, "")]
        locals[0][0] = number(30) + "\x06".b + number(40) + "\x07".b
        expect(draw(cff(["", start + number(-middle) + "\x0a".b], locals: locals))).to eq([corners]), count.to_s
      end
    end

    it "choose the part of the font for each glyph" do
      code = start + number(-107) + "\x0a".b + number(40) + "\x07".b
      locals = [30, 50].map { |length| [number(length) + "\x06".b] }
      ["\0\0\0\1\0".b, [3, 3, 0, 0, 2, 1, 3, 0, 4].pack("CnnCnCnCn")].each do |select|
        table = cff([code] * 4, locals: locals, select: select)
        expect(%w[A B C].map { |character| draw(table, character)[0][1][0] }).to eq([40, 60, 40])
      end
      # One part needs no choice.
      expect(draw(cff([code] * 2, locals: locals.first(1), select: ""))).to eq([corners])
      refuse("invalid CFF font selection", [code] * 2, locals: locals, select: "\3\0\0\0\4".b)
      refuse("unsupported CFF font selection", [code] * 2, locals: locals, select: "\1\0\0\0\4".b)
    end

    it "take the numbers of a dictionary in all forms, and ignore what they do not need" do
      # A real number, and an operator of two bytes whose second one alone would be another operator.
      expect(draw(cff(["", triangle], top: [30, 0x12, 0x1f, 12, 17].pack("C*")))).to eq([corners])
      expect(draw(cff(["", triangle], top: number(2) + "\x0c\x06".b))).to eq([corners])
      # Private data without a place.
      ["", "\x12".b, number(5) + "\x12".b].each { |operands| expect(draw(cff(["", triangle], private_operands: operands))).to eq([corners]) }
    end

    it "are refused with a reason if the font is damaged" do
      refuse("invalid CFF glyph index", [triangle])
      refuse("unsupported CFF charstring type", ["", triangle], top: number(1) + "\x0c\x06".b)
      [25, 31, 255].each { |byte| refuse("invalid CFF number", ["", triangle], top: [byte, 0, 0, 0, 0].pack("C*")) }
      refuse("invalid CFF dictionary", ["", triangle], top: "\x11".b)
      [0, 5].each do |size|
        table = cff(["", triangle])
        table.setbyte(table.index("\2\2\0\1\0\1".b) + 1, size)
        expect { draw(table) }.to raise_error(Glyphic::UnsupportedError, "invalid CFF index")
      end
      # Calls without subroutines, without a number, and with a part of one. A blend belongs into a variable font.
      call = number(-107) + "\x0a".b
      refuse("invalid CFF subroutine", ["", call])
      refuse("invalid CFF subroutine", ["", call], locals: [[]])
      refuse("invalid CFF subroutine", ["", "\x0a".b], locals: [[triangle]])
      refuse("invalid CFF subroutine", ["", [255, -7_012_352, 10].pack("Cl>C")], locals: [[triangle] * 2])
      refuse("invalid CFF charstring", ["", number(5) + number(6) + number(1) + "\x10".b])
    end

    it "have the same curves at every place" do
      curve = [0, 80, 90, 0, 0, -80].sum("".b) { |value| number(value) } + "\x08".b
      here, there = [[0, 0], [500, 300]].map { |x, y| draw(cff(["", number(x) + number(y) + "\x15".b + curve]))[0] }
      expect(here.length).to be > 20
      expect(there.flatten.zip(here.flat_map { |x, y| [x + 500, y + 300] }).map { |one, other| (one - other).abs }.max).to be < 1e-6
    end

    it "close a bow of two curves that goes as far across as up in the direction of the last one" do
      values = [1, 2, 3, 4, 5, 6, 7, 8, 9, 5]
      bow = draw(cff(["", start + values.sum("".b) { |value| number(value) } + number(3) + "\x0c\x25".b + number(90) + "\x06".b]))[0]
      expect(bow.last(2)).to eq([[10, 48], [100, 48]])
    end
  end
end
