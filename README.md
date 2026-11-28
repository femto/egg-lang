# egg-lang

The website of the [Egg programming language](https://github.com/femto/egg),
at <https://femto.github.io/egg-lang/>.

```sh
git clone https://github.com/femto/egg ../egg
git clone https://github.com/femto/clutch-index ../clutch-index
bundle install
bundle exec ruby build.rb --check   # writes _site/; --check compiles the templates' Egg samples
ruby tools/linkcheck.rb             # every relative link and #id in _site exists
ruby -run -e httpd _site -p 8000    # http://localhost:8000/
```

The pages are made from the egg repo, so they stay in step with it:

| page | from |
| --- | --- |
| `/` | `src/index.html.erb`; feature cards from the README's opening bullets |
| `/learn/` | README: Install, Quick start, Commands, Editor support, Debugging |
| `/features/` | README: The compiler catches it, A longer example |
| `/performance/` | README: Performance (the Campfire bars are drawn from its table) |
| `/packages/` | clutch-index, and `docs/clutch.md` |
| `/spec/` | `spec/core.md`, one page per `##` chapter; `/spec/errors/` is `spec/diagnostics.md` |
| `/design/` | `docs/design.md` |

`build.rb` renders Markdown with kramdown (GFM) and highlights Egg at build
time. Links between those files are rewritten to the pages that hold them
(`spec/core.md#…`, `README.md#…`, "section 7" in the spec); links to
anything else in the repo go to GitHub. A README section that is renamed
fails the build rather than vanishing.

The Pages workflow builds on every push to main and once a day, so a new
release, package or spec change shows up without a commit here.
