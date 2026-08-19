"""Repo-wide pytest fixtures.

Stubs pyVim/pyVmomi in sys.modules *before* anything under test imports
them. scripts/vmware_guestexec.py does `from pyVim.connect import ...`
and `from pyVmomi import vim` at module scope -- real pyvmomi is a
control-node runtime dependency (requirements.txt), not something the
unit tests should need installed just to exercise pure logic (URL
substitution, polling/timeout handling, exit-code mapping). Because
`from X import Y` checks sys.modules first, this stub works whether or
not the real package is also installed.
"""
import sys
import types
from unittest.mock import MagicMock


def _install_pyvmomi_stubs():
    if "pyVim.connect" not in sys.modules:
        pyvim_pkg = types.ModuleType("pyVim")
        pyvim_connect = types.ModuleType("pyVim.connect")
        pyvim_connect.SmartConnect = MagicMock(name="SmartConnect")
        pyvim_connect.Disconnect = MagicMock(name="Disconnect")
        pyvim_pkg.connect = pyvim_connect
        sys.modules["pyVim"] = pyvim_pkg
        sys.modules["pyVim.connect"] = pyvim_connect

    if "pyVmomi" not in sys.modules:
        pyvmomi_pkg = types.ModuleType("pyVmomi")
        pyvmomi_pkg.vim = MagicMock(name="vim")
        sys.modules["pyVmomi"] = pyvmomi_pkg


_install_pyvmomi_stubs()
