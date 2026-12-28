#!/usr/bin/env python3
"""Changes whole lines of a source file, and fails if they are not there exactly once.

edit.py FILE before|replace LINE TEXT    edit.py FILE delete LINE...    edit.py FILE after LINE... TEXT
"""
import sys

path, action, *lines = sys.argv[1:]
text = lines.pop() if action != "delete" else None
content = open(path, encoding="utf-8", newline="").read()
eol = "\r\n" if "\r\n" in content else "\n"
source = content.split(eol)
found = [i for i in range(len(source)) if source[i:i + len(lines)] == lines]
if len(found) != 1:
    sys.exit(f"{path}: expected {lines} once, found {len(found)} times")
start, end = found[0], found[0] + len(lines)
source[start:end] = {"before": [text, *lines], "after": [*lines, text], "replace": [text], "delete": []}[action]
open(path, "w", encoding="utf-8", newline="").write(eol.join(source))
print(f"{action} in {path.rsplit('/', 1)[-1]}: {lines[0].strip()}")
