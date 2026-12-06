"""Public Core encoder and decoder options."""

from collections.abc import Sequence
from dataclasses import dataclass
from typing import Literal

from ._defaults import (
    BOOLEAN_STYLE_DEFAULT,
    INLINE_LISTS_DEFAULT,
    INLINE_MAPS_DEFAULT,
    KEY_COLON_DEFAULT,
    LIST_SEPARATOR_DEFAULT,
    MARKERS_DEFAULT,
    TABLES_DEFAULT,
)
from .value import Value


@dataclass(frozen=True, slots=True)
class DecodeOptions:
    registry: Sequence[Value] = ()
    draft: str = ""
    strict: bool = False


@dataclass(frozen=True, slots=True)
class EncodeOptions(DecodeOptions):
    key_colon: Literal["omit", "maps", "prefer"] = KEY_COLON_DEFAULT
    boolean_style: Literal["true-false", "yes-no", "on-off"] = BOOLEAN_STYLE_DEFAULT
    list_separator: Literal["auto", "space", "comma"] = LIST_SEPARATOR_DEFAULT
    inline_lists: bool = INLINE_LISTS_DEFAULT
    inline_maps: bool = INLINE_MAPS_DEFAULT
    tables: bool = TABLES_DEFAULT
    markers: bool = MARKERS_DEFAULT
    flat_brackets: bool = False
    schema_ref: str | None = None
