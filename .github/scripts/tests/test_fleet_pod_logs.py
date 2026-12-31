import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[1] / "fleet-console" / "dump-pod-logs.sh"


class FleetPodLogsTests(unittest.TestCase):
    def test_collects_each_container_and_continues_after_a_missing_log(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pod = {
                "metadata": {"name": "worker"},
                "spec": {
                    "initContainers": [{"name": "init"}],
                    "containers": [{"name": "app"}, {"name": "sidecar"}],
                },
                "status": {"containerStatuses": [{"name": "app", "restartCount": 1}]},
            }
            (root / "pods.json").write_text(json.dumps({"items": [pod]}))
            kubeconfig = root / "config"
            kubeconfig.write_text("test")
            kubectl = root / "kubectl"
            kubectl.write_text(
                '#!/bin/sh\nprintf "%s\\n" "$*" >> "$STATE/calls"\n'
                'case "$1" in\n'
                '  get) cat "$STATE/pods.json" ;;\n'
                '  logs) case "$*" in *"--container init "*) exit 1 ;; esac\n'
                '        echo "test output $*" ;;\n'
                '  *) exit 2 ;;\nesac\n'
            )
            kubectl.chmod(0o755)
            env = dict(os.environ, PATH=tmp + os.pathsep + os.environ["PATH"], STATE=tmp, KUBECONFIG=str(kubeconfig))
            run = subprocess.run(["bash", SCRIPT], env=env, text=True, capture_output=True, check=True)
            calls = (root / "calls").read_text().splitlines()
            self.assertEqual(5, len(calls))
            self.assertTrue(all("--namespace ma" in cmd for cmd in calls))
            self.assertIn("Current log unavailable for worker/init", run.stderr)
            self.assertIn("test output logs --namespace ma worker --container sidecar", run.stdout)
            self.assertEqual(1, sum("--previous" in cmd for cmd in calls))
            self.assertTrue(any("--container app" in cmd and "--previous" in cmd for cmd in calls))
            self.assertEqual(3, run.stdout.count("::endgroup::"))

            (root / "pods.json").write_text('{"items":[]}')
            run = subprocess.run(["bash", SCRIPT], env=env, text=True, capture_output=True, check=True)
            self.assertIn("No pods remain", run.stdout)
            self.assertEqual(len(calls) + 1, len((root / "calls").read_text().splitlines()))
