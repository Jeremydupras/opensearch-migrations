"""Run the release's Jenkins test with this test's fixture config maps."""
import sys

import pytest


class FleetFixtures:
    def __init__(self, test_id):
        self.test_id = test_id

    @pytest.hookimpl(tryfirst=True)
    def pytest_runtest_call(self, item):
        case = item.funcargs["test_case"]
        case.parameters["snapshot-configmap"] = f"fleet-{self.test_id}-storage"
        find_cluster = case.argo_service.get_cluster_from_configmap

        def find_fixture(prefix):
            name = f"{prefix}-{self.test_id}-migration-config"
            cluster = find_cluster(name)
            if cluster is None:
                raise AssertionError(f"Missing prepared cluster fixture {name}")
            return cluster

        case.argo_service.get_cluster_from_configmap = find_fixture


if __name__ == "__main__":
    sys.exit(pytest.main(sys.argv[2:], plugins=[FleetFixtures(sys.argv[1])]))
