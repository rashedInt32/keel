#!/usr/bin/env python3
"""delta.py A.json B.json : what nvim sent between two Keel state dumps."""
import json
import sys

a, b = (json.load(open(p)) for p in sys.argv[1:3])
ev = {k: v - a["events"].get(k, 0) for k, v in b["events"].items() if v - a["events"].get(k, 0)}
print(f"nvim sent {ev or 'nothing'}; rows drawn {b['rows_drawn'] - a['rows_drawn']}")
