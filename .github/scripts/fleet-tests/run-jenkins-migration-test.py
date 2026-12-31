"""Run one released Jenkins case against the lease's prepared fixtures."""
import json
import subprocess
import sys
from pathlib import Path

import pytest

SUITE = Path("/root/lib/integ_test")
CASES = {
    "backfill-0001": ("0001", "Test0001SingleDocumentBackfill"),
    "cdc-0040": ("0040", "Test0040CdcFullE2eSimpleBulk"),
}


class FleetFixtures:
    def __init__(self, test_id):
        self.test_id = test_id

    @pytest.hookimpl(tryfirst=True)
    def pytest_runtest_call(self, item):
        case = item.funcargs["test_case"]
        storage = f"fleet-{self.test_id}-storage"
        case.parameters["snapshot-configmap"] = storage
        if self.test_id == "cdc-0040":
            # The release otherwise sends replay tuples to the root-level tuples/ prefix.
            config = json.loads(subprocess.check_output([
                "kubectl", "-n", case.argo_service.namespace, "get", "configmap", storage, "-o", "json",
            ]))["data"]
            case.parameters["replayer-config-overrides"] = {
                "tupleOutput": {
                    "type": "s3", "bucket": config["BUCKET_NAME"], "region": config["AWS_REGION"],
                    "prefix": f"tests/{self.test_id}/tuples/",
                }
            }
        find_cluster = case.argo_service.get_cluster_from_configmap

        def find_fixture(prefix):
            # The released harness asks for a version-specific prefix. Each lease
            # cluster has exactly one source and target for this test.
            role = prefix.split("-", 1)[0]
            if role not in ("source", "target"):
                raise ValueError(f"Unknown fixture role in {prefix}")
            name = f"{role}-{self.test_id}-migration-config"
            cluster = find_cluster(name)
            if cluster is None:
                raise AssertionError(f"Missing prepared cluster fixture {name}")
            return cluster

        case.argo_service.get_cluster_from_configmap = find_fixture


def fixture_version(role, test_id):
    config = subprocess.check_output([
        "kubectl", "-n", "ma", "get", "configmap", f"{role}-{test_id}-migration-config",
        "-o", "jsonpath={.data.cluster-config}",
    ], text=True)
    return json.loads(config)["version"]


def run(test_id):
    number, expected_class = CASES[test_id]
    run_id = f"fleet-{number}"
    report = SUITE / "results" / run_id / "test_report.json"
    report.unlink(missing_ok=True)
    args = [str(SUITE / "integ_test/ma_workflow_test.py"), f"--test_ids={number}",
            f"--source_version={fixture_version('source', test_id)}",
            f"--target_version={fixture_version('target', test_id)}", "--reuse_clusters",
            f"--unique_id={run_id}", "-s"]
    if test_id == "cdc-0040":
        args.append("--capture_proxy_service_type=ClusterIP")
    result = pytest.main(args, plugins=[FleetFixtures(test_id)])
    if result:
        return result

    # pytest can exit successfully when its version filter skips the requested case.
    data = json.loads(report.read_text())
    summary = data["summary"]
    if ([summary[key] for key in ("expected", "passed", "failed")] != [1, 1, 0]
            or [(test["name"], test["result"]) for test in data["tests"]] != [(expected_class, "passed")]):
        raise RuntimeError(f"Jenkins {number} did not report exactly one passing {expected_class}: {summary}")
    print(f"Jenkins {number} passed ({expected_class}).")
    return 0


if __name__ == "__main__":
    sys.stdout.reconfigure(line_buffering=True)
    sys.exit(run(sys.argv[1]))
