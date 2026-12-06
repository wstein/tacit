import sys
from pathlib import Path

from tacit.__main__ import _registry, main


def test_cli_registry_loads_official_files_without_schema_suffix(
    tmp_path, monkeypatch, capsys
):
    registry = Path(__file__).resolve().parents[3] / "examples/json-schema-2020-12"
    schema = tmp_path / "schema.json"
    schema.write_text(
        '{"$ref":"https://json-schema.org/draft/2020-12/meta/core#/properties/$id"}',
        encoding="utf-8",
    )
    document = tmp_path / "document.tacit"
    document.write_text("42\n", encoding="utf-8")
    monkeypatch.setattr(
        sys,
        "argv",
        ["tacit-py", "decode", str(schema), str(document), "--registry", str(registry)],
    )
    assert main() == 0
    assert capsys.readouterr().out == '"42"\n'


def test_registry_resolves_a_tacit_meta_schema_before_its_dependent(tmp_path):
    (tmp_path / "a-dependent.tacit").write_text(
        "$schema https://example.test/meta#\n$id https://example.test/schema\ncustom 42\n",
        encoding="utf-8",
    )
    (tmp_path / "z-meta.tacit").write_text(
        "$id https://example.test/meta\ntype object\nproperties\n  custom string\n",
        encoding="utf-8",
    )
    registry = _registry([tmp_path])
    assert len(registry) == 2
    assert registry[1] == {"$id": "https://example.test/schema", "custom": "42"}


def test_cli_sidecar_schema_defaults_and_explicit_flags(tmp_path, monkeypatch, capsys):
    schema = tmp_path / "schema.json"
    schema.write_text(
        '{"type":"object","properties":{"tags":{"type":"array","items":{"type":"string"}}},'
        '"x-tacit-format":{"defaults":{"inlineLists":true}}}',
        encoding="utf-8",
    )
    document = tmp_path / "source.tacit"
    document.write_text("$schema schema.json\n# tags\ntags a b\n", encoding="utf-8")
    config = tmp_path / "sample.format.json"
    config.write_text('{"defaults":{"inlineLists":false}}', encoding="utf-8")
    monkeypatch.setattr(
        sys,
        "argv",
        [
            "tacit-py",
            "format",
            str(document),
            "--schema-format",
            "--format-config",
            str(config),
        ],
    )
    assert main() == 0
    assert capsys.readouterr().out == "$schema schema.json\n# tags\ntags\n  a\n  b\n"
    json_doc = tmp_path / "source.json"
    json_doc.write_text('{"tags":["a","b"]}', encoding="utf-8")
    monkeypatch.setattr(
        sys,
        "argv",
        [
            "tacit-py",
            "encode",
            str(schema),
            str(json_doc),
            "--schema-format",
            "--format-config",
            str(config),
            "--inline-lists",
        ],
    )
    assert main() == 0
    assert capsys.readouterr().out == "tags a b\n"
