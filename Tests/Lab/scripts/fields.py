#!/usr/bin/env python3
"""Compare saved lab form defaults and selected options without contacting a guest."""

import argparse
import json
import sys

from api import FORMS, PORTS, LAB_DIR, routes


def summarize(fields, prefix=""):
    for key, value in fields.items():
        name = prefix + key
        if isinstance(value, dict) and value:
            options = [k for k, v in value.items() if isinstance(v, dict) and "selected" in v]
            if options:
                selected = [k for k in options if str(value[k]["selected"]) in ("1", "True")]
                yield name, ", ".join(selected) or "(none selected)"
            else:
                yield from summarize(value, name + ".")
        else:
            yield name, json.dumps(value, ensure_ascii=False)


def read_form(version, form):
    directory = LAB_DIR / "lab" / version
    for route in routes(form, version):
        path = directory / route.replace("/", "_")
        if not path.is_file():
            continue
        try:
            data = json.loads(path.read_text())
        except (ValueError, OSError) as error:
            print(f"{path}: {error}", file=sys.stderr)
            continue
        key = FORMS[form][1]
        if isinstance(data, dict) and isinstance(data.get(key), dict):
            return dict(summarize(data[key]))
        print(f"{path}: no {form} form in saved response", file=sys.stderr)
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("versions", nargs="+", choices=PORTS)
    parser.add_argument("--form", choices=FORMS, help="Show only this editor")
    args = parser.parse_args()
    found = False
    for form in [args.form] if args.form else FORMS:
        rows = [read_form(version, form) for version in args.versions]
        if all(row is None for row in rows):
            continue
        found = True
        print(form, *args.versions, sep="\t")
        for key in sorted({key for row in rows if row for key in row}):
            values = ["(no form)" if row is None else row.get(key, "(absent)") for row in rows]
            print(key, *values, sep="\t")
    if not found:
        parser.error("No matching saved forms. Run api.py first.")


if __name__ == "__main__":
    main()
