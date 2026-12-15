#!/usr/bin/env python3
"""Which end-to-end checks fail, and how often: every attempt (reruns
included) of the last Build ISO runs, from their logs.

    tools/ci-flaky.py [--runs N] [--workflow build.yml] [--repo OWNER/NAME]
                      [--markdown]

For each test job (boot-smoke, window-e2e): how many attempts ran, how many
failed, and in how many of those a rerun of the same commit then passed --
a failure that goes away by itself, which is what a flaky check looks like.
Then each FAIL line the tests printed (numbers taken out, so that "after 27s"
and "after 31s" count as one), with how often and where it last happened.

Uses the gh CLI, logged in, and nothing else. Logs are kept 90 days.
"""
import argparse
import collections
import json
import re
import subprocess
import sys

TEST_JOBS = ("boot-smoke", "window-e2e")


def gh(*args):
    out = subprocess.run(["gh", *args], capture_output=True, text=True)
    if out.returncode != 0:
        raise RuntimeError(out.stderr.strip() or "gh %s failed" % " ".join(args))
    return out.stdout


def api(path):
    return json.loads(gh("api", path))


def normalize(message):
    message = re.sub(r"\([^)]*\)", "(...)", message)
    message = re.sub(r"\d+(\.\d+)?", "#", message)
    return re.sub(r"\s+", " ", message).strip()


def failures(log):
    """The FAIL lines of a job's log, without their time stamps."""
    found = []
    log = re.sub(r"\x1b\[[0-9;]*m", "", log)
    for line in log.splitlines():
        m = re.match(r"^(?:\S+Z )?FAIL  (.*)$", line)
        if m:
            found.append(m.group(1).strip())
    return found


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--runs", type=int, default=20)
    parser.add_argument("--workflow", default="build.yml")
    parser.add_argument("--repo", default=None)
    parser.add_argument("--markdown", action="store_true",
                        help="a Markdown summary (for $GITHUB_STEP_SUMMARY)")
    options = parser.parse_args()
    repo = options.repo or gh("repo", "view", "--json", "nameWithOwner",
                              "--jq", ".nameWithOwner").strip()

    runs = api("repos/%s/actions/workflows/%s/runs?per_page=%d&status=completed"
               % (repo, options.workflow, options.runs))["workflow_runs"]

    attempts = collections.Counter()      # job -> attempts that ran it
    failed = collections.Counter()        # job -> attempts it failed
    passed_on_rerun = collections.Counter()
    messages = collections.defaultdict(list)  # (job, message) -> [(run, attempt, sha)]
    for run in runs:
        outcome = {}                      # job -> [conclusion per attempt]
        for attempt in range(1, run.get("run_attempt", 1) + 1):
            jobs = api("repos/%s/actions/runs/%d/attempts/%d/jobs?per_page=50"
                       % (repo, run["id"], attempt))["jobs"]
            for job in jobs:
                name = job["name"]
                if name not in TEST_JOBS or job["conclusion"] in (None, "skipped"):
                    continue
                # a rerun of only the failed jobs lists the passed ones again
                if job.get("run_attempt", attempt) != attempt:
                    continue
                attempts[name] += 1
                outcome.setdefault(name, []).append(job["conclusion"])
                if job["conclusion"] != "success":
                    failed[name] += 1
                    try:
                        log = gh("api", "--allow-escape-sequences",
                                  "repos/%s/actions/jobs/%d/logs" % (repo, job["id"]))
                    except RuntimeError:
                        log = ""
                    lines = [normalize(m) for m in failures(log)]
                    lines = lines or ["no FAIL line: the job ended %s" % job["conclusion"]]
                    for message in dict.fromkeys(lines):
                        messages[(name, message)].append(
                            (run["id"], attempt, run["head_sha"][:7]))
        for name, conclusions in outcome.items():
            if "success" in conclusions and conclusions[0] != "success":
                passed_on_rerun[name] += 1

    if options.markdown:
        print("### End-to-end checks over the last %d runs of %s\n" % (len(runs), options.workflow))
        print("| job | attempts | failed | passed when run again |")
        print("|---|---|---|---|")
        for name in TEST_JOBS:
            print("| %s | %d | %d | %d |" % (name, attempts[name], failed[name], passed_on_rerun[name]))
        print("\n| job | failure | times | last (run/attempt, commit) |")
        print("|---|---|---|---|")
    else:
        print("last %d runs of %s in %s" % (len(runs), options.workflow, repo))
        for name in TEST_JOBS:
            print("  %-11s %3d attempts, %2d failed, %2d passed when run again"
                  % (name, attempts[name], failed[name], passed_on_rerun[name]))
        print()
    ranked = sorted(messages.items(), key=lambda item: (-len(item[1]), item[0]))
    for (name, message), where in ranked:
        run_id, attempt, sha = where[0]
        if options.markdown:
            print("| %s | %s | %d | %d/%d, %s |" % (name, message.replace("|", "\\|"),
                                                   len(where), run_id, attempt, sha))
        else:
            print("  %2dx %-10s %s\n       last: run %d attempt %d (%s)"
                  % (len(where), name, message, run_id, attempt, sha))
    if not ranked and not options.markdown:
        print("  no failures")
    return 0


if __name__ == "__main__":
    sys.exit(main())
