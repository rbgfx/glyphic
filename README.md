<h1 align="center">Glyphic</h1>

<p align="center">Bitmap and outline font rendering for Ruby graphics.</p>

<p align="center">
  <a href="https://rubygems.org/gems/glyphic"><img src="https://badge.fury.io/rb/glyphic.svg" alt="Gem Version"></a>
  <a href="https://rubygems.org/gems/glyphic"><img src="https://img.shields.io/gem/dt/glyphic?label=downloads" alt="Downloads"></a>
  <a href="https://www.ruby-lang.org/"><img src="https://img.shields.io/badge/ruby-%3E%3D3.1-CC342D?logo=ruby&amp;logoColor=white" alt="Ruby Version"></a>
  <a href="LICENSE.txt"><img src="https://img.shields.io/badge/license-MIT-750014.svg" alt="License"></a>
</p>

[Features](#features) · [Installation](#installation) · [Quick Start](#quick-start)

***

Glyphic loads BDF bitmap fonts and TrueType and OpenType outlines, measures UTF-8 text, and draws it onto Tessel RGBA8 images.

## Features

- BDF bitmap font loading.
- TrueType and OpenType (.ttf, .otf, .ttc) outline loading and rasterization, also from the .woff files of websites.
- Any weight or width of variable fonts.
- Installed fonts by name on macOS and Linux.
- A command that draws text into images and lists fonts.
- Pair kerning from GPOS and kern tables.
- UTF-8 text measurement, wrapping, and text boxes.
- Fallback chains for missing glyphs.
- Color emoji from Apple Color Emoji and Noto Color Emoji.
- Outlined text for photos and game screens.
- Text at any angle.
- Outlines of the letters for SVG files, plotters, and 3D models.
- Direct rendering into Tessel images.
- A built-in font with the letters of European languages for examples and tools.

## Installation

Add Glyphic to your Gemfile:

~~~ruby
gem "glyphic"
~~~

Then run:

~~~sh
bundle install
~~~

Or install the released gem:

~~~sh
gem install glyphic
~~~

### Requirements

- Ruby 3.1 or newer.
- Tessel is installed automatically as a runtime dependency.

## Quick Start

~~~ruby
require "glyphic"
require "tessel"

font = Glyphic.default
image = Tessel::Image.new(240, 40, fill: "#101827")
font.draw(image, 4, 4, "Hello, rbgfx", color: "#ffffff")
image.write("hello.png")
~~~

The text starts at the position. With <code>align: :center</code> its middle is
there, and with <code>align: :right</code> its end:

~~~ruby
font.draw(image, image.width / 2, 22, "in the middle", align: :center)
~~~

Load an external font with <code>Glyphic.load(path)</code>. It reads BDF
bitmap fonts, TrueType fonts, and OpenType fonts with CFF or CFF2 outlines, such as
Noto Sans CJK, Hiragino, and the variable Source Han Sans.

For a font collection (.ttc), choose a face with <code>index:</code>. The
default is the first face.

### Installed fonts

<code>Glyphic.system_font</code> finds an installed font by the name that
applications show, so you do not need its path or its collection index. It loads
the first name that is installed, which lets one script run on macOS and Linux:

~~~ruby
font = Glyphic.system_font("Hiragino Sans", "Noto Sans CJK JP", size: 24, antialias: true)
font.draw(image, 4, 4, "日本語", color: "#ffffff")
~~~

<code>Glyphic.load("Hiragino Sans")</code> finds one such name too, and so does every
option of another gem that passes its font to <code>Glyphic.load</code>.

A family name such as <code>"Menlo"</code> selects the regular style. Use the
full name for another style, such as <code>"Menlo Bold"</code>. The search covers
the system and user font folders of macOS and Linux. The first call reads the
names of all installed fonts, which took about 0.2 seconds for 1,400 files.

<code>Glyphic.system_fonts</code> returns the full names of all installed fonts. With
<code>text:</code> it returns only the fonts that have all characters of a text:

~~~ruby
Glyphic.system_fonts(text: "日本語").first(3)
~~~

### Command line

<code>glyphic render</code> draws a text into an image, and <code>glyphic fonts</code>
finds a font for it:

~~~sh
glyphic fonts --for "見出し"
glyphic render "見出し" --font "Hiragino Sans" --size 48 --color white --background "#1e3a8a" -o title.png
glyphic render "春はあけぼの" --font "Hiragino Mincho ProN" --vertical -o spring.png
glyphic render "Ruby" --font Georgia --size 120 -o logo.svg
echo "A long text that wraps" | glyphic render - --width 320 --align center -o text.png
~~~

An SVG file holds the outlines of the letters, so it stays sharp in any size, also on a computer
without the font. <code>glyphic help</code> lists all options.

### Variable fonts

Many current fonts, such as most of Google Fonts, hold all their weights in one
file. Set a position on the axes of such a font with <code>axes:</code>:

~~~ruby
font = Glyphic.load("Inter[opsz,wght].ttf", size: 24, axes: { wght: 650 })
~~~

The common axes are <code>wght</code> (weight, where 400 is regular and 700 is
bold), <code>wdth</code> (width in percent), and <code>opsz</code> (optical size).
An error lists the axes and their limits when a font does not have the one that you
asked for. Without <code>axes:</code>, <code>load</code> draws the default style of
the file, which is not always the regular one.

<code>system_font</code> accepts <code>axes:</code> too, and finds the named styles:

~~~ruby
font = Glyphic.system_font("Noto Sans JP Bold", size: 24, antialias: true)
~~~

Kerning and the line height stay those of the default style.

### Paragraphs

<code>draw_text_box</code> wraps text to a width in pixels. Call
<code>measure</code> with the same <code>width:</code> to get the size of the
wrapped text, for example to place something below it:

~~~ruby
card = Tessel::Image.new(220, 64, fill: "#ffffff")
font = Glyphic.default
text = "Glyphic wraps this paragraph to the width of its column."
_, height = font.measure(text, width: 200, line_spacing: 1.5)
font.draw_text_box(card, x: 10, y: 10, width: 200, text: text, color: "#111827", line_spacing: 1.5)
font.draw_text_box(card, x: 10, y: 10 + height + 8, width: 200, text: "by rbgfx", color: "#6b7280", align: :right)
card.write("card.png")
~~~

Set <code>align:</code> to <code>:left</code> (the default),
<code>:center</code>, <code>:right</code>, or <code>:justify</code>, which widens the
spaces so that every line except the last one of a paragraph reaches both edges. In
Chinese and Japanese text, it spreads the characters. Set <code>wrap:</code> to
<code>:word</code> (the default), <code>:break_word</code>, <code>:char</code>, or
<code>nil</code> to break only at newlines.

A word that is wider than the box, such as a URL, stays whole with
<code>:word</code> and extends past the edge. The first value that
<code>measure</code> returns is then larger than <code>width:</code>. With
<code>:break_word</code>, such a word continues on the next line:

~~~ruby
log = Tessel::Image.new(140, 48, fill: "#ffffff")
Glyphic.default.draw_text_box(log, x: 4, y: 4, width: 132, text: "See https://example.com/a/long/path", color: "#111827", wrap: :break_word)
log.write("log.png")
~~~

Pass <code>max_lines:</code> to cut text that is too long, such as the title of an
article on a card. The last line then ends in an ellipsis:

~~~ruby
cover = Tessel::Image.new(140, 40, fill: "#ffffff")
Glyphic.default.draw_text_box(cover, x: 4, y: 4, width: 132, text: "How we cut the build time of our Ruby extension in half", color: "#111827", max_lines: 2)
cover.write("cover.png")
~~~

Pass <code>balance: true</code> to make the lines about equally long, so that a title does
not end with one short word on its own line. The number of lines stays the same:

~~~ruby
title = Tessel::Image.new(140, 40, fill: "#ffffff")
Glyphic.default.draw_text_box(title, x: 4, y: 4, width: 132, text: "Drawing charts and maps in Ruby", color: "#111827", align: :center, balance: true)
title.write("title.png")
~~~

It works with <code>wrap: :word</code> and <code>:break_word</code>, and has no effect on text
that <code>max_lines:</code> cuts.

To place text in the middle or at the bottom of a box, pass the
<code>height:</code> of the box and <code>valign:</code>, which is
<code>:top</code> (the default), <code>:middle</code>, or <code>:bottom</code>:

~~~ruby
button = Tessel::Image.new(96, 32, fill: "#2563eb")
Glyphic.default.draw_text_box(button, x: 0, y: 0, width: 96, height: 32, text: "SAVE", color: "#ffffff", align: :center, valign: :middle)
button.write("button.png")
~~~

The height does not clip the text.

### Smooth edges

Pass <code>antialias: true</code> to smooth the edges of outline glyphs when
drawing on a Tessel image:

~~~ruby
font = Glyphic.system_font("Arial", "DejaVu Sans", size: 18, antialias: true)
font.draw(image, 4, 4, "Smooth text", color: "#ffffff")
~~~

### Outlined text

Text drawn on a photo can disappear where the background has a similar color.
Pass <code>outline:</code> to draw a border around each glyph. The width is 1
pixel unless you set <code>outline_width:</code>:

~~~ruby
photo = Tessel::Image.new(240, 40, fill: "#e0f0ff")
Glyphic.default.draw(photo, 8, 8, "READABLE", color: "#ffffff", outline: "#000000", outline_width: 2)
photo.write("caption.png")
~~~

<code>draw_text_box</code> and <code>render</code> accept the same options. The
outline does not change the measured size of the text, so leave room for it at
the edges, for example with <code>padding: 2</code> in <code>render</code>.

### Underlined text

Pass <code>underline: true</code> to <code>draw</code>, <code>draw_text_box</code>, or
<code>render</code> for links and headings. Every line of a paragraph gets its own:

~~~ruby
link = Tessel::Image.new(96, 20, fill: "#ffffff")
Glyphic.default.draw(link, 4, 4, "Read more", color: "#2563eb", underline: true)
link.write("link.png")
~~~

### Letter spacing

<code>with_letter_spacing</code> returns a font with extra pixels between characters,
as in headings and small capitals. Measuring, wrapping, and drawing all use the space:

~~~ruby
heading = Glyphic.default.with_letter_spacing(3)
banner = Tessel::Image.new(heading.text_width("CHAPTER ONE") + 16, 32, fill: "#1f2937")
heading.draw(banner, 8, 12, "CHAPTER ONE", color: "#f9fafb")
banner.write("heading.png")
~~~

A negative number moves the characters closer.

### Turned text

Pass <code>angle:</code> in degrees to turn the text clockwise around
<code>x</code> and <code>y</code>. With <code>-90</code>, the text reads upward,
as beside the vertical axis of a chart:

~~~ruby
chart = Tessel::Image.new(160, 120, fill: "#ffffff")
font = Glyphic.default
font.draw_text_box(chart, x: 4, y: 100, width: 90, text: "Requests", color: "#111827", align: :center, angle: -90)
%w[Mon Tue Wed].each_with_index do |day, index|
  font.draw(chart, 40 + index * 40, 100, day, color: "#111827", angle: 45)
end
chart.write("labels.png")
~~~

<code>render</code> returns an image that is large enough for the turned text.
Quarter turns copy the pixels of the glyphs, and other angles blend them.

### Vertical text

Draw Japanese and Chinese text in columns from top to bottom, which follow each other from
right to left. The position is the top right corner, and <code>height:</code> breaks the columns:

~~~ruby
font = Glyphic.system_font("Hiragino Mincho ProN", "Noto Serif CJK JP", size: 32, antialias: true)
image = Tessel::Image.new(240, 320, fill: "#ffffff")
font.draw_vertical(image, 220, 20, "吾輩は猫である。名前はまだ無い。12月のRuby 4.0", height: 280, color: "#111827", line_spacing: 1.5)
image.write("novel.png")
~~~

Commas, brackets, and long vowel signs take the shapes that the font has for vertical text. Numbers with one
or two digits and marks such as <code>!?</code> stay upright, and Latin words lie on their side.
<code>align:</code> is <code>:top</code>, <code>:middle</code>, or <code>:bottom</code>, and
<code>outline:</code> works as in <code>draw</code>. <code>measure_vertical</code> returns the size, and
<code>render_vertical</code> an image of it.

### Outlines

A <code>Glyphic::Contours</code> takes the place of the image in <code>draw</code>,
<code>draw_text_box</code>, and <code>draw_vertical</code>. It collects the outlines of the letters,
for example for an SVG file or a pen plotter:

~~~ruby
font = Glyphic.system_font("Georgia", "DejaVu Serif", size: 64)
letters = Glyphic::Contours.new
font.draw(letters, 10, 10, "Ruby")
letters.each { |points| puts "#{points.length} points from #{points.first.inspect}" }

File.write("ruby.svg", <<~SVG)
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 100"><path d="#{letters.svg_path}"/></svg>
SVG
~~~

Each outline is a closed list of points in pixels. Holes, as in "b", are outlines in the other direction.
The curves are lines that stay within a hundredth of a pixel, so take a larger size for more detail.
Bitmap fonts give rectangles, and color emoji raise <code>Glyphic::UnsupportedError</code>.

### Text in several languages

<code>Glyphic::Chain</code> takes each character from the first font that has it.
Put the font for Latin text first and add one for Japanese:

~~~ruby
latin = Glyphic.system_font("Arial Bold", "DejaVu Sans Bold", size: 32, antialias: true)
japanese = Glyphic.system_font("Hiragino Sans W6", "Noto Sans CJK JP Bold", size: 32, antialias: true)
font = Glyphic::Chain.new(latin, japanese)

image = Tessel.read("photo.png")
font.draw_text_box(image, x: 20, y: 20, width: image.width - 40, text: "Ruby で字幕を描く", color: "#ffffff", align: :center, outline: "#000000", outline_width: 2)
image.write("caption.png")
~~~

A character that no font in the chain has is drawn as the box that the first font
has for missing characters. Ask <code>font.glyph?("한")</code> to find out before
you draw. Glyphic does not join the letters of Indic scripts.

### Arabic, Persian, Urdu, and Hebrew

Glyphic joins the letters of Arabic, Persian, and Urdu, and draws them and Hebrew from right to left.
Numbers and words in other scripts between them keep their direction. Align the text at
the right yourself:

~~~ruby
font = Glyphic.system_font("Arial", "Geeza Pro", "DejaVu Sans", size: 32, antialias: true)
image = Tessel::Image.new(400, 60, fill: "#ffffff")
font.draw_text_box(image, x: 10, y: 10, width: 380, text: "مرحبا بالعالم (Ruby 4)", color: "#111827", align: :right)
image.write("hello.png")
~~~

The font needs the characters for joined letters that Unicode calls Arabic Presentation
Forms, as most of these fonts have. Letters stay apart in a font without them, such as Noto Nastaliq Urdu.
A paragraph has the direction of its first letter, or of a direction mark such as <code>"\u200F"</code>
in front of it. Marks elsewhere and embeddings have no effect.

### Emoji

Add an emoji font to the end of the chain. Emoji keep their colors, and take only the
opacity of the text:

~~~ruby
letters = Glyphic.system_font("Hiragino Sans", "Noto Sans CJK JP", size: 32, antialias: true)
emoji = Glyphic.system_font("Apple Color Emoji", "Noto Color Emoji", size: 32)
Glyphic::Chain.new(letters, emoji).render("完成しました🎉", color: "#111827").write("done.png")
~~~

<code>Glyphic.load(["Hiragino Sans", "Apple Color Emoji"], size: 32)</code> loads such a chain
in one call. On the command line, repeat <code>--font</code>:

~~~sh
glyphic render "完成しました🎉" --font "Hiragino Sans" --font "Apple Color Emoji" -o done.png
~~~

This works with fonts that store emoji as PNG images, and not with those that store
colored outlines, such as Segoe UI Emoji. Flags, skin tones, and other emoji of several
characters are joined as far as the font has them. With Apple Color Emoji, some families and
couples appear as their members.

## Development

~~~sh
bundle install
bundle exec rake verify
~~~

## Contributing

Bug reports and pull requests are welcome at [rbgfx/glyphic](https://github.com/rbgfx/glyphic).

## License

[MIT](LICENSE.txt)
