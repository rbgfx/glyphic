# Changelog

## [Unreleased]

- Load WOFF fonts, the files of websites. WOFF2 fonts raise an error that says what to use instead.

## [0.8.1] - 2026-12-30

- Print errors of the command also with `RUBYOPT=-W0`, which turns warnings off.
- Pair the angle brackets `U+2329` and `U+232A` in lines from right to left. The order of characters now agrees with all tests of Unicode for text without control characters.
- Explain arguments of `draw` in the wrong order, such as the text before its position.
- Catch `Glyphic::UnsupportedError` with `rescue Glyphic::Error` too. It is still a kind of `ArgumentError`.
- Draw TrueType glyphs that join their parts at numbered points. The two numbers were swapped, so parts were in the wrong place or the glyph was refused.
- Measure text and get outlines of letters several times faster when a font first uses them. Only drawing on an image now needs their pixels.

## [0.8.0] - 2026-12-28

- Print the version with `glyphic -v` too, as the other commands of rbgfx do.
- Explain an unknown `wrap:`, such as `:words`, which broke the text after any character.
- Get the outlines of letters by drawing on a `Glyphic::Contours`, also as the data of an SVG path. `glyphic render "Ruby" -o logo.svg` writes them into an SVG file.
- Draw Japanese and Chinese text in columns from top to bottom with `draw_vertical`, `measure_vertical`, `render_vertical`, and `glyphic render --vertical`. Commas, brackets, and long vowel signs take their vertical shapes, short numbers stay upright, and Latin words lie on their side.
- Join the letters of Arabic, Persian, and Urdu, and draw them and Hebrew from right to left, also between words in other scripts. They appeared apart and in the opposite order.
- Draw color emoji from fonts that store them as PNG images, such as Apple Color Emoji and Noto Color Emoji. Add one to a `Glyphic::Chain`. Flags, skin tones, and other emoji of several characters are joined. `Glyph#image` holds the colors.
- Keep the file of a font only once in memory for all its sizes. 12 sizes of Apple Color Emoji took 2.4 GB.
- Load a `Glyphic::Chain` with `Glyphic.load(["Hiragino Sans", "Apple Color Emoji"], size: 32)`.
- Add the `glyphic` command. `glyphic render` draws a text into an image, and `glyphic fonts` lists the installed fonts.
- Add `Glyphic.system_fonts` for the names of the installed fonts. With `text:` it returns only fonts that have all characters of the text.
- Let the lines of a paragraph reach both edges of the box with `align: :justify` in `draw_text_box`.
- Make the lines of a title about equally long with `balance: true` in `draw_text_box` and `measure`.
- Keep strokes that are thinner than a pixel without `antialias: true`. Small commas looked like periods, an `e` like a `c`, and lines of small Chinese and Japanese characters were missing. Some characters such as `_`, `+`, and `=` did not appear at all in sizes up to 10 pixels.
- Prepare letters of outline fonts in about 20% less time. The images are the same.
- Load without a warning under `ruby -w`.

## [0.7.0] - 2026-12-26

- Load an installed font by its name with `Glyphic.load("Hiragino Sans")`, so that programs with an option for a font file accept names as well.
- Draw accented letters such as `é`, `ü`, and `ł` with `Glyphic.default`, and common signs such as `’`, `“`, `–`, `°`, `×`, `€`, and `→`. They appeared as `?`.
- Break lines after a hyphen, a dash, or a slash between two letters. A word such as `well-known` moved to the next line as a whole, or left the box.
- End shortened text with `…` instead of `...` with `Glyphic.default` too, as with other fonts.
- Center text on a position, or end it there, with `align: :center` and `align: :right` in `draw`. `render` aligns the lines of its image in the same way.
- Leave room for all lines in `render(text, line_spacing: 2)`. The image was as high as with normal spacing, which cut off the last lines.
- Raise an error for options that do not exist, such as `outlne:`. They were ignored.
- Find a font by its name about 30% faster, the first time that `Glyphic.system_font` is called.

## [0.6.0] - 2026-12-26

- Underline text with `underline: true` in `draw`, `draw_text_box`, and `render`.

## [0.5.0] - 2026-12-25

- Add `with_letter_spacing`, which returns a font with more or less space between characters.
- Count the kerning between two words, or between two characters with `wrap: :break_word`, when a line is almost full. A line could be a fraction of a pixel wider than the box.

## [0.4.0] - 2026-12-25

- Load variable OpenType fonts with CFF2 outlines, such as Source Han Sans and Source Serif, in any weight with `axes:`. They raised `UnsupportedError`.
- Take the line height of BDF fonts that do not state their ascent and descent from their glyphs. All lines of a text were drawn on top of each other.
- Prepare large letters with `antialias: true` faster. At 200 pixels, it takes about 40% less time.
- Reject TrueType fonts whose units per em are outside of the 16 to 16384 that the format allows. A damaged file could make a letter of hundreds of millions of pixels.
- Describe a font in one line at a prompt, without its glyphs or the bytes of its file.

## [0.3.0] - 2026-12-25

- Draw lowercase letters with the built-in font. It drew them as capitals, for example in the panels of Twiddle, the sketches of Gesso, and the PNG charts of Inkplot. The width of the text stays the same. Update snapshots with this font after you upgrade.
- Add `wrap: :break_word` to `draw_text_box` and `measure`, which breaks a word that is wider than the box, such as a URL, instead of drawing it past the edge.
- Add `max_lines:` to `draw_text_box` and `measure`, which cuts longer text and ends it with an ellipsis, for example for the title on a card.
- Draw the shape that a TrueType or OpenType font has for missing characters, usually an empty box. Such characters left a blank space, so Japanese text in a Latin font gave an empty image without a hint.
- Draw letters with separate accents and voicing marks as one character, as in the names of some files on macOS. The mark in `が` stood beside the letter.
- Leave out characters without a shape, such as variation selectors, the byte order mark, and soft hyphens, which left a gap or a hyphen in the text. A line can break at a zero-width space.
- Add `height:` and `valign:` to `draw_text_box`, which place the text at the top, middle, or bottom of the box.
- Add `angle:` to `draw`, `draw_text_box`, and `render`, which turns the text clockwise by any number of degrees, for example for the labels of a chart.
- Draw any weight, width, or other style of a variable TrueType font with `axes: { wght: 700 }` in `Glyphic.load` and `Glyphic.system_font`. Only the default style could be drawn.
- Find the named styles of variable fonts in `Glyphic.system_font`, such as `"Noto Sans JP Bold"`. A family name now selects the regular style. It selected the default style, which is Thin in the variable Noto Sans JP from Google Fonts, so text in such a font becomes heavier.
- Say that CFF2 outlines are not supported. The error named a missing `loca` table.
- Load without warnings when Ruby runs with `-w`, as `rake test` does.

## [0.2.0] - 2026-12-24

Text in many fonts is slightly narrower because kerning is applied now, so lines can wrap at other places. Update image snapshots of text after you upgrade.

- Accept `width:`, `wrap:`, and `line_spacing:` in `measure`, which returns the size of wrapped text, so that you can place something below a paragraph.
- Add `Glyphic.system_font`, which loads an installed font by name on macOS and Linux.
- Wrap long lines with `wrap: :char` many times faster.
- Add `outline:` and `outline_width:` to `draw`, `draw_text_box`, and `render`, which keep text readable on photos and game screens.
- Read a font file once instead of twice, which opens large collections such as Songti about three times faster.
- Wrap Chinese and Japanese text, which has no spaces, between characters in `wrap: :word`, and keep punctuation off the start of a line, including half-width `!` and `?`.
- Wrap long lines of text faster.
- Add the missing ASCII punctuation to the built-in font, which drew `,`, `(`, `/`, `%`, and 22 other symbols as `?`.
- Load OpenType fonts with CFF outlines (`.otf` and `.ttc`), such as Noto Sans CJK and Hiragino.
- Speed up TrueType glyph rasterization and glyph cache lookups.
- Apply horizontal kerning pairs from `GPOS` tables and from TrueType and Apple `kern` tables, which were ignored. Text in fonts that have such pairs becomes narrower, so lines can wrap at other places and image snapshots change.
- Fix character wrapping, which raised `FrozenError`, and `draw_text_box` with `wrap: nil`.
- Stop adding blank lines when a run of spaces wraps, and treat CRLF as a line break.
- Load BDF fonts whose properties contain non-UTF-8 text.
- Place TrueType outlines at their left side bearing. Some glyphs, such as `#` and `>` in Times New Roman Italic, were drawn more than a pixel away at 24 pixels.
- Reject invalid TrueType sizes, units per em, and contours, and bound character map ranges.
- Add `antialias: true` to `Glyphic.load` for smooth TrueType glyph edges.
- Load TrueType collections (`.ttc`), with `index:` to choose a face, and fonts with the `true` signature.
- Draw white text when `Chain#draw` gets no `color:`, as `Font#draw` does. It raised `ArgumentError`.
- Add `Chain#text_width` and `Chain#descent`, and apply kerning inside each font of a chain.

## [0.1.2] - 2026-09-26

- Reject truncated or malformed BDF and TrueType fonts with clear errors.

## [0.1.1] - 2026-09-25

- Prevent installation with unsupported major versions of Tessel.

## [0.1.0] - 2026-09-23

- Initial release.
