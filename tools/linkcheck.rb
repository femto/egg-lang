# Checks every relative link in _site: the page exists, and so does its #id.
Encoding.default_external = Encoding::UTF_8
require "pathname"
site = Pathname(ARGV[0] || "_site").expand_path
bad = 0
ids = {}
Dir[site.join("**/*.html").to_s].each { |f| ids[f] = File.read(f).scan(/ id="([^"]+)"/).flatten }
Dir[site.join("**/*.html").to_s].each do |f|
  File.read(f).scan(/(?:href|src)="([^"]*)"/).flatten.each do |l|
    next if l.match?(/\A[a-z]+:/)
    path, frag = l.split("#", 2)
    t = path.empty? ? Pathname(f) : Pathname(f).dirname.join(path)
    t = t.join("index.html") if path.empty? ? false : (path.end_with?("/") || path == "." || path == "./")
    t = t.cleanpath
    unless t.exist?
      bad += 1; warn "#{Pathname(f).relative_path_from(site)}: #{l} (no file)"; next
    end
    if frag && !frag.empty? && !ids[t.to_s]&.include?(frag)
      bad += 1; warn "#{Pathname(f).relative_path_from(site)}: #{l} (no id)"
    end
  end
end
abort "#{bad} broken link(s)" if bad > 0
puts "links ok"
