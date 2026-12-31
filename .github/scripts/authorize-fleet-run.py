"""Authorize a manual fleet run on the trusted pilot branch."""

import os
import re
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


def test_revision(env, maintainers):
    if env["GITHUB_REPOSITORY"] != "Jeremydupras/opensearch-migrations" or env["GITHUB_REF"] != "refs/heads/gha-CIfleet":
        raise ValueError("Expected the gha-CIfleet pilot branch in the migrations fork")
    if env["GITHUB_EVENT_NAME"] != "workflow_dispatch":
        raise ValueError("The fleet pilot requires a manual dispatch")
    if any(env[key].lower() not in maintainers for key in ("GITHUB_ACTOR", "GITHUB_TRIGGERING_ACTOR")):
        raise ValueError("Dispatch and rerun require a current maintainer")

    revision = env["GITHUB_SHA"]
    if not re.fullmatch(r"[a-f0-9]{40}", revision):
        raise ValueError("Expected an immutable pilot commit SHA")
    return revision


if __name__ == "__main__":
    env = os.environ
    revision = test_revision(env, current_maintainers(Path("MAINTAINERS.md").read_text()))
    with open(env["GITHUB_OUTPUT"], "a") as output:
        print(f"test_sha={revision}", file=output)
