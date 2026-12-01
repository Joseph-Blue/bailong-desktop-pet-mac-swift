#!/usr/bin/env python3
"""Codex hooks/list fixture for the AppKit status and installer tests."""
import json
from pathlib import Path
import sys


def response(request):
    if request["method"] == "initialize":
        return {}
    assert request["method"] == "hooks/list"
    project = Path(request["params"]["cwds"][0])
    path = project / ".codex/hooks.json"
    config = json.loads(path.read_bytes())["hooks"] if path.exists() else {}
    marker = project / "fixture-state"
    state = marker.read_text() if marker.exists() else "untrusted"
    rows = []
    for name, (group,) in config.items():
        if state == "partial" and name == "Stop":
            continue
        handler, = group["hooks"]
        rows.append({"eventName":name[0].lower() + name[1:], "handlerType":"command", "command":handler["command"],
                     "timeoutSec":handler["timeout"], "matcher":group.get("matcher"),
                     "enabled":state != "disabled", "trustStatus":"untrusted" if state == "untrusted" else "trusted"})
    errors = [{"message":"读取测试错误"}] if state == "error" else []
    return {"data":[{"cwd":str(project), "hooks":rows, "errors":errors}]}


for line in sys.stdin:
    request = json.loads(line)
    if "id" in request:
        print(json.dumps({"id":request["id"], "result":response(request)}), flush=True)
