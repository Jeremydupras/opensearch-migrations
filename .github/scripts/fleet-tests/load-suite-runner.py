"""Load the suite runner that provision pinned in the console admission policy."""
import hashlib
import json
import subprocess
import sys

config = subprocess.check_output(["kubectl", "-n", "ma", "get", "configmap", "fleet-suite-runner", "-o", "json"])
source = json.loads(config)["data"]["runner.py"].encode()
if hashlib.sha256(source).hexdigest() != sys.argv[3]:
    raise RuntimeError("The suite runner differs from the trusted provision revision")
exec(compile(source, "fleet-suite-runner.py", "exec"), {"__name__": "__main__"})
