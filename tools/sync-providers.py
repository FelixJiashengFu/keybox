"""Regenerate the compiled-in Swift presets from Providers.cs or verify with --check.

No generator or data file is needed at build time or at runtime. Each C# row is a
single new(...) using JSON-compatible string/array literals and a TestKind member.
"""
import argparse
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
CS = ROOT / "src/KeyBox/Core/Providers.cs"
SWIFT = ROOT / "mac/Sources/KeyBoxCore/Providers.swift"
FIELDS = ("name", "color", "baseUrl", "envVar", "consoleUrl", "test", "envHints", "keyPrefixes")


def swift_row(row):
    line = row.strip()
    if not line.startswith("new(") or not line.endswith("),"):
        raise ValueError(f"Unrecognized preset: {line}")
    values = json.loads("[" + re.sub(r", TestKind\.(\w+), ", r', "\1", ', line[4:-2]) + "]")
    if len(values) != len(FIELDS):
        raise ValueError(f"Unexpected preset shape: {line}")
    args = {key: json.dumps(value, ensure_ascii=False) for key, value in zip(FIELDS, values)}
    kind = values[5]
    args["test"] = "." + (kind[0].lower() + kind[1:]).replace("openAiModels", "openAIModels")
    return "        .init(" + ", ".join(f"{k}: {v}" for k, v in args.items()) + "),\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Fail on stale presets instead of writing")
    args = parser.parse_args()
    source = CS.read_text(encoding="utf-8")
    rows = source.split("ProviderPreset[] All =\n    [\n", 1)[1].split("\n    ];", 1)[0].splitlines()
    swift = SWIFT.read_text(encoding="utf-8")
    start = "public static let all: [ProviderPreset] = [\n"
    head, tail = swift.split(start)
    _, rest = tail.split("\n    ]", 1)
    expected = head + start + "".join(map(swift_row, rows)) + "    ]" + rest
    if swift != expected:
        if args.check:
            raise SystemExit("Swift presets are stale. Run python tools/sync-providers.py")
        SWIFT.write_bytes(expected.encode("utf-8"))
    print(f"{len(rows)} presets in sync")


if __name__ == "__main__":
    main()
