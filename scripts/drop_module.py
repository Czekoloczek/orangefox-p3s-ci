#!/usr/bin/env python3
"""Removes a kernel module that nothing depends on, also from the lists that init reads."""
import pathlib
import sys

modules, name = pathlib.Path(sys.argv[1]), sys.argv[2]


def rewrite(file, keep):
    path = modules / file
    lines = path.read_text().splitlines()
    kept = [line for line in lines if keep(line)]
    path.write_text("\n".join(kept) + "\n")
    return len(lines) - len(kept)


def base(path):
    return path.strip().rsplit("/", 1)[-1]


users = [line for line in (modules / "modules.dep").read_text().splitlines()
         if name in map(base, line.partition(":")[2].split())]
if users:
    sys.exit(f"{name} is needed by: {users}")
if rewrite("modules.load.recovery", lambda line: base(line) != name) != 1:
    sys.exit(f"{name} is not in modules.load.recovery")
rewrite("modules.dep", lambda line: base(line.partition(":")[0]) != name)
stem = name.removesuffix(".ko").replace("-", "_")
rewrite("modules.alias", lambda line: line.split()[-1:] != [stem])
rewrite("modules.softdep", lambda line: line.split()[1:2] != [stem])
(modules / name).unlink()
print(f"removed {name}")
