import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
PREPARE = ROOT / ".github/scripts/fleet-backfill/prepare-fixtures.rb"


class FleetSearchFixtureTests(unittest.TestCase):
    def prepare(self, directory, source, target):
        env = dict(os.environ, SEARCH_FIXTURES="true", FLEET_TEST_ID="backfill-0001",
                   SOURCE_IMAGE=source, TARGET_IMAGE=target, RUNNER_TEMP=directory)
        return subprocess.run(["ruby", PREPARE], env=env, cwd=ROOT, capture_output=True, text=True)

    def test_images_helpers_and_runtime_versions_follow_the_job(self):
        with tempfile.TemporaryDirectory() as directory:
            source = "registry.example:5000/fixtures/es:7.9.3"
            target = "registry.example/fixtures/os:2.18.0"
            result = self.prepare(directory, source, target)
            self.assertEqual(0, result.returncode, result.stderr)
            values = json.loads((Path(directory) / "search-cluster-values.json").read_text())
            es, os_image = values["source"], values["target"]["image"]
            self.assertEqual(source, f"{es['image']}:{es['imageTag']}")
            self.assertEqual(target, f"{os_image['repository']}:{os_image['tag']}")
            containers = {c["name"]: c["image"] for c in es["extraInitContainers"] + es["extraContainers"]}
            for helper in ("install-plugins", "init-es-keystore", "refresh-s3-keystore"):
                self.assertEqual(source, containers[helper])
            self.assertIn("nginx", containers["nginx"])
            maps = json.loads((Path(directory) / "search-cluster-configmaps.json").read_text())["items"]
            versions = {cm["metadata"]["name"]: json.loads(cm["data"]["cluster-config"])["version"] for cm in maps}
            self.assertEqual({"source-backfill-0001-migration-config": "ES_7.9",
                              "target-backfill-0001-migration-config": "OS_2.18"}, versions)

    def test_missing_image_or_unversioned_tag_is_rejected_before_provisioning(self):
        for source, target in [("", "registry/os:2.19.1"), ("registry/es:7.10.2", "registry/os:latest")]:
            with self.subTest(source=source, target=target), tempfile.TemporaryDirectory() as directory:
                self.assertNotEqual(0, self.prepare(directory, source, target).returncode)
                self.assertEqual([], list(Path(directory).iterdir()))
