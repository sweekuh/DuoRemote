"""Checks the listing copy in docs/APP-STORE.md against App Store Connect's length limits."""
import re, sys
from pathlib import Path

text = (Path(__file__).resolve().parents[2] / "docs/APP-STORE.md").read_text()
fields = re.findall(r"^\| ([A-Z][\w ]+) \| (\d+) \| (.+) \|$", text, re.M)
description = text.split("## Description\n")[1].split("\n## ")[0].strip()
failed = len(fields) != 4
for name, limit, copy in [*fields, ("Description", "4000", description)]:
    size = len(copy.encode()) if name == "Keywords" else len(copy)
    failed |= size > int(limit)
    print(f"{name}: {size} of {limit}{'  TOO LONG' if size > int(limit) else ''}")
sys.exit(failed)
