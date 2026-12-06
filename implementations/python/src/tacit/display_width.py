"""Tacit column widths from the pinned Unicode data."""

from bisect import bisect_right

from ._width_data import (
    EMOJI,
    EMOJI_CHARACTER,
    MODIFIER,
    MODIFIER_BASE,
    PICTOGRAPHIC,
    SPACING,
    WIDE,
    ZERO,
)

Range = tuple[int, int]


def _contains(ranges: tuple[Range, ...], point: int) -> bool:
    index = bisect_right(ranges, (point, 0x10FFFF)) - 1
    return index >= 0 and point <= ranges[index][1]


def measure(text: str) -> int:
    """Return display columns using the Unicode revision pinned by Tacit."""
    total = last = keycap_state = 0
    base = join_next = regional = False
    previous = -1
    for char in text:
        point = ord(char)
        indicator = 0x1F1E6 <= point <= 0x1F1FF
        keycap = point == 0x20E3 and keycap_state > 0
        keycap_base = point in (0x23, 0x2A) or 0x30 <= point <= 0x39
        if point in (0xFE0E, 0xFE0F) or keycap:
            if last and (point != 0xFE0F or _contains(EMOJI_CHARACTER, previous)):
                adjusted = 1 if point == 0xFE0E else 2
                total += adjusted - last
                last = adjusted
        elif not _contains(ZERO, point) and not (
            _contains(MODIFIER, point) and _contains(MODIFIER_BASE, previous)
        ):
            if (join_next and _contains(PICTOGRAPHIC, point)) or (
                regional and indicator
            ):
                last = 0
            elif _contains(SPACING, point):
                last = 1
            elif indicator or _contains(EMOJI, point) or _contains(WIDE, point):
                last = 2
            else:
                last = 1
            total += last
            base = True
        join_next = point == 0x200D and base
        regional = indicator and not regional
        keycap_state = (
            1 if keycap_base else 2 if point == 0xFE0F and keycap_state == 1 else 0
        )
        previous = point
    return total
