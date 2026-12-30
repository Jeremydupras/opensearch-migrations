import io
import json
import subprocess
import unittest
from contextlib import redirect_stdout
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from unittest.mock import MagicMock, Mock, patch

script = Path(__file__).resolve().parents[1] / "fleet-console" / "stack_progress.py"
spec = spec_from_file_location("stack_progress", script)
progress = module_from_spec(spec)
spec.loader.exec_module(progress)


class StackProgressTests(unittest.TestCase):
    def test_delete_events_are_ordered_deduplicated_and_read_by_stack_id(self):
        def event(event_id, status):
            return [event_id, "time", status, "AWS::EC2::Subnet", "SubnetA", "arn:stack"]

        history = [event("start", "DELETE_IN_PROGRESS"), event("old", "CREATE_COMPLETE")]
        reader = progress.StackProgress("lease-stack", "delete")
        output = io.StringIO()
        with patch.object(subprocess, "run") as run, redirect_stdout(output):
            run.side_effect = [Mock(stdout=json.dumps(rows)) for rows in (
                history, [event("end", "DELETE_COMPLETE"), *history],
            )]
            reader.report()
            reader.report()
        self.assertEqual(output.getvalue().splitlines(), [
            "[CloudFormation] time  DELETE_IN_PROGRESS  AWS::EC2::Subnet  SubnetA",
            "[CloudFormation] time  DELETE_COMPLETE  AWS::EC2::Subnet  SubnetA",
        ])
        self.assertIn("arn:stack", run.call_args.args[0])
        self.assertFalse(reader.active)

    def test_failed_event_read_preserves_operation_exit_code(self):
        for mode, operation in [("deploy", "deploy"), ("delete", "wait")]:
            with self.subTest(mode=mode):
                def run(command, **kwargs):
                    if command[2] == "delete-stack":
                        return Mock(returncode=0)
                    raise subprocess.CalledProcessError(1, command, stderr="private API diagnostic")

                child = MagicMock()
                child.__enter__.return_value.wait.return_value = 7
                output = io.StringIO()
                with patch.object(subprocess, "run", side_effect=run), patch.object(
                    subprocess, "Popen", return_value=child
                ) as start, redirect_stdout(output):
                    self.assertEqual(7, progress.main(mode, "lease-stack"))
                self.assertEqual(operation, start.call_args.args[0][2])
                self.assertEqual(1, output.getvalue().count("Event history unavailable"))
                self.assertNotIn("private API diagnostic", output.getvalue())
