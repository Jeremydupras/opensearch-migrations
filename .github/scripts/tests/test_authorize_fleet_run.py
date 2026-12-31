import unittest
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from unittest.mock import patch

spec = spec_from_file_location("fleet_gate", Path(__file__).resolve().parents[1] / "authorize-fleet-run.py")
gate = module_from_spec(spec)
spec.loader.exec_module(gate)


class FleetTriggerTests(unittest.TestCase):
    def setUp(self):
        self.env = {
            "GITHUB_REPOSITORY": "Jeremydupras/opensearch-migrations",
            "GITHUB_REF": "refs/heads/gha-CIfleet",
            "GITHUB_EVENT_NAME": "workflow_dispatch",
            "GITHUB_ACTOR": "Maintainer",
            "GITHUB_TRIGGERING_ACTOR": "Maintainer",
            "GITHUB_RUN_ATTEMPT": "1",
            "GITHUB_SHA": "a" * 40,
        }

    def revision(self):
        return gate.test_revision(self.env, {"maintainer", "second"})

    def test_current_roster_only(self):
        text = """## Current Maintainers
| Person | [Maintainer](https://github.com/Maintainer) | Team |
## Emeritus
| Person | [Former](https://github.com/Former) | Team |
"""
        self.assertEqual({"maintainer"}, gate.current_maintainers(text))
        with self.assertRaises(ValueError):
            gate.current_maintainers(text.replace("Current Maintainers", "Missing heading"))

    def test_manual_dispatch_selects_trusted_pilot_commit(self):
        self.assertEqual("a" * 40, self.revision())

    def test_maintainer_rerun(self):
        self.env.update(GITHUB_RUN_ATTEMPT="2", GITHUB_TRIGGERING_ACTOR="Second")
        self.assertEqual("a" * 40, self.revision())

    def test_dispatch_and_rerun_require_current_maintainers(self):
        for who in ("GITHUB_ACTOR", "GITHUB_TRIGGERING_ACTOR"):
            with self.subTest(who=who), patch.dict(self.env, {who: "other"}), self.assertRaises(ValueError):
                self.revision()

    def test_automatic_events_cannot_authorize_a_lease(self):
        for event in ("pull_request_target", "pull_request", "push", "schedule", "workflow_run"):
            with self.subTest(event=event), patch.dict(self.env, GITHUB_EVENT_NAME=event), self.assertRaises(ValueError):
                self.revision()

    def test_wrong_repository_ref_or_sha(self):
        for override in (
            {"GITHUB_REPOSITORY": "opensearch-project/opensearch-migrations"},
            {"GITHUB_REF": "refs/heads/main"},
            {"GITHUB_REF": "refs/heads/feature"},
            {"GITHUB_REF": "refs/pull/123/merge"},
            {"GITHUB_SHA": "main"},
        ):
            with self.subTest(override=override), patch.dict(self.env, override), self.assertRaises(ValueError):
                self.revision()
