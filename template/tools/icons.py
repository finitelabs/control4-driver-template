#!/usr/bin/env python3
"""Export the driver icons from resources/Driver Icons.sketch with Sketch's sketchtool.

Everything lands in dist/icons/, laid out like a driver folder (www/icons/ and
www/documentation/images/) plus cards/ for DriverCentral and the website. Each
"State Icon / <id>" artboard's icons land in www/icons/ as <id>_<name>.png. Then each
file a driver already has under drivers/*/www/ is refreshed, and so is the repo-root
documentation/ a root-docs README is built from. The DriverCentral card is also copied
to resources/drivercentral/. Needs Sketch.

With --source svg they come from resources/icons/ instead, rendered with resvg:
icon.svg is the icon, state_<id>.svg a state's, and header.svg the documentation header.
A folder named after a driver holds that driver's own icons and header, and its render
wins over the repo's when it is refreshed. The DriverCentral card is rendered from
resources/drivercentral/product-card.svg, beside the listing it belongs to. The website
cards still come only from Sketch.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from zipfile import ZipFile

SKETCHTOOL = "/Applications/Sketch.app/Contents/Resources/sketchtool/bin/sketchtool"

# Control4's two icon artboards share one name, so they are exported by ID.
ICON_ARTBOARDS = {
    "shaped": "0362998B-27D8-4F37-89B8-5831E90F6779",
    "square": "6F1BF787-D38E-4F93-A465-ACE3C57FFE75",
}

FRAMES = {
    "Documentation Header": "www/documentation/images/header.png",
    "Driver Central Driver Card": "cards/Driver Central Driver Card.png",
    "Website Card - Light": "cards/Website Card - Light.png",
    "Website Card - Dark": "cards/Website Card - Dark.png",
}

# A state icon's artboard holds a copy of the icon group, with the same export formats.
STATE_PREFIX = "State Icon / "

# The icon sizes the Sketch artboards export, in pixels, square.
ICON_SIZES = {
    **{f"experience_{n}": n for n in (*range(20, 150, 10), 300, 512, 1024)},
    "device_sm": 16,
    "device_lg": 32,
}

STATE_SVG_PREFIX = "state_"

# The sizes of the header and the DriverCentral card, which are scaled to their frames.
HEADER_SIZE = (3358, 649)
CARD_SIZE = (300, 300)
CARD_SVG = "resources/drivercentral/product-card.svg"


def export(sketchtool: str, args: list[str], out: Path) -> list[Path]:
    out.mkdir(parents=True)
    subprocess.run(
        [
            sketchtool,
            "export",
            *args,
            f"--output={out}",
            "--overwriting=YES",
            # Sketch 2026 turns trimming on when it opens an older file, which crops icons.
            "--trimmed=NO",
        ],
        check=True,
        stdout=subprocess.DEVNULL,
    )
    return sorted(out.rglob("*.png"))


def state_icons(sketch: Path) -> dict[str, list[str]]:
    """The IDs of the exportable layers in each state artboard, by state."""
    states: dict[str, list[str]] = {}
    with ZipFile(sketch) as z:
        for name in z.namelist():
            if not name.startswith("pages/"):
                continue
            for layer in json.loads(z.read(name)).get("layers", []):
                if layer["name"].startswith(STATE_PREFIX):
                    states[layer["name"][len(STATE_PREFIX) :].strip()] = [
                        child["do_objectID"]
                        for child in layer.get("layers", [])
                        if child.get("exportOptions", {}).get("exportFormats")
                    ]
    return states


def svg_targets(svg: Path, dest: Path) -> list[tuple[Path, int, int]]:
    """The PNGs an SVG in resources/icons/ renders to, under dest, with their sizes;
    none for an SVG that is none of them."""
    state = svg.stem[len(STATE_SVG_PREFIX) :]
    if svg.stem == "icon" or (svg.stem.startswith(STATE_SVG_PREFIX) and state):
        prefix = f"{state}_" if svg.stem != "icon" else ""
        return [
            (dest / "www/icons" / f"{prefix}{name}.png", size, size)
            for name, size in ICON_SIZES.items()
        ]
    if svg.stem == "header":
        return [(dest / FRAMES["Documentation Header"], *HEADER_SIZE)]
    return []


def png_size(png: Path) -> tuple[int, int]:
    with png.open("rb") as f:
        header = f.read(24)
    return int.from_bytes(header[16:20], "big"), int.from_bytes(header[20:24], "big")


def render_svg(resvg: str, svg: Path, png: Path, width: int, height: int) -> bool:
    """Render an SVG to a PNG of that size; False, with a message, if its shape differs."""
    png.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [resvg, "-w", str(width), "-h", str(height), str(svg), str(png)], check=True
    )
    # resvg keeps the aspect ratio, so another shape renders short.
    if png_size(png) != (width, height):
        print(f"{svg} is not {width}x{height} in shape", file=sys.stderr)
        return False
    return True


def render_svgs(resvg: str, icons: Path, out: Path, drivers: Path, card: Path) -> int:
    """Render the repo's SVGs to out/, a driver's own to out/drivers/<driver>/, and the
    DriverCentral card to out/ if the repo has one."""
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
    if card.is_file():
        png = out / FRAMES["Driver Central Driver Card"]
        if not render_svg(resvg, card, png, *CARD_SIZE):
            return 1
        rendered += 1
    if not rendered:
        print(f"no SVG to render in {icons}", file=sys.stderr)
        return 1
    return 0


def place(src: Path, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src, dest)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--sketch", type=Path, default=Path("resources/Driver Icons.sketch")
    )
    parser.add_argument("--style", choices=sorted(ICON_ARTBOARDS), default="shaped")
    parser.add_argument("--source", choices=["sketch", "svg"], default="sketch")
    parser.add_argument("--icons", type=Path, default=Path("resources/icons"))
    parser.add_argument("--out", type=Path, default=Path("dist/icons"))
    parser.add_argument("--drivers", type=Path, default=Path("drivers"))
    parser.add_argument("--root", type=Path, default=Path("."))
    args = parser.parse_args(argv)

    if args.source == "svg":
        resvg = os.environ.get("RESVG") or shutil.which("resvg")
        if not resvg:
            print(
                "make icons needs resvg to render SVGs: brew install resvg"
                " (or set RESVG to point at it)",
                file=sys.stderr,
            )
            return 1
        if not args.icons.is_dir():
            print(f"no {args.icons}", file=sys.stderr)
            return 1
        shutil.rmtree(args.out, ignore_errors=True)
        failed = render_svgs(
            resvg, args.icons, args.out, args.drivers, args.root / CARD_SVG
        )
        if failed:
            return failed
        print("skipped the website cards: they come only from Sketch")
        return refresh(args)

    sketchtool = os.environ.get("SKETCHTOOL", SKETCHTOOL)
    if not Path(sketchtool).is_file():
        print(
            f"make icons needs Sketch: no sketchtool at {sketchtool}"
            " (set SKETCHTOOL to point at it)",
            file=sys.stderr,
        )
        return 1
    if not args.sketch.is_file():
        print(f"no {args.sketch}", file=sys.stderr)
        return 1

    shutil.rmtree(args.out, ignore_errors=True)
    with tempfile.TemporaryDirectory() as tmp:
        icons = export(
            sketchtool,
            ["layers", str(args.sketch), f"--item={ICON_ARTBOARDS[args.style]}"],
            Path(tmp, "icons"),
        )
        if not icons:
            print(f"no {args.style} icon artboard in {args.sketch}", file=sys.stderr)
            return 1
        for png in icons:
            # Named after the artboard: "<artboard>/ experience_1024.png".
            place(png, args.out / "www/icons" / png.name.strip())
        for state, items in sorted(state_icons(args.sketch).items()):
            found = []
            if items:
                found = export(
                    sketchtool,
                    ["layers", str(args.sketch), f"--items={','.join(items)}"],
                    Path(tmp, f"state-{state}"),
                )
            if not found:
                print(f"skipped state icon {state}: nothing in it to export")
            for png in found:
                place(png, args.out / "www/icons" / f"{state}_{png.name.strip()}")
        for i, (frame, dest) in enumerate(FRAMES.items()):
            found = export(
                sketchtool,
                ["artboards", str(args.sketch), f"--items={frame}"]
                + ["--formats=png", "--scales=1"],
                Path(tmp, f"frame-{i}"),
            )
            if found:
                place(found[0], args.out / dest)
            else:
                print(f"skipped {frame}: not in {args.sketch}")
    return refresh(args)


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
    card = args.out / FRAMES["Driver Central Driver Card"]
    committed = args.root / "resources/drivercentral/product-card-300x300.png"
    if card.is_file() and committed.parent.is_dir():
        shutil.copyfile(card, committed)
        refreshed.append(committed)
    print(f"exported to {args.out}/, refreshed {len(refreshed)} files")
    return 0


if __name__ == "__main__":
    sys.exit(main())
