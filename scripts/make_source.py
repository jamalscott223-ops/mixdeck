#!/usr/bin/env python3
"""Write altstore-source.json for a verified Mixdeck IPA.

Usage:
  python scripts/make_source.py Mixdeck-1.0.0.ipa \
      --download-url https://github.com/OWNER/REPO/releases/download/v1.0.0/Mixdeck-1.0.0.ipa \
      --icon-url https://github.com/OWNER/REPO/releases/download/v1.0.0/icon.png \
      --website https://github.com/OWNER/REPO --developer OWNER

Format: https://faq.altstore.io/developers/make-a-source
AltStore refuses an app whose entitlements or privacy texts differ from this file,
so both are read from the IPA itself: entitlements from the app's and the share
extension's signatures, privacy texts from their Info.plist files.
"""
import argparse
import datetime
import json
import sys
from urllib.parse import urlsplit

from verify_ipa import IpaError, fail, verify

SUBTITLE = "YouTube music player with an optional Auto DJ"
DESCRIPTION = (
    "Mixdeck plays music through YouTube's official player, imports playlists from "
    "links and can plan a set for you with Auto DJ."
)


def https_url(value):
    parts = urlsplit(value)
    if parts.scheme != "https" or not parts.netloc:
        raise argparse.ArgumentTypeError(f"must be a full https:// address: {value}")
    return value


def iso_date(value):
    try:
        datetime.datetime.fromisoformat(value)
    except ValueError:
        raise argparse.ArgumentTypeError(f"must be an ISO 8601 date: {value}") from None
    return value


def build_source(facts, args):
    return {
        "name": "Mixdeck",
        "subtitle": SUBTITLE,
        "iconURL": args.icon_url,
        "website": args.website,
        "tintColor": args.tint,
        "apps": [
            {
                "name": facts["name"],
                "bundleIdentifier": facts["bundleIdentifier"],
                "developerName": args.developer,
                "subtitle": SUBTITLE,
                "localizedDescription": DESCRIPTION,
                "iconURL": args.icon_url,
                "tintColor": args.tint,
                "category": "entertainment",
                "versions": [
                    {
                        "version": facts["version"],
                        "buildVersion": facts["buildVersion"],
                        "date": args.date,
                        "localizedDescription": args.notes,
                        "downloadURL": args.download_url,
                        "size": facts["size"],
                        "minOSVersion": facts["minOSVersion"],
                    }
                ],
                "appPermissions": {
                    "entitlements": facts["entitlements"],
                    "privacy": facts["privacy"],
                },
            }
        ],
        "news": [],
    }


def main(argv=None):
    today = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    parser = argparse.ArgumentParser(description="Write altstore-source.json for a Mixdeck IPA.")
    parser.add_argument("ipa")
    parser.add_argument("--download-url", required=True, type=https_url, help="direct link to the IPA")
    parser.add_argument("--icon-url", required=True, type=https_url)
    parser.add_argument("--website", required=True, type=https_url)
    parser.add_argument("--developer", required=True, help="developer name shown in AltStore")
    parser.add_argument("--notes", default="See the release page for what changed.")
    parser.add_argument("--date", default=today, type=iso_date)
    parser.add_argument("--tint", default="#7C5CFF")
    parser.add_argument("--output", default="altstore-source.json")
    args = parser.parse_args(argv)

    try:
        facts = verify(args.ipa)
    except IpaError as error:
        return fail(error)
    if not urlsplit(args.download_url).path.endswith(".ipa"):
        print("--download-url must point straight at the .ipa file", file=sys.stderr)
        return 1
    with open(args.output, "w", encoding="utf-8", newline="\n") as file:
        json.dump(build_source(facts, args), file, indent=2, ensure_ascii=False)
        file.write("\n")
    print(f"Wrote {args.output} for {facts['name']} {facts['version']} ({facts['size']:,} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
