import importlib.util
from pathlib import Path

import pytest

SCRIPT_PATH = Path(__file__).resolve().parents[2] / "scripts" / "vmware_guestexec.py"


def _load_guestexec_module():
    spec = importlib.util.spec_from_file_location("vmware_guestexec", SCRIPT_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@pytest.fixture
def guestexec():
    """A fresh import of scripts/vmware_guestexec.py per test.

    Fresh per-test (not session-scoped) so monkeypatching module-level
    names like `find_vm` or `run` in one test can never leak into
    another -- each test gets its own module object.
    """
    return _load_guestexec_module()
