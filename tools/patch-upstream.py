#!/usr/bin/env python3
"""Which of arm64-patch/patches/ RenkuOS/Source's main no longer needs.

The build applies the patches to one pinned commit (HAIKU_TREE_GIT_REF in
build-renku-arm64-iso.sh; tests/patches-apply.sh checks that). Upstream
moves on meanwhile, and takes over some of what the patches do -- 0017,
0026, 0031 and 0032 were retired that way, each noticed only when the pin
moved. This applies the patches, in order, to upstream's current main
instead, and sorts each one:

    applies     applies as it is (and is applied, for the patches after it)
    upstream    every change it makes is in main already: it reverse-applies,
                or each of its hunks does -- retire it
    partly      some hunks are in main already, the rest apply (those are
                applied); trim it when the pin moves
    conflicts   at least one hunk neither applies nor is in main (the hunks
                that apply are applied); rework it when the pin moves.
                "after NNNN" when an earlier patch already failed in the
                same file -- likely a knock-on, not its own conflict

and reports, for each patch arm64-patch/upstream-prs.tsv says was sent
upstream, that pull request's state: a merged one means its patch (or the
part of it the PR covers) should go.

    tools/patch-upstream.py [--ref main] [--tree DIR] [--patches DIR] [--markdown]

Exits 1 when there is something to do now: a patch is wholly upstream, a
PR on the list was merged, or the list names a patch that does not exist.
A patch that conflicts with main or is partly there is reported, not a
failure: it only matters when the pin moves (tests/patches-apply.sh, with
HAIKU_TREE_GIT_REF=main, is the check to run then). 2 on an error of its
own (no network, ...).

GH_TOKEN or GITHUB_TOKEN, if set, is used for the GitHub API (the PR
states); without one, the unauthenticated rate limit applies.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PATCHES = os.path.join(ROOT, "arm64-patch", "patches")
PRS = os.path.join(ROOT, "arm64-patch", "upstream-prs.tsv")
BUILD = os.path.join(ROOT, "build-renku-arm64-iso.sh")
REPO = "RenkuOS/Source"


def default_url():
	with open(BUILD) as f:
		m = re.search(r'^HAIKU_TREE_GIT_URL="\$\{HAIKU_TREE_GIT_URL:-(.*)\}"$', f.read(), re.M)
	return m.group(1) if m else "https://github.com/RenkuOS/Source.git"


def git(tree, *args, check=True, input=None):
	r = subprocess.run(["git", "-C", tree, *args], input=input,
		capture_output=True, text=input is None or isinstance(input, str))
	if check and r.returncode != 0:
		err = r.stderr if isinstance(r.stderr, str) else r.stderr.decode(errors="replace")
		print("patch-upstream: git %s: %s" % (" ".join(args), err.strip()), file=sys.stderr)
		sys.exit(2)
	return r


def checkout(tree, url, ref):
	if not os.path.isdir(os.path.join(tree, ".git")):
		git(tree, "init", "-q")
		git(tree, "remote", "add", "origin", url)
	git(tree, "fetch", "-q", "--depth", "1", "origin", ref)
	git(tree, "checkout", "-q", "--force", "--detach", "FETCH_HEAD")
	git(tree, "reset", "-q", "--hard", "FETCH_HEAD")
	git(tree, "clean", "-qfdx")
	return git(tree, "log", "-1", "--format=%H%x09%cs%x09%s").stdout.strip().split("\t", 2)


# A patch file split into units git apply takes on their own: one per hunk,
# with its file's header in front; a file diff with no hunks (binary, a
# rename, a mode change) is one unit.
def units(data):
	text = data.decode("utf-8", errors="surrogateescape")
	files = re.split(r"(?m)^(?=diff --git )", text)
	out = []
	for f in files[1:]:
		path = re.match(r"diff --git a/(\S+) b/(\S+)", f).group(2)
		# a patch's trailing "-- \n2.x" signature belongs to no hunk
		f = re.sub(r"(?m)^-- \n[\s\S]*\Z", "", f)
		if "GIT binary patch" in f or "\n@@ " not in f:
			out.append((path, f))
			continue
		head, _, body = f.partition("\n@@ ")
		hunks = ("@@ " + body).split("\n@@ ")
		for i, h in enumerate(hunks):
			h = h if i == 0 else "@@ " + h
			out.append((path, head + "\n" + h.rstrip("\n") + "\n"))
	return out


def apply(tree, patch, *flags):
	if isinstance(patch, str):
		patch = patch.encode("utf-8", errors="surrogateescape")
	return git(tree, "apply", "--whitespace=nowarn", *flags, "-", check=False, input=patch).returncode == 0


def classify(tree, patches):
	results = []
	failed_files = {}	# path -> first patch that failed there
	for name in sorted(os.listdir(patches)):
		if not name.endswith(".patch"):
			continue
		with open(os.path.join(patches, name), "rb") as f:
			data = f.read()
		num = name[:4]
		us = units(data)
		r = {"patch": name[:-6], "hunks": len(us), "new": 0, "present": 0, "conflict": 0,
			"files": [], "after": []}
		if apply(tree, data, "--check"):
			apply(tree, data)
			r["status"] = "applies"
			r["new"] = len(us)
		elif apply(tree, data, "--reverse", "--check"):
			r["status"] = "upstream"
			r["present"] = len(us)
		else:
			for path, u in us:
				if apply(tree, u, "--check"):
					apply(tree, u)
					r["new"] += 1
				elif apply(tree, u, "--reverse", "--check"):
					r["present"] += 1
				else:
					r["conflict"] += 1
					if path not in r["files"]:
						r["files"].append(path)
			if r["conflict"]:
				r["status"] = "conflicts"
				for p in r["files"]:
					if p in failed_files and failed_files[p] not in r["after"]:
						r["after"].append(failed_files[p])
				for p in r["files"]:
					failed_files.setdefault(p, num)
			elif r["new"]:
				r["status"] = "partly"
			else:
				r["status"] = "upstream"
		results.append(r)
	return results


def read_prs():
	prs = []
	with open(PRS) as f:
		for line in f:
			line = line.rstrip("\n")
			if not line or line.startswith("#"):
				continue
			cols = line.split("\t")
			prs.append({"patch": cols[0], "pr": int(cols[1]), "what": cols[2] if len(cols) > 2 else ""})
	return prs


def pr_state(number):
	req = urllib.request.Request("https://api.github.com/repos/%s/pulls/%d" % (REPO, number),
		headers={"Accept": "application/vnd.github+json", "User-Agent": "patch-upstream"})
	token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
	if token:
		req.add_header("Authorization", "Bearer " + token)
	try:
		with urllib.request.urlopen(req, timeout=30) as resp:
			pr = json.load(resp)
	except Exception as e:
		return {"state": "unknown (%s)" % e, "title": "", "merged_at": None}
	state = "merged" if pr.get("merged_at") else pr["state"]
	return {"state": state, "title": pr.get("title", ""), "merged_at": pr.get("merged_at")}


LABEL = {"applies": "applies", "upstream": "**upstream**", "partly": "partly upstream",
	"conflicts": "conflicts"}


def report(base, results, prs, markdown, check_prs=True):
	patches = {r["patch"]: r for r in results}
	by_num = {r["patch"][:4]: r for r in results}
	for p in prs:
		p["result"] = patches.get(p["patch"])
	actions = []
	for r in results:
		if r["status"] == "upstream":
			actions.append("%s: every change it makes is in upstream main -- retire it" % r["patch"])
	for p in prs:
		if p["result"] is None and check_prs:
			actions.append("upstream-prs.tsv: no patch %s (retired? take its line out)" % p["patch"])
		elif p["result"] is not None and p["state"] == "merged":
			actions.append("%s: %s#%d (%s) was merged -- retire %s" % (p["patch"], REPO, p["pr"],
				p["title"], "the part it covers (%s)" % p["what"] if p["what"] else "it"))

	count = {}
	for r in results:
		count[r["status"]] = count.get(r["status"], 0) + 1
	summary = ", ".join("%d %s" % (count[s], s) for s in LABEL if s in count)
	out = []
	if markdown:
		out.append("## Patches against upstream main")
		out.append("")
		out.append("`%s` (%s, %s) -- %d patches: %s." % (base[0][:10], base[1], base[2],
			len(results), summary))
		out.append("")
		if actions:
			out.append("**To do now:**")
			out.append("")
			out += ["- " + a for a in actions]
		else:
			out.append("Nothing to do now: no patch is wholly upstream and no listed PR was merged.")
		out.append("")
		out.append("### Upstream pull requests (`arm64-patch/upstream-prs.tsv`)")
		out.append("")
		out.append("| Patch | PR | State | Covers | Patch against main |")
		out.append("| --- | --- | --- | --- | --- |")
		for p in prs:
			st = LABEL[p["result"]["status"]] if p["result"] else "*(no such patch)*"
			out.append("| `%s` | [#%d](https://github.com/%s/pull/%d) %s | %s | %s | %s |" % (
				p["patch"], p["pr"], REPO, p["pr"], p["title"].replace("|", "\\|"),
				"**merged**" if p["state"] == "merged" else p["state"], p["what"] or "all of it", st))
		out.append("")
		notable = [r for r in results if r["status"] != "applies"]
		out.append("### Patches that do not simply apply")
		out.append("")
		if notable:
			out.append("| Patch | Against main | Hunks new / in main / conflicting | Conflicting files |")
			out.append("| --- | --- | --- | --- |")
			for r in notable:
				st = LABEL[r["status"]]
				if r["after"]:
					st += " (after %s)" % ", ".join(r["after"])
				out.append("| `%s` | %s | %d / %d / %d | %s |" % (r["patch"], st, r["new"],
					r["present"], r["conflict"], "<br>".join("`%s`" % f for f in r["files"])))
		else:
			out.append("None: all %d apply to main as they are." % len(results))
		out.append("")
	else:
		print("upstream main %s (%s, %s): %s" % (base[0][:10], base[1], base[2], summary))
		for r in results:
			extra = ""
			if r["status"] != "applies":
				extra = "  hunks new/in main/conflicting %d/%d/%d" % (r["new"], r["present"], r["conflict"])
				if r["after"]:
					extra += "  after " + ",".join(r["after"])
				if r["files"]:
					extra += "  " + " ".join(r["files"])
			print("%-10s %s%s" % (r["status"], r["patch"], extra))
		for p in prs:
			print("PR #%-5d %-7s %s (%s)" % (p["pr"], p["state"], p["patch"], p["what"] or "all of it"))
		for a in actions:
			print("TODO " + a)
	if out:
		print("\n".join(out))
	return actions


def main():
	ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
	ap.add_argument("--ref", default="main", help="upstream branch, tag or commit (default main)")
	ap.add_argument("--url", default=os.environ.get("HAIKU_TREE_GIT_URL") or default_url())
	ap.add_argument("--tree", help="checkout to use (reused if a clone; it is reset)")
	ap.add_argument("--patches", default=PATCHES, help="patch directory (default arm64-patch/patches)")
	ap.add_argument("--markdown", action="store_true", help="a Markdown report (for a job summary)")
	a = ap.parse_args()

	tmp = None
	tree = a.tree
	if not tree:
		tmp = tempfile.TemporaryDirectory()
		tree = tmp.name
	os.makedirs(tree, exist_ok=True)
	try:
		base = checkout(tree, a.url, a.ref)
		results = classify(tree, a.patches)
	finally:
		if tmp:
			tmp.cleanup()
	prs = read_prs()
	for p in prs:
		p.update(pr_state(p["pr"]))
	actions = report(base, results, prs, a.markdown, check_prs=a.patches == PATCHES)
	if any(p["state"].startswith("unknown") for p in prs):
		print("patch-upstream: could not read some PR states", file=sys.stderr)
		return 2
	return 1 if actions else 0


if __name__ == "__main__":
	sys.exit(main())
