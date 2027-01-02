"""Write a Java Properties file without changing values containing separators or escapes."""

import argparse
import os
from pathlib import Path


ENVIRONMENT_NAMES = {
    "storeFile": "DSH_RELEASE_STORE_FILE",
    "storePassword": "DSH_RELEASE_STORE_PASSWORD",
    "keyAlias": "DSH_RELEASE_KEY_ALIAS",
    "keyPassword": "DSH_RELEASE_KEY_PASSWORD",
}


def escape_property(value: str) -> str:
    escaped = []
    for character in value:
        if character == "\\":
            escaped.append("\\\\")
        elif character == " ":
            escaped.append("\\ ")
        elif character == "\t":
            escaped.append("\\t")
        elif character == "\n":
            escaped.append("\\n")
        elif character == "\r":
            escaped.append("\\r")
        elif character == "\f":
            escaped.append("\\f")
        elif character in "=:#!":
            escaped.append("\\" + character)
        elif ord(character) < 0x20 or ord(character) > 0x7E:
            code_point = ord(character)
            if code_point <= 0xFFFF:
                escaped.append(f"\\u{code_point:04x}")
            else:
                scalar = code_point - 0x10000
                high = 0xD800 + (scalar >> 10)
                low = 0xDC00 + (scalar & 0x3FF)
                escaped.extend((f"\\u{high:04x}", f"\\u{low:04x}"))
        else:
            escaped.append(character)
    return "".join(escaped)


def write_release_properties(path: Path) -> None:
    values = {
        name: os.environ[ENVIRONMENT_NAMES[name]]
        for name in ENVIRONMENT_NAMES
    }
    contents = "".join(
        f"{name}={escape_property(values[name])}\n"
        for name in ENVIRONMENT_NAMES
    )
    path.write_text(contents, encoding="ascii", newline="\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    args = parser.parse_args()
    write_release_properties(args.path)


if __name__ == "__main__":
    main()
