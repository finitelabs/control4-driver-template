#!/usr/bin/env python3
"""The template renders: tests/template-renders/<name>.yml holds one render's non-default answers, on top of
tests/template-renders/fixtures.yml, and <name>.files is the list of files it renders. Every combination in
tests/template-renders/invalid/ must fail to render; a "# expect: <text>" first line names the error it must fail with.

Run with an interpreter that has copier (and so PyYAML), e.g. `uvx --from copier python tests/template_renders.py`.

    tests/template_renders.py                   make and check every template render, and check every invalid one fails
    tests/template_renders.py update            rewrite every <name>.files from a fresh render (make snapshots)
    tests/template_renders.py matrix            the render names, as JSON, for CI's matrix
    tests/template_renders.py render NAME DIR   a fresh render of NAME in DIR, replacing an earlier render there
    tests/template_renders.py example NAME DIR  add the example driver, with NAME's variants, to the render in DIR
    tests/template_renders.py check NAME DIR    check a render of NAME already in DIR
    tests/template_renders.py invalid           check every invalid combination fails
"""

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

import yaml

from build_checks import CLOUD_MONITORING_LUA

ROOT = Path(__file__).resolve().parent.parent
EXAMPLE_DRIVERS = ROOT / "example-driver" / "drivers"
# example_light is an adapter over lib.light, so only a render with the light token gets it, and its rig.
EXAMPLE_LIGHT = "example_light"
EXAMPLE_LIGHT_RIGS = ROOT / "example-driver" / "test" / "light_rigs.lua"
# example_thermostat is an adapter over lib.thermostat, so only a render with the thermostat token gets it, and its rig.
EXAMPLE_THERMOSTAT = "example_thermostat"
EXAMPLE_THERMOSTAT_RIGS = ROOT / "example-driver" / "test" / "thermostat_rigs.lua"
RENDERS = ROOT / "tests" / "template-renders"
INVALID = RENDERS / "invalid"
FIXTURES = RENDERS / "fixtures.yml"
# A host in embedded_drivers installs what it embeds through lib.embedded's install, as test_driver_restores holds it to.
HOST_LUA = """
local hostEmbedded = require("lib.embedded")
local hostLateInit = OnDriverLateInit

function OnDriverLateInit(...)
  hostLateInit(...)
  hostEmbedded:install()
end
"""


def names():
    return sorted(p.stem for p in RENDERS.glob("*.yml") if p != FIXTURES)


def load(path):
    return yaml.safe_load(path.read_text(encoding="utf-8")) or {}


def answers(path):
    """The fixtures with the file's answers over them; a null answer leaves that fixture out."""
    merged = load(FIXTURES)
    merged.update(load(path))
    return {key: value for key, value in merged.items() if value is not None}


def render(data, dst):
    """Render the working tree, uncommitted edits included, as `copier copy --vcs-ref HEAD` does."""
    from copier import run_copy

    run_copy(str(ROOT), str(dst), data=data, defaults=True, vcs_ref="HEAD", unsafe=True, quiet=True)


def known(name):
    if name not in names():
        sys.exit(f"no render {name!r}: tests/template-renders has {', '.join(names())}")


def render_into(name, directory):
    directory = Path(directory)
    if directory.exists():
        if not (directory / ".copier-answers.yml").exists():
            sys.exit(f"{directory} is not a template render, so it is left alone")
        shutil.rmtree(directory)
    render(answers(RENDERS / f"{name}.yml"), directory)
    print(f"rendered {name} in {directory}")


def copy_example(drivers, name):
    """A copy of the example driver under its own folder, package and driver name."""
    shutil.copytree(drivers / "example", drivers / name)
    title = name.replace("_", " ").title()
    archive = name.replace("_", ".")
    for file, old, new in (
        ("driver.c4zproj", 'name="example"', f'name="{archive}"'),
        ("driver.xml", "<name>Example Driver</name>", f"<name>{title}</name>"),
        ("driver.xml", "<model>Example Driver</model>", f"<model>{title}</model>"),
    ):
        path = drivers / name / file
        text = path.read_text(encoding="utf-8")
        if old not in text:
            sys.exit(f"{path} has no {old} to rename")
        path.write_text(text.replace(old, new, 1), encoding="utf-8")
    print(f"added {name}, a copy of the example driver")


def add_example(name, directory):
    """A render has no driver to build; example-driver/, outside template/ so never rendered, is one."""
    drivers = Path(directory) / "drivers"
    tokens = str(answers(RENDERS / f"{name}.yml").get("vendor_modules", "")).split()
    light, thermostat = "light" in tokens, "thermostat" in tokens
    skip = [n for n, on in ((EXAMPLE_LIGHT, light), (EXAMPLE_THERMOSTAT, thermostat)) if not on]
    shutil.copytree(EXAMPLE_DRIVERS, drivers, ignore=shutil.ignore_patterns(*skip) if skip else None)
    if light:
        shutil.copy(EXAMPLE_LIGHT_RIGS, Path(directory) / "test" / "light_rigs.lua")
    if thermostat:
        shutil.copy(EXAMPLE_THERMOSTAT_RIGS, Path(directory) / "test" / "thermostat_rigs.lua")
    variants = RENDERS / f"{name}.example-variants.json"
    if variants.exists():
        shutil.copy(variants, drivers / "example" / "variants.json")
    print(f"added the example driver to {directory}")
    # A driver the render's embedded_drivers puts in a host's package, and a host that isn't an example driver, is a
    # copy of the example under its own name. Every copy is made before any host is wired, so no copy is wired too.
    hosts = []
    for pair in answers(RENDERS / f"{name}.yml").get("embedded_drivers", "").split():
        host, names = pair.split(":")
        if host not in hosts:
            hosts.append(host)
        for embedded in [host] + names.split(","):
            if not (drivers / embedded).exists():
                copy_example(drivers, embedded)
    # So is a driver a dc_pid listing sells that isn't an example driver. Each listing has its own changelog.
    listings = answers(RENDERS / f"{name}.yml").get("dc_pid")
    if isinstance(listings, dict):
        for listing, sold in listings.items():
            for driver in sold["drivers"]:
                if not (drivers / driver).exists():
                    copy_example(drivers, driver)
            changelog = Path(directory) / "resources" / "drivercentral" / listing / "CHANGELOG.md"
            changelog.parent.mkdir(parents=True, exist_ok=True)
            changelog.write_text("# Changelog\n\n## Unreleased\n", encoding="utf-8")
    # The first host loads lib.embedded itself, any other through a module of its own, as a driver may.
    for i, host in enumerate(hosts):
        lua = HOST_LUA
        if i > 0:
            module = f"{host}_setup"
            (Path(directory) / "src" / f"{module}.lua").write_text('return require("lib.embedded")\n', encoding="utf-8")
            lua = lua.replace('require("lib.embedded")', f'require("{module}")')
        with open(drivers / host / "driver.lua", "a", encoding="utf-8") as f:
            f.write(lua)
        print(f"wired {host} to install what it embeds through lib.embedded")
    # test_diagnostics_reporting fails a driver that never reports, in a repo that ships lib.diagnostics.
    if answers(RENDERS / f"{name}.yml").get("cloud_diagnostics"):
        for lua in sorted(drivers.glob("*/driver.lua")):
            with open(lua, "a", encoding="utf-8") as f:
                f.write(CLOUD_MONITORING_LUA)
        print("wired Cloud Monitoring into each example driver")


def file_list(directory):
    directory = Path(directory)
    return sorted(
        p.relative_to(directory).as_posix()
        for p in directory.rglob("*")
        if (p.is_file() or p.is_symlink()) and ".git" not in p.relative_to(directory).parts
    )


def snapshot(name):
    return RENDERS / f"{name}.files"


def drift(name, directory):
    """The snapshot's differences from the render, as +/- lines."""
    path = snapshot(name)
    want = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
    got = file_list(directory)
    return [f"+ {f}" for f in got if f not in want] + [f"- {f}" for f in want if f not in got]


# Content checks. Each looks at the render and the answers it came from, never at a render's name.


def check_stale_workflow(data, directory):
    path = Path(directory) / ".github" / "workflows" / "stale.yml"
    if not data.get("stale_issues"):
        return []
    text = path.read_text(encoding="utf-8")
    problems = []
    if re.search(r"\{%|\{#|(^|[^$])\{\{", text, re.M):
        problems.append("stale.yml has unrendered Jinja")
    workflow = yaml.safe_load(text)
    condition = workflow["jobs"]["label-external"]["if"]
    exempt = re.search(r"fromJSON\('(.*)'\)", condition)
    want = str(data.get("stale_exempt_authors", "")).split()
    if not exempt or json.loads(exempt.group(1)) != want:
        problems.append(f"stale.yml exempts {exempt and exempt.group(1)}, want {json.dumps(want)}")
    step = workflow["jobs"]["stale"]["steps"][0]["with"]
    for key, answer, default in (
        ("days-before-issue-stale", "stale_days", 30),
        ("days-before-issue-close", "stale_close_days", 14),
    ):
        if step.get(key) != data.get(answer, default):
            problems.append(f"stale.yml {key} is {step.get(key)}, want {data.get(answer, default)}")
    return problems


def check_github_setup(data, directory):
    path = Path(directory) / "tools" / "github-setup"
    problems = []
    if not os.access(path, os.X_OK):
        problems.append("tools/github-setup is not executable")
    lines = path.read_text(encoding="utf-8").splitlines()
    if f"NAME={data['project_name']}" not in lines:
        problems.append(f"tools/github-setup does not set NAME={data['project_name']}")
    visibility = data["repo_visibility"]
    if f"VISIBILITY={visibility}" not in lines:
        problems.append(f"tools/github-setup does not set VISIBILITY={visibility}")
    return problems


def check_upload_retention(data, directory):
    text = (Path(directory) / ".github" / "workflows" / "build.yml").read_text(encoding="utf-8")
    uploads = text.count("uses: actions/upload-artifact")
    visibility = data["repo_visibility"]
    keep = (
        "github.event_name == 'pull_request' && 3 || 14"
        if visibility == "public"
        else "github.ref_type == 'tag' && 14 || github.event_name == 'pull_request' && 1 || 3"
    )
    want = f"retention-days: ${{{{ {keep} }}}}"
    retention = [line.strip() for line in text.splitlines() if "retention-days:" in line]
    matching = retention.count(want)
    if uploads == 0 or len(retention) != uploads or matching != uploads:
        return [
            f"every actions/upload-artifact step in build.yml needs {want} in a {visibility} repo "
            f"({uploads} uploads, {matching} of {len(retention)} retention lines match)"
        ]
    if "        id: build\n" not in text:
        return ["build.yml's Build step needs id: build, which the upload steps check"]
    skipped = text.count("if: always() && steps.build.outcome == 'success' && hashFiles('drivers/*/driver.xml') != ''")
    if skipped != uploads:
        return [
            f"every upload step in build.yml must upload only a finished build and skip a repo with no driver yet"
            f" ({skipped} of {uploads} do)"
        ]
    built = (["drivercentral"] if data["drivercentral"] else []) + ["oss"]
    unbuilt = [d for d in built if f"hashFiles('dist/{d}/**') != ''" not in text]
    if unbuilt:
        return [f"the {', '.join(unbuilt)} upload in build.yml must skip a distribution the build didn't make"]
    if uploads != len(built):
        return [f"build.yml has {uploads} uploads, want one for each of {', '.join(built)}"]
    return []


def check_contributing(data, directory):
    text = (Path(directory) / "CONTRIBUTING.md").read_text(encoding="utf-8")
    problems = []
    has = "\n### Cloud Monitoring\n" in text
    if has != bool(data.get("cloud_diagnostics")):
        problems.append(
            f"CONTRIBUTING.md's Cloud Monitoring section is {'there' if has else 'missing'} with cloud_diagnostics {data.get('cloud_diagnostics', False)}"
        )
    light = "light" in str(data.get("vendor_modules", "")).split()
    has = "\n## Writing a Light Driver\n" in text
    if has != light:
        problems.append(
            f"CONTRIBUTING.md's Writing a Light Driver section is {'there' if has else 'missing'} with the light token {'on' if light else 'off'}"
        )
    thermostat = "thermostat" in str(data.get("vendor_modules", "")).split()
    has = "\n## Writing a Thermostat Driver\n" in text
    if has != thermostat:
        problems.append(
            f"CONTRIBUTING.md's Writing a Thermostat Driver section is {'there' if has else 'missing'} with the thermostat token {'on' if thermostat else 'off'}"
        )
    # A file the list leaves out is taken for the repo's own, and an edit to it there conflicts at the next update.
    managed = text.split("### What's Managed by the Template\n", 1)[-1].split("\n### ", 1)[0]
    named = set(re.findall(r"`([^`\n]+)`", managed))
    for folder in ("src/lib", "tools", "test"):
        for path in sorted((Path(directory) / folder).iterdir()):
            name = path.name + ("/" if path.is_dir() else "")
            # The list gives the test/test_*.lua suites as one.
            if folder == "test" and name.startswith("test_"):
                continue
            if name not in named and f"{folder}/{name}" not in named:
                problems.append(f"CONTRIBUTING.md's list of what the template manages leaves out {folder}/{name}")
    return problems


def check_build_secrets(data, directory):
    """tools/preprocess.py takes each declared secret from the environment, then .env, and prints no value."""
    with tempfile.TemporaryDirectory() as tmp:
        render_copy = Path(tmp) / "render"
        shutil.copytree(directory, render_copy, symlinks=True)
        probe = render_copy / "drivers" / "probe"
        probe.mkdir(parents=True, exist_ok=True)
        (probe / "driver.lua").write_text(
            'A="__CI_SECRET_A__" B="__CI_SECRET_B__" D="__CI_SECRET_D__"\n'
            '--#ifdef DRIVERCENTRAL\nE="__CI_SECRET_E__"\n--#endif\n'
        )
        (render_copy / ".env.default").write_text(
            "# CI probe\nCI_SECRET_A=\nCI_SECRET_B=\nCI_SECRET_D=\nCI_SECRET_E=\n"
        )
        (render_copy / ".env").write_text("CI_SECRET_A=from-dotenv\nCI_SECRET_B=from-dotenv\n")
        env = {k: v for k, v in os.environ.items() if not k.startswith("CI_SECRET_") and k != "REQUIRE_SECRETS"}
        preprocess = [sys.executable, "tools/preprocess.py"]

        def run(args, **extra):
            return subprocess.run(
                preprocess + args, cwd=render_copy, env={**env, **extra}, capture_output=True, text=True
            )

        problems = []
        out = run(["--oss"], CI_SECRET_A="from-env")
        got = (render_copy / "build" / "oss" / "drivers" / "probe" / "driver.lua").read_text().strip()
        if got != 'A="from-env" B="from-dotenv" D=""':
            problems.append(f"build secrets substituted as {got}")
        if "from-" in out.stdout:
            problems.append("preprocess.py printed a secret's value")
        if "CI_SECRET_D is not set" not in out.stdout:
            problems.append("preprocess.py did not warn that CI_SECRET_D is not set")
        if run(["--oss"], REQUIRE_SECRETS="1").returncode == 0:
            problems.append("REQUIRE_SECRETS passed with CI_SECRET_D missing")
        # CI_SECRET_E is read only by DriverCentral code: an OSS build doesn't need it, a DriverCentral one does.
        oss_only = run(["--oss"], REQUIRE_SECRETS="1", CI_SECRET_D="set")
        if oss_only.returncode != 0:
            problems.append(f"REQUIRE_SECRETS failed an OSS build on a DriverCentral-only secret: {oss_only.stderr.strip()}")
        dc = run(["--drivercentral", "--product-id", "1"], REQUIRE_SECRETS="1", CI_SECRET_D="set")
        if dc.returncode == 0 or "CI_SECRET_E" not in dc.stderr + dc.stdout:
            problems.append("REQUIRE_SECRETS passed a DriverCentral build with CI_SECRET_E missing")
        if "/.env" not in (render_copy / ".gitignore").read_text().splitlines():
            problems.append(".gitignore does not ignore /.env")
        return problems


def check_named_secrets(data, directory):
    """build.yml passes each build secret by name, exactly the ones .env.default declares, and never toJSON(secrets)."""
    dc = data["drivercentral"]
    want = (["SUPPORT_CODE_SECRET", "SUPPORT_PHONE", "SUPPORT_EMAIL"] if dc else []) + (
        ["INFLUXDB_URL", "INFLUXDB_TOKEN", "INFLUXDB_METRICS_DB", "INFLUXDB_LOGS_DB"]
        if dc and data.get("cloud_diagnostics")
        else []
    )
    want += [name for name in str(data.get("extra_build_secrets", "")).split() if name not in want]
    workflow = (Path(directory) / ".github" / "workflows" / "build.yml").read_text(encoding="utf-8")
    passed = re.findall(r"\$\{\{[^}]*?\bsecrets\.([A-Za-z_][A-Za-z0-9_]*)[^}]*\}\}", workflow)
    declared = re.findall(r"^([A-Z_][A-Z0-9_]*)=", (Path(directory) / ".env.default").read_text(encoding="utf-8"), re.M)
    problems = []
    if "toJSON(secrets)" in workflow:
        problems.append("build.yml hands toJSON(secrets) to a step")
    gate = "github.event.pull_request.user.login != 'dependabot[bot]' && secrets."
    ungated = [line.strip() for line in workflow.splitlines() if "secrets." in line and gate not in line]
    if ungated:
        problems.append(f"build.yml passes a secret to a Dependabot PR build: {ungated[0]}")
    if sorted(passed) != sorted(want):
        problems.append(f"build.yml passes {sorted(passed)}, want {sorted(want)}")
    if sorted(declared) != sorted(want):
        problems.append(f".env.default declares {sorted(declared)}, want {sorted(want)}")
    check = subprocess.run(
        [sys.executable, "tools/preprocess.py", "--check-secrets"], cwd=directory, capture_output=True, text=True
    )
    if check.returncode != 0:
        problems.append(f"preprocess.py --check-secrets fails on the render: {check.stderr.strip()}")
    return problems


def check_icon_style(data, directory):
    if data.get("icon_source", "sketch") != "sketch":
        return []
    want = data.get("icon_style", "shaped")
    lines = (Path(directory) / "Makefile").read_text(encoding="utf-8").splitlines()
    if f"ICON_STYLE ?= {want}" not in lines:
        return [f"the Makefile does not set ICON_STYLE ?= {want}"]
    return []


def check_icon_source(data, directory):
    """A render names nothing of the icon source it did not pick."""
    others = {"sketch": "resvg|resources/icons|product-card\\.svg", "svg": "sketch|icon_style"}
    other = re.compile(others[data.get("icon_source", "sketch")], re.I)
    return [
        f"{rel} names the other icon source"
        for rel, text in render_texts(Path(directory))
        if rel != ".copier-answers.yml" and other.search(text)
    ]


def check_product_id(data, directory):
    """The dc_pid answer reaches the Makefile, as one product's DC_PRODUCT_ID or several listings' DC_LISTINGS, and a
    DriverCentral build writes one product's id into each driver's lib.drivercentral. build_checks.py's listings check
    covers several's."""
    if not data["drivercentral"]:
        return []
    makefile = (Path(directory) / "Makefile").read_text(encoding="utf-8").splitlines()
    answer = data.get("dc_pid", 0)
    if isinstance(answer, dict):
        want = " ".join(f"{name}={listing['pid']}:{','.join(listing['drivers'])}" for name, listing in answer.items())
        want = f"DC_LISTINGS   := {want}"
        return [] if want in makefile else [f"the Makefile does not set {want}"]
    if f"DC_PRODUCT_ID := {answer}" not in makefile:
        return [f"the Makefile does not set DC_PRODUCT_ID := {answer}"]
    with tempfile.TemporaryDirectory() as tmp:
        render_copy = Path(tmp) / "render"
        shutil.copytree(directory, render_copy, symlinks=True)
        probe = render_copy / "drivers" / "probe"
        probe.mkdir(parents=True, exist_ok=True)
        (probe / "driver.lua").write_text("", encoding="utf-8")
        built = subprocess.run(["make", "preprocess"], cwd=render_copy, capture_output=True, text=True)
        if built.returncode != 0:
            return [f"make preprocess fails on the render: {built.stderr.strip()}"]
        own = render_copy / "build" / "drivercentral" / "drivers" / "probe" / "lib" / "drivercentral.lua"
        line = f'DriverCentral.PRODUCT_ID = tonumber("{answer}") or 0'
        if not own.exists() or line not in own.read_text(encoding="utf-8").splitlines():
            return [f"the DriverCentral build's lib.drivercentral does not set {line}"]
    return []


def render_texts(root):
    """Each file's text by its path, a Sketch file's JSON included; a file that is neither is left out."""
    for path in sorted(root.rglob("*")):
        if not path.is_file() or ".git" in path.parts:
            continue
        rel = path.relative_to(root).as_posix()
        if path.suffix == ".sketch":
            with zipfile.ZipFile(path) as zf:
                yield rel, "\n".join(zf.read(n).decode("utf-8") for n in zf.namelist() if n.endswith(".json"))
            continue
        try:
            yield rel, path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            yield rel, ""


def check_distributions(data, directory):
    """The Makefile builds the distributions answer, and a render without DriverCentral names it nowhere in its setup."""
    root = Path(directory)
    makefile = (root / "Makefile").read_text(encoding="utf-8").splitlines()
    want = f"DISTRIBUTIONS := {' '.join(sorted(data['distributions']))}"
    problems = [] if want in makefile else [f"the Makefile does not set {want}"]
    if data["drivercentral"]:
        return problems
    for rel, text in render_texts(root):
        setup = rel in ("Makefile", ".env.default") or rel.startswith(".github/")
        if setup and re.search(r"drivercentral|driver central", text, re.I):
            problems.append(f"{rel} names DriverCentral in a render without DriverCentral")
    return problems


def check_branding(data, directory):
    """Only a finitelabs repo carries Finite Labs' name or logo, in its text, its Sketch file or a file's name."""
    if data["finitelabs"]:
        return []
    problems = []
    for rel, text in render_texts(Path(directory)):
        # The build's packager is cloned from its one home, and _src_path names the template it came from.
        text = text.replace("https://github.com/finitelabs/drivers-driverpackager.git", "")
        if rel != ".copier-answers.yml" and re.search(r"finite ?labs", text, re.I):
            problems.append(f"{rel} names Finite Labs in a repo outside finitelabs")
        if re.search(r"finite-?labs", Path(rel).name, re.I):
            problems.append(f"{rel} is Finite Labs' own file, in a repo outside finitelabs")
    return problems


CHECKS = [
    check_stale_workflow,
    check_github_setup,
    check_upload_retention,
    check_contributing,
    check_build_secrets,
    check_named_secrets,
    check_icon_style,
    check_icon_source,
    check_product_id,
    check_distributions,
    check_branding,
]


def check(name, directory):
    # The answers the render recorded, the distributions default among them, under the ones it was given.
    recorded = yaml.safe_load((Path(directory) / ".copier-answers.yml").read_text(encoding="utf-8"))
    data = {**recorded, **answers(RENDERS / f"{name}.yml")}
    data["drivercentral"] = "drivercentral" in data["distributions"]
    data["finitelabs"] = data["github_org"] == "finitelabs"
    problems = [
        f"file list differs from tests/template-renders/{name}.files (make snapshots): {line}"
        for line in drift(name, directory)
    ]
    for fn in CHECKS:
        problems += fn(data, directory)
    return problems


def invalid_failures():
    """Each invalid combination's problem, if it rendered or failed for another reason."""
    problems = []
    for path in sorted(INVALID.glob("*.yml")):
        first = path.read_text(encoding="utf-8").splitlines()[0]
        expect = first[len("# expect:") :].strip() if first.startswith("# expect:") else None
        with tempfile.TemporaryDirectory() as tmp:
            try:
                render(answers(path), Path(tmp) / "render")
            except Exception as err:  # copier raises its own validation errors and ValueError
                if expect and expect not in str(err):
                    problems.append(f"invalid/{path.name} failed, but not with {expect!r}: {err}")
                continue
        problems.append(f"invalid/{path.name} rendered")
    return problems


class RendersTest(unittest.TestCase):
    def test_every_render_matches_its_snapshot_and_checks(self):
        for name in names():
            with self.subTest(render=name), tempfile.TemporaryDirectory() as tmp:
                render(answers(RENDERS / f"{name}.yml"), Path(tmp) / "render")
                self.assertEqual(check(name, Path(tmp) / "render"), [])

    def test_every_invalid_combination_fails(self):
        self.assertTrue(list(INVALID.glob("*.yml")), "tests/template-renders/invalid has no combinations")
        self.assertEqual(invalid_failures(), [])


def update():
    for name in names():
        with tempfile.TemporaryDirectory() as tmp:
            render(answers(RENDERS / f"{name}.yml"), Path(tmp) / "render")
            snapshot(name).write_text("\n".join(file_list(Path(tmp) / "render")) + "\n", encoding="utf-8")
        print(f"wrote tests/template-renders/{name}.files")


def main(argv):
    if not argv:
        unittest.main(argv=[sys.argv[0], "-v"])
    command = argv[0]
    if command == "update":
        update()
    elif command == "matrix":
        print(json.dumps(names()))
    elif command == "render" and len(argv) == 3:
        known(argv[1])
        render_into(argv[1], argv[2])
    elif command == "example" and len(argv) == 3:
        known(argv[1])
        add_example(argv[1], argv[2])
    elif command == "check" and len(argv) == 3:
        problems = check(argv[1], argv[2])
        for problem in problems:
            print(f"::error::{problem}")
        sys.exit(1 if problems else 0)
    elif command == "invalid":
        problems = invalid_failures()
        for problem in problems:
            print(f"::error::{problem}")
        sys.exit(1 if problems else 0)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
