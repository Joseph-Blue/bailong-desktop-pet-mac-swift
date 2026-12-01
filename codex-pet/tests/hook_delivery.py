"""Exercise the pet's PostToolUse and Stop hooks with the installed CLI and local Responses."""
import argparse
from contextlib import ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
import tempfile
from threading import Event, Thread
from uuid import uuid4

from routes import CORE, Port
from steer_delivery import Client, server, wait


class Responses(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        run = self.server
        raw = self.rfile.read(int(self.headers["Content-Length"]))
        if self.headers.get("Content-Encoding") == "zstd":
            from compression.zstd import decompress
            raw = decompress(raw)
        body = json.loads(raw)
        number = len(run.roles) + 1
        roles = [item.get("role") for item in body.get("input", [])
                 if run.marker and run.marker in json.dumps(item, ensure_ascii=False)]
        run.roles.append(roles)
        if number == 1:
            run.started.set()
            if not run.release.wait(12):
                self.send_error(504)
                return
        if number == 1 and run.kind == "PostToolUse":
            item = {"type":"function_call","call_id":"tool1","id":"fc_1","name":"exec_command",
                    "arguments":json.dumps({"cmd":"/usr/bin/true"})}
        else:
            answer = run.marker if roles else "fixture finished"
            item = {"type":"message","role":"assistant","id":f"msg_{number}","status":"completed",
                    "content":[{"type":"output_text","text":answer}]}
        rid = f"resp_{number}"
        frames = [
            {"type":"response.created","response":{"id":rid,"status":"in_progress"}},
            {"type":"response.output_item.added","output_index":0,"item":item},
            {"type":"response.output_item.done","output_index":0,"item":item},
            {"type":"response.completed","response":{"id":rid,"status":"completed","output":[item],
                                                      "usage":{"input_tokens":10,"output_tokens":10,"total_tokens":20}}},
        ]
        data = "".join("data: " + json.dumps(frame) + "\n\n" for frame in frames).encode()
        self.send_response(200)
        self.send_header("Content-Type","text/event-stream")
        self.send_header("Content-Length",str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def trial(cli, kind):
    with tempfile.TemporaryDirectory() as temp, ExitStack() as stack:
        root = Path(temp).resolve()
        store = root / "store"
        store.mkdir()
        env = {"HOME":str(root),"TMPDIR":str(root),"PATH":"/usr/bin:/bin","CODEX_HOME":str(store),
               "CODEX_PET_RUNTIME":str(root / "pet"),"CODEX_PET_CLI":cli}
        fixture = ThreadingHTTPServer(("127.0.0.1",0), Responses)
        fixture.roles, fixture.marker, fixture.kind = [], "", kind
        fixture.started, fixture.release = Event(), Event()
        Thread(target=fixture.serve_forever, daemon=True).start()
        stack.callback(fixture.server_close)
        stack.callback(fixture.shutdown)
        stack.callback(fixture.release.set)
        config = store / "config.toml"
        config.write_text('model = "gpt-5.4"\nmodel_provider = "fixture"\n[model_providers.fixture]\n'
                          f'name = "test"\nbase_url = "http://127.0.0.1:{fixture.server_port}/v1"\n'
                          'wire_api = "responses"\nrequires_openai_auth = false\nsupports_websockets = false\n')
        (store / "hooks.json").write_bytes(subprocess.check_output([CORE,"hooks-config"]))
        with ExitStack() as setup:
            preparer = Client(setup,server(setup,root,env,"setup"),"hook_setup")
            rows = preparer.call("hooks/list",{"cwds":[str(root)]})["data"][0]["hooks"]
            assert len(rows) == 7
            with config.open("a") as f:
                for row in rows:
                    assert Path(row["sourcePath"]) == store / "hooks.json"
                    f.write(f'\n[hooks.state.{json.dumps(row["key"])}]\ntrusted_hash = {json.dumps(row["currentHash"])}\n')
        hub = Port(["hub"],env)
        stack.callback(hub.close)
        hub.take(event="ready")
        owner = Client(stack,server(stack,root,env,"owner"),"hook_owner")
        thread = owner.call("thread/start",{"cwd":str(root),"approvalPolicy":"never","sandbox":"read-only"})["thread"]["id"]
        turn = owner.call("turn/start",{"threadId":thread,"input":[{"type":"text","text":"Run the fixture."}]})["turn"]["id"]
        wait(fixture.started, "首个请求")
        hub.take(event="session",thread=thread,turn=turn,phase="UserPromptSubmit")
        fixture.marker = "PET-HOOK-" + uuid4().hex[:10]
        hub.send(action="supplement",thread=thread,turn=turn,text=fixture.marker,clientRequest="draft")
        hub.take(event="hookWaiting",clientRequest="draft")
        fixture.release.set()
        hub.take(event="hookWritten",clientRequest="draft",turn=turn,hook=kind)
        while not any(e.get("method") == "turn/completed" for e in owner.events):
            owner.events.append(json.loads(owner.ws.recv(timeout=12)))
        turns = [e["params"]["turn"] for e in owner.events if e.get("method") in ("turn/started","turn/completed")]
        assert [t["id"] for t in turns] == [turn,turn] and turns[-1]["status"] == "completed", turns
        answers = [e["params"]["item"]["text"] for e in owner.events if e.get("method") == "item/completed"
                   and e["params"]["item"].get("type") == "agentMessage"]
        assert len(fixture.roles) == 2 and not fixture.roles[0] and fixture.roles[1], fixture.roles
        assert answers[-1] == fixture.marker, answers
        print(f"{kind}: 原轮完成，第二次请求标记角色 {fixture.roles[1]}，回复匹配", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    args = parser.parse_args()
    for event in ("PostToolUse","Stop"):
        trial(str(args.cli.resolve()), event)
