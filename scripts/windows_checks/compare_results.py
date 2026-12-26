#!/usr/bin/env python3
"""Vergleicht vollständige Ergebnisse aus verify_formats.py --write-results."""

import argparse
import hashlib
import json
from pathlib import Path
import sys

sys.dont_write_bytecode = True
from verify_formats import CASES, require


def load(path):
    results = json.loads(path.read_bytes())
    require(set(results) == {case.family for case in CASES}, f"Unvollständige Formatliste in {path}")
    for family, item in results.items():
        files = item["files"]
        markdown = item["markdown"]
        names = {name for name, digest in files.items() if digest and name.endswith(".md")}
        require(names and names == set(markdown), f"Markdown fehlt für {family} in {path}")
        for name, text in markdown.items():
            require(hashlib.sha256(text.encode("utf-8")).hexdigest() == files[name],
                    f"Markdown und Prüfsumme widersprechen sich für {family}/{name} in {path}")
    return results


def compare(reference, candidate):
    differences = {}
    for family, expected in reference.items():
        actual = candidate[family]
        require(expected["sources"] == actual["sources"], f"Andere Testquellen für {family}")
        changes = {}
        left, right = expected["files"], actual["files"]
        for key, names in (
            ("missing", left.keys() - right.keys()),
            ("extra", right.keys() - left.keys()),
            ("changed", {name for name in left.keys() & right.keys() if left[name] != right[name]}),
        ):
            if names:
                changes[key] = sorted(names)
        for key in ("sourceMappings", "omittedMappingCount", "diagnostics"):
            if expected[key] != actual[key]:
                changes[key] = True
        if changes:
            differences[family] = changes
    return differences


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    try:
        reference = load(args.reference)
        differences = compare(reference, load(args.candidate))
    except (OSError, ValueError, TypeError, KeyError, AssertionError) as error:
        parser.error(str(error))
    print(json.dumps({"families": len(reference), "identical": len(reference) - len(differences),
                      "differences": differences}, ensure_ascii=False, indent=2))
    return int(bool(differences))


if __name__ == "__main__":
    sys.exit(main())
