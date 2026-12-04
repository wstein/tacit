"""Convert pilot records between JSON and the YAML and XML baseline forms."""

import json
import re
import sys
import xml.etree.ElementTree as ET

import yaml


NS = "http://www.w3.org/2005/xpath-functions"
ET.register_namespace("", NS)
JSON_NUMBER = re.compile(r"-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?")


class Number(str):
    """Preserve the spelling of a JSON number during conversion."""


class BaselineDumper(yaml.SafeDumper):
    def ignore_aliases(self, data):
        return True


def represent_number(dumper, value):
    kind = "float" if re.search(r"[.eE]", value) else "int"
    return dumper.represent_scalar("tag:yaml.org,2002:" + kind, value)


BaselineDumper.add_representer(Number, represent_number)


def number(text):
    if not JSON_NUMBER.fullmatch(text):
        raise ValueError(f"Expected a JSON-compatible number: {text!r}")
    return Number(text)


def as_json(value):
    if isinstance(value, Number):
        return value
    if isinstance(value, dict):
        return "{" + ",".join(json.dumps(key) + ":" + as_json(item) for key, item in value.items()) + "}"
    if isinstance(value, list):
        return "[" + ",".join(map(as_json, value)) + "]"
    return json.dumps(value, ensure_ascii=False)


def unique_pairs(items):
    result = {}
    for key, value in items:
        if not isinstance(key, str) or isinstance(key, Number) or key in result:
            raise ValueError(f"Expected a unique string key: {key!r}")
        result[key] = value
    return result


def read_yaml(node, ancestors=frozenset()):
    if node is None or node in ancestors:
        raise ValueError("Expected a YAML document without recursive aliases")
    ancestors |= {node}
    kind = node.tag.removeprefix("tag:yaml.org,2002:")
    if kind == "map":
        return unique_pairs((read_yaml(key, ancestors), read_yaml(value, ancestors)) for key, value in node.value)
    if kind == "seq":
        return [read_yaml(item, ancestors) for item in node.value]
    if kind == "str":
        return node.value
    if kind in {"int", "float"}:
        return number(node.value)
    if kind == "bool" and node.value.lower() in {"true", "false"}:
        return node.value.lower() == "true"
    if kind == "null":
        return None
    raise ValueError(f"Unsupported YAML tag or value: {kind}")


def to_xml(value, key=None):
    if value is None:
        kind, text = "null", None
    elif isinstance(value, bool):
        kind, text = "boolean", json.dumps(value)
    elif isinstance(value, Number):
        kind, text = "number", value
    elif isinstance(value, str):
        kind, text = "string", value
    elif isinstance(value, list):
        kind, text = "array", None
    else:
        kind, text = "map", None
    node = ET.Element(f"{{{NS}}}{kind}", {} if key is None else {"key": key})
    node.text = text
    if isinstance(value, dict):
        node.extend(to_xml(item, name) for name, item in value.items())
    elif isinstance(value, list):
        node.extend(map(to_xml, value))
    return node


def from_xml(node, keyed=False):
    if set(node.attrib) != ({"key"} if keyed else set()) or not node.tag.startswith(f"{{{NS}}}"):
        raise ValueError("Expected W3C JSON-to-XML element and attributes")
    kind = node.tag.split("}", 1)[1]
    text = node.text or ""
    if kind in {"map", "array"}:
        if text.strip() or any((child.tail or "").strip() for child in node):
            raise ValueError("Unexpected text in XML container")
        if kind == "map":
            return unique_pairs((child.get("key"), from_xml(child, True)) for child in node)
        return [from_xml(child) for child in node]
    if len(node):
        raise ValueError("Unexpected children in XML scalar")
    if kind == "string":
        return text
    if kind == "number":
        return number(text.strip())
    if kind == "boolean" and text.strip() in {"true", "false"}:
        return text.strip() == "true"
    if kind == "null" and not text.strip():
        return None
    raise ValueError(f"Unsupported XML value: {kind}")


def main():
    operation, syntax = sys.argv[1:]
    text = sys.stdin.read()
    if operation == "encode":
        value = json.loads(text, parse_int=number, parse_float=number, object_pairs_hook=unique_pairs)
        if syntax == "yaml":
            print(yaml.dump(value, Dumper=BaselineDumper, allow_unicode=True, sort_keys=False), end="")
        else:
            node = to_xml(value)
            ET.indent(node, space="  ")
            print(ET.tostring(node, encoding="unicode", short_empty_elements=True))
    elif syntax == "yaml":
        print(as_json(read_yaml(yaml.compose(text, Loader=yaml.SafeLoader))))
    else:
        if "<!DOCTYPE" in text:
            raise ValueError("XML document types are outside the comparison mapping")
        print(as_json(from_xml(ET.fromstring(text))))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, ET.ParseError, yaml.YAMLError) as error:
        sys.exit(str(error))
