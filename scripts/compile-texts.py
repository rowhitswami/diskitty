#!/usr/bin/python3
# compile-texts.py <texts.xcstrings> <Resources folder>: puts the texts into the app, in a folder for each language.
# Xcode has a tool for this, but this way the app can be built without Xcode.
import json, pathlib, plistlib, re, sys

catalog, resources = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
source = json.loads(catalog.read_text())
plain, counted = {}, {}
for key, text in source["strings"].items():
    for language, form in text.get("localizations", {}).items():
        if "stringUnit" in form:
            plain.setdefault(language, {})[key] = form["stringUnit"]["value"]
            continue
        # One form for one and another for many. The first whole number in the text decides.
        parts = re.findall(r"%(?:\d+\$)?(@|lld|lf)", key)
        place = parts.index("lld") + 1
        counted.setdefault(language, {})[key] = {
            "NSStringLocalizedFormatKey": f"%{place}$#@value@" if len(parts) > 1 else "%#@value@",
            "value": {"NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": "lld",
                      **{count: unit["stringUnit"]["value"] for count, unit in form["variations"]["plural"].items()}},
        }
for texts, kind in ((plain, "strings"), (counted, "stringsdict")):
    for language, words in texts.items():
        folder = resources / f"{language}.lproj"
        folder.mkdir(parents=True, exist_ok=True)
        with open(folder / f"{catalog.stem}.{kind}", "wb") as file:
            plistlib.dump(words, file, fmt=plistlib.FMT_BINARY)
