import pytest

from tacit import Schema, parse_json
from tacit.format_config import (
    FormatConfig,
    FormatConfigError,
    FormatterOptions,
    local_settings,
    resolve_config,
)


def test_defaults_and_paths_apply_in_source_order():
    schema = Schema.from_value(
        parse_json(
            '{"x-tacit-format":{"profile":"compact","defaults":{"inlineLists":true,"tables":true},'
            '"paths":{"/a~1b":"block","/rows/01":"markers","/missing":"named","/rows/0":"groups"}}}'
        )
    )
    document = parse_json('{"a/b":[],"rows":[{}]}')
    options = FormatterOptions(
        schema_format=True,
        inline_lists=False,
        format_config=FormatConfig(
            {"defaults": {"tables": False}, "paths": {"/a~1b": "inline"}}
        ),
    )
    config = resolve_config(document, schema.root, options)
    assert config.compact and not config.core.inline_lists and not config.core.tables
    assert config.paths == {("a/b",): "inline", ("rows", "0"): "groups"}


@pytest.mark.parametrize(
    "config",
    [
        {"defaults": {"lineWidth": 0}},
        {"defaults": {"lineWidth": True}},
        {"defaults": {"lineWidth": 9_007_199_254_740_992}},
        {"defaults": {"inlineLists": "true"}},
        {"defaults": {"layout": "inline"}},
        {"profile": "unknown"},
        {"paths": {"/~2": "table"}},
        {"paths": {"a": "table"}},
        {"paths": {"/a": "unknown"}},
    ],
)
def test_invalid_config_reports_format_error(config):
    with pytest.raises(FormatConfigError, match="format config"):
        FormatConfig(config)


def test_local_config_error_reports_data_pointer():
    schema = Schema.from_value(
        parse_json('{"properties":{"a/b":{"x-tacit-format":{"inlineLists":true}}}}')
    )
    config = resolve_config(
        {"a/b": []}, schema.root, FormatterOptions(schema_format=True)
    )
    with pytest.raises(FormatConfigError, match=r'data JSON Pointer "/a~1b"'):
        local_settings(schema.root.property("a/b"), config.descend("a/b"))
