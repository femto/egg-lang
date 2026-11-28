#!/usr/bin/env ruby
# Builds the site into _site/.
#
#   ruby build.rb [--egg DIR] [--index DIR] [--out DIR] [--check]
#
# --egg is a checkout of femto/egg (default ../egg): the version, the social
# image and, with --check, the eggc that checks every Egg sample on the
# page. --index is a checkout of femto/clutch-index (default
# ../clutch-index): the package list. Neither is required; a missing one
# leaves its part out.

require "erb"
require "fileutils"
require "open3"
require "strscan"
require "tmpdir"

ROOT = __dir__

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

# Syntax highlighting for Egg, at build time: the page needs no script.
module Highlight
  KEYWORDS = %w[fn return if else while for break continue switch var const
                true false and or struct enum union try catch orelse error inout sink comptime uses
                allow extern link owned null defer errdefer unsafe].freeze
  TYPES = %w[i8 i16 i32 i64 u8 u16 u32 u64 usize f32 f64 bool void str type].freeze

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

  # A diagnostic: file:line:col, the error code, then the message.
  def self.diag(text)
    text.lines.map do |l|
      if (m = l.match(/\A(\S+:\d+:\d+): (error)(\[E\d+\]): (.*)\z/m))
        %(<span class="loc">#{esc(m[1])}:</span> <span class="err">#{m[2]}#{m[3]}</span>: #{esc(m[4])})
      else esc(l)
      end
    end.join
  end
end

# What the page shows of a checkout it was given.
egg_dir = File.directory?(opts[:egg]) ? opts[:egg] : nil
version = nil
if egg_dir && (v = File.read(File.join(egg_dir, "lib/egg/version.rb"))[/VERSION = "([^"]+)"/, 1])
  version = v
end

packages = []
if File.directory?(File.join(opts[:index], "packages"))
  Dir[File.join(opts[:index], "packages/*.toml")].sort.each do |f|
    t = File.read(f)
    repo = t[/^repo = "([^"]+)"/, 1]
    slug = repo&.sub(%r{\Ahttps://github\.com/}, "")&.sub(/\.git\z/, "")
    desc = nil
    if slug && slug != repo
      out, _, st = Open3.capture3("gh", "api", "repos/#{slug}", "--jq", ".description") rescue nil
      desc = out.strip if st&.success? && !out.strip.empty?
    end
    packages << { name: t[/^name = "([^"]+)"/, 1], repo: repo,
                  version: t.scan(/^version = "([^"]+)"/).flatten.last, desc: desc }
  end
end

# Every Egg sample the page renders, so --check can compile them.
samples = []
egg = lambda do |name, code|
  code = code.strip
  samples << [name, code]
  %(<pre class="code"><code>#{Highlight.egg(code)}</code></pre>)
end
diag = ->(text) { %(<pre class="diag"><code>#{Highlight.diag(text.strip)}</code></pre>) }

html = ERB.new(File.read(File.join(ROOT, "src/index.html.erb")), trim_mode: "-").result(binding)

if opts[:check]
  abort "--check needs --egg" unless egg_dir
  eggc = File.join(egg_dir, "bin/eggc")
  bad = 0
  Dir.mktmpdir do |dir|
    samples.each do |name, code|
      next if name.end_with?("!")   # a fragment, not a whole file
      path = File.join(dir, "#{name}.egg")
      File.write(path, code + "\n")
      out, st = Open3.capture2e(eggc, "check", path)
      next if st.success?
      bad += 1
      warn "#{name}: eggc check failed\n#{out}"
    end
  end
  abort "#{bad} sample(s) do not compile" if bad > 0
  puts "#{samples.count { |n, _| !n.end_with?("!") }} samples compile"
end

FileUtils.rm_rf(opts[:out])
FileUtils.mkdir_p(opts[:out])
File.write(File.join(opts[:out], "index.html"), html)
FileUtils.cp(File.join(ROOT, "src/style.css"), opts[:out])
FileUtils.cp(File.join(ROOT, "src/egg.svg"), opts[:out])
if egg_dir && File.exist?(social = File.join(egg_dir, "screenshot/social.png"))
  FileUtils.cp(social, File.join(opts[:out], "social.png"))
end
File.write(File.join(opts[:out], ".nojekyll"), "")
puts "built #{opts[:out]}"
