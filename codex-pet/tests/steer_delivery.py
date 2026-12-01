"""Repeat same-turn delivery against real Codex and a local Responses SSE fixture (macOS/Linux)."""
import argparse
from contextlib import ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from threading import Event, Thread
import time
from uuid import uuid4

from routes import Port
from websockets.sync.client import unix_connect


class Fixture(ThreadingHTTPServer):
    def __init__(self):
        super().__init__(("127.0.0.1", 0), Responses)
        self.marker = "steer-" + str(uuid4())
        self.started, self.finish_first, self.delivered, self.release = (Event() for _ in range(4))
        Thread(target=self.serve_forever, kwargs={"poll_interval":0.05}, daemon=True).start()

    def close(self):
        self.finish_first.set()
        self.release.set()
        self.shutdown()
        self.server_close()


class Responses(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        fixture = self.server
        raw = self.rfile.read(int(self.headers["content-length"]))
        if self.headers.get("Content-Encoding") == "zstd":
            from compression.zstd import decompress
            raw = decompress(raw)
        items = json.loads(raw).get("input", [])
        for item in items:
            if item.get("role") == "user" and any(x.get("text") == fixture.marker for x in item.get("content", [])):
                fixture.delivered.set()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        self.wfile.write(b": local stream\n\n")
        self.wfile.flush()
        if fixture.started.is_set():
            fixture.release.wait(15)
            return
        fixture.started.set()
        fixture.finish_first.wait(10)
        plan = {"plan":[{"step":"local fixture", "status":"completed"}]}
        events = [
            {"type":"response.created", "response":{"id":"fixture", "status":"in_progress"}},
            {"type":"response.output_item.done", "output_index":0, "item":{
                "type":"function_call", "id":"fc_fixture", "call_id":"call_fixture",
                "name":"update_plan", "arguments":json.dumps(plan)}},
            {"type":"response.completed", "response":{"id":"fixture", "status":"completed", "output":[]}},
        ]
        try:
            for event in events:
                self.wfile.write(("data: " + json.dumps(event) + "\n\n").encode())
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass  # The client can cancel its first sample when steering.


class Client:
    def __init__(self, stack, socket, name):
        self.ws = stack.enter_context(unix_connect(str(socket), uri="ws://localhost/rpc", proxy=None,
                                                   open_timeout=4, close_timeout=1))
        self.sequence = 0
        self.events = []
        self.call("initialize", {"clientInfo":{"name":name, "version":"1"}, "capabilities":{"experimentalApi":True}})
        self.ws.send(json.dumps({"method":"initialized"}))

    def call(self, name, params, expect_error=False):
        self.sequence += 1
        self.ws.send(json.dumps({"id":self.sequence, "method":name, "params":params}))
        end = time.monotonic() + 7
        while True:
            v = json.loads(self.ws.recv(timeout=max(0.01, end-time.monotonic())))
            if v.get("id") == self.sequence and "method" not in v:
                if expect_error:
                    return v["error"]
                if "error" in v:
                    raise ValueError(v["error"])
                return v["result"]
            self.events.append(v)


def server(stack, cwd, env, name):
    path = cwd / (name + ".sock")
    p = subprocess.Popen([env["CODEX_PET_CLI"], "app-server", "--listen", "unix://" + str(path)],
                         env=env, cwd=cwd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    def close():
        if p.poll() is None:
            p.terminate()
        try:
            p.wait(timeout=3)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()
    stack.callback(close)
    deadline = time.monotonic() + 5
    while not path.is_socket():
        if time.monotonic() > deadline or p.poll() is not None:
            raise RuntimeError("app-server 启动失败")
        time.sleep(.025)
    return path


def wait(event, label):
    if not event.wait(7):
        raise AssertionError(label + "超时")


def sidecar_trial(stack, cwd, env, fixture):
    pet = Port(["sidecar", str(cwd)], env)
    stack.callback(pet.close)
    thread = pet.take(event="session", phase="ready")["thread"]
    pet.send(action="reply", thread=thread, turn=None, text="start")
    turn = pet.take(event="session", phase="working")["turn"]
    pet.take(event="submitted")
    wait(fixture.started, "等待首个请求")
    pet.send(action="reply", thread=thread, turn=turn, clientRequest="steer", text=fixture.marker)
    pet.take(event="submitted", thread=thread, turn=turn, clientRequest="steer")
    fixture.finish_first.set()
    wait(fixture.delivered, "同轮插话送达")
    pet.send(action="stop", thread=thread, turn=turn)
    pet.take(event="session", thread=thread, turn=turn, phase="interrupted")


def shared_trial(stack, cwd, env, fixture):
    sock = server(stack, cwd, env, "shared")
    owner, pet = Client(stack, sock, "original_window"), Client(stack, sock, "pet_client")
    other = Client(stack, server(stack, cwd, env, "other"), "separate_server")
    thread = owner.call("thread/start", {"cwd":str(cwd)})["thread"]["id"]
    turn = owner.call("turn/start", {"threadId":thread,"input":[{"type":"text","text":"start"}]})["turn"]["id"]
    wait(fixture.started, "等待首个请求")
    params = {"threadId":thread,"expectedTurnId":turn,"input":[{"type":"text","text":fixture.marker}]}
    assert "thread not found" in other.call("turn/steer", params, expect_error=True)["message"]
    assert "expected active turn" in pet.call("turn/steer", dict(params, expectedTurnId=str(uuid4())), expect_error=True)["message"]
    assert pet.call("turn/steer", params)["turnId"] == turn
    fixture.finish_first.set()
    wait(fixture.delivered, "同轮插话送达")
    owner.call("turn/interrupt", {"threadId":thread, "turnId":turn})
    end = time.monotonic() + 7
    while not any(v.get("method") == "turn/completed" and v["params"]["turn"]["id"] == turn
                  and v["params"]["turn"]["status"] == "interrupted" for v in owner.events):
        owner.events.append(json.loads(owner.ws.recv(timeout=max(.01, end-time.monotonic()))))
    assert [v["params"]["turn"]["id"] for v in owner.events if v.get("method")=="turn/started"] == [turn]


def trial(run, cli):
    with tempfile.TemporaryDirectory() as root, ExitStack() as stack:
        cwd = Path(root).resolve()
        store = cwd / "store"
        store.mkdir()
        fixture = Fixture()
        stack.callback(fixture.close)
        (store / "config.toml").write_text(
            'model = "gpt-5.4"\nmodel_provider = "fixture"\n[model_providers.fixture]\nname = "Local fixture"\n'
            f'base_url = "http://127.0.0.1:{fixture.server_port}/v1"\nwire_api = "responses"\n'
            'requires_openai_auth = false\nsupports_websockets = false\n')
        env = {"HOME":root,"TMPDIR":root,"PATH":"/usr/bin:/bin","CODEX_HOME":str(store),
               "CODEX_PET_CLI":cli,"RUST_LOG":"error"}
        run(stack, cwd, env, fixture)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--trials", type=int, default=10)
    parser.add_argument("--cli", default=os.environ.get("CODEX_PET_CLI") or shutil.which("codex"))
    args = parser.parse_args()
    if not args.cli or args.trials < 1:
        parser.error("需要 Codex CLI 和正数试验次数")
    failed = False
    for run in (sidecar_trial, shared_trial):
        successes = 0
        for index in range(args.trials):
            try:
                trial(run, str(Path(args.cli).resolve()))
                successes += 1
            except Exception as error:
                print(f"{run.__name__} #{index + 1}: {type(error).__name__}: {error}", flush=True)
                failed = True
        print(f"{run.__name__}: {successes}/{args.trials}", flush=True)
    raise SystemExit(int(failed))
