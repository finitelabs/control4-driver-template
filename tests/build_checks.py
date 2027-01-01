#!/usr/bin/env python3
"""The checks CI's build leg runs in a template render that holds the example driver and has had
`make init` (make render render-example in-render-init). Run with an interpreter that has PyYAML,
e.g. `uvx --from copier python tests/build_checks.py CHECK DIR`.

    tests/build_checks.py driverless DIR        before its first driver, make build and make verify pass as no-ops
    tests/build_checks.py doc-alerts DIR        docs.py renders each GitHub alert as GitHub does, and fmt keeps it
    tests/build_checks.py idempotent DIR        make build, commit, make build: the second build changes nothing
    tests/build_checks.py doc-titles DIR        each driver's HTML and PDF docs are titled as the PDF is named
    tests/build_checks.py extra-docs DIR        each EXTRA_DOCS document is built, preprocessed, into its titled PDF
    tests/build_checks.py readme-images DIR     README.md links an image, and every ./images/ link resolves
    tests/build_checks.py encrypted DIR         a build that substitutes a secret packages every distribution encrypted
    tests/build_checks.py cloud-monitoring DIR  Cloud Monitoring as CONTRIBUTING.md wires it reaches only DriverCentral
    tests/build_checks.py ui-page DIR           a page that embeds lib/ui ships it inline, in every distribution
    tests/build_checks.py embedded DIR          a host in embedded_drivers ships each driver it names in its package
    tests/build_checks.py load-check DIR        a module first required during start-up is bundled, and check-loads
                                                fails a package without it
    tests/build_checks.py narrowed DIR          make build passes with DISTRIBUTIONS := oss and stops when oss is left out
    tests/build_checks.py listings DIR          with several DriverCentral listings, each driver's build carries its
                                                listing's product id, and each listing its own changelog entries and upload

encrypted, cloud-monitoring, ui-page and load-check each wire a probe into the example driver, run `make build-nodocs`,
the first two with fake secrets, and put the files they edit back afterwards. None depends on how those files are
formatted.
"""

import contextlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
import zlib
from datetime import date
from html import escape, unescape
from pathlib import Path
from xml.etree import ElementTree


EXAMPLE = Path("drivers") / "example"
DISTRIBUTIONS = ["drivercentral", "oss"]
DIAGNOSTICS = Path("src") / "lib" / "diagnostics.lua"
UI_KIT = Path("src") / "lib" / "ui"
UI_PAGE = EXAMPLE / "www" / "html" / "index.html"
# A probe page that embeds the kit and each component the render ships.
UI_PAGE_HTML = """<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<style>
{styles}
</style>
</head>
<body>
<div class="nav"><div class="nav-tab active" data-panel="status">Status</div></div>
<div class="panel active" id="panel-status"></div>
<script>
{scripts}
Kit.initTabs();
</script>
</body>
</html>
"""
UI_FILES = ("style.css", "variables.css", "expressions.css", "page.js", "variables.js", "expressions.js",
            "collapse.css", "collapse.js", "menu.css", "menu.js", "combobox.css", "combobox.js", "color.css", "color.js", "pickgrid.css", "pickgrid.js")


def kit_as_built(text, build):
    """A kit file as a build ships it: its directive lines go, and a DriverCentral build drops what #ifndef
    DRIVERCENTRAL holds (the dev login)."""
    out, skip = [], False
    for line in text.splitlines(keepends=True):
        directive = line.strip()
        if directive == "// #ifndef DRIVERCENTRAL":
            skip = build == "drivercentral"
            continue
        if directive == "// #endif":
            skip = False
            continue
        if not skip:
            out.append(line)
    return "".join(out)

EXAMPLE_SECRET = "EXAMPLE_SECRET"
EXAMPLE_SECRET_VALUE = "ci-secret-value"
# A secret only DriverCentral code reads, named so no Keychain holds it.
NARROWED_DC_SECRET = "CI_NARROWED_DC_ONLY_SECRET"

CLOUD_MONITORING_PROPERTY = "Cloud Monitoring"
CLOUD_MONITORING_ACTION = "Diagnostics Snapshot"

# The build secrets CONTRIBUTING.md tells a driver to declare, each with a fake value nothing else in a build holds.
CLOUD_MONITORING_SECRETS = {
    "INFLUXDB_URL": "https://influx.example.test",
    "INFLUXDB_TOKEN": "ci-token-value",
    "INFLUXDB_METRICS_DB": "ci_metrics_db",
    "INFLUXDB_LOGS_DB": "ci_logs_db",
}

# The property, action, handlers and late-init wrap CONTRIBUTING.md's Cloud Monitoring section gives, in #ifdefs.
CLOUD_MONITORING_PROPERTY_XML = f"""
<!-- #ifdef DRIVERCENTRAL -->
<property>
  <name>{CLOUD_MONITORING_PROPERTY}</name>
  <type>LIST</type>
  <default>Enabled</default>
  <items>
    <item>Disabled</item>
    <item>Enabled</item>
  </items>
  <description>Sends memory and error reports to Finite Labs.</description>
</property>
<!-- #endif -->"""

CLOUD_MONITORING_ACTIONS_XML = f"""
<!-- #ifdef DRIVERCENTRAL -->
<actions>
  <action>
    <name>{CLOUD_MONITORING_ACTION}</name>
    <command>DiagnosticsSnapshot</command>
  </action>
</actions>
<!-- #endif -->"""

CLOUD_MONITORING_LUA = """
--#ifdef DRIVERCENTRAL
local diagnostics = require("lib.diagnostics")

function OPC.Cloud_Monitoring(propertyValue)
  diagnostics:setEnabled(propertyValue == "Enabled")
end

function EC.DiagnosticsSnapshot()
  diagnostics:dumpSnapshot()
end

OnDriverLateInit = diagnostics:wrapLateInit(OnDriverLateInit)
--#endif
"""

# Modules the example driver first requires while it starts: one in OnDriverLateInit, one in a property's handler.
START_UP_MODULES = {
    "lib.late-init-probe": Path("src") / "lib" / "late-init-probe.lua",
    "lib.property-probe": Path("src") / "lib" / "property-probe.lua",
}
START_UP_PROPERTY_XML = """
<property>
  <name>Probe &amp; Property</name>
  <type>STRING</type>
  <default></default>
</property>"""
START_UP_LUA = """
local probedLateInit = OnDriverLateInit
function OnDriverLateInit()
  probedLateInit()
  require("lib.late-init-probe")
end

function OPC.Probe_Property()
  require("lib.property-probe")
end
"""


def distributions(render):
    """The distributions the render's distributions answer names."""
    answers = (render / ".copier-answers.yml").read_text(encoding="utf-8")
    match = re.search(r"^distributions:\n((?:- .*\n)+)", answers, re.MULTILINE)
    return sorted(line[2:].strip() for line in match.group(1).splitlines()) if match else DISTRIBUTIONS


def run(args, render, **env):
    """Run a command in the render, exiting with its status if it fails."""
    result = subprocess.run(args, cwd=render, env={**os.environ, **env})
    if result.returncode != 0:
        print(f"::error::{' '.join(args)} failed in {render}")
        sys.exit(result.returncode)


def packages(render, build):
    """Relative to the render, as messages name them."""
    return sorted(p.relative_to(render) for p in (render / "dist" / build / "c4z").glob("*.c4z"))


def members(render, c4z):
    """Each file in the package, by name."""
    with zipfile.ZipFile(render / c4z) as zf:
        return {name: zf.read(name) for name in zf.namelist() if not name.endswith("/")}


def parse(xml):
    try:
        return ElementTree.fromstring(xml)
    except ElementTree.ParseError:
        return None


def encryption_problems(c4z, files):
    """What keeps the package from holding its Lua encrypted, as the packager encrypts it."""
    root = parse(files.get("driver.xml", b""))
    problems = []
    if "driver.lua.encrypted" not in files:
        problems.append(f"{c4z} has no driver.lua.encrypted")
    if "driver.lua" in files:
        problems.append(f"{c4z} holds driver.lua in plain text")
    if root is None or root.find('config/script[@encryption="2"]') is None:
        problems.append(f"{c4z} driver.xml does not ask for encryption")
    return problems


def property_names(xml):
    root = parse(xml)
    return [] if root is None else [(p.findtext("name") or "").strip() for p in root.iter("property")]


def holds(files, pattern):
    return any(re.search(pattern, data) for data in files.values())


def alternatives(*words):
    return "|".join(re.escape(word) for word in words).encode()


def parse_env_names(path):
    """The names a .env.default declares, in order."""
    if not path.exists():
        return []
    names = []
    for line in path.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            names.append(line.split("=", 1)[0].strip())
    return names


def env_default(names):
    return "# CI probe\n" + "".join(f"{name}=\n" for name in names)


def insert_after(text, tag, snippet, path):
    """Put snippet right after the file's one tag, whatever its indentation or line breaks."""
    found = list(re.finditer(tag, text))
    if len(found) != 1:
        sys.exit(f"::error::the probe needs exactly one {tag} in {path}, which has {len(found)}")
    return text[: found[0].end()] + snippet + text[found[0].end() :]


@contextlib.contextmanager
def restored(render, *paths):
    """Put each path back as it was, or remove it if it was not there."""
    saved = {path: (render / path).read_bytes() if (render / path).exists() else None for path in paths}
    try:
        yield
    finally:
        for path, data in saved.items():
            if data is None:
                (render / path).unlink(missing_ok=True)
            else:
                (render / path).write_bytes(data)


def report(problems, passed):
    for problem in problems:
        print(f"::error::{problem}")
    if problems:
        return 1
    print(passed)
    return 0


def driverless(render):
    """A new repo has no driver until its first lands, and its build and CI must still pass."""
    if (render / "drivers").exists():
        return report(["the render already has drivers/, so this check tests nothing"], "")
    problems = []
    for target, says in (
        ("build", "nothing to build"),
        ("build-nodocs", "nothing to build"),
        ("verify", "nothing to verify"),
    ):
        result = subprocess.run(["make", target], cwd=render, capture_output=True, text=True)
        if result.returncode != 0:
            lines = (result.stdout + result.stderr).splitlines()
            why = next((line for line in reversed(lines) if "Error" in line), lines[-1] if lines else "")
            problems.append(f"make {target} fails with no drivers: {why.strip()[:200]}")
        elif says not in result.stdout:
            problems.append(f"make {target} with no drivers does not say {says}")
    if (render / "dist").exists():
        problems.append("make build with no drivers made dist/")
    return report(problems, "A repo with no driver yet builds and verifies nothing")


def doc_alerts(render):
    """The driver docs use GitHub's alerts, and nothing else checks how they render."""
    python = str(render / ".venv" / "bin" / "python3")
    kinds = ("NOTE", "TIP", "IMPORTANT", "WARNING", "CAUTION")
    problems = []
    with tempfile.TemporaryDirectory() as tmp:
        md = Path(tmp) / "index.md"
        md.write_text("# Alerts\n\n" + "\n".join(f"> [!{kind}]\n> A {kind.lower()} alert.\n" for kind in kinds))
        if (
            subprocess.run([python, "tools/docs.py", "fmt", "--check", "--wrap", "80", str(md)], cwd=render).returncode
            != 0
        ):
            problems.append("docs.py fmt would rewrite a GitHub alert")
        run([python, "tools/docs.py", "md2html", str(md), tmp], render)
        html = (Path(tmp) / "index.html").read_text(encoding="utf-8")
    for kind in kinds:
        if f"markdown-alert markdown-alert-{kind.lower()}" not in html:
            problems.append(f"a [!{kind}] alert does not render as an alert")
    titles = html.count('class="markdown-alert-title"')
    if titles != len(kinds):
        problems.append(f"the HTML has {titles} alert titles, want {len(kinds)}")
    if "[!" in html:
        problems.append("an alert's [!KIND] marker shows as text")
    return report(problems, f"docs.py renders all {len(kinds)} GitHub alerts")


def idempotent(render):
    run(["git", "init", "-q"], render)
    run(["git", "config", "user.email", "ci@example.com"], render)
    run(["git", "config", "user.name", "ci"], render)
    run(["make", "build"], render)
    run(["git", "add", "-A"], render)
    run(["git", "commit", "-q", "-m", "first build"], render)
    run(["make", "build"], render)
    if subprocess.run(["make", "verify-clean"], cwd=render).returncode != 0:
        return report(["make build is not idempotent: the second build changed the tree"], "")
    print("make build is idempotent")
    return 0


def pdf_objects(path):
    """The PDF's compressed streams unpacked and joined: WeasyPrint keeps the document's title in one."""
    data = path.read_bytes()
    unpacked = []
    for start in re.finditer(rb"stream\r?\n", data):
        with contextlib.suppress(zlib.error):
            unpacked.append(zlib.decompressobj().decompress(data[start.end():]))
    return b"\n".join(unpacked)


def doc_titles(render):
    """Runs on what make build left. No build fails on a wrong title, which only a browser tab or a PDF viewer shows."""
    problems = []
    checked = 0
    for build in distributions(render):
        for driver in sorted((render / "build" / build / "drivers").iterdir()):
            shared = driver / ".variant_pdf"
            name = (
                shared.read_text(encoding="utf-8")
                if shared.exists()
                else ElementTree.parse(driver / "driver.xml").findtext("name")
            )
            title = f"{name} Documentation"
            page = (driver / "www" / "documentation" / "index.html").read_text(encoding="utf-8")
            if f"<title>{escape(title)}</title>" not in page:
                problems.append(f"{build}: {driver.name}'s index.html is not titled {title}")
            pdf = render / "dist" / build / "docs" / f"{title}.pdf"
            if not pdf.is_file():
                problems.append(f"{build}: {driver.name} has no {pdf.name}")
            elif f"/Title ({title})".encode() not in pdf_objects(pdf):
                problems.append(f"{build}: {pdf.name} is not titled {title}")
            checked += 1
    if not checked:
        problems.append("the build has no driver, so this check tests nothing")

    python = str(render / ".venv" / "bin" / "python3")
    heading = '# <span style="color:#17BCF2">Supported *Devices*</span> & more\n\n# Second\n'
    for source, given, want in (
        (heading, ["Locks & Doors"], "Locks & Doors"),
        (heading, [], "Supported Devices & more"),
        ("No heading.\n", [], "index"),
    ):
        with tempfile.TemporaryDirectory() as tmp:
            md = Path(tmp) / "index.md"
            md.write_text(source, encoding="utf-8")
            run([python, "tools/docs.py", "md2html", str(md), tmp, *given], render)
            page = (Path(tmp) / "index.html").read_text(encoding="utf-8")
        title = unescape(re.search(r"<title>(.*)</title>", page).group(1))
        if title != want:
            problems.append(f"md2html titles a page {title}, want {want}")
    return report(problems, f"The HTML and the PDF of all {checked} built documents are titled as the PDF is named")


EXTRA_DOC_TITLE = "Probe Guide & Notes"
EXTRA_DOC = """# A heading the title replaces

<!-- #ifdef DRIVERCENTRAL -->

Only in the DriverCentral guide.

<!-- #else -->

Only in the open source guide.

<!-- #endif -->
"""


def extra_docs(render):
    """A repo lists extra documents in Makefile.local. Each must build in every distribution, after the
    preprocessor, into its titled PDF beside the drivers' own, and a name with no title must stop the build."""
    problems = []
    docs_dir = render / "documentation"
    made_dir = not docs_dir.exists()
    try:
        docs_dir.mkdir(exist_ok=True)
        with restored(render, Path("Makefile.local"), Path("documentation") / "guide.md"):
            (docs_dir / "guide.md").write_text(EXTRA_DOC, encoding="utf-8")
            (render / "Makefile.local").write_text(
                f"EXTRA_DOCS := guide\nEXTRA_DOC_TITLE_guide := {EXTRA_DOC_TITLE}\n"
            )
            run(["make", "preprocess", "docs-extra"], render)
            for build in distributions(render):
                pdf = render / "dist" / build / "docs" / f"{EXTRA_DOC_TITLE}.pdf"
                page = render / "build" / build / "documentation" / "guide.html"
                if not pdf.is_file():
                    problems.append(f"{build}: EXTRA_DOCS made no {pdf.name}")
                elif f"/Title ({EXTRA_DOC_TITLE})".encode() not in pdf_objects(pdf):
                    problems.append(f"{build}: {pdf.name} is not titled {EXTRA_DOC_TITLE}")
                text = page.read_text(encoding="utf-8") if page.is_file() else ""
                want, other = (
                    ("Only in the DriverCentral guide.", "Only in the open source guide.")
                    if build == "drivercentral"
                    else ("Only in the open source guide.", "Only in the DriverCentral guide.")
                )
                if want not in text or other in text:
                    problems.append(f"{build}: guide.html is not the preprocessed {build} guide")
                pdf.unlink(missing_ok=True)

            (render / "Makefile.local").write_text("EXTRA_DOCS := guide\n")
            result = subprocess.run(["make", "docs-extra"], cwd=render, capture_output=True, text=True)
            if result.returncode == 0 or "EXTRA_DOC_TITLE_guide is not set" not in result.stderr:
                problems.append("docs-extra passes a name in EXTRA_DOCS that has no EXTRA_DOC_TITLE")
    finally:
        if made_dir:
            shutil.rmtree(docs_dir, ignore_errors=True)
    return report(problems, "An EXTRA_DOCS document builds, preprocessed, into its titled PDF in every distribution")


def release_versions(render):
    """The render's numbered_releases answer sets the tags CI takes and the date an ordinary build stamps."""
    python = str(render / ".venv" / "bin" / "python3")
    answers = (render / ".copier-answers.yml").read_text(encoding="utf-8")
    numbered = re.search(r"^numbered_releases: true$", answers, re.MULTILINE) is not None
    problems = []
    cases = (
        (("v2026120702", "2026120702"), ("v2026120702-rc1", "2026120702"), ("v20261208", None))
        if numbered
        else (("v20261208", "20261208"), ("v20261208-rc1", "20261208"), ("v2026120702", None))
    )
    for tag, expected in cases:
        result = subprocess.run(
            [python, "tools/package.py", "tag-version", tag], cwd=render, capture_output=True, text=True
        )
        if expected is None:
            if result.returncode == 0:
                problems.append(f"CI's tag-version accepted {tag}, a tag of the other format")
        elif result.returncode != 0 or result.stdout.strip() != f"DRIVER_VERSION={expected}":
            problems.append(f"CI's tag-version did not stamp {expected} from {tag}")

    run(["make", "preprocess"], render)
    driver_xmls = sorted((render / "build/oss/drivers").glob("*/driver.xml"))
    if not driver_xmls:
        problems.append("The build produced no OSS driver.xml files")

    def check_stamps(expected):
        for driver_xml in driver_xmls:
            version = ElementTree.parse(driver_xml).findtext("version")
            if version != expected:
                problems.append(f"{driver_xml.relative_to(render)} has version {version}, want {expected}")

    run(["sh", "-c", "unset DRIVER_VERSION; make update-xml-version"], render)
    check_stamps(date.today().strftime("%Y%m%d") + ("99" if numbered else ""))

    # build.yml passes the tag's version on make's command line, which beats one Makefile.local pins.
    local = Path("Makefile.local")
    with restored(render, local):
        (render / local).write_text("DRIVER_VERSION := 2026120701\n", encoding="utf-8")
        run(
            ["sh", "-c", 'make update-xml-version ${DRIVER_VERSION:+DRIVER_VERSION="$DRIVER_VERSION"}'],
            render, DRIVER_VERSION="2026120702",
        )
        check_stamps("2026120702")

    with tempfile.TemporaryDirectory() as tmp:
        md = Path(tmp) / "CHANGELOG.md"
        html = Path(tmp) / "revisions.html"
        md.write_text(
            "## Unreleased\n\n- Unreleased entry\n\n"
            "## v2026120702 - 2026-12-07\n\n- Numbered entry\n\n"
            "## v20261206 - 2026-12-06\n\n- Date-only entry\n",
            encoding="utf-8",
        )
        run([python, "tools/docs.py", "revisions", str(md), str(html)], render)
        revisions = html.read_text(encoding="utf-8")
        if "Numbered entry" not in revisions or "Date-only entry" not in revisions or "Unreleased entry" in revisions:
            problems.append("Revisions must include both release formats and omit unreleased entries")
    return report(problems, "Tags and the build stamp follow numbered_releases, and both formats appear in Revisions")


def readme_images(render):
    """A README image that docs-readme failed to copy breaks nothing else in the build."""
    readme = render / "README.md"
    refs = sorted(set(re.findall(rb'\./images/[^")\s]+', readme.read_bytes() if readme.is_file() else b"")))
    if not refs:
        return report(["README.md links no images, so this check tests nothing"], "")
    missing = [os.fsdecode(ref) for ref in refs if not (render / os.fsdecode(ref)).is_file()]
    return report(
        [f"README.md links {ref}, which does not exist" for ref in missing], f"README.md's {len(refs)} images resolve"
    )


def narrowed(render):
    """CONTRIBUTING.md's one supported narrowing is DISTRIBUTIONS := oss in Makefile.local. That build must pass and
    write nothing under dist/drivercentral, or CI's drivercentral upload would act on it. oss can't be dropped, since
    releases are built from it, so a build without it must stop with the error that says so, before it writes dist/.
    """
    problems = []

    def build_with(names, env=None):
        (render / "Makefile.local").write_text(f"DISTRIBUTIONS := {names}\n")
        for build in DISTRIBUTIONS:
            shutil.rmtree(render / "dist" / build, ignore_errors=True)
        return subprocess.run(
            ["make", "build"], cwd=render, capture_output=True, text=True, env={**os.environ, **(env or {})}
        )

    with restored(render, Path("Makefile.local")):
        result = build_with("oss")
        if result.returncode != 0:
            lines = (result.stdout + result.stderr).splitlines()
            why = next((line for line in reversed(lines) if "Error" in line), lines[-1] if lines else "")
            problems.append(f"make build with DISTRIBUTIONS := oss fails: {why.strip()[:200]}")
        else:
            # verify-clean is left out: the probe's own Makefile.local dirties the tree.
            if subprocess.run(["make", "verify-pdfs", "verify-size"], cwd=render).returncode != 0:
                problems.append("make verify with DISTRIBUTIONS := oss fails")
            if not packages(render, "oss"):
                problems.append("with DISTRIBUTIONS := oss, the oss build made no package")
            if (render / "dist" / "drivercentral").exists():
                problems.append("with DISTRIBUTIONS := oss, the build still wrote dist/drivercentral")

    # A tag build sets REQUIRE_SECRETS. An OSS-only one needs no secret that only DriverCentral code reads.
    with restored(render, Path("Makefile.local"), Path(".env.default"), EXAMPLE / "driver.lua"):
        declared = list(parse_env_names(render / ".env.default")) + [NARROWED_DC_SECRET]
        (render / ".env.default").write_text(env_default(declared))
        with open(render / EXAMPLE / "driver.lua", "a") as lua:
            lua.write(f'\n--#ifdef DRIVERCENTRAL\nNARROWED_PROBE = "__{NARROWED_DC_SECRET}__"\n--#endif\n')
        others = {name: "ci-narrowed-value" for name in declared if name != NARROWED_DC_SECRET}
        result = build_with("oss", {**others, "REQUIRE_SECRETS": "1", NARROWED_DC_SECRET: ""})
        if result.returncode != 0:
            lines = (result.stdout + result.stderr).splitlines()
            why = next((line for line in reversed(lines) if "Error" in line), lines[-1] if lines else "")
            problems.append(f"a tag build with DISTRIBUTIONS := oss needs a DriverCentral-only secret: {why.strip()[:200]}")
        if "drivercentral" in distributions(render):
            result = build_with("oss drivercentral", {**others, "REQUIRE_SECRETS": "1", NARROWED_DC_SECRET: ""})
            if result.returncode == 0 or NARROWED_DC_SECRET not in result.stdout + result.stderr:
                problems.append("a tag build of both distributions passes without the DriverCentral secret its code reads")

    with restored(render, Path("Makefile.local")):
        result = build_with("drivercentral")
        if result.returncode == 0:
            problems.append("make build with DISTRIBUTIONS := drivercentral passes, but oss can't be dropped")
        elif "must include oss" not in result.stderr:
            problems.append("make build with DISTRIBUTIONS := drivercentral fails without saying oss is required")
        if any((render / "dist" / build).exists() for build in DISTRIBUTIONS):
            problems.append("make build with DISTRIBUTIONS := drivercentral wrote dist/ before stopping")
    return report(
        problems, "make build passes with DISTRIBUTIONS := oss, and stops with its error when oss is left out"
    )


def encrypted(render):
    problems = []
    with restored(render, Path(".env.default"), EXAMPLE / "driver.lua"):
        (render / ".env.default").write_text(env_default([EXAMPLE_SECRET]))
        with open(render / EXAMPLE / "driver.lua", "a") as lua:
            lua.write(f'\nEXAMPLE_BUILD_SECRET = "__{EXAMPLE_SECRET}__"\n')
        run(["make", "build-nodocs"], render, **{EXAMPLE_SECRET: EXAMPLE_SECRET_VALUE})
        for build in distributions(render):
            if not packages(render, build):
                problems.append(f"the {build} build made no package")
            for c4z in packages(render, build):
                files = members(render, c4z)
                problems += encryption_problems(c4z, files)
                if holds(files, alternatives(EXAMPLE_SECRET_VALUE)):
                    problems.append(f"{c4z} holds the secret in plain text")
            if (render / "dist" / build / "source").exists():
                problems.append(f"dist/{build}/source was kept with a secret in it")
    return report(problems, "A build with a secret is encrypted in every distribution")


def cloud_monitoring(render):
    if not (render / DIAGNOSTICS).is_file():
        print("This render has no lib.diagnostics.")
        return 0
    secrets = CLOUD_MONITORING_SECRETS
    values = alternatives(*secrets.values())
    traces = alternatives(
        "lib.diagnostics", CLOUD_MONITORING_PROPERTY, CLOUD_MONITORING_ACTION, *secrets, *secrets.values()
    )
    problems = []
    with restored(render, Path(".env.default"), EXAMPLE / "driver.xml", EXAMPLE / "driver.lua"):
        (render / ".env.default").write_text(env_default(secrets))
        xml_path = render / EXAMPLE / "driver.xml"
        xml = xml_path.read_text(encoding="utf-8")
        if re.search(r"<actions[\s>/]", xml):
            sys.exit(f"::error::the probe adds <actions>, and {EXAMPLE / 'driver.xml'} already has one")
        xml = insert_after(xml, r"<properties\s*>", CLOUD_MONITORING_PROPERTY_XML, EXAMPLE / "driver.xml")
        xml = insert_after(xml, r"</properties\s*>", CLOUD_MONITORING_ACTIONS_XML, EXAMPLE / "driver.xml")
        xml_path.write_text(xml, encoding="utf-8")
        lua_path = render / EXAMPLE / "driver.lua"
        if 'require("lib.diagnostics")' not in lua_path.read_text(encoding="utf-8"):
            with open(lua_path, "a") as lua:
                lua.write(CLOUD_MONITORING_LUA)
        run(["make", "build-nodocs"], render, **secrets)
        for build in distributions(render):
            if not packages(render, build):
                problems.append(f"the {build} build made no package")
            for c4z in packages(render, build):
                files = members(render, c4z)
                if build.startswith("drivercentral"):
                    problems += encryption_problems(c4z, files)
                    # Only the example driver carries the probe; another driver in the render, such as
                    # example_light, has no Cloud Monitoring property of its own.
                    probed = Path(c4z).stem == EXAMPLE.name
                    if probed and CLOUD_MONITORING_PROPERTY not in property_names(files.get("driver.xml", b"")):
                        problems.append(f"{c4z} has no {CLOUD_MONITORING_PROPERTY} property")
                    if holds(files, values):
                        problems.append(f"{c4z} holds a secret in plain text")
                else:
                    if "driver.lua" not in files or "driver.lua.encrypted" in files:
                        problems.append(f"{c4z} is encrypted: a Cloud Monitoring secret reached the {build} build")
                    if holds(files, traces):
                        problems.append(f"{c4z} carries Cloud Monitoring")
            built = render / "build" / build / DIAGNOSTICS
            if build.startswith("drivercentral"):
                text = built.read_text(encoding="utf-8") if built.is_file() else ""
                for name, value in secrets.items():
                    if value not in text:
                        problems.append(f"the {build} build did not substitute {name} into {DIAGNOSTICS}")
                # A placeholder no declared secret replaced: the library and CONTRIBUTING.md disagree.
                for left in sorted(set(re.findall(r"__[A-Z][A-Z0-9_]*__", text))):
                    problems.append(f"the {build} build left {left} in {DIAGNOSTICS}")
    return report(problems, "Cloud Monitoring: DriverCentral encrypted with the values, OSS plain without it")


def ui_page(render):
    if not (render / UI_KIT).is_dir():
        print("This render has no lib/ui.")
        return 0
    names = [name for name in UI_FILES if (render / UI_KIT / name).exists()]
    kit = {name: (render / UI_KIT / name).read_text(encoding="utf-8") for name in names}
    embed = "<!-- #embed ../../../../src/lib/ui/{} -->".format
    html = UI_PAGE_HTML.format(
        styles="\n".join(embed(n) for n in names if n.endswith(".css")),
        scripts="\n".join(embed(n) for n in names if n.endswith(".js")),
    )
    problems = []
    with restored(render, UI_PAGE):
        (render / UI_PAGE).parent.mkdir(parents=True, exist_ok=True)
        (render / UI_PAGE).write_text(html, encoding="utf-8")
        # The render's own page test finds the probe and resolves its embeds.
        run(["test/run_test.sh", "test_ui.lua"], render)
        run(["make", "build-nodocs"], render)
        for build in distributions(render):
            if not packages(render, build):
                problems.append(f"the {build} build made no package")
            for c4z in packages(render, build):
                page = members(render, c4z).get("www/html/index.html", b"").decode("utf-8")
                if not page:
                    problems.append(f"{c4z} has no www/html/index.html")
                    continue
                if re.search(r"^\s*<!--\s*#embed\s", page, re.MULTILINE):
                    problems.append(f"{c4z}'s page still holds an #embed line")
                for name, text in kit.items():
                    if kit_as_built(text, build).strip() not in page:
                        problems.append(f"{c4z}'s page does not hold {name} whole")
                if (build == "drivercentral") == ("devLogin" in page):
                    problems.append(f"{c4z}'s page has the dev login where it shouldn't, or lacks it where it should")
    return report(problems, "A page that embeds lib/ui ships the kit and its components inline in every distribution, the dev login in OSS only")


def embedded_answer(render):
    """The embedded_drivers answer's pairs, read as YAML, as a long answer is folded onto more lines."""
    import yaml

    answers = yaml.safe_load((render / ".copier-answers.yml").read_text(encoding="utf-8")) or {}
    return str(answers.get("embedded_drivers") or "").split()


def embedded(render):
    """A host in embedded_drivers ships each driver it names under c4z/, as that driver's own build made it, and its
    build's lib.embedded names each of them under the host's package."""
    pairs = embedded_answer(render)
    if not pairs:
        print("This render embeds no driver.")
        return 0
    run(["make", "build-nodocs"], render)
    problems = []
    for build in distributions(render):
        out = Path("dist") / build / "c4z"
        for pair in pairs:
            host, names = pair.split(":")
            host_archive = ElementTree.parse(render / "drivers" / host / "driver.c4zproj").getroot().get("name") + ".c4z"
            if not (render / out / host_archive).exists():
                problems.append(f"the {build} build made no {host_archive}")
                continue
            files = members(render, out / host_archive)
            if build == "drivercentral":
                problems += encryption_problems(out / host_archive, files)
            built = (render / "build" / build / "src" / "lib" / "embedded.lua").read_text(encoding="utf-8")
            listed = re.search(r'\["' + re.escape(host_archive) + r'"\]\s*=\s*\{([^}]*)\}', built)
            if not listed:
                problems.append(f"the {build} build's lib.embedded has no {host_archive}")
            for name in names.split(","):
                archive = ElementTree.parse(render / "drivers" / name / "driver.c4zproj").getroot().get("name") + ".c4z"
                if listed and f'"{archive}"' not in listed.group(1):
                    problems.append(f"the {build} build's lib.embedded doesn't name {archive} for {host_archive}")
                own = render / out / archive
                if not own.exists():
                    problems.append(f"the {build} build made no {archive} of its own")
                elif files.get(f"c4z/{archive}") != own.read_bytes():
                    problems.append(f"{out / host_archive} does not hold c4z/{archive} as its own build made it")
    return report(problems, "Each host ships the drivers it embeds under c4z/, as their own builds made them, in every distribution")


def load_check(render):
    """A module first required during start-up is bundled, and tools/check-loads.lua fails a package that lost one."""
    problems = []
    with restored(render, EXAMPLE / "driver.xml", EXAMPLE / "driver.lua", *START_UP_MODULES.values()):
        for path in START_UP_MODULES.values():
            (render / path).write_text("return {}\n", encoding="utf-8")
        xml_path = render / EXAMPLE / "driver.xml"
        xml = xml_path.read_text(encoding="utf-8")
        xml = insert_after(xml, r"<properties\s*>", START_UP_PROPERTY_XML, EXAMPLE / "driver.xml")
        xml_path.write_text(xml, encoding="utf-8")
        with open(render / EXAMPLE / "driver.lua", "a") as lua:
            lua.write(START_UP_LUA)
        run(["make", "build-nodocs"], render)
        # The drivers built from the example: itself, or each variant its variants.json names.
        probed = {
            build: [
                path.parent for path in sorted((render / "build" / build / "drivers").glob("*/driver.lua"))
                if all(module in path.read_text(encoding="utf-8") for module in START_UP_MODULES)
            ]
            for build in distributions(render)
        }
        for build, drivers in probed.items():
            if not drivers:
                sys.exit(f"::error::no driver in the {build} build has the probe")
            for driver in drivers:
                squishy = (driver / "squishy").read_text(encoding="utf-8")
                for module in START_UP_MODULES:
                    if f'Module "{module}"' not in squishy:
                        problems.append(f"the {build} build of {driver.name} doesn't bundle {module}, which start-up requires")
        driver = probed["oss"][0]
        source = (render / "dist" / "oss" / "source" / f"{driver.name}.lua").read_text(encoding="utf-8")

        for module in START_UP_MODULES:
            with tempfile.NamedTemporaryFile("w", suffix=".lua", encoding="utf-8") as packaged:
                packaged.write(source.replace(f"package.preload['{module}']", "package.preload['unbundled']"))
                packaged.flush()
                result = subprocess.run(
                    ["luajit", "../../../../tools/check-loads.lua", packaged.name],
                    cwd=driver, capture_output=True, text=True,
                )
            if result.returncode == 0 or module not in result.stderr:
                problems.append(f"check-loads passes a package without {module}, which start-up requires")
    return report(problems, "Every module start-up requires is bundled, and check-loads fails a package without one")


LISTING_CHANGELOG = """# Changelog

## v20260101 - 2026-01-01

### Added

- Added a change every listing has.

<!-- #ifdef LISTING_{condition} -->

- Added a change only {listing} has.

<!-- #endif -->
"""


# Stands in for resvg, which CI doesn't have: a PNG header of the asked size, then the SVG it was given.
FAKE_RESVG = """#!/usr/bin/env python3
import pathlib, sys
_, _, width, _, height, svg, png = sys.argv
size = int(width).to_bytes(4, "big") + int(height).to_bytes(4, "big")
pathlib.Path(png).write_bytes(bytes(16) + size + pathlib.Path(svg).read_bytes())
"""


def listing_cards(render):
    """make icons renders the shared product card and a listing's own, each beside its SVG, and no other listing's."""
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        art = root / "resources" / "drivercentral"
        for folder in (root / "resources" / "icons", art / "own", art / "plain"):
            folder.mkdir(parents=True)
        (art / "product-card.svg").write_text("shared", encoding="utf-8")
        (art / "own" / "product-card.svg").write_text("own", encoding="utf-8")
        resvg = root / "resvg"
        resvg.write_text(FAKE_RESVG, encoding="utf-8")
        resvg.chmod(0o755)
        script = [sys.executable, str(render / "tools" / "svg_icons.py")]
        subprocess.run(script, cwd=root, env={**os.environ, "RESVG": str(resvg)}, check=True)
        got = {str(card.parent.relative_to(art)): card.read_bytes()[24:] for card in art.rglob("product-card-*.png")}
    if got != {".": b"shared", "own": b"own"}:
        return [f"make icons rendered the product cards {got}"]
    return []


def listings(render):
    """With several DriverCentral listings, each driver's DriverCentral build bundles its listing's product id, each
    listing's Revisions tab and docs leave out another listing's changelog entry, which the OSS docs keep, its upload gets
    its own product card or else the shared one, and its zip holds only the drivers it sells."""
    import yaml

    answer = (yaml.safe_load((render / ".copier-answers.yml").read_text(encoding="utf-8")) or {}).get("dc_pid")
    if not isinstance(answer, dict):
        print("This render has one DriverCentral listing.")
        return 0
    if len(answer) < 2:
        return report(["the render's dc_pid needs two listings"], "")
    last = list(answer)[-1]
    art = Path("resources") / "drivercentral"
    changelog = Path("CHANGELOG.md")
    card, own_card = art / "product-card-300x300.png", art / last / "product-card-300x300.png"
    cards = [art / name / card.name for name in answer]
    problems = listing_cards(render) if (render / "tools" / "svg_icons.py").exists() else []
    with restored(render, changelog, card, *cards):
        for path in cards:
            (render / path).unlink(missing_ok=True)
        condition = last.upper()
        (render / changelog).write_text(LISTING_CHANGELOG.format(listing=last, condition=condition), encoding="utf-8")
        (render / card).parent.mkdir(parents=True, exist_ok=True)
        (render / card).write_bytes(b"shared card")
        (render / own_card).write_bytes(b"own card")
        run(["make", "build"], render)
        dist = render / "dist" / "drivercentral"
        for name in answer:
            want_card = b"own card" if name == last else b"shared card"
            got_card = dist / name / card.name
            if not got_card.exists() or got_card.read_bytes() != want_card:
                problems.append(f"{got_card.relative_to(render)} is not the {name} listing's product card")
        zips = {path.stem for path in dist.glob("*.zip")}
        if (dist / "listing").exists() or zips != set(answer):
            problems.append(f"dist/drivercentral holds the zips {sorted(zips)}, or a listing/ folder no product has")
        drivers = render / "build" / "drivercentral" / "drivers"
        markers = list(drivers.glob("*/.listing"))
        for name, listing in answer.items():
            built = [marker.parent for marker in markers if marker.read_text(encoding="utf-8") == name]
            if not built:
                problems.append(f"the build lists no driver for the {name} listing")
            want = set()
            for driver in built:
                own = driver / "lib" / "drivercentral.lua"
                line = f"DriverCentral.PRODUCT_ID = {listing['pid']}"
                if not own.exists() or line not in own.read_text(encoding="utf-8").splitlines():
                    problems.append(f"the DriverCentral build of {driver.name} does not set {line}")
                if 'Module "lib.drivercentral" "./lib/drivercentral.lua"' not in (driver / "squishy").read_text(encoding="utf-8"):
                    problems.append(f"the DriverCentral build of {driver.name} doesn't bundle its own lib.drivercentral")
                archive = ElementTree.parse(driver / "driver.c4zproj").getroot().get("name") + ".c4z"
                want.add(f"c4z/{archive}")
            upload = dist / f"{name}.zip"
            if not upload.exists():
                problems.append(f"the build made no {upload.relative_to(render)}")
            else:
                with zipfile.ZipFile(upload) as zf:
                    got = {member for member in zf.namelist() if member.startswith("c4z/")}
                    docs = [member for member in zf.namelist() if member.startswith("docs/")]
                if got != want:
                    problems.append(f"{upload.relative_to(render)} holds {sorted(got)}, not {sorted(want)}")
                if not docs:
                    problems.append(f"{upload.relative_to(render)} holds no PDF")
            doc = Path("www") / "documentation" / "index.md"
            pages = {dist / name / "revisions.html": name == last}
            for driver in built:
                pages[driver / doc] = name == last
                pages[render / "build" / "oss" / "drivers" / driver.name / doc] = True
            for page, want_own in pages.items():
                text = page.read_text(encoding="utf-8") if page.exists() else ""
                if "a change every listing has" not in text:
                    problems.append(f"{page.relative_to(render)} lacks the changelog entry every listing has")
                if (f"a change only {last} has" in text) != want_own:
                    problems.append(f"{page.relative_to(render)} {'lacks' if want_own else 'has'} {last}'s own changelog entry")
    return report(problems, "Each listing's drivers carry its product id, and each listing has its own entries and upload")


CHECKS = {
    "doc-alerts": doc_alerts,
    "release-versions": release_versions,
    "driverless": driverless,
    "idempotent": idempotent,
    "doc-titles": doc_titles,
    "extra-docs": extra_docs,
    "readme-images": readme_images,
    "encrypted": encrypted,
    "cloud-monitoring": cloud_monitoring,
    "ui-page": ui_page,
    "embedded": embedded,
    "load-check": load_check,
    "narrowed": narrowed,
    "listings": listings,
}


def main(argv):
    if len(argv) != 2 or argv[0] not in CHECKS:
        sys.exit(__doc__)
    sys.exit(CHECKS[argv[0]](Path(argv[1]).resolve()))


if __name__ == "__main__":
    main(sys.argv[1:])
