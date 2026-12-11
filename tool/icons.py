#!/usr/bin/env python3
"""`moon run app:icons`: every platform's app icon, from resources/icon.svg.

Also the tray icons (lib/tray.dart): the mark alone, black on clear, as the
macOS menu bar's template image, and the tile for Windows' notification area.
Debug builds show each with the ribbon.

Also the podcast apps' icons for the "Listen in…" menu, from
resources/podcast_apps/*.svg (taken from listenbox.app), as asset PNGs.

Also the web app's (packages/desktop/web/): the favicon, the tile alone, edge
to edge; the manifest's icons as the desktop apps' are; and its maskable
ones, which iOS takes for the home screen too, full-bleed as iOS's is.

Release and profile builds get the icon as it is; debug builds get it with a
red DEBUG ribbon across the top-right corner, like Flutter's debug banner, so
a dev build is never mistaken for the installed app. iOS gets the release
icon only, full-bleed and opaque.

macOS only: Google Chrome renders the SVG (headless), sips resizes it. The
outputs are committed, so building needs neither.
"""
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "packages" / "desktop"
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"


def ribbon(height: int, font: int, spacing: int) -> str:
    """Flutter's debug banner: Color(0xA0B71C1C) over the icon, white bold text."""
    return f"""<g clip-path="url(#tile)"><g transform="rotate(45 724 300)">
<rect x="224" y="{300 - height // 2}" width="1000" height="{height}" fill="#B71C1C"/>
<text x="724" y="300" dominant-baseline="central" text-anchor="middle"
 font-family="Helvetica Neue, Helvetica, Arial, sans-serif" font-weight="800"
 font-size="{font}" letter-spacing="{spacing}" fill="#fff">DEBUG</text></g></g>"""


RIBBON = ribbon(140, 92, 8)

# As wide as the mark leaves room for, so it reads at the tray's 16-18 points.
TRAY_RIBBON = ribbon(190, 136, 4)


def menu_bar_debug(mark: str) -> tuple[str, str]:
    """The menu bar's debug icon in two layers: the mark, and the ribbon over it.

    The menu bar tints only a template, which has no colour: the mark is one,
    cut back from where the ribbon goes, and the ribbon is drawn on top of it
    (lib/tray_ribbon.dart).
    """
    def band(height: int, fill: str) -> str:
        return f'<rect x="-71" y="{71 - height / 2}" width="400" height="{height}" fill="{fill}" transform="rotate(45 129 71)"/>'
    head = '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="38 38 124 124">'
    return (f'{head}<mask id="cut"><rect x="38" y="38" width="124" height="124" fill="#fff"/>{band(40, "#000")}</mask>'
            f'<g mask="url(#cut)">{mark.replace("#fff", "#000")}</g></svg>',
            f'{head}{band(30, "#D32F2F")}'
            '<text x="129" y="71" transform="rotate(45 129 71)" dominant-baseline="central" text-anchor="middle"'
            ' font-family="Helvetica Neue, Helvetica, Arial, sans-serif" font-weight="800" font-size="24"'
            ' letter-spacing="1" fill="#fff">DEBUG</text></svg>')


def debug_svg(svg: str, banner: str = RIBBON) -> str:
    """The icon with the ribbon, clipped to the icon's tile (its first path)."""
    tile = re.search(r'<path d="([^"]+)"', svg)
    if not tile:
        sys.exit("icon.svg: expected its first <path> to be the tile")
    head, body = re.match(r"(<svg[^>]*>)(.*)</svg>\s*$", svg, re.S).groups()
    clip = f'<defs><clipPath id="tile"><path d="{tile.group(1)}"/></clipPath></defs>'
    return f"{head}{clip}{body}{banner}</svg>\n"


def render(svg: str, out: Path, work: Path) -> None:
    source = work / f"{out.stem}.svg"
    source.write_text(svg)
    subprocess.run(
        [CHROME, "--headless", "--disable-gpu", "--hide-scrollbars",
         "--default-background-color=00000000", "--window-size=1024,1024",
         f"--screenshot={out}", source.as_uri()],
        check=True, capture_output=True,
    )


def resize(master: Path, size: int, out: Path) -> None:
    out.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy(master, out)
    if size != 1024:
        subprocess.run(["sips", "-z", str(size), str(size), str(out)], check=True, capture_output=True)


def ico(master: Path, out: Path, work: Path) -> None:
    """A Windows .ico of PNG entries (Vista and later)."""
    images = []
    for size in (16, 24, 32, 48, 64, 128, 256):
        png = work / f"{out.stem}-{size}.png"
        resize(master, size, png)
        images.append((size, png.read_bytes()))
    header = struct.pack("<HHH", 0, 1, len(images))
    offset = len(header) + 16 * len(images)
    entries, data = b"", b""
    for size, png in images:
        entries += struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(png), offset + len(data))
        data += png
    out.write_bytes(header + entries + data)


def sized(svg: str, px: int = 1024) -> str:
    """[svg] drawn at px × px, whatever its root says."""
    head = re.match(r"<svg[^>]*>", svg).group(0)
    bare = re.sub(r'\s(width|height)="[^"]*"', "", head)
    return svg.replace(head, bare.replace("<svg", f'<svg width="{px}" height="{px}"', 1), 1)


def podcast_app_icons(work: Path) -> None:
    """Menu icons, 24 logical pixels, at 1x, 2x and 3x (lib/podcast_apps.dart)."""
    assets = APP / "assets" / "podcast_apps"
    for source in sorted((ROOT / "resources" / "podcast_apps").glob("*.svg")):
        master = work / f"app-{source.stem}.png"
        render(sized(source.read_text()), master, work)
        for scale, folder in ((1, assets), (2, assets / "2.0x"), (3, assets / "3.0x")):
            resize(master, 24 * scale, folder / f"{source.stem}.png")


def tray_icons(svg: str, work: Path) -> None:
    """The tray's icons, as assets (lib/tray.dart)."""
    tray = APP / "assets" / "tray"
    # The mark: icon.svg's group over the tile, in its own 200-unit space.
    mark = re.search(r'<g transform="[^"]*">(.*?)</g>', svg, re.S).group(1)
    template = ('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="38 38 124 124">'
                + mark.replace("#fff", "#000") + "</svg>")
    master = work / "tray-template.png"
    render(template, master, work)
    # 18pt in the menu bar, drawn at 2x.
    resize(master, 36, tray / "template.png")
    tile = work / "tray-tile.png"
    render(svg, tile, work)
    resize(tile, 32, tray / "tile.png")

    tile = work / "tray-tile-debug.png"
    render(debug_svg(svg, TRAY_RIBBON), tile, work)
    resize(tile, 32, tray / "tile_debug.png")
    for name, layer in zip(("template_debug", "ribbon"), menu_bar_debug(mark)):
        master = work / f"tray-{name}.png"
        render(layer, master, work)
        resize(master, 36, tray / f"{name}.png")


def full_bleed(svg: str) -> str:
    """The icon filling the square: the tile's colour edge to edge, with the
    mark scaled up by as much as the tile is."""
    fill = re.search(r'<path d="[^"]+" fill="([^"]+)"', svg).group(1)
    mark = re.search(r'<g transform="[^"]*">.*?</g>', svg, re.S).group(0)
    full = re.sub(r'translate\(100 100\) scale\(4\.12\)', "scale(5.12)", mark)
    if full == mark:
        sys.exit("icon.svg: expected the mark's group at translate(100 100) scale(4.12)")
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">'
            f'<rect width="1024" height="1024" fill="{fill}"/>{full}</svg>')


def web_icons(svg: str, work: Path) -> None:
    """The web app's icons (packages/desktop/web/index.html, manifest.json).

    The favicon is the tile alone, edge to edge, as a tab has no room for the
    desktop icon's margin. The manifest's plain icons are the desktop apps',
    for an installed app's dock or taskbar. Its maskable ones are full-bleed:
    the mark stays inside the safe circle any mask leaves, and iOS, which
    rounds the corners itself and blackens what is clear, takes the 192 px one
    as the home screen's icon (apple-touch-icon).
    """
    web = APP / "web"
    head = re.match(r"<svg[^>]*>", svg).group(0)
    tile = svg.replace(head, re.sub(r'viewBox="[^"]*"', 'viewBox="100 100 824 824"', head), 1)
    master = work / "web-favicon.png"
    render(tile, master, work)
    resize(master, 64, web / "favicon.png")

    master = work / "web.png"
    render(svg, master, work)
    for size in (192, 512):
        resize(master, size, web / "icons" / f"Icon-{size}.png")

    master = work / "web-maskable.png"
    render(full_bleed(svg), master, work)
    for size in (192, 512):
        resize(master, size, web / "icons" / f"Icon-maskable-{size}.png")


def ios_icon(svg: str, work: Path) -> None:
    """iOS: one 1024 px icon, which Xcode sizes for every device.

    iOS rounds the corners itself, so the icon fills the square (full_bleed).
    App Store Connect rejects an icon with an alpha channel, so the PNG goes
    through JPEG, which has none, at the best quality.
    """
    master = work / "ios.png"
    render(full_bleed(svg), master, work)
    flat = work / "ios.jpg"
    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "best", str(master), "--out", str(flat)],
                   check=True, capture_output=True)
    catalog = APP / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    shutil.rmtree(catalog)
    catalog.mkdir()
    subprocess.run(["sips", "-s", "format", "png", str(flat), "--out", str(catalog / "icon.png")],
                   check=True, capture_output=True)
    (catalog / "Contents.json").write_text(
        '{\n  "images" : [\n    {\n      "filename" : "icon.png",\n      "idiom" : "universal",\n'
        '      "platform" : "ios",\n      "size" : "1024x1024"\n    }\n  ],\n'
        '  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n')


def main() -> None:
    svg = (ROOT / "resources" / "icon.svg").read_text()
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        ios_icon(svg, work)
        web_icons(svg, work)
        for variant, text in (("release", svg), ("debug", debug_svg(svg))):
            master = work / f"{variant}.png"
            render(text, master, work)
            debug = variant == "debug"

            # macOS: an asset catalog per variant; the Debug configuration
            # compiles AppIconDebug (Runner.xcodeproj).
            catalog = APP / "macos/Runner/Assets.xcassets" / ("AppIconDebug.appiconset" if debug else "AppIcon.appiconset")
            catalog.mkdir(parents=True, exist_ok=True)
            shutil.copy(APP / "macos/Runner/Assets.xcassets/AppIcon.appiconset/Contents.json", catalog / "Contents.json") if debug else None
            for size in (16, 32, 64, 128, 256, 512, 1024):
                resize(master, size, catalog / f"app_icon_{size}.png")

            # Android: the debug source set overrides main's launcher icon.
            res = APP / "android/app/src" / ("debug" if debug else "main") / "res"
            for density, size in (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)):
                resize(master, size, res / f"mipmap-{density}" / "ic_launcher.png")

            # Windows: Runner.rc picks app_icon_debug.ico when _DEBUG is defined.
            ico(master, APP / "windows/runner/resources" / ("app_icon_debug.ico" if debug else "app_icon.ico"), work)

            # Linux: the runner sets the window icon from the bundle's data/.
            resize(master, 256, APP / "linux/runner/resources" / ("app_icon_debug.png" if debug else "app_icon.png"))
        podcast_app_icons(work)
        tray_icons(svg, work)
    print("icons written")


if __name__ == "__main__":
    main()
