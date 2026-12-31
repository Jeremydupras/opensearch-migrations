"""Run a Jenkins suite sequentially against its leased fixtures."""
import json
import subprocess
import sys
from pathlib import Path

import pytest

SUITE = Path("/root/lib/integ_test")
CASES = {
    "0001": "Test0001SingleDocumentBackfill",
    "0002": "Test0002SingleDocumentBackfillWithRfsCoordinatorCluster",
    "0040": "Test0040CdcFullE2eSimpleBulk",
}


class FleetFixtures:
    def __init__(self, test_id):
        self.test_id = test_id

    def pytest_make_parametrize_id(self, config, val, argname):
        if argname == "test_case":
            return type(val).__name__
        return None

    @pytest.hookimpl(tryfirst=True)
    def pytest_runtest_call(self, item):
        case = item.funcargs["test_case"]
        storage = f"fleet-{self.test_id}-storage"
        case.parameters["snapshot-configmap"] = storage
        name = type(case).__name__
        if name in (CASES["0002"], CASES["0040"]):
            config = json.loads(subprocess.check_output([
                "kubectl", "-n", case.argo_service.namespace, "get", "configmap", storage, "-o", "json",
            ]))["data"]
            prefix = f"tests/{self.test_id}/"
            if name == CASES["0002"]:
                # 3.4.2 otherwise writes failed documents to the chart's default bucket.
                prepare = case.prepare_workflow_snapshot_and_migration_config

                def prepare_with_lease_storage():
                    prepare()
                    for migration in case.workflow_snapshot_and_migration_config[0]["migrations"]:
                        stream = migration["documentBackfillConfig"]["failedDocumentStream"]
                        stream.update(bucket=config["BUCKET_NAME"], prefix=prefix + "0002/failed-documents/")

                case.prepare_workflow_snapshot_and_migration_config = prepare_with_lease_storage
            else:
                case.parameters["replayer-config-overrides"] = {
                    "tupleOutput": {
                        "type": "s3", "bucket": config["BUCKET_NAME"], "region": config["AWS_REGION"],
                        "prefix": prefix + "tuples/",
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


def run(test_id, case_ids):
    expected_classes = [CASES[number] for number in case_ids.split(",")]
    run_id = f"fleet-{test_id}"
    report = SUITE / "results" / run_id / "test_report.json"
    report.unlink(missing_ok=True)
    args = [str(SUITE / "integ_test/ma_workflow_test.py"), f"--test_ids={case_ids}",
            f"--source_version={fixture_version('source', test_id)}",
            f"--target_version={fixture_version('target', test_id)}", "--reuse_clusters",
            f"--unique_id={run_id}", "-v", "-s"]
    if test_id == "cdc":
        args.append("--capture_proxy_service_type=ClusterIP")
    result = pytest.main(args, plugins=[FleetFixtures(test_id)])
    if result:
        return result

    # pytest can exit successfully when its version filter skips the requested case.
    data = json.loads(report.read_text())
    summary = data["summary"]
    expected = len(expected_classes)
    results = [(test["name"], test["result"]) for test in data["tests"]]
    if ([summary[key] for key in ("expected", "passed", "failed")] != [expected, expected, 0]
            or sorted(results) != sorted((name, "passed") for name in expected_classes)):
        raise RuntimeError(f"Jenkins cases {case_ids} did not all pass exactly once: {summary}, {results}")
    for name, status in results:
        print(f"{name}: {status}")
    return 0


if __name__ == "__main__":
    sys.stdout.reconfigure(line_buffering=True)
    sys.exit(run(sys.argv[1], sys.argv[2]))
