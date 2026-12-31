"""Run a Jenkins suite sequentially against its leased fixtures."""
import json
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import boto3
import pytest
import yaml

SUITE = Path("/root/lib/integ_test")
CASES = {
    "0001": "Test0001SingleDocumentBackfill",
    "0002": "Test0002SingleDocumentBackfillWithRfsCoordinatorCluster",
    "0003": "Test0003ApprovalGateIntegration",
    "0031": "Test0031CdcOnlyLiveTraffic",
    "0032": "Test0032CdcOnlyGenerateData",
    "0033": "Test0033CdcOnlyMixedOperations",
    "0040": "Test0040CdcFullE2eSimpleBulk",
    "0042": "Test0042CdcFullE2eMountableTransforms",
}


def config_data(name):
    result = subprocess.check_output(["kubectl", "-n", "ma", "get", "configmap", name, "-o", "json"])
    return json.loads(result)["data"]


def start_approval_workflow(case):
    # Keep the three migration steps from 3.4.2. The suite already owns the search
    # fixtures, so the wrapper has no cluster provisioning, test-data pauses or teardown.
    spec = yaml.safe_load((SUITE / "testWorkflows/cdcE2eMigrationWithClusters.yaml").read_text())["spec"]
    main = next(template for template in spec["templates"] if template["name"] == "main")
    steps = {step["name"]: step for group in main["steps"] for step in group}
    generate = steps["generate-base-config"]
    main["steps"] = [[generate], [steps["add-traffic-config"]], [steps["run-full-migration-with-workflow-cli"]]]
    spec["templates"] = [main]
    del spec["onExit"]
    # The released generator takes workflow-format endpoints. Fleet search fixtures use no auth.
    endpoints = {}
    for role, cluster in (("source", case.source_cluster), ("target", case.target_cluster)):
        config = cluster.config
        if "no_auth" not in config:
            raise ValueError(f"Expected the prepared no-auth {role} fixture")
        endpoint = {"endpoint": config["endpoint"], "allowInsecure": config["allow_insecure"]}
        if role == "source":
            endpoint["version"] = config["version"].replace("_", " ")
        endpoints[role + "-config"] = endpoint
    for parameter in generate["arguments"]["parameters"]:
        if parameter["name"] in endpoints:
            parameter["value"] = json.dumps(endpoints[parameter["name"]])
    values = {**case.parameters, "snapshot-and-migration-configs": case.workflow_snapshot_and_migration_config}
    for parameter in spec["arguments"]["parameters"]:
        if parameter["name"] in values:
            value = values[parameter["name"]]
            parameter["value"] = value if isinstance(value, str) else json.dumps(value)
    workflow = {"apiVersion": "argoproj.io/v1alpha1", "kind": "Workflow",
                "metadata": {"generateName": "fleet-approval-gates-"}, "spec": spec}
    spec["podMetadata"] = {"annotations": {"karpenter.sh/do-not-disrupt": "true"}}
    result = subprocess.run(["kubectl", "create", "-n", case.argo_service.namespace, "-f", "-", "-o", "json"],
                            input=json.dumps(workflow), stdout=subprocess.PIPE, text=True, check=True)
    case.workflow_name = json.loads(result.stdout)["metadata"]["name"]


def verify_s3_tuples(case, output, verify_files):
    # Supply current S3 objects to the released check, which inspects local gzip files.
    s3 = boto3.client("s3", region_name=output["region"])
    downloaded = set()
    with tempfile.TemporaryDirectory() as directory:
        case.TUPLE_GLOB = f"{directory}/tuples-*.log.gz"
        for attempt in range(60):
            for page in s3.get_paginator("list_objects_v2").paginate(Bucket=output["bucket"], Prefix=output["prefix"]):
                for obj in page.get("Contents", []):
                    key = obj["Key"]
                    if key in downloaded or not Path(key).match("tuples-*.log.gz"):
                        continue
                    path = f"{directory}/tuples-{len(downloaded)}.log.gz"
                    s3.download_file(output["bucket"], key, path)
                    downloaded.add(key)
            try:
                verify_files(max_attempts=1, delay=0)
                return
            except AssertionError:
                if attempt == 59:
                    raise
            time.sleep(5)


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
        prefix = f"tests/{self.test_id}/"
        if name == CASES["0002"]:
            config = config_data(storage)
            prepare = case.prepare_workflow_snapshot_and_migration_config

            def prepare_with_lease_storage():
                prepare()
                for migration in case.workflow_snapshot_and_migration_config[0]["migrations"]:
                    stream = migration["documentBackfillConfig"]["failedDocumentStream"]
                    stream.update(bucket=config["BUCKET_NAME"], prefix=prefix + "0002/failed-documents/")

            case.prepare_workflow_snapshot_and_migration_config = prepare_with_lease_storage
        if self.test_id == "cdc" or name == CASES["0003"]:
            config = config_data(storage)
            number = name[4:8]
            output = {"type": "s3", "bucket": config["BUCKET_NAME"], "region": config["AWS_REGION"],
                      "prefix": f"{prefix}{number}/tuples/"}
            prepare_parameters = case.prepare_workflow_parameters

            def prepare_with_replay_output(keep_workflows=False):
                prepare_parameters(keep_workflows=keep_workflows)
                # 0042 defines its request and tuple transforms during parameter preparation.
                case.parameters.setdefault("replayer-config-overrides", {})["tupleOutput"] = output

            case.prepare_workflow_parameters = prepare_with_replay_output
            if name == CASES["0003"]:
                case.workflow_start = lambda: start_approval_workflow(case)
            if name == CASES["0042"]:
                verify_files = case._wait_for_transformed_tuple_file
                case._wait_for_transformed_tuple_file = lambda: verify_s3_tuples(case, output, verify_files)
                cleanup = case.cleanup

                def cleanup_transform_context():
                    try:
                        cleanup()
                    finally:
                        subprocess.run(["kubectl", "delete", "configmap", "-n", case.argo_service.namespace,
                                        "--ignore-not-found", *case.context_configmap_names], check=True)

                case.cleanup = cleanup_transform_context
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
    if test_id == "cdc" or "0003" in case_ids.split(","):
        args.append("--capture_proxy_service_type=ClusterIP")
    if test_id == "cdc":
        args.append("--speedup_factor=20")
    if "0042" in case_ids.split(","):
        images = config_data(f"fleet-{test_id}-transform-images")
        for bank in ("basic", "sequence", "context"):
            args.append(f"--transform_image_{bank}={images[bank]}")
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
