"""Tests for the worker dispatch and handler functions."""

import sys
import os
import json
import subprocess
import pytest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from worker import handle_ping, HANDLERS


class TestHandlePing:
    def test_returns_pong(self):
        result = handle_ping({})
        assert result == {"status": "pong"}

    def test_ignores_extra_fields(self):
        result = handle_ping({"id": 1, "command": "ping", "extra": "stuff"})
        assert result == {"status": "pong"}


class TestHandlers:
    def test_all_commands_registered(self):
        expected = {"ping", "optimize", "edivisive", "forecast", "usl"}
        assert set(HANDLERS.keys()) == expected

    def test_handlers_are_callable(self):
        for name, handler in HANDLERS.items():
            assert callable(handler), f"Handler for '{name}' is not callable"


class TestWorkerProcess:
    """Integration tests that run worker.py as a subprocess."""

    def _send_command(self, proc, command, payload=None):
        request = {"command": command, "id": 1}
        if payload:
            request.update(payload)
        proc.stdin.write(json.dumps(request) + "\n")
        proc.stdin.flush()
        line = proc.stdout.readline()
        return json.loads(line)

    @pytest.fixture
    def worker_proc(self):
        worker_path = os.path.join(os.path.dirname(__file__), "..", "worker.py")
        proc = subprocess.Popen(
            [sys.executable, "-u", worker_path],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            cwd=os.path.dirname(worker_path),
        )
        yield proc
        proc.stdin.close()
        proc.terminate()
        proc.wait(timeout=5)

    def test_ping_via_subprocess(self, worker_proc):
        response = self._send_command(worker_proc, "ping")
        assert response["ok"] is True
        assert response["id"] == 1
        assert response["result"]["status"] == "pong"

    def test_unknown_command_via_subprocess(self, worker_proc):
        response = self._send_command(worker_proc, "nonexistent")
        assert response["ok"] is False
        assert "unknown command" in response["error"]

    def test_multiple_requests_via_subprocess(self, worker_proc):
        for i in range(3):
            request = {"command": "ping", "id": i + 1}
            worker_proc.stdin.write(json.dumps(request) + "\n")
            worker_proc.stdin.flush()
            line = worker_proc.stdout.readline()
            response = json.loads(line)
            assert response["ok"] is True
            assert response["id"] == i + 1

    def test_malformed_json_returns_error(self, worker_proc):
        worker_proc.stdin.write("not valid json\n")
        worker_proc.stdin.flush()
        line = worker_proc.stdout.readline()
        response = json.loads(line)
        assert response["ok"] is False
        assert "error" in response
