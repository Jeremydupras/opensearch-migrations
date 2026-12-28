"""Select the commit a GitHub Actions fleet run may test."""

import json
import os
import re
import subprocess
from pathlib import Path


def current_maintainers(roster):
    section = re.search(r"^## Current Maintainers\s*$([\s\S]*?)(?=^#{1,2} |\Z)", roster, re.MULTILINE)
    if not section:
        raise ValueError("Missing current maintainer roster")
    # Read only the GitHub ID column of the current maintainers table.
    accounts = set()
    for line in section[1].splitlines():
        cells = line.strip().strip("|").split("|")
        if len(cells) == 3:
            profile = re.fullmatch(
                r"\[([\w-]+)\]\(https://github\.com/\1/?\)", cells[1].strip(), re.IGNORECASE
            )
            if profile:
                accounts.add(profile[1].lower())
    return accounts


def test_revision(env, event, maintainers, current_pr):
    repo = "Jeremydupras/opensearch-migrations"
    if env["GITHUB_REPOSITORY"] != repo or env["GITHUB_REF"] != "refs/heads/gha-CIfleet":
        raise ValueError("Expected the gha-CIfleet pilot branch in the migrations fork")

    kind = env["GITHUB_EVENT_NAME"]
    actor = env["GITHUB_ACTOR"].lower()
    triggering_actor = env["GITHUB_TRIGGERING_ACTOR"].lower()
    labeled = kind == "pull_request_target" and event.get("action") == "labeled"
    if kind == "workflow_dispatch" or labeled:
        if actor not in maintainers or triggering_actor not in maintainers:
            raise ValueError("Dispatch and test labels require a current maintainer")
    elif env["GITHUB_RUN_ATTEMPT"] != "1" and triggering_actor not in maintainers:
        raise ValueError("A fleet rerun requires a current maintainer")

    if kind == "pull_request_target":
        pr = event["pull_request"]
        if pr["base"]["ref"] != "gha-CIfleet" or pr["base"]["repo"]["full_name"] != repo:
            raise ValueError("Expected a PR targeting the gha-CIfleet pilot branch")
        if labeled and event["label"]["name"] == "run-eks-tests":
            if event["sender"]["login"].lower() != actor:
                raise ValueError("Label sender differs from the run actor")
            number = pr["number"]
            if type(number) is not int or number < 1:
                raise ValueError("Invalid PR number")
            live = current_pr(number)
            revision = pr["head"]["sha"]
            if (
                live["state"] != "open"
                or live["head"]["sha"] != revision
                or not any(label["name"] == "run-eks-tests" for label in live["labels"])
            ):
                raise ValueError("The labeled revision is no longer current")
        elif event["action"] == "closed" and pr.get("merged") is True:
            revision = pr["merge_commit_sha"]
        else:
            raise ValueError("Expected the fleet test label or a merged PR")
    elif kind == "workflow_dispatch":
        revision = env["GITHUB_SHA"]
    else:
        raise ValueError("Unsupported fleet trigger")

    if not isinstance(revision, str) or not re.fullmatch(r"[a-f0-9]{40}", revision):
        raise ValueError("Expected an immutable commit SHA")
    return revision


def get_pr(number):
    result = subprocess.check_output(
        ["gh", "api", f"repos/Jeremydupras/opensearch-migrations/pulls/{number}"]
    )
    return json.loads(result)


if __name__ == "__main__":
    env = os.environ
    event = json.loads(Path(env["GITHUB_EVENT_PATH"]).read_text())
    revision = test_revision(env, event, current_maintainers(Path("MAINTAINERS.md").read_text()), get_pr)
    with open(env["GITHUB_OUTPUT"], "a") as output:
        print(f"test_sha={revision}", file=output)
