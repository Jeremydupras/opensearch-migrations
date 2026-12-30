"""Run the normal CloudFormation deploy or delete waiter and print lease-scoped events."""

import json
import subprocess
import sys
import time


class StackProgress:
    def __init__(self, stack, operation):
        self.stack = stack
        self.operation = operation
        self.seen = set()
        self.active = {}
        self.warned = False
        self.started = self.last_message = time.monotonic()

    def report(self):
        try:
            # The CLI paginates the stack history. Request only fields used for progress.
            response = subprocess.run(
                ["aws", "cloudformation", "describe-stack-events", "--stack-name", self.stack,
                 "--query", "StackEvents[].[EventId,Timestamp,ResourceStatus,ResourceType,LogicalResourceId,StackId]",
                 "--output", "json"], capture_output=True, text=True, timeout=20, check=True,
            )
            for event_id, timestamp, status, kind, name, stack_id in reversed(json.loads(response.stdout)):
                self.stack = stack_id  # Deleted stacks can still be queried by ID.
                if event_id in self.seen or (self.operation == "delete" and not status.startswith("DELETE_")):
                    continue
                self.seen.add(event_id)
                print(f"[CloudFormation] {timestamp}  {status}  {kind}  {name}", flush=True)
                self.last_message = time.monotonic()
                if status.endswith("_IN_PROGRESS") and kind not in ("AWS::CloudFormation::Stack", "STACK"):
                    self.active[name] = kind
                else:
                    self.active.pop(name, None)
        except (subprocess.SubprocessError, OSError, ValueError, TypeError) as error:
            # A new stack may not exist during change-set creation. Other read failures
            # must not mask the deploy/waiter's exit status or print a raw API payload.
            missing = isinstance(error, subprocess.CalledProcessError) and "does not exist" in (error.stderr or "")
            if not missing and not self.warned:
                print("[CloudFormation] Event history unavailable. Continuing to wait for the operation.", flush=True)
                self.warned = True
        now = time.monotonic()
        if now - self.last_message >= 60:
            pending = ", ".join(list(self.active)[:4]) or "stack operation"
            print(f"[CloudFormation] {int(now - self.started)}s elapsed. Waiting for {pending}.", flush=True)
            self.last_message = now


def main(operation, stack, *args):
    progress = StackProgress(stack, operation)
    if operation == "deploy":
        command = ["aws", "cloudformation", "deploy", "--stack-name", stack, *args]
    elif operation == "delete":
        # Resolve the stack ID before deletion so the final events remain addressable.
        progress.report()
        result = subprocess.run(["aws", "cloudformation", "delete-stack", "--stack-name", stack])
        if result.returncode:
            return result.returncode
        command = ["aws", "cloudformation", "wait", "stack-delete-complete", "--stack-name", stack]
    else:
        raise ValueError("expected deploy or delete")
    print(f"[CloudFormation] Waiting for {operation} on {stack}.", flush=True)
    with subprocess.Popen(command) as process:
        while True:
            try:
                status = process.wait(timeout=15)
            except subprocess.TimeoutExpired:
                progress.report()
                continue
            progress.report()
            print(f"[CloudFormation] {operation} finished with exit code {status}.", flush=True)
            return status


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
