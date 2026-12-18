"""Tests that resource tools return the same content as their resources.

These guard against drift between the tool and resource endpoints.
"""

from __future__ import annotations

import json

from baybe_mcp import server


class TestToolResourceParity:
    def test_list_types_matches_resource(self):
        assert server.list_types() == server.types_resource()

    def test_get_schema_matches_resource(self):
        assert server.get_schema("NumericalDiscreteParameter") == (
            server.schema_resource("NumericalDiscreteParameter")
        )

    def test_get_docs_links_matches_resource(self):
        assert server.get_docs_links() == server.docs_resource()

    def test_list_concepts_matches_resource(self, monkeypatch):
        import baybe_mcp.concepts as concepts

        monkeypatch.setattr(concepts, "fetch_text", lambda *a, **k: None)
        assert server.list_concepts() == server.concepts_index_resource()

    def test_list_recipes_matches_resource(self, monkeypatch):
        import baybe_mcp.recipes as recipes

        monkeypatch.setattr(recipes, "fetch_text", lambda *a, **k: None)
        assert server.list_recipes() == server.recipes_index_resource()


def test_server_exposes_workflow_instructions():
    """The server publishes workflow guidance mentioning the key steps."""
    instructions = server.mcp._mcp_server.instructions
    assert instructions
    for keyword in ("validate", "recommend", "concept", "schema", "serialization"):
        assert keyword in instructions


class TestResourceToolsContent:
    def test_get_schema_unknown_type(self):
        result = json.loads(server.get_schema("NoSuchType"))
        assert "error" in result

    def test_get_recipe_offline(self, monkeypatch, tmp_path):
        import baybe_mcp.recipes as recipes

        monkeypatch.setattr(server, "_CACHE_DIR", str(tmp_path))
        monkeypatch.setattr(server, "_RECIPES_DIR", str(tmp_path / "recipes"))
        monkeypatch.setattr(recipes, "fetch_text", lambda *a, **k: None)
        result = json.loads(server.get_recipe("Serialization", "validate_config.py"))
        assert "error" in result

    def test_get_recipe_user(self, monkeypatch, tmp_path):
        recipes_dir = tmp_path / "recipes"
        recipes_dir.mkdir()
        (recipes_dir / "howto.md").write_text("# How To")

        monkeypatch.setattr(server, "_CACHE_DIR", str(tmp_path / "cache"))
        monkeypatch.setattr(server, "_RECIPES_DIR", str(recipes_dir))
        assert server.get_recipe("Custom_Recipes", "howto.md") == "# How To"


class TestPathTraversal:
    """Names from clients must not reach files outside their directories."""

    BAD_NAMES = ["../secret.md", "..", "/etc/passwd", "a/b", "a\\b", ""]

    def _setup(self, monkeypatch, tmp_path):
        import baybe_mcp.concepts as concepts
        import baybe_mcp.recipes as recipes

        cache = tmp_path / "cache"
        (cache / "recipes" / "T").mkdir(parents=True)
        (tmp_path / "secret.md").write_text("SECRET")
        monkeypatch.setattr(server, "_CACHE_DIR", str(cache))
        monkeypatch.setattr(server, "_RECIPES_DIR", str(tmp_path / "recipes"))
        fetched = []
        fake = lambda url, *a, **k: fetched.append(url)  # noqa: E731
        monkeypatch.setattr(recipes, "fetch_text", fake)
        monkeypatch.setattr(concepts, "fetch_text", fake)
        return fetched

    def test_get_recipe_rejects_traversal(self, monkeypatch, tmp_path):
        fetched = self._setup(monkeypatch, tmp_path)
        for bad in self.BAD_NAMES:
            for args in (("T", bad), (bad, "x.md"), ("Custom_Recipes", bad)):
                result = server.get_recipe(*args)
                assert "SECRET" not in result
                assert "Invalid recipe" in json.loads(result)["error"]
        assert fetched == []

    def test_get_recipe_relative_escape_blocked(self, monkeypatch, tmp_path):
        self._setup(monkeypatch, tmp_path)
        result = server.get_recipe("..", "../../secret.md")
        assert "SECRET" not in result

    def test_get_concept_rejects_traversal(self, monkeypatch, tmp_path):
        fetched = self._setup(monkeypatch, tmp_path)
        for bad in self.BAD_NAMES:
            result = server.get_concept(bad)
            assert "Invalid concept name" in json.loads(result)["error"]
        assert fetched == []

    def test_get_schema_rejects_traversal(self):
        for bad in self.BAD_NAMES:
            result = json.loads(server.get_schema(bad))
            assert "Invalid type name" in result["error"]


class TestAllowedHosts:
    """Requests addressed to the configured public hostname must be accepted."""

    HOST = "baybe-mcp.example.com"

    def _app(self, monkeypatch, hosts):
        from mcp.server.fastmcp import FastMCP

        app = FastMCP("t")
        monkeypatch.setattr(app.settings, "transport_security", server._transport_security(hosts))
        return app.streamable_http_app()

    def _post(self, app, host):
        from starlette.testclient import TestClient

        body = {
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": {
                "protocolVersion": "2025-06-18",
                "capabilities": {},
                "clientInfo": {"name": "t", "version": "0"},
            },
        }
        with TestClient(app, base_url=f"https://{host}") as client:
            return client.post(
                "/mcp",
                json=body,
                headers={"Accept": "application/json, text/event-stream"},
            )

    def test_configured_host_accepted(self, monkeypatch):
        response = self._post(self._app(monkeypatch, [self.HOST]), self.HOST)
        assert response.status_code == 200

    def test_other_host_rejected(self, monkeypatch):
        response = self._post(self._app(monkeypatch, [self.HOST]), "evil.example.com")
        assert response.status_code == 421

    def test_env_var_populates_cli(self, monkeypatch):
        monkeypatch.setenv("BAYBEMCP_ALLOWED_HOSTS", f" {self.HOST} ,other.example.com")
        captured = {}
        monkeypatch.setattr(server, "_run_server", lambda args: captured.update(vars(args)))
        server.main(["run", "--transport", "streamable-http"])
        assert captured["allowed_hosts"] == [self.HOST, "other.example.com"]


def test_allowed_hosts_env_var_survives_baybe_import():
    """BayBE refuses unknown BAYBE_* env vars at import; ours must not collide."""
    import os
    import subprocess
    import sys

    env = {**os.environ, "BAYBEMCP_ALLOWED_HOSTS": "baybe-mcp.example.com"}
    result = subprocess.run(
        [sys.executable, "-c", "import baybe_mcp.server"],
        env=env,
        capture_output=True,
        text=True,
        timeout=300,
    )
    assert result.returncode == 0, result.stderr


def test_healthz_bypasses_host_allow_list(monkeypatch):
    """The ALB probes by task IP, which isn't an allowed Host for /mcp."""
    from starlette.testclient import TestClient

    monkeypatch.setattr(
        server.mcp.settings,
        "transport_security",
        server._transport_security(["baybe-mcp.example.com"]),
    )
    app = server.mcp.streamable_http_app()
    with TestClient(app, base_url="http://172.29.35.47:8000") as client:
        response = client.get("/healthz")
    assert response.status_code == 200
    assert response.json()["status"] == "ok"
