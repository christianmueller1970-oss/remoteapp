#!/usr/bin/env python3
"""Pflegt den Appcast (Update-Liste für Sparkle) im Release-Repo.

  appcast.py add <appcast.xml> --version 0.2.0 --build 57 --url <zip-url> \
                 --signature <edSignature> --length <bytes> --min-system 26.0
  appcast.py promote <appcast.xml> --build 57
  appcast.py list <appcast.xml>

Neue Einträge tragen den Kanal «beta» (Vorabversion). «promote» entfernt den Kanal:
erst dann erhalten ihn Macs, die keine Vorabversionen laden.
"""
import argparse
import re
import sys
from email.utils import formatdate
from xml.sax.saxutils import escape, quoteattr

CHANNEL = "beta"
EMPTY = """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>RemoteApp</title>
  </channel>
</rss>
"""
ITEM = re.compile(r"[ \t]*<item>.*?</item>\n", re.S)
CHANNEL_LINE = re.compile(r"[ \t]*<sparkle:channel>[^<]*</sparkle:channel>\n")


def build_of(item):
    match = re.search(r"<sparkle:version>(\d+)</sparkle:version>", item)
    return int(match.group(1)) if match else None


def items(text):
    return [m.group(0) for m in ITEM.finditer(text)]


def add(text, version, build, url, signature, length, min_system):
    if not url.startswith("https://"):
        raise SystemExit("Die Download-Adresse muss mit https:// beginnen.")
    builds = [b for b in map(build_of, items(text)) if b is not None]
    if builds and build <= max(builds):
        raise SystemExit(f"Build {build} ist nicht höher als der höchste vorhandene ({max(builds)}).")
    item = (
        "    <item>\n"
        f"      <title>{escape(version)}</title>\n"
        f"      <pubDate>{formatdate(usegmt=True)}</pubDate>\n"
        f"      <sparkle:version>{build}</sparkle:version>\n"
        f"      <sparkle:shortVersionString>{escape(version)}</sparkle:shortVersionString>\n"
        f"      <sparkle:minimumSystemVersion>{escape(min_system)}</sparkle:minimumSystemVersion>\n"
        f"      <sparkle:channel>{CHANNEL}</sparkle:channel>\n"
        f"      <enclosure url={quoteattr(url)} sparkle:edSignature={quoteattr(signature)} "
        f'length="{length}" type="application/octet-stream"/>\n'
        "    </item>\n"
    )
    marker = "  </channel>"
    if text.count(marker) != 1:
        raise SystemExit("Appcast hat nicht genau ein </channel>.")
    return text.replace(marker, item + marker)


def promote(text, build):
    found = [i for i in items(text) if build_of(i) == build]
    if len(found) != 1:
        raise SystemExit(f"Build {build} kommt {len(found)}-mal im Appcast vor, erwartet: genau einmal.")
    item = found[0]
    if not CHANNEL_LINE.search(item):
        raise SystemExit(f"Build {build} ist bereits freigegeben.")
    return text.replace(item, CHANNEL_LINE.sub("", item))


def listing(text):
    lines = []
    for item in items(text):
        version = re.search(r"<sparkle:shortVersionString>([^<]*)<", item)
        stage = "Vorabversion" if CHANNEL_LINE.search(item) else "freigegeben"
        lines.append(f"Build {build_of(item)}  Version {version.group(1) if version else '?'}  {stage}")
    return "\n".join(lines) or "Keine Einträge."


def main():
    parser = argparse.ArgumentParser(description="Appcast pflegen")
    commands = parser.add_subparsers(dest="command", required=True)
    a = commands.add_parser("add")
    a.add_argument("file")
    a.add_argument("--version", required=True)
    a.add_argument("--build", required=True, type=int)
    a.add_argument("--url", required=True)
    a.add_argument("--signature", required=True)
    a.add_argument("--length", required=True, type=int)
    a.add_argument("--min-system", required=True)
    p = commands.add_parser("promote")
    p.add_argument("file")
    p.add_argument("--build", required=True, type=int)
    l = commands.add_parser("list")
    l.add_argument("file")
    commands.add_parser("empty")
    args = parser.parse_args()

    if args.command == "empty":
        sys.stdout.write(EMPTY)
        return
    with open(args.file, encoding="utf-8") as handle:
        text = handle.read()
    if args.command == "list":
        print(listing(text))
        return
    if args.command == "add":
        text = add(text, args.version, args.build, args.url, args.signature, args.length, args.min_system)
    else:
        text = promote(text, args.build)
    with open(args.file, "w", encoding="utf-8") as handle:
        handle.write(text)


if __name__ == "__main__":
    main()
