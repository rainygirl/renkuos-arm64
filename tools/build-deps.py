#!/usr/bin/env python3
"""Keeps copies of the packages the build downloads, and checks they last.

build-renku-arm64-iso.sh downloads packages it does not build: HaikuPorts'
bootstrap packages, RenkuPorts' WebKit, R Chromium. Their servers keep only
what they currently publish -- R Chromium's revision 31 disappeared the day a
32 came out, and the build stopped there. The build therefore lists every
external package it used (external-packages.tsv in its work directory:
file name, SHA-256, where it came from, where it is now), and falls back to
the copies kept here, as assets of this repository's `build-deps` release (a
prerelease, so never the "latest" release qemu-renkuos.sh downloads).

    build-deps.py archive <external-packages.tsv>
        Uploads the packages the release does not have yet, and the list
        itself. Run by the Build ISO workflow after a build.
    build-deps.py check
        For every package on the list: is it still where the build gets it
        from, and is there a copy? Fails if one is gone from both -- the next
        build would fail on it. Run every day by the Build dependencies
        workflow.

Needs GITHUB_TOKEN (contents: write for archive) and GITHUB_REPOSITORY.
"""

import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

TAG = "build-deps"
LIST = "external-packages.tsv"
API = "https://api.github.com"


def asset_name(name):
	# GitHub stores "~" in an asset's name as "." (HaikuPorts versions have
	# one, e.g. cdrtools-3.02~a09); the build asks for the same name
	return name.replace("~", ".")


def repo():
	return os.environ.get("GITHUB_REPOSITORY", "rainygirl/renkuos-arm64")


def request(method, url, data=None, headers=None, token=True):
	h = {"Accept": "application/vnd.github+json", "User-Agent": "renku-build-deps"}
	if token and os.environ.get("GITHUB_TOKEN"):
		h["Authorization"] = "Bearer " + os.environ["GITHUB_TOKEN"]
	h.update(headers or {})
	# GitHub's API answers 502/503 now and then: try again, a few times
	for attempt in range(5):
		req = urllib.request.Request(url, data=data, method=method, headers=h)
		try:
			with urllib.request.urlopen(req, timeout=600) as resp:
				body = resp.read()
				return json.loads(body) if body and "json" in resp.headers.get("Content-Type", "") else body
		except urllib.error.HTTPError as e:
			# (a DELETE whose answer was lost may have been done: gone is done)
			if attempt > 0 and method == "DELETE" and e.code == 404:
				return b""
			if e.code < 500 or attempt == 4:
				raise
		except (urllib.error.URLError, TimeoutError, ConnectionError):
			if attempt == 4:
				raise
		print(f"build-deps: {method} {url.split('?')[0]}: trying again", file=sys.stderr)
		time.sleep(10 * (attempt + 1))


def release(create):
	try:
		return request("GET", f"{API}/repos/{repo()}/releases/tags/{TAG}")
	except urllib.error.HTTPError as e:
		if e.code != 404 or not create:
			raise
	body = {
		"tag_name": TAG,
		"name": "Build dependencies",
		"body": "Copies of the packages build-renku-arm64-iso.sh downloads, kept "
			"in case their servers stop publishing them (tools/build-deps.py). "
			"Not a RenkuOS release.",
		"prerelease": True,
		"make_latest": "false",
	}
	return request("POST", f"{API}/repos/{repo()}/releases",
		json.dumps(body).encode(), {"Content-Type": "application/json"})


def assets(rel):
	found, page = {}, 1
	while True:
		batch = request("GET", f"{API}/repos/{repo()}/releases/{rel['id']}/assets?per_page=100&page={page}")
		for a in batch:
			found[a["name"]] = a
		if len(batch) < 100:
			return found
		page += 1


def upload(rel, path, name):
	url = rel["upload_url"].split("{", 1)[0] + "?name=" + urllib.parse.quote(name)
	with open(path, "rb") as f:
		data = f.read()
	request("POST", url, data, {"Content-Type": "application/octet-stream"})


def read_list(text):
	rows = []
	for line in text.splitlines():
		if not line.strip() or line.startswith("#"):
			continue
		name, sha, url, *rest = line.split("\t")
		rows.append({"name": name, "sha256": sha, "url": url, "path": rest[0] if rest else ""})
	return rows


def sha256(path):
	h = hashlib.sha256()
	with open(path, "rb") as f:
		while chunk := f.read(1 << 20):
			h.update(chunk)
	return h.hexdigest()


def archive(list_path):
	rows = read_list(open(list_path).read())
	rel = release(create=True)
	have = assets(rel)
	added = 0
	for row in rows:
		if asset_name(row["name"]) in have:
			continue
		if not row["path"] or not os.path.exists(row["path"]):
			print(f"::warning::{row['name']}: not on this machine, not archived")
			continue
		if sha256(row["path"]) != row["sha256"]:
			print(f"::warning::{row['name']}: SHA-256 differs from the list, not archived")
			continue
		upload(rel, row["path"], asset_name(row["name"]))
		print(f"archived {row['name']}")
		added += 1
	# the list itself, replaced
	if LIST in have:
		request("DELETE", f"{API}/repos/{repo()}/releases/assets/{have[LIST]['id']}")
	upload(rel, list_path, LIST)
	print(f"{added} package(s) archived, {len(rows)} on the list")


def reachable(url):
	# a one-byte range: some package servers answer HEAD differently
	try:
		req = urllib.request.Request(url, headers={"Range": "bytes=0-0", "User-Agent": "renku-build-deps"})
		with urllib.request.urlopen(req, timeout=60) as resp:
			return resp.status in (200, 206)
	except Exception:
		return False


def check():
	try:
		rel = release(create=False)
	except urllib.error.HTTPError as e:
		if e.code != 404:
			raise
		sys.exit(f"no {TAG} release yet -- run the Build ISO workflow once")
	have = assets(rel)
	if LIST not in have:
		sys.exit(f"no {LIST} in the {TAG} release yet -- run the Build ISO workflow once")
	rows = read_list(request("GET", have[LIST]["url"], headers={"Accept": "application/octet-stream"}).decode())
	gone, lost = [], []
	for row in rows:
		up = reachable(row["url"])
		kept = asset_name(row["name"]) in have
		if not up and kept:
			gone.append(row)
		elif not up:
			lost.append(row)
	summary = [f"## Build dependencies: {len(rows)} external packages", ""]
	if not gone and not lost:
		summary.append("All are still published where the build downloads them, and archived.")
	for row in gone:
		msg = f"{row['name']}: no longer at {row['url']} -- the build uses the copy in {TAG}"
		print(f"::warning::{msg}")
		summary.append("- " + msg)
	for row in lost:
		msg = f"{row['name']}: no longer at {row['url']}, and not archived -- the next build fails on it"
		print(f"::error::{msg}")
		summary.append("- **" + msg + "**")
	not_archived = [r["name"] for r in rows if asset_name(r["name"]) not in have]
	if not_archived:
		summary.append("")
		summary.append(f"Not archived yet ({len(not_archived)}): " + ", ".join(not_archived))
	text = "\n".join(summary) + "\n"
	print(text)
	if os.environ.get("GITHUB_STEP_SUMMARY"):
		with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as f:
			f.write(text)
	if lost:
		sys.exit(1)


if __name__ == "__main__":
	if len(sys.argv) == 3 and sys.argv[1] == "archive":
		archive(sys.argv[2])
	elif len(sys.argv) == 2 and sys.argv[1] == "check":
		check()
	else:
		sys.exit(__doc__)
