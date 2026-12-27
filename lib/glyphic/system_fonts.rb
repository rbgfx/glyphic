# frozen_string_literal: true

module Glyphic
  # Finds installed fonts by the names that applications show. Reads only the tables that it needs from each file.
  module SystemFonts
    DIRECTORIES = %w[
      ~/Library/Fonts /Library/Fonts /System/Library/Fonts
      ~/.local/share/fonts ~/.fonts /usr/local/share/fonts /usr/share/fonts
    ].freeze
    FAMILY = [1, 16].freeze
    FULL_NAME = [4, 6].freeze
    private_constant :DIRECTORIES, :FAMILY, :FULL_NAME

    # `distance` is smaller for a style that is closer to the regular one. `styles` maps the full name of each named style
    # of a variable font to its position on the axes. `title` is the full name to show, and the others are in small letters.
    # `offset` is the position of the list of tables.
    Face = Struct.new(:path, :index, :families, :full_names, :distance, :styles, :title, :offset)
    private_constant :Face

    module_function

    # Returns the path, the collection index, and the axes of a face. A family name selects its regular style.
    def find(name)
      name = name.to_s.downcase
      face = faces.find { |candidate| candidate.full_names.include?(name) } ||
        faces.find { |candidate| candidate.styles.key?(name) } ||
        faces.select { |candidate| candidate.families.include?(name) }.min_by(&:distance)
      [face.path, face.index, face.styles[name] || face.styles["#{name} regular"]] if face
    end

    def faces
      directories = DIRECTORIES.map { |directory| File.expand_path(directory) }
      @faces ||= {}
      @faces[directories] ||= directories.flat_map do |directory|
        # Dir.glob ignores FNM_CASEFOLD, so a pattern would miss names such as ARIAL.TTF on Linux.
        files = Dir.glob("**/*", base: directory).grep(/\.(?:ttf|otf|ttc)\z/i)
        files.flat_map { |file| read_faces(File.join(directory, file)) }
      end
    end

    # Reads only the character map, because a file can have hundreds of megabytes.
    def characters?(face, codepoints)
      File.open(face.path, "rb") do |io|
        tables = read_tables(io, face.offset)
        glyph_count = read(io, tables.fetch("maxp").first + 4, 2).unpack1("n")
        map = CharacterMap.new(read(io, *tables.fetch("cmap")), glyph_count).to_h
        codepoints.all? { |codepoint| map.key?(codepoint) }
      end
    rescue KeyError, UnsupportedError, SystemCallError
      false
    end

    # A damaged or unreadable file must not hide the other fonts.
    def read_faces(path)
      File.open(path, "rb") do |io|
        offsets = [0]
        offsets = read(io, 12, read(io, 8, 4).unpack1("N") * 4).unpack("N*") if read(io, 0, 4) == "ttcf"
        offsets.each_with_index.map { |offset, index| read_face(io, offset, path, index) }
      end
    rescue UnsupportedError, SystemCallError
      []
    end
    private_class_method :read_faces

    def read_face(io, offset, path, index)
      tables = read_tables(io, offset)
      raise UnsupportedError, "font has no name or no outlines" unless tables.key?("name") && tables.key?("head")

      styles = tables.key?("fvar") ? read_styles(io, tables["fvar"].first) : []
      names = read_names(read(io, *tables["name"]), FAMILY + FULL_NAME + styles.map(&:first))
      weight, width, style = tables.key?("OS/2") ? read(io, tables["OS/2"].first + 4, 60).unpack("n2x54n") : [400, 5, 0]
      # The first bit of the style marks an italic face, and 400 and 5 are the regular weight and width.
      distance = [style & 1, (weight - 400).abs, (width - 5).abs]
      title = names[FULL_NAME.first].first
      names = names.transform_values { |values| values.map(&:downcase) }.tap { |all| all.default = [] }
      families = names.values_at(*FAMILY).flatten
      styles = styles.flat_map { |id, axes| families.product(names[id]).map { |full_name| [full_name.join(" "), axes] } }.to_h
      Face.new(path, index, families, names.values_at(*FULL_NAME).flatten, distance, styles, title, offset)
    end
    private_class_method :read_face

    # Maps the names of the tables to their positions and lengths.
    def read_tables(io, offset)
      count = read(io, offset + 4, 2).unpack1("n")
      read(io, offset + 12, count * 16).unpack("a4x4N2" * count).each_slice(3).to_h { |tag, *range| [tag, range] }
    end
    private_class_method :read_tables

    # Returns the name identifier and the axis values of each named style in an "fvar" table.
    def read_styles(io, table)
      offset, _, axis_count, axis_size, count, size = read(io, table + 4, 12).unpack("n6")
      offset += table
      tags = Array.new(axis_count) { |axis| read(io, offset + axis * axis_size, 4) }
      Array.new(count) do |style|
        id, *values = read(io, offset + axis_count * axis_size + style * size, 4 + axis_count * 4).unpack("nx2l>*")
        [id, tags.zip(values.map { |value| (value / 65_536.0).round(4) }).to_h]
      end
    end
    private_class_method :read_styles

    def read_names(data, ids)
      names = Hash.new { |all, id| all[id] = [] }
      count, strings = data.unpack("x2n2")
      raise UnsupportedError, "invalid name table" unless strings && data.bytesize >= 6 + count * 12

      # Platform 1 is the older Macintosh encoding. Its names come last, because some have a ? for each letter.
      records = data.unpack("nx4n3" * count, offset: 6).each_slice(4).partition { |platform, *| platform != 1 }.flatten(1)
      records.each do |platform, id, length, offset|
        next unless ids.include?(id)

        text = data.byteslice(strings + offset, length)
        next unless text

        # The older encoding matches UTF-8 for English names.
        text = platform == 1 ? text.force_encoding(Encoding::UTF_8).scrub : text.encode(Encoding::UTF_8, Encoding::UTF_16BE, invalid: :replace, undef: :replace)
        names[id] << text
      end
      names
    end
    private_class_method :read_names

    def read(io, offset, length)
      raise UnsupportedError, "truncated font file" if offset + length > io.size

      length.zero? ? "".b : io.pread(length, offset)
    end
    private_class_method :read
  end
  private_constant :SystemFonts
end
