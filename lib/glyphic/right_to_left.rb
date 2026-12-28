# frozen_string_literal: true

module Glyphic
  # Joins Arabic letters, and puts the characters of each line in the order from left to right in which they are drawn.
  module RightToLeft
    LETTERS = '\u0590-\u08FF\uFB1D-\uFDFF\uFE70-\uFEFE\u{10800}-\u{10FFF}\u{1E800}-\u{1EFFF}'
    ANY = /[\u200F#{LETTERS}]/
    # A shadda and a vowel in one character are marks as well.
    SHADDA = { "\u064C" => "\uFC5E", "\u064D" => "\uFC5F", "\u064E" => "\uFC60", "\u064F" => "\uFC61", "\u0650" => "\uFC62" }.freeze
    MARK = /[\p{M}\uFC5E-\uFC63&&[#{LETTERS}]]/
    ARABIC = /[\u0620-\u06FF]/
    ZERO_WIDTH_JOINER, KASHIDA = "\u200D", "\u0640"
    # The classes of the Unicode Bidirectional Algorithm. All others are neutral.
    CLASSES = [
      [:mark, /[\p{Mn}\p{Me}\uFC5E-\uFC63]/],
      [:number, /[0-9\u06F0-\u06F9\u00B2\u00B3\u00B9\u2070\u2074-\u2079\u2080-\u2089\uFF10-\uFF19]/],
      [:arabic_number, /[\u0600-\u0605\u0660-\u0669\u066B\u066C\u06DD\u08E2]/],
      [:sign, /[-+\u207A\u207B\u208A\u208B\u2212\uFB29\uFE62\uFE63\uFF0B\uFF0D]/],
      [:unit, /[\p{Sc}&&[^\u060B\uFDFC]]|[#%\u00B0\u00B1\u0609\u060A\u066A\u2030-\u2034\u212E\u2213\uFE5F\uFE6A\uFF03\uFF05]/],
      [:separator, %r{[,./:\u00A0\u060C\u202F\u2044\uFE50\uFE52\uFE55\uFF0C\uFF0E\uFF0F\uFF1A]}],
      [:neutral, /[\u0606\u0607\u060E\u060F\u06DE\u06E9\uFD3E-\uFD4F\uFDCF\uFDFD-\uFDFF]/],
      [:arabic, /[\u0608-\u085F\u0860-\u08FF\uFB50-\uFDFF\uFE70-\uFEFE\u{1EC70}-\u{1EEFF}&&[^\u07C0-\u085F]]/],
      [:right, ANY],
      [:left, /[\u200E\p{L}\p{Nd}\p{Nl}\p{Mc}]/]
    ].freeze
    BRACKETS = %W[() [] {} «» ‹› <> ≤≥ （） ［］ ｛｝ ＜＞ 「」 『』 【】 〈〉 《》 〔〕 ⟨⟩ \u2329\u232A].to_h(&:chars).freeze
    MIRRORED = BRACKETS.merge(BRACKETS.invert).freeze
    # Quotation marks and signs change their direction, but do not hold text together.
    PAIRS = BRACKETS.except("«", "‹", "<", "≤", "＜").freeze
    private_constant :LETTERS, :SHADDA, :ARABIC, :ZERO_WIDTH_JOINER, :KASHIDA, :CLASSES, :BRACKETS, :MIRRORED, :PAIRS

    module_function

    # A paragraph starts at the side of its first letter.
    def paragraph?(text)
      text.each_char do |character|
        type = classify(character)
        return type != :left if %i[left right arabic].include?(type)
      end
      false
    end

    # Keeps the direction of the paragraph for a line that starts with a letter of the other one.
    def mark(line, right) = paragraph?(line) == right ? line : "#{right ? "\u200F" : "\u200E"}#{line}"

    # Unicode has a character for each shape of a letter. Most fonts with Arabic letters have them.
    def join(text, font)
      return text unless text.match?(ARABIC)

      units = text.unicode_normalize(:nfc).scan(/\u0644\p{M}*[\u0622\u0623\u0625\u0627]|./m)
      units = units.flat_map { |unit| lam_alef(unit, font) }
      letters = units.each_index.reject { |index| units[index].match?(/\A\p{M}/) }
      letters.each_with_index.each_with_object(units.dup) do |(index, position), joined|
        shapes = forms[units[index]] or next
        before = shapes.length > 1 && position.positive? && joins_next?(units[letters[position - 1]])
        after = shapes.length == 4 && letters[position + 1] && joins_previous?(units[letters[position + 1]])
        shape = shapes[(before ? 1 : 0) + (after ? 2 : 0)]
        joined[index] = shape if font.glyph?(shape)
      end.join.gsub(/([\u064C-\u0650])\u0651|\u0651([\u064C-\u0650])/) do |marks|
        ligature = SHADDA[Regexp.last_match(1) || Regexp.last_match(2)]
        font.glyph?(ligature) ? ligature : marks
      end
    end

    # The line as it is drawn from left to right. A mark stays behind its letter.
    def reorder(line, right)
      characters = line.chars
      levels = levels(characters.map { |character| classify(character) }, characters, right ? 1 : 0)
      line[/\s*\z/].length.times { |index| levels[-1 - index] = right ? 1 : 0 }
      order = characters.each_index.to_a
      levels.max.to_i.downto(1) do |level|
        order = order.chunk_while { |first, second| (levels[first] >= level) == (levels[second] >= level) }
                     .flat_map { |run| levels[run[0]] >= level ? run.reverse : run }
      end
      order.slice_when { |index, _| !(levels[index].odd? && characters[index].match?(MARK)) }.flat_map(&:reverse)
           .map { |index| levels[index].odd? ? MIRRORED.fetch(characters[index], characters[index]) : characters[index] }.join
    end

    def classify(character)
      CLASSES.each { |type, pattern| return type if character.match?(pattern) }
      :neutral
    end

    # The rules W1 to W7, N0 to N2, I1, and I2 for a text without embeddings.
    def levels(types, characters, base)
      side = base.zero? ? :left : :right
      marks = types.map { |type| type == :mark }
      types.each_index { |index| types[index] = index.zero? ? side : types[index - 1] if marks[index] }
      resolve_numbers(types, side)
      resolve_brackets(types, characters, marks, side)
      directions = types.map { |type| %i[number arabic_number].include?(type) ? :right : type }
      index = 0
      while index < types.length
        finish = index
        finish += 1 while directions[finish] == :neutral
        before = index.zero? ? side : directions[index - 1]
        types.fill(before == (directions[finish] || side) ? before : side, index...finish)
        index = finish + 1
      end
      types.map do |type|
        case type
        when :left then base * 2
        when :right then 1
        else 2
        end
      end
    end

    def resolve_numbers(types, side)
      strong = side
      types.each_with_index do |type, index|
        strong = type if %i[left right arabic].include?(type)
        types[index] = :arabic_number if type == :number && strong == :arabic
      end
      types.map! { |type| type == :arabic ? :right : type }
      types.each_index.select { |index| index.positive? && %i[sign separator].include?(types[index]) }.each do |index|
        before, after = types[index - 1], types[index + 1]
        types[index] = before if before == after && (before == :number || (before == :arabic_number && types[index] == :separator))
      end
      types.each_index.slice_when { |first, second| types[first] != types[second] }.to_a.each do |run|
        next unless types[run[0]] == :unit
        next unless types[run[-1] + 1] == :number || (run[0].positive? && types[run[0] - 1] == :number)

        run.each { |index| types[index] = :number }
      end
      types.map! { |type| %i[sign separator unit].include?(type) ? :neutral : type }
      strong = side
      types.each_with_index do |type, index|
        strong = type if %i[left right].include?(type)
        types[index] = :left if type == :number && strong == :left
      end
    end

    # A pair of brackets takes the direction of the paragraph if its text has some of it, and otherwise the one before it.
    def resolve_brackets(types, characters, marks, side)
      bracket_pairs(types, characters).each do |first, last|
        inside = types[first + 1...last].filter_map { |type| direction(type) }.uniq
        next if inside.empty?

        before = types[0...first].reverse_each.filter_map { |type| direction(type) }.first || side
        resolved = inside.include?(side) ? side : before
        [first, last].each do |index|
          types[index] = resolved
          types[index] = resolved while marks[index += 1]
        end
      end
    end

    def bracket_pairs(types, characters)
      open = []
      characters.each_with_index.with_object([]) do |(character, index), pairs|
        next unless types[index] == :neutral

        # Unicode has these brackets twice, and one can close the other.
        character = character.tr("\u2329\u232A", "\u3008\u3009")
        if PAIRS.key?(character)
          # Unicode ignores all brackets of such a line.
          return [] if open.length == 63

          open << [PAIRS[character], index]
        elsif (position = open.rindex { |closing, _| closing == character })
          pairs << [open[position][1], index]
          open.slice!(position..)
        end
      end.sort
    end

    def direction(type) = { left: :left, right: :right, number: :right, arabic_number: :right }[type]

    # The letter alone, after another, before another, and between two.
    def forms
      @forms ||= [*0xFB50..0xFBB1, *0xFBD3..0xFBE9, *0xFBFC..0xFBFF, *0xFE80..0xFEFC].map { |codepoint| [codepoint].pack("U") }
                                                                                     .group_by { |shape| shape.unicode_normalize(:nfkc) }
                                                                                     .select { |letter, _| letter.length == 1 || letter.start_with?("\u0644") }
                                                                                     .merge("\u0649" => %W[\uFEEF \uFEF0 \uFBE8 \uFBE9], "\u06D5" => %W[\u06D5 \uFEEA])
    end

    # The letters lam and alef become one, and the marks between them follow it.
    def lam_alef(unit, font)
      return unit unless unit.length > 1

      letters = "#{unit[0]}#{unit[-1]}"
      forms[letters].all? { |shape| font.glyph?(shape) } ? [letters, *unit[1...-1].chars] : unit.chars
    end

    def joins_next?(unit) = [ZERO_WIDTH_JOINER, KASHIDA].include?(unit) || forms[unit]&.length == 4

    def joins_previous?(unit) = [ZERO_WIDTH_JOINER, KASHIDA].include?(unit) || forms.fetch(unit, []).length > 1
    private_class_method :classify, :levels, :resolve_numbers, :resolve_brackets, :bracket_pairs, :direction, :forms, :lam_alef, :joins_next?, :joins_previous?
  end
  private_constant :RightToLeft
end
