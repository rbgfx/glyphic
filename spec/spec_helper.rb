# frozen_string_literal: true

require "glyphic"
require "tmpdir"

# Builds font files from plain numbers.
module FontFiles
  # Glyphs from 1 on belong to the characters from "A" on. A unit of the font is a pixel.
  def load_font(glyph_count: 40, axes: nil, size: 1024, antialias: false, **tables)
    tables = {
      head: "\0".b * 18 + [1024].pack("n") + "\0".b * 30 + [1, 0].pack("n2"), hhea: [1, 0, 800, -224].pack("n2s>2") + "\0".b * 26 + [glyph_count].pack("n"),
      maxp: [1, 0, glyph_count].pack("n3"), hmtx: [500, 0].pack("n2") * glyph_count, loca: "\0".b * 4 * (glyph_count + 1), glyf: "\0".b,
      cmap: [0, 1, 3, 10, 12].pack("n4N") + [12, 0, 28, 0, 1, 65, 63 + glyph_count, 1].pack("n2N6")
    }.merge(tables).compact
    offset = 12 + tables.length * 16
    records = tables.map { |tag, data| (tag.to_s.b + [0, offset, data.bytesize].pack("N3")).tap { offset += data.bytesize } }
    Dir.mktmpdir do |directory|
      path = File.join(directory, "font.ttf")
      File.binwrite(path, ["\0\1\0\0".b, [tables.length, 0, 0, 0].pack("n4"), *records, *tables.values].join)
      return Glyphic.load(path, size: size, antialias: antialias, axes: axes)
    end
  end

  # Puts parts behind a head, which gets the position of each part.
  def with_offsets(parts, head_size)
    position = head_size
    offsets = parts.map { |part| position.tap { position += part.bytesize } }
    [yield(offsets), *parts].join
  end
end

RSpec.configure do |config|
  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = ".rspec_status"

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end
end
