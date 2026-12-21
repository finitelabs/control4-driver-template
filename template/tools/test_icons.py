#!/usr/bin/env python3
"""Tests for tools/icons.py's SVG route: what each SVG in resources/icons/ renders to,
and which render each file a driver or the repo has is refreshed from. A fake resvg
stands in for the real one, so the tests need neither resvg nor Sketch.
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

    def existing(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"old")
        return path

    def driver_icon(self, driver, name):
        return self.existing(self.drivers / driver / "www" / "icons" / name)

    def driver_header(self, driver):
        return self.existing(
            self.drivers / driver / "www" / "documentation" / "images" / "header.png"
        )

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

    def test_the_header_renders_at_its_frame_and_a_drivers_own_wins(self):
        self.svg("header.svg")
        self.svg("own/header.svg")
        shared = self.driver_header("shared")
        own = self.driver_header("own")
        root = self.existing(self.root / "documentation" / "images" / "header.png")
        self.assertEqual(self.run_icons(), (0, ""))
        png = self.out / "www" / "documentation" / "images" / "header.png"
        self.assertEqual(icons.png_size(png), (3358, 649))
        self.assertEqual(self.source(shared), "header.svg")
        self.assertEqual(self.source(own), "own/header.svg")
        self.assertEqual(self.source(root), "header.svg")

    def listing_svg(self, text="<svg/>"):
        svg = self.root / "resources" / "drivercentral" / "product-card.svg"
        svg.parent.mkdir(parents=True, exist_ok=True)
        svg.write_text(text)
        return svg

    def test_the_drivercentral_card_renders_beside_its_listing(self):
        self.svg("icon.svg")
        svg = self.listing_svg()
        self.assertEqual(self.run_icons(), (0, ""))
        card = self.root / "resources" / "drivercentral" / "product-card-300x300.png"
        self.assertEqual(icons.png_size(card), (300, 300))
        self.assertEqual(Path(card.read_bytes()[24:].decode()), svg)

    def test_a_card_of_another_shape_fails(self):
        self.svg("icon.svg")
        self.listing_svg("<svg><!-- wide --></svg>")
        code, stderr = self.run_icons()
        self.assertEqual(code, 1)
        self.assertIn("product-card.svg is not 300x300 in shape", stderr)

    def test_an_svg_named_for_nothing_is_skipped(self):
        self.svg("logo.svg")
        code, stderr = self.run_icons()
        self.assertEqual(code, 1)
        self.assertIn("no SVG to render", stderr)

    def test_a_card_alone_is_enough_to_render(self):
        self.listing_svg()
        self.assertEqual(self.run_icons(), (0, ""))

    def test_an_icon_that_is_not_square_fails(self):
        self.svg("icon.svg", "<svg><!-- wide --></svg>")
        code, stderr = self.run_icons()
        self.assertEqual(code, 1)
        self.assertIn("icon.svg is not 20x20 in shape", stderr)

    def test_a_header_of_another_shape_fails(self):
        self.svg("header.svg", "<svg><!-- wide --></svg>")
        code, stderr = self.run_icons()
        self.assertEqual(code, 1)
        self.assertIn("header.svg is not 3358x649 in shape", stderr)

    def test_without_resvg_it_says_how_to_get_it(self):
        self.svg("icon.svg")
        no_resvg = mock.patch("shutil.which", return_value=None)
        with mock.patch.dict(os.environ, {"RESVG": ""}), no_resvg:
            code, stderr = self.run_icons()
        self.assertEqual(code, 1)
        self.assertIn("brew install resvg", stderr)


if __name__ == "__main__":
    unittest.main()
