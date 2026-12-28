import unittest
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from unittest.mock import Mock

spec = spec_from_file_location("fleet_gate", Path(__file__).resolve().parents[1] / "authorize-fleet-run.py")
gate = module_from_spec(spec)
spec.loader.exec_module(gate)


class FleetTriggerTests(unittest.TestCase):
    def setUp(self):
        self.env = {
            "GITHUB_REPOSITORY": "Jeremydupras/opensearch-migrations",
            "GITHUB_REF": "refs/heads/gha-CIfleet",
            "GITHUB_EVENT_NAME": "pull_request_target",
            "GITHUB_ACTOR": "Maintainer",
            "GITHUB_TRIGGERING_ACTOR": "Maintainer",
            "GITHUB_RUN_ATTEMPT": "1",
            "GITHUB_SHA": "a" * 40,
        }
        self.pr = {
            "number": 123,
            "base": {"ref": "gha-CIfleet", "repo": {"full_name": self.env["GITHUB_REPOSITORY"]}},
            "head": {"sha": "b" * 40},
            "merged": False,
            "merge_commit_sha": "c" * 40,
        }
        self.event = {
            "pull_request": self.pr,
            "action": "labeled",
            "label": {"name": "run-eks-tests"},
            "sender": {"login": "maintainer"},
        }
        self.live = Mock(
            return_value={"state": "open", "head": self.pr["head"], "labels": [self.event["label"]]}
        )

    def revision(self):
        return gate.test_revision(self.env, self.event, {"maintainer", "second"}, self.live)

    def test_current_roster_only(self):
        text = """## Current Maintainers
| Person | [Maintainer](https://github.com/Maintainer) | Team |
## Emeritus
| Person | [Former](https://github.com/Former) | Team |
"""
        self.assertEqual({"maintainer"}, gate.current_maintainers(text))
        with self.assertRaises(ValueError):
            gate.current_maintainers(text.replace("Current Maintainers", "Missing heading"))

    def test_label_selects_exact_event_head(self):
        self.assertEqual("b" * 40, self.revision())
        self.live.assert_called_once_with(123)

    def test_manual_dispatch_selects_pilot_branch_revision(self):
        self.env["GITHUB_EVENT_NAME"] = "workflow_dispatch"
        self.assertEqual("a" * 40, self.revision())
        self.live.assert_not_called()

    def test_maintainer_rerun(self):
        self.env.update(GITHUB_RUN_ATTEMPT="2", GITHUB_TRIGGERING_ACTOR="Second")
        self.assertEqual("b" * 40, self.revision())

    def test_merged_pr_selects_merge_result(self):
        self.event["action"] = "closed"
        self.pr["merged"] = True
        self.assertEqual("c" * 40, self.revision())
        self.live.assert_not_called()

    def test_rejects_nonmaintainer_dispatch_label_or_rerun(self):
        for kind in ("pull_request_target", "workflow_dispatch"):
            for who in ("GITHUB_ACTOR", "GITHUB_TRIGGERING_ACTOR"):
                with self.subTest(kind=kind, who=who), unittest.mock.patch.dict(
                    self.env, {"GITHUB_EVENT_NAME": kind, who: "other", "GITHUB_RUN_ATTEMPT": "2"}
                ), self.assertRaises(ValueError):
                    self.revision()

    def test_unapproved_events_do_not_select_a_revision(self):
        for kind in ("push", "schedule", "pull_request"):
            with self.subTest(kind=kind), unittest.mock.patch.dict(
                self.env, GITHUB_EVENT_NAME=kind
            ), self.assertRaises(ValueError):
                self.revision()
        for action in ("synchronize", "closed", "opened"):
            with self.subTest(action=action), unittest.mock.patch.dict(
                self.event, action=action
            ), self.assertRaises(ValueError):
                self.revision()
        self.event["label"] = {"name": "other-label"}
        with self.assertRaises(ValueError):
            self.revision()

    def test_rejects_different_head_removed_label_or_closed_pr(self):
        for changes in [{"head": {"sha": "d" * 40}}, {"labels": []}, {"state": "closed"}]:
            with self.subTest(changes=changes), unittest.mock.patch.dict(
                self.live.return_value, changes
            ), self.assertRaises(ValueError):
                self.revision()

    def test_wrong_ref_or_base(self):
        self.pr["base"]["ref"] = "release"
        with self.assertRaises(ValueError):
            self.revision()
        self.env.update(GITHUB_EVENT_NAME="workflow_dispatch", GITHUB_REF="refs/heads/feature")
        with self.assertRaises(ValueError):
            self.revision()

    def test_other_repository_or_fork_main_cannot_authorize_pilot(self):
        for override in (
            {"GITHUB_REPOSITORY": "opensearch-project/opensearch-migrations"},
            {"GITHUB_REF": "refs/heads/main"},
        ):
            with self.subTest(override=override), unittest.mock.patch.dict(
                self.env, override
            ), self.assertRaises(ValueError):
                self.revision()
