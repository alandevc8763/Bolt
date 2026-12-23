#!/usr/bin/env python3
"""Every Chinese text in the Swift sources must be the second argument of L(english, chinese).

Lines that end in "// not translated" are data, such as default keywords.
"""
import glob
import re
import sys

CJK = re.compile("[\u3000-\u9fff\uff00-\uffef]")


def literals(s):
    """Outermost string literals as (start, end), skipping comments and regex literals."""
    out, i = [], 0

    def string(i):
        hashes = 0
        while s[i] == "#":
            hashes, i = hashes + 1, i + 1
        quote = '"""' if s.startswith('"""', i) else '"'
        i += len(quote)
        end, escape = quote + "#" * hashes, "\\" + "#" * hashes
        while not s.startswith(end, i):
            if not s.startswith(escape, i):
                i += 1
                continue
            i += len(escape)
            if s[i] != "(":
                i += 1
                continue
            depth, i = 1, i + 1
            while depth:
                if s[i] == '"':
                    i = string(i)
                    continue
                depth += {"(": 1, ")": -1}.get(s[i], 0)
                i += 1
        return i + len(end)

    while i < len(s):
        if s.startswith("//", i):
            i = s.find("\n", i) if "\n" in s[i:] else len(s)
        elif s.startswith("/*", i):
            i = s.index("*/", i) + 2
        elif s.startswith("#/", i):
            i = s.index("/#", i) + 2
        elif re.match(r'#*"', s[i:i + 4]):
            j = string(i)
            out.append((i, j))
            i = j
        else:
            i += 1
    return out


problems = 0
for path in sorted(glob.glob("Sources/**/*.swift", recursive=True)):
    s = open(path, encoding="utf-8").read()
    previous = (0, 0)
    for start, end in literals(s):
        line_end = s.find("\n", end)
        if CJK.search(s[start:end]) and not s[start:line_end].rstrip().endswith("// not translated"):
            paired = s[previous[1]:start].strip() == "," and s[:previous[0]].endswith("L(")
            if not paired or CJK.search(s[previous[0]:previous[1]].replace("\u3000", "")):
                problems += 1
                print(f"{path}:{s.count(chr(10), 0, start) + 1}: not in L(english, chinese): {s[start:end][:60]}")
        previous = (start, end)
print("language check:", "ok" if not problems else f"{problems} problem(s)")
sys.exit(1 if problems else 0)
