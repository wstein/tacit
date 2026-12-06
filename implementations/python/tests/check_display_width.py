"""Width driver for the shared all-scalar conformance check."""

import json
import sys

from tacit.display_width import measure


def main() -> None:
    widths = bytes(
        measure(chr(point))
        for point in range(0x110000)
        if not 0xD800 <= point <= 0xDFFF
    )
    sequence_widths = [measure(text) for text in json.load(sys.stdin)]
    sys.stdout.buffer.write(widths)
    sys.stdout.buffer.write(json.dumps(sequence_widths).encode("ascii"))


if __name__ == "__main__":
    main()
