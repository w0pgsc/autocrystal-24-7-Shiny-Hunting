"""Copy a pret disassembly with its version switches resolved, for the builders.

Usage:  python -I resolve_version.py <pokegold dir> <out dir> _GOLD|_SILVER

pokegold keeps Gold and Silver in one tree: "IF DEF(_GOLD) ... ELIF
DEF(_SILVER) ... ENDC" (and ELSE). build_world.py / build_battle.py read
the .asm files as plain text, so this writes a copy where only the chosen
version's lines are left. Other IF blocks are left as they are.
"""
import os, re, shutil, sys

SRC, DST, VER = sys.argv[1], sys.argv[2], sys.argv[3]
VCOND = re.compile(r"^\s*(IF|ELIF)\s+DEF\(\s*(_GOLD|_SILVER)\s*\)\s*$", re.I)


def resolve(lines):
    out, stack = [], []   # frames: [is_version_block, taking_now, taken_already]
    for line in lines:
        t = line.split(";")[0].strip()
        m = VCOND.match(t)
        up = t.upper()
        if m and m.group(1).upper() == "IF":
            take = m.group(2).upper() == VER
            stack.append([True, take, take]); continue
        if m and stack and stack[-1][0]:
            f = stack[-1]; take = (not f[2]) and m.group(2).upper() == VER
            f[1] = take; f[2] = f[2] or take; continue
        if up == "ELSE" and stack and stack[-1][0]:
            f = stack[-1]; f[1] = not f[2]; f[2] = True; continue
        if up == "ENDC" and stack and stack[-1][0]:
            stack.pop(); continue
        if re.match(r"^IF\b", up):
            stack.append([False, True, True])
        elif up == "ENDC" and stack:
            stack.pop()
        if all(f[1] for f in stack if f[0]):
            out.append(line)
    return out


for root, dirs, files in os.walk(SRC):
    dirs[:] = [d for d in dirs if d != ".git"]
    rel = os.path.relpath(root, SRC)
    os.makedirs(os.path.join(DST, rel), exist_ok=True)
    for f in files:
        s, d = os.path.join(root, f), os.path.join(DST, rel, f)
        if f.endswith((".asm", ".inc")):
            with open(s, encoding="utf-8", newline="") as h:
                lines = h.read().splitlines(keepends=True)
            with open(d, "w", encoding="utf-8", newline="") as h:
                h.writelines(resolve(lines))
        elif f.endswith((".blk", ".bin")):
            shutil.copyfile(s, d)
