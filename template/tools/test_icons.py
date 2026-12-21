#!/usr/bin/env python3
"""Tests for tools/icons.py's SVG route: what each SVG in resources/icons/ renders to,
and which render each file a driver already has is refreshed from. A fake resvg stands
in for the real one, so the tests need neither resvg nor Sketch.
"""

import contextlib
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parent))
import icons  # noqa: E402

# Writes a PNG header at the size asked, then the SVG's path, so a test can tell which
# SVG a PNG came from. An SVG holding "wide" renders half as tall, as resvg keeps a
# wide SVG's aspect ratio.
FAKE_RESVG = """\
import sys
from pathlib import Path

args = sys.argv[1:]
width, height = int(args[args.index("-w") + 1]), int(args[args.index("-h") + 1])
svg, png = args[-2], args[-1]
if "wide" in Path(svg).read_text():
    height //= 2
Path(png).write_bytes(
    b"\\x89PNG\\r\\n\\x1a\\n\\x00\\x00\\x00\\x0dIHDR"
    + width.to_bytes(4, "big")
    + height.to_bytes(4, "big")
    + svg.encode()
)
"""


class SvgIconsTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.icons = self.root / "resources" / "icons"
        self.icons.mkdir(parents=True)
        self.drivers = self.root / "drivers"
        self.drivers.mkdir()
        self.out = self.root / "dist" / "icons"
        resvg = self.root / "resvg"
        resvg.write_text(f"#!{sys.executable}\n{FAKE_RESVG}")
        resvg.chmod(0o755)
        patch = mock.patch.dict(os.environ, {"RESVG": str(resvg)})
        patch.start()
        self.addCleanup(patch.stop)

    def svg(self, rel, text="<svg/>"):
        path = self.icons / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def driver_icon(self, driver, name):
        path = self.drivers / driver / "www" / "icons" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"old")
        return path

    def source(self, png):
        """The SVG a fake render came from, relative to resources/icons/."""
        return Path(png.read_bytes()[24:].decode()).relative_to(self.icons).as_posix()

    def run_icons(self):
        stderr = io.StringIO()
        quiet = contextlib.redirect_stdout(io.StringIO())
        with quiet, contextlib.redirect_stderr(stderr):
            code = icons.main(
                [
                    "--source=svg",
                    f"--icons={self.icons}",
                    f"--out={self.out}",
                    f"--drivers={self.drivers}",
                    f"--root={self.root}",
                ]
            )
        return code, stderr.getvalue()

    def test_the_icon_and_a_state_render_at_every_size(self):
        self.svg("icon.svg")
        self.svg("state_running.svg")
        self.assertEqual(self.run_icons(), (0, ""))
        names = sorted(p.name for p in (self.out / "www" / "icons").iterdir())
        self.assertEqual(
            names,
            sorted(
                [f"{name}.png" for name in icons.ICON_SIZES]
                + [f"running_{name}.png" for name in icons.ICON_SIZES]
            ),
        )
        self.assertEqual(len(icons.ICON_SIZES), 18)
        for name, size in icons.ICON_SIZES.items():
            png = self.out / "www" / "icons" / f"{name}.png"
            self.assertEqual(icons.png_size(png), (size, size))

    def test_a_drivers_own_icon_wins_and_the_others_take_the_repos(self):
        self.svg("icon.svg")
        self.svg("own/icon.svg")
        shared = self.driver_icon("shared", "experience_70.png")
        own = self.driver_icon("own", "experience_70.png")
        self.assertEqual(self.run_icons(), (0, ""))
        self.assertEqual(self.source(shared), "icon.svg")
        self.assertEqual(self.source(own), "own/icon.svg")

    def test_a_driver_without_its_own_state_icon_takes_the_repos(self):
        self.svg("icon.svg")
        self.svg("state_on.svg")
        self.svg("own/icon.svg")
        state = self.driver_icon("own", "on_experience_70.png")
        self.assertEqual(self.run_icons(), (0, ""))
        self.assertEqual(self.source(state), "state_on.svg")

    def test_a_driver_keeps_only_the_icons_it_has(self):
        self.svg("icon.svg")
        self.driver_icon("shared", "experience_70.png")
        self.assertEqual(self.run_icons(), (0, ""))
        self.assertEqual(
            [p.name for p in (self.drivers / "shared" / "www" / "icons").iterdir()],
            ["experience_70.png"],
        )

    def test_a_folder_named_after_no_driver_renders_nothing(self):
        self.svg("icon.svg")
        self.svg("gone/icon.svg")
        self.assertEqual(self.run_icons(), (0, ""))
        self.assertFalse((self.out / "drivers" / "gone").exists())

    def test_an_svg_named_neither_icon_nor_state_is_skipped(self):
        self.svg("logo.svg")
        code, stderr = self.run_icons()
        self.assertEqual(code, 1)
        self.assertIn("no icon.svg or state_<id>.svg", stderr)

    def test_an_svg_that_is_not_square_fails(self):
        self.svg("icon.svg", "<svg><!-- wide --></svg>")
        code, stderr = self.run_icons()
        self.assertEqual(code, 1)
        self.assertIn("is not square", stderr)

    def test_without_resvg_it_says_how_to_get_it(self):
        self.svg("icon.svg")
        no_resvg = mock.patch("shutil.which", return_value=None)
        with mock.patch.dict(os.environ, {"RESVG": ""}), no_resvg:
            code, stderr = self.run_icons()
        self.assertEqual(code, 1)
        self.assertIn("brew install resvg", stderr)


if __name__ == "__main__":
    unittest.main()
