#!/usr/bin/env python3
"""Render the driver icons and documentation header from the SVGs in resources/icons/
with resvg.

Everything lands in dist/icons/, laid out like a driver folder (www/icons/ and
www/documentation/images/) plus cards/ for DriverCentral. icon.svg is the icon,
state_<id>.svg a state's, and header.svg the documentation header. A folder named after
a driver holds that driver's own. Then each file a driver already has under
drivers/*/www/ is refreshed, from its own render where it has one, and so is the
repo-root documentation/ a root-docs README is built from. The DriverCentral card is
rendered from resources/drivercentral/product-card.svg and copied beside it, and so is
the card of a listing whose resources/drivercentral/<listing>/ has its own. Needs resvg.
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
from pathlib import Path

# The icon sizes, in pixels, square.
ICON_SIZES = {
    **{f"experience_{n}": n for n in (*range(20, 150, 10), 300, 512, 1024)},
    "device_sm": 16,
    "device_lg": 32,
}

STATE_PREFIX = "state_"

# Where the header and the DriverCentral card land, and their sizes.
HEADER_PNG = "www/documentation/images/header.png"
CARD_PNG = "cards/Driver Central Driver Card.png"
HEADER_SIZE = (3358, 649)
CARD_SIZE = (300, 300)
CARD_SVG = "product-card.svg"


def svg_targets(svg: Path, dest: Path) -> list[tuple[Path, int, int]]:
    """The PNGs an SVG in resources/icons/ renders to, under dest, with their sizes;
    none for an SVG that is none of them."""
    state = svg.stem[len(STATE_PREFIX) :]
    if svg.stem == "icon" or (svg.stem.startswith(STATE_PREFIX) and state):
        prefix = f"{state}_" if svg.stem != "icon" else ""
        return [
            (dest / "www/icons" / f"{prefix}{name}.png", size, size)
            for name, size in ICON_SIZES.items()
        ]
    if svg.stem == "header":
        return [(dest / HEADER_PNG, *HEADER_SIZE)]
    return []


def card_folders(root: Path, out: Path) -> list[tuple[Path, Path]]:
    """Each folder a DriverCentral card can be in, the repo's and then each listing's,
    and where under out its card renders."""
    art = root / "resources/drivercentral"
    return [(art, out)] + [
        (folder, out / "listings" / folder.name)
        for folder in sorted(art.glob("*"))
        if folder.is_dir()
    ]


def png_size(png: Path) -> tuple[int, int]:
    with png.open("rb") as f:
        header = f.read(24)
    return int.from_bytes(header[16:20], "big"), int.from_bytes(header[20:24], "big")


def render_svg(resvg: str, svg: Path, png: Path, width: int, height: int) -> bool:
    """Render an SVG to a PNG of that size; False, with a message, on another shape."""
    png.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [resvg, "-w", str(width), "-h", str(height), str(svg), str(png)], check=True
    )
    # resvg keeps the aspect ratio, so another shape renders short.
    if png_size(png) != (width, height):
        print(f"{svg} is not {width}x{height} in shape", file=sys.stderr)
        return False
    return True


def render_svgs(resvg: str, icons: Path, out: Path, drivers: Path, root: Path) -> int:
    """Render the repo's SVGs to out/, a driver's own to out/drivers/<driver>/, the
    DriverCentral card to out/ if the repo has one, and a listing's own to
    out/listings/<listing>/."""
    folders = [(icons, out)]
    for folder in sorted(p for p in icons.iterdir() if p.is_dir()):
        if (drivers / folder.name).is_dir():
            folders.append((folder, out / "drivers" / folder.name))
        else:
            print(f"skipped {folder}: no driver {drivers / folder.name}")
    rendered = 0
    for folder, dest in folders:
        for svg in sorted(folder.glob("*.svg")):
            targets = svg_targets(svg, dest)
            if not targets:
                print(f"skipped {svg}: not an icon or header")
            for png, width, height in targets:
                if not render_svg(resvg, svg, png, width, height):
                    return 1
            rendered += bool(targets)
    for folder, dest in card_folders(root, out):
        card = folder / CARD_SVG
        if card.is_file():
            if not render_svg(resvg, card, dest / CARD_PNG, *CARD_SIZE):
                return 1
            rendered += 1
    if not rendered:
        print(f"no SVG to render in {icons}", file=sys.stderr)
        return 1
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--icons", type=Path, default=Path("resources/icons"))
    parser.add_argument("--out", type=Path, default=Path("dist/icons"))
    parser.add_argument("--drivers", type=Path, default=Path("drivers"))
    parser.add_argument("--root", type=Path, default=Path("."))
    args = parser.parse_args(argv)

    resvg = os.environ.get("RESVG") or shutil.which("resvg")
    if not resvg:
        print(
            "make icons needs resvg: brew install resvg (or set RESVG to point at it)",
            file=sys.stderr,
        )
        return 1
    if not args.icons.is_dir():
        print(f"no {args.icons}", file=sys.stderr)
        return 1

    shutil.rmtree(args.out, ignore_errors=True)
    failed = render_svgs(resvg, args.icons, args.out, args.drivers, args.root)
    return failed or refresh(args)


def refresh(args: argparse.Namespace) -> int:
    """Copy each exported file over the one a driver, or the repo root, already has."""
    refreshed = []
    for driver in sorted(p for p in args.drivers.glob("*") if p.is_dir()):
        own = args.out / "drivers" / driver.name
        for dest in sorted((driver / "www").rglob("*.png")):
            rel = dest.relative_to(driver)
            src = own / rel if (own / rel).is_file() else args.out / rel
            if src.is_file():
                shutil.copyfile(src, dest)
                refreshed.append(dest)
    for src in sorted((args.out / "www").rglob("*.png")):
        root = args.root / src.relative_to(args.out / "www")
        if root.is_file():
            shutil.copyfile(src, root)
            refreshed.append(root)
    for folder, rendered in card_folders(args.root, args.out):
        card = rendered / CARD_PNG
        if card.is_file():
            committed = folder / "product-card-300x300.png"
            shutil.copyfile(card, committed)
            refreshed.append(committed)
    print(f"exported to {args.out}/, refreshed {len(refreshed)} files")
    return 0


if __name__ == "__main__":
    sys.exit(main())
