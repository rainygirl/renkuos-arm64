#!/usr/bin/env python3
"""manifest.json for a release: what it is, from what, and its files.

    tools/release-manifest.py <tag> <channel> <run> <sha> <dir> <file>... > manifest.json

Next to SHA256SUMS (and signed through it): the build it came from (the
Build ISO run, the commit, RenkuOS/Source's commit), the patch set
(arm64-patch/patches, its first and last), the packages taken from other
people's servers (R Chromium's version, from 0042's repository list), and
each file with its size and SHA-256. A bug report (--report) or an update
can say exactly which build it is; the release's own file names stay as
they are (the launcher fetches renku-arm64-live-current.iso by that name).
"""

import datetime
import hashlib
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def source_ref():
    with open(os.path.join(ROOT, "build-renku-arm64-iso.sh")) as f:
        for line in f:
            m = re.match(r'HAIKU_TREE_GIT_REF="\$\{HAIKU_TREE_GIT_REF:-(.*)\}"$', line.strip())
            if m:
                return m.group(1)
    return None


def patches():
    names = sorted(n[:-len(".patch")] for n in os.listdir(os.path.join(ROOT, "arm64-patch", "patches"))
                   if n.endswith(".patch"))
    return {"count": len(names), "first": names[0] if names else None,
            "last": names[-1] if names else None, "names": names}


def rchromium():
    for name in os.listdir(os.path.join(ROOT, "arm64-patch", "patches")):
        if not name.startswith("0042-"):
            continue
        with open(os.path.join(ROOT, "arm64-patch", "patches", name), errors="replace") as f:
            for line in f:
                # (the repository list's line, as build-renku-arm64-iso.sh reads it)
                m = re.match(r"\+\s*(rchromium-[0-9]\S*)", line)
                if m:
                    return m.group(1)
    return None


def describe(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return {"name": os.path.basename(path), "size": os.path.getsize(path),
            "sha256": digest.hexdigest()}


def main(argv):
    if len(argv) < 6:
        print(__doc__.strip().splitlines()[2].strip(), file=sys.stderr)
        return 2
    tag, channel, run, sha, folder = argv[1:6]
    manifest = {
        "tag": tag,
        "channel": channel,
        "made": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "build": {"workflow": "Build ISO", "run": int(run) if run.isdigit() else run,
                  "commit": sha, "source": {"repository": "RenkuOS/Source", "commit": source_ref()}},
        "patches": patches(),
        "packages": {"rchromium": rchromium()},
        "files": [describe(os.path.join(folder, name)) for name in argv[6:]],
    }
    json.dump(manifest, sys.stdout, indent=1, ensure_ascii=False)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
