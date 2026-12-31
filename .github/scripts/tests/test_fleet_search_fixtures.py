import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
SETUP = ROOT / ".github/scripts/fleet-backfill/setup.sh"


class FleetSearchFixtureTests(unittest.TestCase):
    def setup_fixtures(self, directory, source, target, *args):
        env = dict(os.environ, SEARCH_FIXTURES="true", FLEET_TEST_ID="backfill-0001",
                   SOURCE_IMAGE=source, TARGET_IMAGE=target, PATH=f"{directory}:{os.environ['PATH']}")
        return subprocess.run(["bash", SETUP, *args], env=env, cwd=ROOT, capture_output=True, text=True)

    @unittest.skipUnless(shutil.which("yq"), "fixture installation uses the GitHub runner's yq")
    def test_images_helpers_and_runtime_versions_follow_the_job(self):
        with tempfile.TemporaryDirectory() as directory:
            helm = Path(directory) / "helm"
            helm.write_text(
                '#!/bin/sh\nprintf "%s\\n" "$@"\n'
                'while [ "$1" != -f ]; do shift; done\n'
                'yq -o=json -I=0 \'[.source.extraInitContainers[], .source.extraContainers[]] | '
                'map({"name": .name, "image": .image})\' "$2"\n'
            )
            helm.chmod(0o755)
            kubectl = Path(directory) / "kubectl"
            kubectl.write_text(
                '#!/bin/sh\ncase "$1" in\n'
                '  create) printf "%s\\n" "$3" "${9#--from-literal=cluster-config=}";;\n'
                '  apply) cat;;\n  *) exit 1;;\nesac\n'
            )
            kubectl.chmod(0o755)
            source = "registry.example:5000/fixtures/es:7.9.3"
            target = "registry.example/fixtures/os:2.18.0"
            result = self.setup_fixtures(directory, source, target)
            self.assertEqual(0, result.returncode, result.stderr)
            lines = result.stdout.splitlines()
            self.assertIn("source.image=registry.example:5000/fixtures/es,source.imageTag=7.9.3,source.esMajorVersion=7", lines)
            self.assertIn("target.image.repository=registry.example/fixtures/os,target.image.tag=2.18.0", lines)
            helpers = json.loads(next(line for line in lines if line.startswith("[")))
            containers = {container["name"]: container["image"] for container in helpers}
            for helper in ("install-plugins", "init-es-keystore", "refresh-s3-keystore"):
                self.assertEqual(source, containers[helper])
            self.assertIn("nginx", containers["nginx"])
            for role, version in [("source", "ES_7.9"), ("target", "OS_2.18")]:
                name = f"{role}-backfill-0001-migration-config"
                self.assertEqual(version, json.loads(lines[lines.index(name) + 1])["version"])

    def test_missing_image_or_unversioned_tag_is_rejected_before_provisioning(self):
        for source, target in [("", "registry/os:2.19.1"), ("registry/es:7.10.2", "registry/os:latest")]:
            with self.subTest(source=source, target=target), tempfile.TemporaryDirectory() as directory:
                self.assertNotEqual(0, self.setup_fixtures(directory, source, target, "--validate").returncode)
                self.assertEqual([], list(Path(directory).iterdir()))
