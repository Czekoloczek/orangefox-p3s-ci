#!/usr/bin/env python3
"""Removes kernel modules that no other module needs, also from the lists that init reads.

drop_module.py MODULES_DIR NAME.ko...
"""
import pathlib
import sys

modules, names = pathlib.Path(sys.argv[1]), set(sys.argv[2:])
stems = {name.removesuffix(".ko").replace("-", "_") for name in names}


def rewrite(file, keep):
    path = modules / file
    lines = path.read_text().splitlines()
    kept = [line for line in lines if keep(line)]
    path.write_text("\n".join(kept) + "\n")
    return len(lines) - len(kept)


def base(path):
    return path.strip().rsplit("/", 1)[-1]


for line in (modules / "modules.dep").read_text().splitlines():
    module, _, needs = line.partition(":")
    if base(module) not in names and (used := names & set(map(base, needs.split()))):
        sys.exit(f"{base(module)} needs {', '.join(sorted(used))}")
if rewrite("modules.load.recovery", lambda line: base(line) not in names) != len(names):
    sys.exit(f"modules.load.recovery does not list all of: {', '.join(sorted(names))}")
rewrite("modules.dep", lambda line: base(line.partition(":")[0]) not in names)
rewrite("modules.alias", lambda line: not stems & set(line.split()[-1:]))
rewrite("modules.softdep", lambda line: not stems & set(line.split()[1:2]))
for name in sorted(names):
    (modules / name).unlink()
print("removed", *sorted(names))
