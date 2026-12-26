#!/usr/bin/env python3
"""Update site/public/appcast.xml and site/public/index.html for a signed macOS release."""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
from email.utils import format_datetime
import html
import math
from pathlib import Path
import re


def format_mb(size_bytes: int) -> str:
    mb = max(1, round(size_bytes / (1000 * 1000)))
    return f"{mb} MB"


def build_description_html(version: str, release_notes: str) -> str:
    cleaned = release_notes.strip()
    if not cleaned:
        return (
            f"        <h2>PERIL! v{html.escape(version)}</h2>\n"
            "        <p>Signed &amp; Apple-notarized Universal macOS update for PERIL!.</p>"
        )

    lines = [line.strip() for line in cleaned.splitlines() if line.strip()]
    bullets = []
    for line in lines:
        item = re.sub(r"^[-*•]\s+", "", line)
        bullets.append(f"          <li>{html.escape(item)}</li>")
    return (
        f"        <h2>PERIL! v{html.escape(version)}</h2>\n"
        "        <ul>\n"
        + "\n".join(bullets)
        + "\n        </ul>"
    )


def update_appcast(
    appcast_path: Path,
    version: str,
    build: str,
    dmg_url: str,
    length: int,
    ed_signature: str,
    release_notes: str,
) -> None:
    xml = appcast_path.read_text(encoding="utf-8")
    pub_date = format_datetime(datetime.now(timezone.utc))
    desc_html = build_description_html(version, release_notes)

    new_item = (
        "    <item>\n"
        f"      <title>Version {html.escape(version)}</title>\n"
        f"      <pubDate>{pub_date}</pubDate>\n"
        f"      <sparkle:version>{html.escape(build)}</sparkle:version>\n"
        f"      <sparkle:shortVersionString>{html.escape(version)}</sparkle:shortVersionString>\n"
        "      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>\n"
        "      <description><![CDATA[\n"
        f"{desc_html}\n"
        "      ]]></description>\n"
        "      <enclosure\n"
        f'        url="{html.escape(dmg_url, quote=True)}"\n'
        f'        length="{length}"\n'
        '        type="application/octet-stream"\n'
        f'        sparkle:edSignature="{html.escape(ed_signature, quote=True)}"\n'
        "      />\n"
        "    </item>"
    )

    # Replace existing <item> for the same shortVersionString if re-running a release
    same_version_pattern = re.compile(
        r"    <item>\s*.*?<sparkle:shortVersionString>"
        + re.escape(version)
        + r"</sparkle:shortVersionString>.*?</item>\n?",
        re.DOTALL,
    )
    xml = same_version_pattern.sub("", xml)

    marker = "<language>en</language>"
    if marker not in xml:
        raise SystemExit(f"Could not find {marker!r} in {appcast_path}")

    updated = xml.replace(marker, f"{marker}\n{new_item}", 1)
    appcast_path.write_text(updated, encoding="utf-8")


def update_index_html(index_path: Path, version: str, length: int) -> None:
    content = index_path.read_text(encoding="utf-8")
    size_label = format_mb(length)

    content = re.sub(
        r"(<span data-release-version>)[^<]*(</span>)",
        rf"\g<1>v{version}\g<2>",
        content,
    )
    content = re.sub(
        r"(<span data-release-size>)[^<]*(</span>)",
        rf"\g<1>{size_label}\g<2>",
        content,
    )
    index_path.write_text(content, encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description="Update appcast.xml and index.html for a new Peril release.")
    parser.add_argument("--version", required=True, help="Semantic version without leading v (e.g. 1.0.1)")
    parser.add_argument("--build", required=True, help="Monotonically increasing CFBundleVersion integer (e.g. 2)")
    parser.add_argument("--dmg-url", required=True, help="Direct HTTPS download URL for Peril.dmg")
    parser.add_argument("--length", required=True, type=int, help="Exact byte length of Peril.dmg")
    parser.add_argument("--ed-signature", required=True, help="Sparkle 2 EdDSA base64 signature")
    parser.add_argument("--release-notes", default="", help="Optional plain-text release notes")
    parser.add_argument("--appcast", default="site/public/appcast.xml")
    parser.add_argument("--index", default="site/public/index.html")
    args = parser.parse_args()

    version = args.version.lstrip("v")
    update_appcast(
        Path(args.appcast),
        version=version,
        build=args.build,
        dmg_url=args.dmg_url,
        length=args.length,
        ed_signature=args.ed_signature,
        release_notes=args.release_notes,
    )
    update_index_html(Path(args.index), version=version, length=args.length)
    print(f"Updated {args.appcast} and {args.index} for v{version} (build {args.build}, {format_mb(args.length)}).")


if __name__ == "__main__":
    main()
