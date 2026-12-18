"""Tests for version helpers, cache, and resources (network mocked)."""

from __future__ import annotations

import json

from baybe_mcp import cache, introspect, recipes, version


# ---------------------------------------------------------------------------
# version helpers
# ---------------------------------------------------------------------------


class TestVersion:
    def test_detects_installed_version(self):
        v = version.get_baybe_version()
        assert v is not None
        assert v.count(".") >= 2  # e.g. 0.15.0

    def test_docs_url_contains_version(self):
        v = version.get_baybe_version()
        assert version.docs_base_url(v).endswith(v)

    def test_docs_url_latest_fallback(self, monkeypatch):
        # When the version cannot be detected, fall back to 'latest'.
        monkeypatch.setattr(version, "get_baybe_version", lambda: None)
        assert version.docs_base_url(None).endswith("latest")


# ---------------------------------------------------------------------------
# cache version-guard
# ---------------------------------------------------------------------------


class TestCache:
    def test_cache_invalid_before_build(self, tmp_path):
        assert cache.is_cache_valid(tmp_path) is False

    def test_cache_valid_after_matching_build(self, tmp_path):
        recipes_dir = tmp_path / "recipes"
        cache.write_manifest(
            tmp_path,
            version.get_baybe_version(),
            cache.recipes_hash(recipes_dir),
        )
        assert cache.is_cache_valid(tmp_path, recipes_dir=recipes_dir) is True

    def test_cache_invalid_on_version_mismatch(self, tmp_path):
        cache.write_manifest(tmp_path, "0.0.0-not-installed")
        assert cache.is_cache_valid(tmp_path) is False

    def test_cache_invalid_on_recipes_change(self, tmp_path):
        recipes_dir = tmp_path / "recipes"
        recipes_dir.mkdir()
        (recipes_dir / "a.md").write_text("# A")
        cache.write_manifest(
            tmp_path,
            version.get_baybe_version(),
            cache.recipes_hash(recipes_dir),
        )
        assert cache.is_cache_valid(tmp_path, recipes_dir=recipes_dir) is True
        # Editing a recipe invalidates the cache.
        (recipes_dir / "a.md").write_text("# A changed")
        assert cache.is_cache_valid(tmp_path, recipes_dir=recipes_dir) is False


# ---------------------------------------------------------------------------
# introspection: types + schema
# ---------------------------------------------------------------------------


class TestIntrospection:
    def test_types_tree_grouped(self):
        tree = introspect.build_types_tree()
        assert "Parameter" in tree
        names = {e["type"] for e in tree["Parameter"]}
        assert "NumericalDiscreteParameter" in names

    def test_schema_has_fields(self):
        schema = introspect.build_schema("NumericalDiscreteParameter")
        assert "values" in schema["fields"]
        assert schema["fields"]["name"]["required"] is True

    def test_schema_lists_alternative_constructors(self):
        schema = introspect.build_schema("SearchSpace")
        assert "from_product" in schema["constructors"]
        assert "from_json" not in schema["constructors"]

    def test_schema_nested_ref(self):
        schema = introspect.build_schema("SingleTargetObjective")
        assert schema["fields"]["target"]["$ref"] == "baybe://schema/Target"


# ---------------------------------------------------------------------------
# recipes (network mocked)
# ---------------------------------------------------------------------------


class TestRecipes:
    def test_index_success(self, monkeypatch):
        def fake_fetch(url, timeout=10.0):
            if url.endswith("examples?ref=" + (version.get_baybe_version() or "")):
                return json.dumps([{"name": "Basics", "type": "dir"}])
            if "examples/Basics" in url:
                return json.dumps([{"name": "start.py", "type": "file"}])
            return None

        monkeypatch.setattr(recipes, "fetch_text", fake_fetch)
        idx = recipes.build_recipes_index()
        assert "Basics" in idx["topics"]
        assert idx["topics"]["Basics"][0]["file"] == "start.py"
        assert idx["topics"]["Basics"][0]["source"] == "docs"

    def test_index_offline_fallback(self, monkeypatch):
        monkeypatch.setattr(recipes, "fetch_text", lambda *a, **k: None)
        idx = recipes.build_recipes_index()
        assert idx["topics"] == {}
        assert "link" in idx

    def test_user_recipes_merged(self, monkeypatch, tmp_path):
        monkeypatch.setattr(recipes, "fetch_text", lambda *a, **k: None)
        recipes_dir = tmp_path / "recipes"
        (recipes_dir / "Nested").mkdir(parents=True)
        (recipes_dir / "top.md").write_text("# Top")
        (recipes_dir / "Nested" / "inner.md").write_text("# Inner")

        idx = recipes.build_recipes_index(recipes_dir)
        # Top-level files go under Custom_Recipes; subfolders become topics.
        assert idx["topics"]["Custom_Recipes"][0]["file"] == "top.md"
        assert idx["topics"]["Custom_Recipes"][0]["source"] == "user"
        assert idx["topics"]["Nested"][0]["file"] == "inner.md"

    def test_user_recipes_absent_dir(self, monkeypatch, tmp_path):
        monkeypatch.setattr(recipes, "fetch_text", lambda *a, **k: None)
        idx = recipes.build_recipes_index(tmp_path / "does_not_exist")
        assert idx["topics"] == {}


def test_build_bakes_pages_for_offline_serving(monkeypatch, tmp_path):
    """Concept pages and doc recipes are cached at build time, not on first use.

    Deployed containers can't reach GitHub at run time (egress firewall), so
    anything not baked into the cache is unavailable.
    """
    import baybe_mcp.concepts as concepts
    from baybe_mcp import server

    v = version.get_baybe_version()

    def fake_github(url, timeout=10.0):
        pages = {
            f"docs/concepts?ref={v}": json.dumps(
                [{"name": "serialization.md", "type": "file"}]
            ),
            "docs/concepts/serialization.md": "# Serialization",
            f"examples?ref={v}": json.dumps([{"name": "Basics", "type": "dir"}]),
            f"examples/Basics?ref={v}": json.dumps(
                [{"name": "start.py", "type": "file"}]
            ),
            "examples/Basics/start.py": "print('recipe')",
        }
        return next((body for end, body in pages.items() if url.endswith(end)), None)

    monkeypatch.setattr(concepts, "fetch_text", fake_github)
    monkeypatch.setattr(recipes, "fetch_text", fake_github)
    server._build_concepts(tmp_path)
    server._build_recipes(tmp_path)

    offline = lambda *a, **k: None  # noqa: E731
    monkeypatch.setattr(concepts, "fetch_text", offline)
    monkeypatch.setattr(recipes, "fetch_text", offline)
    monkeypatch.setattr(server, "_CACHE_DIR", str(tmp_path))
    monkeypatch.setattr(server, "_RECIPES_DIR", str(tmp_path / "no_user_recipes"))
    assert server.get_concept("serialization") == "# Serialization"
    assert server.get_recipe("Basics", "start.py") == "print('recipe')"
