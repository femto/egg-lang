# egg-lang

The website of the [Egg programming language](https://github.com/femto/egg),
at <https://femto.github.io/egg-lang/>.

```sh
git clone https://github.com/femto/egg ../egg
git clone https://github.com/femto/clutch-index ../clutch-index
ruby build.rb --check     # writes _site/; --check compiles every Egg sample with eggc
```

`build.rb` needs only Ruby. It reads the version and social image from an egg
checkout (`--egg`, default `../egg`) and the package list from a clutch-index
checkout (`--index`, default `../clutch-index`). The page is
`src/index.html.erb`; Egg code in it is highlighted at build time.

The Pages workflow builds and deploys on every push to main and once a day,
so a new release or package shows up without a commit here.
