import os
import subprocess
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[1] / "fleet-storage" / "test-data.sh"


class FleetCleanupTests(unittest.TestCase):
    def test_snapshot_verification_is_read_only_and_reports_leftovers(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            calls = root / "calls"
            aws = root / "aws"
            aws.write_text(
                '#!/bin/sh\necho "$*" >> "$CALLS"\n'
                'case "$2" in\n'
                '  list-objects-v2) if [ -n "$ERROR" ]; then echo "$ERROR" >&2; exit 1; fi; echo "$OBJECTS";;\n'
                '  list-multipart-uploads) echo "$UPLOADS";;\n'
                '  *) exit 2;;\nesac\n'
            )
            aws.chmod(0o755)
            env = dict(
                os.environ,
                PATH=str(root) + os.pathsep + os.environ["PATH"],
                CALLS=str(calls),
                ACCOUNT_ID="123456789012",
                LEASE_ID="L1234567890123456",
                AWS_REGION="us-east-1",
                FLEET_LAYOUT="parallel",
                FLEET_TEST_ID="backfill-0001",
            )
            for objects, uploads, error, expected in [
                ('{"KeyCount":0}', '{}', '', 0),
                ('{"KeyCount":1}', '{}', '', 1),
                ('{"KeyCount":0}', '{"Uploads":[{}]}', '', 1),
                ('', '', '(NoSuchBucket)', 0),
                ('', '', '(AccessDenied)', 1),
            ]:
                with self.subTest(objects=objects, uploads=uploads, error=error):
                    calls.write_text("")
                    result = subprocess.run(
                        ["bash", SCRIPT, "verify"],
                        env=dict(env, OBJECTS=objects, UPLOADS=uploads, ERROR=error),
                        capture_output=True,
                        text=True,
                    )
                    self.assertEqual(expected, result.returncode, result.stderr)
                    commands = calls.read_text().splitlines()
                    self.assertTrue(commands)
                    for command in commands:
                        self.assertIn(command.split()[1], ["list-objects-v2", "list-multipart-uploads"])
                        self.assertIn("--prefix tests/backfill-0001/", command)
                        self.assertIn("--bucket migrations-slot002-123456789012-1234567890123456-us-east-1", command)
