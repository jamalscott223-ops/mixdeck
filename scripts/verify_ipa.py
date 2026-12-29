#!/usr/bin/env python3
"""Check that an IPA is a complete Mixdeck build that AltStore can sign again.

Usage: python scripts/verify_ipa.py Mixdeck.ipa [--no-share] [--version 1.0.0] [--json out.json]

The full IPA must hold the share extension, with the App Group in both signatures.
With --no-share it must hold no extension and no App Group.
Exits 0 and prints a summary, or exits 1 with one line per problem.
"""
import argparse
import hashlib
import json
import os
import plistlib
import re
import struct
import sys
import zipfile

BUNDLE_ID = "app.mixdeck.player"
SHARE_ID = "app.mixdeck.player.share"
SHARE_PATH = "PlugIns/MixdeckShare.appex/"
APP_GROUP = "group.app.mixdeck.player"
GROUPS_KEY = "com.apple.security.application-groups"

MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
CPU_ARM64 = 0x0100000C
MH_EXECUTE = 2
LC_CODE_SIGNATURE = 0x1D
CS_SUPERBLOB = 0xFADE0CC0
CS_ENTITLEMENTS = 0xFADE7171
LC_VERSION_MIN_IPHONEOS = 0x25
LC_BUILD_VERSION = 0x32
PLATFORM_IOS = 2
PLATFORM_NAMES = {1: "macOS", 2: "iOS", 6: "Mac Catalyst", 7: "iOS Simulator"}

PROFILE_NAMES = re.compile(r"\.(mobileprovision|provisionprofile)$", re.I)
SECRET_NAMES = re.compile(
    r"(^\.env(\..+)?$|^\.netrc$|^\.npmrc$|^id_(rsa|dsa|ecdsa|ed25519)|"
    r"\.(p12|pfx|p8|pem|key|keychain|keychain-db|jks|xcconfig)$|"
    r"^(secrets?|credentials?|client_secret.*)\.(json|plist|ya?ml|txt)$)",
    re.I,
)
SECRET_TEXT = [
    ("Google API key", re.compile(rb"AIza[0-9A-Za-z_\-]{35}")),
    ("GitHub token", re.compile(rb"(gh[pousr]_[0-9A-Za-z]{36}|github_pat_[0-9A-Za-z_]{60,})")),
    ("private key", re.compile(rb"-----BEGIN [A-Z ]*PRIVATE KEY-----\s+[A-Za-z0-9+/=]{40}")),
]


class IpaError(Exception):
    """Carries every problem found, one string each."""

    def __init__(self, *problems):
        super().__init__("; ".join(problems))
        self.problems = list(problems)


def read_entitlements(blob):
    """Return the entitlements in a code signature, or {} if it has none."""
    magic, _, count = struct.unpack_from(">3I", blob)
    if magic != CS_SUPERBLOB:
        raise IpaError("has a damaged code signature")
    for i in range(min(count, 64)):
        offset = struct.unpack_from(">2I", blob, 12 + i * 8)[1]
        magic, length = struct.unpack_from(">2I", blob, offset)
        if magic == CS_ENTITLEMENTS:
            try:
                return plistlib.loads(blob[offset + 8 : offset + length])
            except Exception as error:
                raise IpaError(f"has unreadable entitlements: {error}") from None
    return {}


def read_macho(data):
    """Return {"signed", "entitlements"} for the arm64 iOS slice, or raise IpaError."""
    if len(data) < 32:
        raise IpaError("is too small to be a Mach-O file")
    start = 0
    if struct.unpack_from(">I", data)[0] == FAT_MAGIC:
        for i in range(min(struct.unpack_from(">I", data, 4)[0], 16)):
            cpu, _, offset, _, _ = struct.unpack_from(">5I", data, 8 + i * 20)
            if cpu == CPU_ARM64:
                start = offset
                break
        else:
            raise IpaError("has no arm64 slice")
    magic, cpu, _, filetype, ncmds = struct.unpack_from("<5I", data, start)
    if magic != MH_MAGIC_64:
        raise IpaError("is not a 64-bit Mach-O file")
    if cpu != CPU_ARM64:
        raise IpaError(f"is not arm64 (CPU type 0x{cpu:08x})")
    if filetype != MH_EXECUTE:
        raise IpaError(f"is not a main program (Mach-O type {filetype})")

    platform, signature, pos = None, None, start + 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<2I", data, pos)
        if size < 8:
            raise IpaError("has a damaged load command")
        if cmd == LC_BUILD_VERSION:
            platform = struct.unpack_from("<I", data, pos + 8)[0]
        elif cmd == LC_VERSION_MIN_IPHONEOS and platform is None:
            platform = PLATFORM_IOS
        elif cmd == LC_CODE_SIGNATURE:
            offset, length = struct.unpack_from("<2I", data, pos + 8)
            signature = data[start + offset : start + offset + length]
        pos += size
    if platform != PLATFORM_IOS:
        name = PLATFORM_NAMES.get(platform, f"unknown platform {platform}")
        raise IpaError(f"was built for {name}, not for iPhone (iOS)")
    return {
        "signed": signature is not None,
        "entitlements": read_entitlements(signature) if signature is not None else {},
    }


def check_bundle(ipa, root, label, expected_id, problems):
    """Check one .app or .appex, add what is wrong to problems and return its facts."""
    names = ipa.namelist()
    try:
        info = plistlib.loads(ipa.read(root + "Info.plist"))
    except KeyError:
        raise IpaError(f"{root}Info.plist is missing") from None
    except Exception as error:
        raise IpaError(f"{root}Info.plist cannot be read: {error}") from None
    if not isinstance(info, dict):
        raise IpaError(f"{root}Info.plist is not a dictionary")

    def text(key, meaning):
        value = info.get(key)
        if not isinstance(value, str) or not value.strip():
            problems.append(f"{label} Info.plist has no {meaning} ({key})")
            return ""
        if "$(" in value:
            problems.append(f"{label} Info.plist {key} was never filled in: {value}")
        return value

    facts = {
        "info": info,
        "id": text("CFBundleIdentifier", "bundle id"),
        "version": text("CFBundleShortVersionString", "version"),
        "build": text("CFBundleVersion", "build number"),
        "min_ios": text("MinimumOSVersion", "minimum iOS version"),
        "executable": text("CFBundleExecutable", "executable name"),
        "signed": False,
        "entitlements": {},
    }
    if facts["id"] and facts["id"] != expected_id:
        problems.append(f"{label} bundle id is {facts['id']}, expected {expected_id}")

    executable = root + facts["executable"]
    if facts["executable"] and executable not in names:
        problems.append(f"{label} executable {facts['executable']} is missing")
    elif facts["executable"]:
        entry = ipa.getinfo(executable)
        mode = entry.external_attr >> 16
        if entry.create_system == 3 and mode and not mode & 0o111:
            problems.append(f"{label} executable lost its executable permission when zipped")
        try:
            facts.update(read_macho(ipa.read(entry)))
        except IpaError as error:
            problems += [f"{label} executable {p}" for p in error.problems]
        except struct.error:
            problems.append(f"{label} executable is cut short")
    return facts


def app_groups(facts):
    groups = facts["entitlements"].get(GROUPS_KEY, [])
    return groups if isinstance(groups, list) else [groups]


def verify(path, expected_version=None, share=True):
    """Return a dict of facts about the IPA, or raise IpaError."""
    if not os.path.isfile(path):
        raise IpaError(f"file not found: {path}")
    if not zipfile.is_zipfile(path):
        raise IpaError("not a valid zip file, so not an IPA")

    problems = []
    with zipfile.ZipFile(path) as ipa:
        try:
            damaged = ipa.testzip()
        except Exception as error:  # zlib, struct and zipfile errors all mean the same here
            raise IpaError(f"the zip is damaged: {error}") from None
        if damaged:
            raise IpaError(f"the zip is damaged at {damaged}")

        names = ipa.namelist()
        for name in names:
            if name.startswith(("/", "\\")) or ".." in name.replace("\\", "/").split("/"):
                raise IpaError(f"unsafe path in the zip: {name}")

        apps = sorted({m.group(1) for m in (re.match(r"Payload/([^/]+\.app)/", n) for n in names) if m})
        if len(apps) != 1:
            found = ", ".join(apps) if apps else "none"
            raise IpaError(f"expected exactly one Payload/*.app, found {len(apps)} ({found})")
        root = f"Payload/{apps[0]}/"

        app = check_bundle(ipa, root, "app", BUNDLE_ID, problems)
        info, bundles = app["info"], [app]
        if expected_version and app["version"] and app["version"] != expected_version:
            problems.append(
                f"app version is {app['version']}, expected {expected_version} "
                "(set CFBundleShortVersionString to $(MARKETING_VERSION) in ios/project.yml)"
            )

        if root + "Assets.car" not in names:
            problems.append("no compiled icons: Assets.car is missing")
        elif not ipa.read(root + "Assets.car").startswith(b"BOMStore"):
            problems.append("Assets.car is not a compiled asset catalog")
        if not info.get("CFBundleIcons") and not info.get("CFBundleIcons~ipad"):
            problems.append("Info.plist names no app icon (CFBundleIcons)")

        found = {m.group(1) for m in (re.match(r"(.+?\.appex)(/|$)", n) for n in names) if m}
        allowed = {root + SHARE_PATH.rstrip("/")} if share else set()
        for extra in sorted(found - allowed):
            problems.append(f"unexpected app extension: {extra}")
        if share and not allowed <= found:
            problems.append(f"the share extension is missing: {SHARE_PATH} (use --no-share for that IPA)")
        elif share:
            extension = check_bundle(ipa, root + SHARE_PATH, "share extension", SHARE_ID, problems)
            bundles.append(extension)
            point = extension["info"].get("NSExtension")
            point = point.get("NSExtensionPointIdentifier") if isinstance(point, dict) else None
            if point != "com.apple.share-services":
                problems.append("share extension is not a share extension (NSExtensionPointIdentifier)")
            for key, meaning in (("version", "version"), ("build", "build number")):
                if extension[key] and app[key] and extension[key] != app[key]:
                    problems.append(
                        f"share extension {meaning} {extension[key]} differs from the app's {app[key]}"
                    )
        for bundle, label in zip(bundles, ("app", "share extension")):
            if share and APP_GROUP not in app_groups(bundle):
                problems.append(f"{label} signature does not carry the App Group {APP_GROUP}")
            elif not share and app_groups(bundle):
                problems.append(f"{label} still has an App Group, which --no-share must not have")

        for name in names:
            if name.endswith("/"):
                continue
            leaf = name.rsplit("/", 1)[-1]
            if PROFILE_NAMES.search(leaf):
                problems.append(f"embedded provisioning profile found: {name}")
            elif SECRET_NAMES.search(leaf):
                problems.append(f"file that looks like a secret: {name}")
            data = ipa.read(name)
            problems += [f"{label} found inside {name}" for label, rx in SECRET_TEXT if rx.search(data)]

    if problems:
        raise IpaError(*problems)

    with open(path, "rb") as file:
        sha256 = hashlib.file_digest(file, "sha256").hexdigest()
    return {
        "file": os.path.basename(path),
        "app": apps[0],
        "name": info.get("CFBundleDisplayName") or info.get("CFBundleName") or app["executable"],
        "bundleIdentifier": app["id"],
        "version": app["version"],
        "buildVersion": app["build"],
        "minOSVersion": app["min_ios"],
        "signed": app["signed"],
        "shareExtension": share,
        "entitlements": sorted({key for b in bundles for key in b["entitlements"]}),
        "privacy": {
            k: v for b in bundles for k, v in sorted(b["info"].items()) if k.endswith("UsageDescription")
        },
        "size": os.path.getsize(path),
        "sha256": sha256,
    }


def fail(error):
    for problem in error.problems:
        print(f"IPA check failed: {problem}", file=sys.stderr)
    return 1


def main(argv=None):
    parser = argparse.ArgumentParser(description="Check a Mixdeck IPA before release.")
    parser.add_argument("ipa")
    parser.add_argument("--version", help="fail unless the app has exactly this version")
    parser.add_argument("--no-share", action="store_true", help="expect no share extension")
    parser.add_argument("--json", help="also write the facts to this file")
    args = parser.parse_args(argv)
    try:
        facts = verify(args.ipa, args.version, share=not args.no_share)
    except IpaError as error:
        return fail(error)
    print(f"IPA OK      {facts['file']}")
    print(f"App         {facts['name']} ({facts['bundleIdentifier']})")
    print(f"Version     {facts['version']} (build {facts['buildVersion']})")
    print(f"Needs       iOS {facts['minOSVersion']} or later, arm64")
    print(f"Share       {'button included' if facts['shareExtension'] else 'no button'}")
    print(f"Signature   {'ad hoc or other' if facts['signed'] else 'none'} (AltStore signs it again)")
    print(f"Entitlement {', '.join(facts['entitlements']) or 'none'}")
    print(f"Size        {facts['size']:,} bytes")
    print(f"SHA-256     {facts['sha256']}")
    if args.json:
        with open(args.json, "w", encoding="utf-8") as file:
            json.dump(facts, file, indent=2)
    return 0


if __name__ == "__main__":
    sys.exit(main())
