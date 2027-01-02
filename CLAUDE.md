# control4-driver-template

The Copier template every Control4 driver repo is cut from. Editing `template/`
is editing every driver at once.

This file covers the template's mechanics only. Driver conventions are kept
outside this repo; do not restate them here.

## CI renders the template rather than running it

`.github/workflows/template.yml` renders every answer set in `tests/template-renders/`
and runs each render's tests and format checks, and builds the example driver in
each. Not to be confused with `template/.github/workflows/`, which renders
*into* driver repos and never runs here.

Each `tests/template-renders/<name>.yml` holds one render's non-default answers, on top
of `tests/template-renders/fixtures.yml`, and `<name>.files` lists the files it renders.
`tests/template_renders.py` checks each render against its list, and checks the content
that depends on the answers: stale.yml's exempt list and days, CONTRIBUTING's
Cloud Monitoring section, build-secret substitution, and the build secrets
build.yml passes by name. Every combination in
`tests/template-renders/invalid/` must fail to render, with the error its `# expect:`
line names.

Every gating defect so far passed a default render and appeared only under a
non-default one, so when you add an `_exclude` entry or a question, add a
render that exercises it and run `make snapshots`: the `.files` diff is what to
review. `make template-renders` runs the snapshot and content checks for every
render locally.

CI runs each leg as one make target, so a leg runs the same locally:
`make render-checks NAME=<name>` is the render leg and `make build-checks
NAME=<name>` the build leg, rendered into a temp folder (`RENDER=` to move it).
Each step is a target of its own, which `make help` lists; the build leg's
checks are `tests/build_checks.py`.

## Rendering, and the default that lies

```bash
copier copy --trust --defaults --vcs-ref HEAD \
  --data project_name=control4-probe \
  --data github_org=finitelabs \
  --data readme_driver_slug=probe \
  --data repo_visibility=private \
  . /tmp/render
```

Two things about that command are not optional:

- **`--vcs-ref HEAD` or you test the wrong tree.** Copier renders from the latest
  **tag** by default, not from your checkout. Omit the flag today and you render
  v0.9.14 while HEAD is three commits ahead — the render succeeds and tells you
  nothing about your change. `HEAD` is special-cased to mean the working tree, so
  it picks up uncommitted edits too.
- **`--defaults` alone is not enough.** `project_name`, `github_org`,
  `readme_driver_slug` and `repo_visibility` have no defaults and Copier
  hard-fails on the first one it reaches. The others answer themselves.

To reproduce a *specific* repo rather than a generic one, feed it that repo's own
answers: take its `.copier-answers.yml`, drop the `_`-prefixed keys, and pass it
with `--data-file`. Rendering the old and new refs with the same answers and
diffing the two trees is what turns "this looks right" into evidence.

## Merging propagates nothing

A merged PR reaches zero drivers. The sequence is **merge → tag → `copier update`
per repo**, and each of those is a separate step someone has to do.

Ten repos carry `.copier-answers.yml`. Enumerate them live rather than trusting a
list — the count has been wrong before, and a stale local clone is not evidence:

```bash
gh api repos/finitelabs/<repo>/contents/.copier-answers.yml \
  --jq .content | base64 -d | grep ^_commit
```

against `git tag --sort=-v:refname | head -1` tells you which repos are behind.
A template ticket is not done at merge; it is done when the drift is closed.

## `_exclude` gates files on answers

`copier.yml`'s `_exclude` list drops files the answers did not select —
`vendor_modules` the optional vendored libraries, `stale_issues` the stale-issue workflow, and
`cloud_diagnostics` the Cloud Monitoring library and its tests, since a repo
opts in to reporting. `vendor_modules` has five exceptions to holding only vendored
libraries. `expressions` gates `src/lib/expressions.lua`,
`src/lib/expression-sandbox.lua` and their tests. It's an optional module a driver
opts into, like crypto, and gating it keeps a render from conflicting with
Essentials' own `src/lib/expressions.lua` at its next update. `ui` gates
`src/lib/ui/`, the kit for a custom Composer tab, and its test file
(`test/test_ui.lua`, and `test/test_ui_expression_tab.lua` with `expressions`), so the
repos without a tab carry neither its page files nor tests that prove nothing
there. A page splices `style.css` and `page.js` in with `#embed` at build time.
`light` gates `src/lib/light.lua`, `src/lib/light/` and its test kit, whose
conformance run also holds every light driver.xml to the library's checks: a Light V2 driver is an adapter over the library, and the
library's own tests in `tests/light/` run in the template's render leg only.
`blind` gates `src/lib/blind.lua` and its tests (`test/test_blind_proxy.lua`, over
`test/blind_rig.lua` and `test/blind_fake_proxy.lua`): the blind proxy library a
shade driver feeds through its own adapter, so a repo without shades carries
neither.
`thermostat` gates `src/lib/thermostat.lua`, `src/lib/thermostat/` and its test
kit, as `light` does, with the library's own tests in `tests/thermostat/`.
There is no other module-to-module gating: every other `src/lib/*.lua` renders unconditionally, and
`gen-squishy` bundles only what a driver actually requires, so a rendered-but-unused
module is zero bytes in the `.c4z`. A new `src/lib` file needs no `_exclude` entry.

The `distributions` answer (a multi-select; `oss` is required) sets the
Makefile's `DISTRIBUTIONS` and build.yml's uploads, and copier.yml derives the
hidden `drivercentral` bool from it for the template's conditionals; a new
marketplace becomes another choice. The default is `drivercentral oss` for
`github_org` `finitelabs`, so an update that leaves it out keeps every
finitelabs repo as it is, and `oss` for anyone else. With `oss` alone the
render has no DriverCentral
secrets in `.env.default` or build.yml, no drivercentral upload, no
`resources/drivercentral/` or `resources/documentation/images/` (the Finite Labs
logo), no DriverCentral cloud client (`vendor/cloud-client-byte.lua`) or the
tests that run it (`test/test_drivercentral.lua`, `test/dc_cloud.lua`), no
`support-code` or `dc-release` targets, and a CONTRIBUTING.md that names no
DriverCentral workflow; `check_distributions` holds it to that.
Branding is separate from distributions: copier.yml derives a hidden
`finitelabs` bool (`github_org == 'finitelabs'`), and only a finitelabs repo
gets the Finite Labs logo (in `resources/documentation/images/` and the listing's
`assets/`), the house design of the DriverCentral listing (each page under
`resources/drivercentral/`, `scene.js` and the listing README's playbook), and
CONTRIBUTING.md's Finite Labs wording and links. Each listing page is
`{% if finitelabs %}` the house page `{% else %}` a plain boilerplate page:
white, an accent bar in `primary_color`, system fonts, the repo's own
`assets/vendor-logo.png` and the brand's `brand-mark.png`, each left out when
missing, and the same `render.sh` sizes and `data-ready` contract. `resources/Driver Icons.sketch`
is the same neutral file for every repo. `check_branding` fails any render
outside finitelabs that names Finite Labs in a file, inside its Sketch file or in
a file name; the `oss-only` and `outside-drivercentral` renders run it. The DriverCentral libraries (`lib.drivercentral`,
`lib.support-code`, the cloud client) still render, since shared code and tests
load them, and an `oss` build compiles them out. `dc_pid` and
`cloud_diagnostics` are asked only with the `drivercentral` distribution. A repo can still narrow
with `DISTRIBUTIONS := oss` in `Makefile.local`.
`check-distributions` stops any build that leaves out `oss`, since releases are
built from it, and the `narrowed` build check covers both cases. A tag build
(`REQUIRE_SECRETS`) needs only the secrets whose placeholder its own built files
hold. `dc_pid` is a DriverCentral product id, or a map of listings in a repo that
names its listing or sells several products. copier.yml turns both into the hidden
`listings` map, a lone id being one listing with the repo's name that sells every
driver, and only it is read after that, so every repo has one layout. The Makefile
holds it as `DC_LISTINGS`, `preprocess.py` writes each listing's id over the first one's in its
drivers' own copies of `lib/drivercentral.lua`, and each listing gets its own copy of the
starter set in `resources/drivercentral/<listing>/`. The template holds that set once, in
a folder whose name is a Copier `yield` over `listings`. The `_migrations` entry moves an
older repo's set into its listing's folder during `copier update`, and can go once every
repo has updated. `CHANGELOG.md` stays one file: an entry inside `#ifdef LISTING_<NAME>`
is left out of the other listings' DriverCentral docs and Revisions tabs, and the `oss`
build defines every listing's condition. The `dc-listings` render covers it.

`_skip_if_exists` holds `CHANGELOG.md`, `src/constants.lua`, `.env.default`,
`resources/Driver Icons.sketch`, `resources/icons/**` and `resources/drivercentral/**` except
`resources/drivercentral/render.sh`, so existing repos never receive changes to them;
only newly created ones do, and a repo gets any of them it lacks. `render.sh` is the
template's tool, not driver content, so `copier update` keeps it current.
This is why the template can seed `src/constants.lua`
(with the property-visibility keys its lib requires) and `.env.default` (with the
build secrets it passes) without clobbering what a driver has since added. A repo
without `resources/Driver Icons.sketch` gets the template's on its next `copier
update`, even when it keeps its own icons under another name.

`icon_source` gates the icon sources the same way: `sketch` renders the Sketch file and
`svg` renders `resources/icons/` (its placeholder SVGs, and `product-card.svg` in the
DriverCentral listing) in its place. An `_exclude` entry removes the file at
`copier update` even when `_skip_if_exists` holds it, so a repo that switches loses the
template's files of the other source, but not its own `state_<id>.svg` or `<driver>/`
folders; the README says so. A render carries one source's code and docs only:
`tools/icons.py` exports from Sketch and `tools/svg_icons.py` renders the SVGs, so a change to
what one refreshes goes in both, and `check_icon_source` fails a render that names the other.
Only the SVGs draw each listing's own product card: the Sketch file has one card, which
`make icons` copies to the listing's folder only when the repo has one listing.

## Jinja

**Only `.jinja` files have their contents rendered**, with the suffix stripped on
the way out — currently `Makefile`, `CONTRIBUTING.md`, `CHANGELOG.md`,
`.env.default`, `src/lib/drivercentral.lua`, the build, stale and
release-PR label workflows, `tools/github-setup`, `tools/package.py` and
`tools/test_package.py`, the
DriverCentral marketing pages under `resources/drivercentral/`, and the
answers file. Everything else
is copied byte for byte, so `{{` in any other `.lua` or `.py` file passes
straight through and is not a template error. In the label workflow GitHub's
`${{ }}` expressions sit in a `{% raw %}` block. In `tools/github-setup.jinja` a bash
`${#var}` would open a Jinja comment.
The corollary is the one that bites: adding `{{ project_name }}` to a file that
is not named `.jinja` silently ships the literal braces to ten repos.

File *paths* are templated regardless of suffix, which is how
`template/{{ _copier_conf.answers_file }}.jinja` becomes each repo's
`.copier-answers.yml`. That file is Copier's own bookkeeping; do not hand-edit its
output in driver repos.

`jinja2.ext.do` is enabled.
