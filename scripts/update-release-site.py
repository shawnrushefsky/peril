#!/usr/bin/env python3
"""Update site/public/appcast.xml and site/public/index.html for a signed macOS release."""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
from email.utils import format_datetime
import html
from pathlib import Path
import re
import subprocess


def format_mb(size_bytes: int) -> str:
    mb = max(1, round(size_bytes / (1000 * 1000)))
    return f"{mb} MB"


def collect_git_changelog(current_tag: str | None = None) -> str:
    """Builds a clean bullet list of user-facing commits since the previous v* release tag."""
    try:
        tags_out = subprocess.check_output(
            ["git", "tag", "--list", "v*", "--sort=-v:refname"],
            text=True,
            stderr=subprocess.DEVNULL,
        ).splitlines()
    except Exception:
        tags_out = []

    prev_tag = None
    for tag in tags_out:
        t = tag.strip()
        if t and t != current_tag:
            prev_tag = t
            break

    rev_range = f"{prev_tag}..HEAD" if prev_tag else "HEAD~15..HEAD"
    try:
        commits = subprocess.check_output(
            ["git", "log", rev_range, "--no-merges", "--pretty=format:%s"],
            text=True,
            stderr=subprocess.DEVNULL,
        ).splitlines()
    except Exception:
        return ""

    ignore_prefixes = (
        "Release v",
        "Merge ",
        "Clean up whatisperil.tv",
        "Tighten remaining triplet",
        "Upgrade whatisperil.tv",
    )
    bullets = []
    for msg in commits:
        clean = msg.strip()
        if not clean or clean.startswith(ignore_prefixes):
            continue
        bullets.append(f"- {clean}")
    return "\n".join(bullets)


def format_inline_markdown(text: str) -> str:
    escaped = html.escape(text)
    escaped = re.sub(r"`([^`]+)`", r"<code>\1</code>", escaped)
    escaped = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", escaped)
    return escaped


def build_description_html(version: str, release_notes: str, release_page_url: str | None = None) -> str:
    style = (
        "        <style>\n"
        "          body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; font-size: 13px; line-height: 1.5; margin: 12px 16px; }\n"
        "          h2 { font-size: 16px; margin: 0 0 8px; }\n"
        "          h3 { font-size: 13.5px; margin: 12px 0 4px; }\n"
        "          ul { margin: 6px 0 10px; padding-left: 18px; }\n"
        "          li { margin: 4px 0; }\n"
        "          code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; padding: 1px 4px; border-radius: 4px; background: rgba(127,127,127,0.16); }\n"
        "          .footer-link { margin-top: 12px; font-size: 12px; opacity: 0.78; }\n"
        "          @media (prefers-color-scheme: dark) { body { color: #f2f2f7; } a { color: #ffd460; } }\n"
        "        </style>\n"
    )

    cleaned = release_notes.strip()
    body_parts = [f"        <h2>What's New in PERIL! v{html.escape(version)}</h2>"]

    if not cleaned:
        body_parts.append("        <p>Bug fixes and improvements for PERIL!.</p>")
    else:
        in_list = False
        for raw_line in cleaned.splitlines():
            line = raw_line.strip()
            if not line:
                if in_list:
                    body_parts.append("        </ul>")
                    in_list = False
                continue
            if line.startswith("##"):
                if in_list:
                    body_parts.append("        </ul>")
                    in_list = False
                heading = line.lstrip("#").strip()
                body_parts.append(f"        <h3>{format_inline_markdown(heading)}</h3>")
            elif re.match(r"^[-*•]\s+", line):
                if not in_list:
                    body_parts.append("        <ul>")
                    in_list = True
                item = re.sub(r"^[-*•]\s+", "", line)
                body_parts.append(f"          <li>{format_inline_markdown(item)}</li>")
            else:
                if in_list:
                    body_parts.append("        </ul>")
                    in_list = False
                body_parts.append(f"        <p>{format_inline_markdown(line)}</p>")
        if in_list:
            body_parts.append("        </ul>")

    if release_page_url:
        safe_url = html.escape(release_page_url, quote=True)
        body_parts.append(
            f'        <p class="footer-link"><a href="{safe_url}">View full release notes on GitHub</a></p>'
        )

    return style + "\n".join(body_parts)


def update_appcast(
    appcast_path: Path,
    version: str,
    build: str,
    dmg_url: str,
    length: int,
    ed_signature: str,
    release_notes: str,
    release_page_url: str | None = None,
) -> None:
    xml = appcast_path.read_text(encoding="utf-8")
    pub_date = format_datetime(datetime.now(timezone.utc))
    desc_html = build_description_html(version, release_notes, release_page_url=release_page_url)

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
    parser.add_argument("--dmg-url", default="", help="Direct HTTPS download URL for Peril.dmg")
    parser.add_argument("--length", type=int, default=0, help="Exact byte length of Peril.dmg")
    parser.add_argument("--ed-signature", default="", help="Sparkle 2 EdDSA base64 signature")
    parser.add_argument("--release-notes", default="", help="Optional plain-text/Markdown release notes")
    parser.add_argument("--release-notes-file", default="", help="Optional path to a Markdown release notes file")
    parser.add_argument("--release-page-url", default="", help="Optional GitHub release page link for Sparkle changelog")
    parser.add_argument("--write-notes-only", default="", help="Generate/resolve Markdown changelog to this path and exit")
    parser.add_argument("--appcast", default="site/public/appcast.xml")
    parser.add_argument("--index", default="site/public/index.html")
    args = parser.parse_args()

    version = args.version.lstrip("v")
    notes = args.release_notes.strip()
    if not notes and args.release_notes_file:
        p = Path(args.release_notes_file)
        if p.exists():
            notes = p.read_text(encoding="utf-8").strip()
    if not notes:
        notes = collect_git_changelog(current_tag=f"v{version}")

    if args.write_notes_only:
        out_path = Path(args.write_notes_only)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        resolved = notes if notes else f"- Signed & Apple-notarized Universal macOS update for PERIL! v{version}."
        out_path.write_text(resolved + "\n", encoding="utf-8")
        print(f"Wrote changelog to {out_path}")
        return

    if not args.dmg_url or not args.length or not args.ed_signature:
        raise SystemExit("--dmg-url, --length, and --ed-signature are required unless --write-notes-only is used.")

    update_appcast(
        Path(args.appcast),
        version=version,
        build=args.build,
        dmg_url=args.dmg_url,
        length=args.length,
        ed_signature=args.ed_signature,
        release_notes=notes,
        release_page_url=args.release_page_url or None,
    )
    update_index_html(Path(args.index), version=version, length=args.length)
    print(f"Updated {args.appcast} and {args.index} for v{version} (build {args.build}, {format_mb(args.length)}).")


if __name__ == "__main__":
    main()
