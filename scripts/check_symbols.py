#!/usr/bin/env python3
"""Audit undefined symbols of an ELF binary against libraries that will exist on
OpenHarmony (OHOS sysroot libc.so, and optionally libc++_shared.so).

Usage:
  check_symbols.py --nm <llvm-nm> --binary <elf> --libs lib1,lib2 [--json out.json]
                   [--require sym1,sym2] [--defined-in-binary sym1,sym2]
Exit code 1 if any non-weak undefined symbol cannot be resolved in allowed libs.
"""
import argparse
import json
import subprocess
import sys


def nm(nm_bin, *args):
    p = subprocess.run([nm_bin, *args], capture_output=True, text=True)
    if p.returncode != 0 and p.stderr.strip():
        print(p.stderr, file=sys.stderr)
    return [l for l in p.stdout.splitlines() if l.strip()]


def parse_undefined(nm_bin, elf):
    syms = []
    # llvm-nm -D -u prints lines like "                 U symbol" or "                 w symbol"
    # For static binaries -u prints "                 U symbol" as well.
    for line in nm(nm_bin, "-u", "--format=posix", elf):
        parts = line.split()
        if len(parts) >= 2:
            name, kind = parts[0], parts[1]
            syms.append((name, kind))
        elif len(parts) == 1:
            f = nm(nm_bin, "-u", elf)
            for l in f:
                t = l.split()
                if len(t) >= 2:
                    syms.append((t[-1], t[-2]))
            break
    return syms


def parse_defined(nm_bin, libs, dynamic):
    defined = set()
    for lib in libs:
        args = ["--defined-only"]
        if dynamic:
            args.append("-D")
        args.append("--format=posix")
        args.append(lib)
        for line in nm(nm_bin, *args):
            parts = line.split()
            if not parts:
                continue
            name = parts[0].split("@")[0]
            defined.add(name)
    return defined


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--nm", default="llvm-nm")
    ap.add_argument("--binary", required=True)
    ap.add_argument("--libs", default="")
    ap.add_argument("--json", default="")
    ap.add_argument("--require", default="", help="symbols that must be defined in --binary")
    ap.add_argument("--label", default="")
    a = ap.parse_args()

    libs = [x for x in a.libs.split(",") if x]
    dynamic = True
    for l in libs:
        if l.endswith("libc.a"):
            dynamic = False
    undef = parse_undefined(a.nm, a.binary)
    uniq = {}
    for name, kind in undef:
        n = name.split("@")[0]
        uniq.setdefault(n, kind)
    defined = parse_defined(a.nm, libs, dynamic) if libs else set()

    missing, missing_weak, ok = [], [], []
    for name, kind in sorted(uniq.items()):
        if name in defined:
            ok.append(name)
        elif kind in ("w", "v"):  # weak undefined is legal if unresolved
            missing_weak.append(name)
        else:
            missing.append(name)

    bad_prefix = [s for s in missing if s.startswith("__isoc99_") or s.startswith("_dl_") or s.startswith("__libc_")]

    req_missing = []
    if a.require:
        defined_in_bin = set()
        for line in nm(a.nm, "--defined-only", "--format=posix", a.binary):
            parts = line.split()
            if parts:
                defined_in_bin.add(parts[0].split("@")[0])
        for s in [x for x in a.require.split(",") if x]:
            if s not in defined_in_bin:
                req_missing.append(s)

    res = {
        "label": a.label or a.binary,
        "binary": a.binary,
        "allowed_libs": libs,
        "undefined_total": len(uniq),
        "resolved_in_allowed_libs": len(ok),
        "weak_unresolved": missing_weak,
        "missing": missing,
        "glibc_only_like": bad_prefix,
        "required_missing": req_missing,
    }
    print(json.dumps(res, indent=2))
    if a.json:
        with open(a.json, "w") as f:
            json.dump(res, f, indent=2)
    if missing or req_missing:
        print(f"AUDIT FAILED: {len(missing)} unresolved non-weak symbol(s), "
              f"{len(req_missing)} missing required symbol(s)", file=sys.stderr)
        return 1
    print(f"AUDIT OK: all {len(ok)} non-weak undefined symbols resolved in allowed libs "
          f"({len(missing_weak)} weak unresolved)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
