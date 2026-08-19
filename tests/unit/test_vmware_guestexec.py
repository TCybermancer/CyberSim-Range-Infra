"""Unit tests for scripts/vmware_guestexec.py.

No ESXi/vCenter connection required -- pyVim/pyVmomi are stubbed in
tests/conftest.py, and every test here drives find_vm()/run()/main()
through mocked SmartConnect/ProcessManager/FileManager objects instead.
"""
from unittest.mock import MagicMock

import pytest


# --------------------------------------------------------------------------
# find_vm
# --------------------------------------------------------------------------

def _container_view(vms):
    container = MagicMock()
    container.view = vms
    return container


def test_find_vm_returns_matching_vm(guestexec):
    target = MagicMock(name="target"); target.name = "target"
    other = MagicMock(name="other"); other.name = "other"
    content = MagicMock()
    content.viewManager.CreateContainerView.return_value = _container_view([other, target])

    result = guestexec.find_vm(content, "target")

    assert result is target


def test_find_vm_returns_none_when_no_match(guestexec):
    other = MagicMock(); other.name = "other"
    content = MagicMock()
    content.viewManager.CreateContainerView.return_value = _container_view([other])

    assert guestexec.find_vm(content, "does-not-exist") is None


def test_find_vm_destroys_container_view_after_lookup(guestexec):
    """Leaking ContainerViews is a real, easy-to-hit ESXi resource limit --
    the finally: container.Destroy() must run whether or not a match is found."""
    content = MagicMock()
    container = _container_view([])
    content.viewManager.CreateContainerView.return_value = container

    guestexec.find_vm(content, "anything")

    container.Destroy.assert_called_once()


# --------------------------------------------------------------------------
# run()
# --------------------------------------------------------------------------

class _FakeHTTPResponse:
    def __init__(self, body: bytes):
        self._body = body

    def read(self):
        return self._body

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


def _si_with_pm_fm():
    si = MagicMock()
    content = MagicMock()
    si.RetrieveContent.return_value = content
    pm = content.guestOperationsManager.processManager
    fm = content.guestOperationsManager.fileManager
    return si, pm, fm


def test_run_success_path_returns_exit_code_and_output(guestexec, monkeypatch):
    si, pm, fm = _si_with_pm_fm()
    pm.StartProgramInGuest.return_value = 4242
    finished_proc = MagicMock(endTime="2026-01-01T00:00:00Z", exitCode=0)
    pm.ListProcessesInGuest.return_value = [finished_proc]

    finfo = MagicMock()
    finfo.url = "https://*/folder/ansible_guestexec_out.txt?dcPath=x"
    fm.InitiateFileTransferFromGuest.return_value = finfo

    monkeypatch.setenv("ESXI_HOST", "esxi1.lab.local")
    captured_url = {}

    def fake_urlopen(url, context=None, timeout=None):
        captured_url["url"] = url
        return _FakeHTTPResponse(b"command output")

    monkeypatch.setattr(guestexec.urllib.request, "urlopen", fake_urlopen)

    exit_code, output = guestexec.run(si, MagicMock(), MagicMock(), "whoami", timeout=30)

    assert exit_code == 0
    assert output == "command output"
    # the "*" placeholder in the guest-ops transfer URL must be replaced
    # with the real ESXi host, not left as a literal wildcard
    assert "esxi1.lab.local" in captured_url["url"]
    assert "*" not in captured_url["url"]


def test_run_no_wait_returns_immediately_without_polling(guestexec):
    si, pm, fm = _si_with_pm_fm()
    pm.StartProgramInGuest.return_value = 999

    exit_code, output = guestexec.run(si, MagicMock(), MagicMock(), "shutdown /r", timeout=30, no_wait=True)

    assert exit_code is None
    assert "999" in output
    pm.ListProcessesInGuest.assert_not_called()
    fm.InitiateFileTransferFromGuest.assert_not_called()


def test_run_raises_timeout_error_when_process_never_finishes(guestexec, monkeypatch):
    si, pm, fm = _si_with_pm_fm()
    pm.StartProgramInGuest.return_value = 1
    still_running = MagicMock(endTime=None)
    pm.ListProcessesInGuest.return_value = [still_running]

    # Drive the deadline check without a real sleep: two "while" checks
    # (out_path stamp, deadline calc, first loop check True, second loop
    # check False) then exit the loop via the while/else -> TimeoutError.
    times = iter([1000.0, 1000.0, 1000.0, 1006.0])
    monkeypatch.setattr(guestexec.time, "time", lambda: next(times))
    monkeypatch.setattr(guestexec.time, "sleep", lambda _seconds: None)

    with pytest.raises(TimeoutError):
        guestexec.run(si, MagicMock(), MagicMock(), "long-running", timeout=5)


def test_run_output_fetch_failure_yields_placeholder_not_a_crash(guestexec, monkeypatch):
    """If the command itself failed to start, the output file may never
    exist -- InitiateFileTransferFromGuest raising shouldn't blow up the
    whole run(), just degrade to a placeholder string."""
    si, pm, fm = _si_with_pm_fm()
    pm.StartProgramInGuest.return_value = 1
    pm.ListProcessesInGuest.return_value = [MagicMock(endTime="done", exitCode=1)]
    fm.InitiateFileTransferFromGuest.side_effect = RuntimeError("no such file")

    exit_code, output = guestexec.run(si, MagicMock(), MagicMock(), "bad-command", timeout=30)

    assert exit_code == 1
    assert "no such file" in output


# --------------------------------------------------------------------------
# main()
# --------------------------------------------------------------------------

def _set_required_env(monkeypatch, guest_password=True):
    monkeypatch.setenv("ESXI_HOST", "esxi1")
    monkeypatch.setenv("ESXI_USER", "root")
    monkeypatch.setenv("ESXI_PASSWORD", "hunter2")
    monkeypatch.setenv("GUEST_USER", "administrator")
    if guest_password:
        monkeypatch.setenv("GUEST_PASSWORD", "guestpw")


def test_main_credentials_are_never_argv_flags(guestexec):
    """Regression guard for the script's stated security property (see its
    module docstring): credentials must only ever be readable from argv
    flags, so `ps`/shell history/Ansible's command audit log never see
    them. Fails loudly if a future edit adds --password/--user etc."""
    parser_actions = guestexec.argparse.ArgumentParser()
    # Re-derive the same parser main() builds and inspect its flags.
    import inspect
    source = inspect.getsource(guestexec.main)
    assert "add_argument" in source
    for forbidden in ("--password", "--user", "--esxi-password", "--guest-password"):
        assert forbidden not in source


def test_main_missing_required_env_var_raises(monkeypatch, guestexec):
    # ESXI_HOST intentionally left unset.
    monkeypatch.setenv("ESXI_USER", "root")
    monkeypatch.setenv("ESXI_PASSWORD", "hunter2")
    monkeypatch.setenv("GUEST_USER", "administrator")
    monkeypatch.setattr("sys.argv", ["vmware_guestexec.py", "--vm-name", "dc01", "--command", "whoami"])

    with pytest.raises(KeyError):
        guestexec.main()


def test_main_returns_2_and_disconnects_when_vm_not_found(monkeypatch, guestexec, capsys):
    _set_required_env(monkeypatch)
    monkeypatch.setattr("sys.argv", ["vmware_guestexec.py", "--vm-name", "missing-vm", "--command", "whoami"])

    fake_si = MagicMock()
    monkeypatch.setattr(guestexec, "SmartConnect", lambda **kwargs: fake_si)
    monkeypatch.setattr(guestexec, "Disconnect", MagicMock())
    monkeypatch.setattr(guestexec, "find_vm", lambda content, name: None)

    rc = guestexec.main()

    assert rc == 2
    assert "missing-vm" in capsys.readouterr().err
    guestexec.Disconnect.assert_called_once_with(fake_si)


def test_main_no_wait_returns_0_even_though_exit_code_is_none(monkeypatch, guestexec):
    _set_required_env(monkeypatch)
    monkeypatch.setattr(
        "sys.argv",
        ["vmware_guestexec.py", "--vm-name", "dc01", "--command", "shutdown /r", "--no-wait"],
    )
    monkeypatch.setattr(guestexec, "SmartConnect", lambda **kwargs: MagicMock())
    monkeypatch.setattr(guestexec, "Disconnect", MagicMock())
    monkeypatch.setattr(guestexec, "find_vm", lambda content, name: MagicMock())
    monkeypatch.setattr(guestexec, "run", lambda *a, **kw: (None, "<fire-and-forget>"))

    assert guestexec.main() == 0


def test_main_returns_1_when_exit_code_is_none_and_waited(monkeypatch, guestexec):
    """Distinguishes the --no-wait case above from a *waited* run whose
    exit code somehow never got set -- that should read as a failure (1),
    not silently succeed."""
    _set_required_env(monkeypatch)
    monkeypatch.setattr("sys.argv", ["vmware_guestexec.py", "--vm-name", "dc01", "--command", "whoami"])
    monkeypatch.setattr(guestexec, "SmartConnect", lambda **kwargs: MagicMock())
    monkeypatch.setattr(guestexec, "Disconnect", MagicMock())
    monkeypatch.setattr(guestexec, "find_vm", lambda content, name: MagicMock())
    monkeypatch.setattr(guestexec, "run", lambda *a, **kw: (None, "no output"))

    assert guestexec.main() == 1


def test_main_propagates_the_command_exit_code(monkeypatch, guestexec):
    _set_required_env(monkeypatch)
    monkeypatch.setattr("sys.argv", ["vmware_guestexec.py", "--vm-name", "dc01", "--command", "exit 17"])
    monkeypatch.setattr(guestexec, "SmartConnect", lambda **kwargs: MagicMock())
    monkeypatch.setattr(guestexec, "Disconnect", MagicMock())
    monkeypatch.setattr(guestexec, "find_vm", lambda content, name: MagicMock())
    monkeypatch.setattr(guestexec, "run", lambda *a, **kw: (17, "some output"))

    assert guestexec.main() == 17


def test_main_writes_command_output_to_stdout(monkeypatch, guestexec, capsys):
    _set_required_env(monkeypatch)
    monkeypatch.setattr("sys.argv", ["vmware_guestexec.py", "--vm-name", "dc01", "--command", "whoami"])
    monkeypatch.setattr(guestexec, "SmartConnect", lambda **kwargs: MagicMock())
    monkeypatch.setattr(guestexec, "Disconnect", MagicMock())
    monkeypatch.setattr(guestexec, "find_vm", lambda content, name: MagicMock())
    monkeypatch.setattr(guestexec, "run", lambda *a, **kw: (0, "administrator\n"))

    guestexec.main()

    assert capsys.readouterr().out == "administrator\n"
