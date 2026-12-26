"""Compares the texts Xcode found in the code with Shared/nl.lproj/Localizable.strings.

Usage: python3 scripts/check_dutch.py BUILD_FOLDER   (built with SWIFT_EMIT_LOC_STRINGS=YES)
Fails when a text has no Dutch, or when the values to fill in aren't of the same kind and in the same order.
"""
import json
import pathlib
import re
import sys

# Only values, signs and names: the same in both languages.
SAME = re.compile(r"^(?:%(?:\d+\$)?(?:@|lld|lf)|%%|[^A-Za-z])*$")
VALUES = re.compile(r"%(?:\d+\$)?(@|lld|lf)")


def read_strings(path):
    text = pathlib.Path(path).read_text(encoding="utf-8")
    pairs = re.findall(r'^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$', text, re.M)
    clean = lambda part: part.replace("\\n", "\n").replace('\\"', '"').replace("\\\\", "\\")
    return {clean(key): clean(value) for key, value in pairs}


dutch = read_strings("Shared/nl.lproj/Localizable.strings")
found = {}
files = [path for path in pathlib.Path(sys.argv[1]).rglob("*.stringsdata") if "SourcePackages" not in str(path)]
for path in files:
    if "Tests" in str(path):
        continue
    data = json.loads(path.read_text(encoding="utf-8"))
    for item in data.get("tables", {}).get("Localizable", []):
        found.setdefault(item["key"], pathlib.Path(data.get("source", path.name)).name)

missing = {key: source for key, source in found.items() if key not in dutch and not SAME.match(key)}
wrong = [key for key, value in dutch.items() if VALUES.findall(key) != VALUES.findall(value)]
unused = [key for key in dutch if key not in found]
print(f"{len(found)} texts in {len(files)} files, {len(missing)} without Dutch, {len(wrong)} wrong, {len(unused)} not in the code")
for key in unused:
    print("not in the code:", json.dumps(key, ensure_ascii=False))
for key, source in sorted(missing.items(), key=lambda pair: pair[1]):
    print(f"::error::no Dutch, {source}: {json.dumps(key, ensure_ascii=False)}")
for key in wrong:
    print("::error::other values:", json.dumps(key, ensure_ascii=False))
sys.exit(1 if missing or wrong or not found else 0)
