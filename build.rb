#!/usr/bin/env ruby
# Builds the site into _site/.
#
#   bundle exec ruby build.rb [--egg DIR] [--index DIR] [--out DIR] [--check]
#
# --egg is a checkout of femto/egg (default ../egg): the README, docs and
# spec the pages are made from, the version and the social image; with
# --check, its eggc checks every Egg sample written into the templates.
# --index is a checkout of femto/clutch-index (default ../clutch-index): the
# package list, left out when it is missing.

require "cgi"
require "digest"
require "erb"
require "fileutils"
require "open3"
require "pathname"
require "strscan"
require "tmpdir"
require "kramdown"
require "kramdown-parser-gfm"

Encoding.default_external = Encoding::UTF_8
ROOT = __dir__
GH = "https://github.com/femto/egg"

opts = { egg: File.expand_path("../egg", ROOT), index: File.expand_path("../clutch-index", ROOT),
         out: File.join(ROOT, "_site"), check: false }
args = ARGV.dup
until args.empty?
  case (a = args.shift)
  when "--egg" then opts[:egg] = File.expand_path(args.shift)
  when "--index" then opts[:index] = File.expand_path(args.shift)
  when "--out" then opts[:out] = File.expand_path(args.shift)
  when "--check" then opts[:check] = true
  else abort "usage: ruby build.rb [--egg DIR] [--index DIR] [--out DIR] [--check]"
  end
end
EGG = opts[:egg]
abort "no egg checkout at #{EGG} (--egg DIR)" unless File.directory?(File.join(EGG, "spec"))

# Syntax highlighting for Egg, at build time: the pages need no script.
module Highlight
  KEYWORDS = %w[fn return if else while for break continue switch var const
                true false and or struct enum union try catch orelse error inout sink comptime uses
                allow extern link owned null defer errdefer unsafe].freeze
  TYPES = %w[i8 i16 i32 i64 u8 u16 u32 u64 usize f32 f64 bool void str type].freeze
  DIAG = /\A(\S+:\d+:\d+): (error|warning)(\[E\d+\])?: (.*)\z/m

  def self.esc(s) = ERB::Util.html_escape(s)

  def self.span(cls, s) = %(<span class="#{cls}">#{esc(s)}</span>)

  def self.egg(code)
    s = StringScanner.new(code)
    out = +""
    after_fn = false
    until s.eos?
      if (t = s.scan(/\s+/)) then out << t; next
      elsif (t = s.scan(%r{//[^\n]*})) then out << span("c", t)
      elsif (t = s.scan(/"(?:\\.|[^"\\\n])*"/)) then out << span("s", t)
      elsif (t = s.scan(/'(?:\\.|[^'\\\n])+'/)) then out << span("s", t)
      elsif (t = s.scan(/0x[0-9a-fA-F_]+|0b[01_]+|\d[\d_]*(?:\.\d+)?/)) then out << span("n", t)
      elsif (t = s.scan(/@[A-Za-z_]\w*/)) then out << span("b", t)
      elsif (t = s.scan(/[A-Za-z_]\w*/))
        out << if after_fn then span("f", t)
               elsif KEYWORDS.include?(t) then span("k", t)
               elsif TYPES.include?(t) || t.match?(/\A[A-Z]/) then span("t", t)
               elsif s.check(/\(/) then span("f", t)
               else esc(t)
               end
        after_fn = (t == "fn")
        next
      else out << esc(s.getch)
      end
      after_fn = false
    end
    out
  end

  # Shell: comments dimmed.
  def self.shell(code)
    code.lines.map { |l| l.sub(/\A(.*?)(\s#.*|\A#.*)?(\n?)\z/m) { esc($1) + ($2 ? span("c", $2) : "") + $3 } }.join
  end

  def self.diag?(code) = code.lines.any? { |l| l.match?(DIAG) }

  # A diagnostic: file:line:col, the error code, then the message.
  def self.diag(text)
    text.lines.map do |l|
      if (m = l.match(DIAG))
        %(<span class="loc">#{esc(m[1])}:</span> <span class="err">#{m[2]}#{m[3]}</span>: #{esc(m[4])})
      else esc(l)
      end
    end.join
  end

  def self.block(lang, code)
    code = code.chomp
    case lang
    when "egg", "zig" then %(<pre class="code"><code>#{egg(code)}</code></pre>)
    when "bash", "sh", "shell", "console", "powershell" then %(<pre class="code"><code>#{shell(code)}</code></pre>)
    else
      if diag?(code) then %(<pre class="diag"><code>#{diag(code)}</code></pre>)
      else %(<pre class="code"><code>#{esc(code)}</code></pre>)
      end
    end
  end
end

# Markdown, split at headings outside code fences.
module Md
  def self.lines_outside_fences(text)
    fence = false
    text.lines.map do |l|
      fence = !fence if l.start_with?("```")
      [l, fence || l.start_with?("```")]
    end
  end

  # [[heading line or nil, body], ...] split at the level's headings.
  def self.split(text, level)
    mark = "#" * level + " "
    parts = [[nil, +""]]
    lines_outside_fences(text).each do |l, in_code|
      if !in_code && l.start_with?(mark) then parts << [l.chomp, +""]
      else parts.last[1] << l
      end
    end
    parts
  end

  # Raises every heading outside code fences by `by` levels.
  def self.promote(text, by)
    lines_outside_fences(text).map do |l, in_code|
      !in_code && l =~ /\A(#+) / && $1.size > by ? l.sub(/\A#{"#" * by}/, "") : l
    end.join
  end

  # GitHub's heading id.
  def self.slug(title) = title.strip.downcase.gsub(/[^\p{Word}\- ]/, "").tr(" ", "-")

  def self.read(rel) = File.read(File.join(EGG, rel), encoding: "UTF-8")
end

class Page
  attr_reader :path, :title, :ids, :nav
  attr_accessor :html, :h1_id, :desc

  # path is the page's directory in the site ("" for the home page,
  # "spec/3-types/" for a chapter); nav says which top link is current.
  def initialize(path, title, nav)
    @path, @title, @nav = path, title, nav
    @ids = []   # [source file, heading id] the page holds
  end

  def depth = path.count("/")

  # A link from this page to the site path `to` ("spec/", "spec/#x").
  def rel(to)
    r = "../" * depth + to
    r.empty? ? "./" : r
  end
end

# What templates see: helpers that render into the current page.
class Ctx
  attr_reader :page, :version, :packages, :samples, :gh, :social

  def initialize(site, page)
    @site, @page = site, page
    @version, @packages, @samples, @social = site.version, site.packages, site.samples, site.social
    @gh = GH
  end

  def u(to) = page.rel(to)
  def h(s) = ERB::Util.html_escape(s)

  # Markdown from `source` (a path in the egg repo, for its links).
  def md(text, source)
    html = Kramdown::Document.new(text, input: "GFM", hard_wrap: false, syntax_highlighter: nil,
                                        auto_ids: true).to_html
    html.scan(/<h[1-6] id="([^"]+)"/) { page.ids << [source, $1] }
    html = html.gsub(%r{<pre><code(?: class="language-([\w-]+)")?>(.*?)</code></pre>}m) do
      Highlight.block($1, CGI.unescapeHTML($2))
    end
    html = html.gsub(%r{<table>(.*?)</table>}m) { %(<div class="table"><table>#{$1}</table></div>) }
    html.gsub(/(href|src)="([^"]*)"/) do
      attr, link = $1, $2
      link.match?(/\A[a-z]+:/) ? %(#{attr}="#{link}") : %(#{attr}="egg-src:#{source}|#{link}")
    end
  end

  # "section 7" in the spec's prose, linked to its chapter.
  def link_sections(html)
    skip = 0
    html.split(/(<[^>]+>)/).map do |part|
      if part.start_with?("<")
        skip += 1 if part.match?(/\A<(code|pre|a|h[1-6])[\s>]/)
        skip -= 1 if part.match?(%r{\A</(code|pre|a|h[1-6])>})
        part
      elsif skip.zero?
        part.gsub(/\bsection (\d+)\b/) { %(<a href="egg-sec:#{$1}">section #{$1}</a>) }
      else part
      end
    end.join
  end

  def readme(name) = @site.readme_section(name)

  # The README's opening bullets: [[title, markdown], ...].
  def highlights = @site.highlights

  def egg(name, code)
    code = code.strip
    samples << [name, code]
    %(<pre class="code"><code>#{Highlight.egg(code)}</code></pre>)
  end

  def diag(text) = %(<pre class="diag"><code>#{Highlight.diag(text.strip)}</code></pre>)

  # An "On this page" list of the h2 headings in html.
  def toc(html)
    items = html.scan(%r{<h2 id="([^"]+)">(.*?)</h2>}m)
    return "" if items.size < 2
    lis = items.map { |id, t| %(<li><a href="##{id}">#{t.gsub(/<[^>]+>/, "")}</a></li>) }.join
    %(<nav class="toc"><p>On this page</p><ul>#{lis}</ul></nav>)
  end

  def render(template, **locals)
    b = binding
    locals.each { |k, v| b.local_variable_set(k, v) }
    ERB.new(File.read(File.join(ROOT, "src", template)), trim_mode: "-").result(b)
  end
end

class Site
  attr_reader :version, :packages, :samples, :pages, :chapters, :social

  # Where each whole document in the egg repo lives on the site.
  DOCS = { "spec/core.md" => "spec/", "spec/diagnostics.md" => "spec/errors/",
           "docs/design.md" => "design/", "docs/clutch.md" => "packages/" }.freeze

  def initialize(index_dir)
    @version = Md.read("lib/egg/version.rb")[/VERSION = "([^"]+)"/, 1]
    @packages = load_packages(index_dir)
    @samples = []
    @pages = []
    @readme = Md.split(Md.read("README.md"), 2)
    @social = load_social
  end

  # The card image for link previews: its size from the PNG header, and a
  # version from its bytes, so X and others fetch it again when it changes.
  def load_social
    path = File.join(EGG, "screenshot/social.png")
    return nil unless File.exist?(path)
    bytes = File.binread(path)
    w, h = bytes[16, 8].unpack("NN")
    { width: w, height: h, version: Digest::SHA256.hexdigest(bytes)[0, 8] }
  end

  def load_packages(dir)
    Dir[File.join(dir, "packages/*.toml")].sort.map do |f|
      t = File.read(f, encoding: "UTF-8")
      repo = t[/^repo = "([^"]+)"/, 1]
      slug = repo&.sub(%r{\Ahttps://github\.com/}, "")&.sub(/\.git\z/, "")
      desc = nil
      if slug && slug != repo
        out, _, st = Open3.capture3("gh", "api", "repos/#{slug}", "--jq", ".description") rescue nil
        desc = out.strip if st&.success? && !out.strip.empty?
      end
      { name: t[/^name = "([^"]+)"/, 1], repo: repo, version: t.scan(/^version = "([^"]+)"/).flatten.last, desc: desc }
    end
  end

  def highlights
    # A bold title without a full stop runs on into its sentence
    # ("**No undefined behaviour** outside ..."), so the text repeats it.
    hs = @readme[0][1].scan(/^- \*\*(.+?)(\.?)\*\* (.+)$/).map do |title, stop, text|
      [title, stop.empty? ? "#{title} #{text}" : text]
    end
    abort "README.md lost its opening bullets" if hs.empty?
    hs
  end

  # A page's description for search and link previews: its first real
  # paragraph (not a byline), as text, cut at a word near 200 characters.
  def summary(html)
    html.scan(%r{<p(?: class="sub")?>(.*?)</p>}m).each do |(para)|
      text = CGI.unescapeHTML(para.gsub(/<[^>]+>/, "")).gsub(/\s+/, " ").strip
      next if text.size < 40
      return text.size > 200 ? text[0, 200].sub(/\s+\S*\z/, "") + "…" : text
    end
    nil
  end

  # A README section, its "## " heading included, so it fails loudly when
  # one is renamed.
  def readme_section(name)
    head, body = @readme.find { |hd, _| hd == "## #{name}" }
    abort "README.md has no section '## #{name}'" unless head
    "#{head}\n#{body}"
  end

  def page(path, title, nav, template, **locals)
    p = Page.new(path, title, nav)
    ctx = Ctx.new(self, p)
    content = ctx.render(template, **locals)
    p.desc ||= summary(content) unless path.empty?
    p.html = ctx.render("layout.html.erb", content: content)
    @pages << p
    p
  end

  def build
    page("", nil, nil, "index.html.erb")
    page("features/", "Features", "features", "features.html.erb")
    page("performance/", "Performance", "performance", "performance.html.erb")
    page("packages/", "Packages", "packages", "packages.html.erb")
    page("learn/", "Learn", "learn", "learn.html.erb")
    page("design/", "Design", "learn", "doc.html.erb", source: "docs/design.md", text: Md.read("docs/design.md"))

    # The spec: its introduction, then one page per chapter.
    intro, *chs = Md.split(Md.read("spec/core.md"), 2)
    @chapters = chs.map do |head, body|
      title = head.sub(/\A## /, "")
      { num: title[/\A(\d+)\./, 1], title: title, slug: Md.slug(title), text: "# #{title}\n#{Md.promote(body, 1)}" }
    end
    page("spec/", "Language spec", "spec", "spec.html.erb", chapter: nil, text: intro[1])
    @chapters.each_with_index do |ch, i|
      page("spec/#{ch[:slug]}/", ch[:title], "spec", "spec.html.erb", chapter: ch, text: ch[:text],
           prev_ch: i > 0 ? @chapters[i - 1] : nil, next_ch: @chapters[i + 1])
    end
    page("spec/errors/", "Error codes", "spec", "doc.html.erb", source: "spec/diagnostics.md",
         text: Md.read("spec/diagnostics.md"), spec_nav: true)
    resolve_links
  end

  def resolve_links
    anchors = {}
    @pages.each { |p| p.ids.each { |src, id| anchors["#{src}##{id}"] ||= [p, id] } }
    @pages.each do |p|
      p.html = p.html.gsub(/egg-sec:(\d+)/) do
        ch = @chapters.find { |c| c[:num] == $1 }
        ch ? p.rel("spec/#{ch[:slug]}/") : "#{GH}/blob/main/spec/core.md"
      end
      p.html = p.html.gsub(/egg-src:([^|"]+)\|([^"]*)/) do
        src, link = $1, $2
        file, frag = link.split("#", 2)
        file = file.to_s.empty? ? src : Pathname(File.dirname(src)).join(file).cleanpath.to_s
        if frag && (hit = anchors["#{file}##{frag}"])
          target, id = hit
          target.equal?(p) ? "##{id}" : p.rel(target.path + (id == target.h1_id ? "" : "##{id}"))
        elsif !frag && DOCS[file]
          p.rel(DOCS[file])
        else
          kind = File.directory?(File.join(EGG, file)) ? "tree" : "blob"
          "#{GH}/#{kind}/main/#{file == "." ? "" : file}#{frag ? "##{frag}" : ""}"
        end
      end
    end
  end

  def check
    eggc = File.join(EGG, "bin/eggc")
    bad = 0
    whole = @samples.reject { |n, _| n.end_with?("!") }   # "!" marks a fragment
    Dir.mktmpdir do |dir|
      whole.each do |name, code|
        path = File.join(dir, "#{name}.egg")
        File.write(path, code + "\n")
        out, st = Open3.capture2e(eggc, "check", path)
        next if st.success?
        bad += 1
        warn "#{name}: eggc check failed\n#{out}"
      end
    end
    abort "#{bad} sample(s) do not compile" if bad > 0
    puts "#{whole.size} samples compile"
  end

  def write(out)
    FileUtils.rm_rf(out)
    @pages.each do |p|
      FileUtils.mkdir_p(File.join(out, p.path))
      File.write(File.join(out, p.path, "index.html"), p.html)
    end
    %w[style.css egg.svg].each { |f| FileUtils.cp(File.join(ROOT, "src", f), out) }
    social = File.join(EGG, "screenshot/social.png")
    FileUtils.cp(social, File.join(out, "social.png")) if File.exist?(social)
    File.write(File.join(out, ".nojekyll"), "")
    puts "built #{@pages.size} pages into #{out}"
  end
end

site = Site.new(opts[:index])
site.build
site.check if opts[:check]
site.write(opts[:out])
