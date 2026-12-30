#!/usr/bin/env python3
"""Naive brace/paren balance check that ignores comments and string literals."""
import io
import sys


def strip_code(source):
    out = []
    i = 0
    n = len(source)
    while i < n:
        c = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        if c == "/" and nxt == "/":
            i += 2
            while i < n and source[i] != "\n":
                i += 1
            continue
        if c == "/" and nxt == "*":
            i += 2
            while i + 1 < n and not (source[i] == "*" and source[i + 1] == "/"):
                i += 1
            i += 2
            continue
        if c == '"' or c == "'":
            quote = c
            i += 1
            while i < n:
                if source[i] == "\\":
                    i += 2
                    continue
                if source[i] == quote:
                    i += 1
                    break
                if source[i] == "\n" and quote == "'":
                    break
                i += 1
            out.append('""')
            continue
        out.append(c)
        i += 1
    return "".join(out)


failures = 0
for path in sys.argv[1:]:
    src = io.open(path, encoding="utf-8").read()
    t = strip_code(src)
    pairs = [("{", "}"), ("(", ")"), ("[", "]")]
    ok = all(t.count(a) == t.count(b) for a, b in pairs)
    print(path, "braces", t.count("{"), t.count("}"),
          "parens", t.count("("), t.count(")"),
          "brackets", t.count("["), t.count("]"),
          "OK" if ok else "MISMATCH")
    if not ok:
        failures += 1
sys.exit(1 if failures else 0)
