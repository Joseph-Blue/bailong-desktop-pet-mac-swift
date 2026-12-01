#!/usr/bin/env python3
"""Protocol regressions. Run after cargo build with python3 tests/routes.py."""
import json
import os
from pathlib import Path
from queue import Queue, Empty
import shutil
import subprocess
import sys
import tempfile
from threading import Thread
import unittest
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
CORE = ROOT / "target/debug/codex-pet-core"
T, U = "owned-thread", "owned-turn"


def fake_server():
    def send(v):
        print(json.dumps(v), flush=True)

    def notify(method, **p):
        send({"method": method, "params": {"threadId": T, **p}})

    def request(i, method, **p):
        send({"method": method, "id": i, "params": {"threadId": T, "turnId": U, "itemId": "item", **p}})

    results = []
    for line in sys.stdin:
        v = json.loads(line)
        m, i, p = v.get("method"), v.get("id"), v.get("params", {})
        if m == "initialize":
            send({"id": i, "result": {}})
        elif m == "thread/start":
            send({"id": i, "result": {"thread": {"id": T}, "model":"host-model", "reasoningEffort":"high", "serviceTier":"priority"}})
        elif m == "thread/resume":
            assert p["threadId"] == T
            send({"id":i, "result":{"thread":{"id":T, "turns":[]}}})
        elif m == "turn/start":
            assert p["threadId"] == T and p["input"][0]["text"] == "start"
            send({"id": i, "result": {"turn": {"id": U}}})
            notify("turn/started", turn={"id": U})
            changes = [{"path":"math.swift","kind":{"type":"add"},"diff":"line one\nline two\n"}]
            notify("item/fileChange/patchUpdated", turnId=U, itemId="edit", changes=changes)
            notify("item/completed", turnId=U, item={"id":"edit","type":"fileChange","status":"completed"})
            request(15, "item/commandExecution/requestApproval", command="pwd", availableDecisions=["decline", "accept"])
            request("15", "item/tool/requestUserInput", questions=[{"id": "q", "question": "选哪一个？", "options": [{"label": "甲"}]}])
            request(16, "item/tool/requestUserInput", questions=[{"id": "q", "question": "secret prompt", "isSecret": True}])
            request(17, "item/tool/requestUserInput", questions=[{"id": "q", "question": "expired"}])
            notify("serverRequest/resolved", requestId=17)
        elif m == "turn/steer":
            assert p["expectedTurnId"] == U
            reply_turn = "different-turn" if p["input"][0]["text"] == "wrong receipt" else U
            send({"id": i, "result": {"turnId": reply_turn}})
        elif m == "turn/interrupt":
            assert p == {"threadId": T, "turnId": U}
            send({"id": i, "result": {}})
            notify("turn/completed", turn={"id": U, "status": "interrupted"})
        elif "result" in v:
            results.append((i, v["result"]))
            if len(results) == 3:
                assert (16, {"answers": {}}) in results
                assert ("15", {"answers": {"q": {"answers": ["甲"]}}}) in results
                assert (15, {"decision": "decline"}) in results
                notify("item/completed", turnId=U, item={"type": "agentMessage", "text": "回到原请求"})


class Port:
    def __init__(self, args, env):
        self.process = subprocess.Popen([CORE, *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.PIPE, env=env, text=True)
        self.inbox = Queue()
        def read():
            for line in self.process.stdout:
                self.inbox.put(json.loads(line))
            self.inbox.put(None)
        self.reader = Thread(target=read, daemon=True)
        self.reader.start()

    def send(self, **v):
        self.process.stdin.write(json.dumps(v) + "\n")
        self.process.stdin.flush()

    def take(self, **match):
        seen = []
        while True:
            try:
                v = self.inbox.get(timeout=4)
            except Empty:
                raise AssertionError(("超时", match, seen))
            if v is None:
                raise AssertionError(self.process.stderr.read())
            if all(v.get(k) == x for k, x in match.items()):
                return v
            seen.append(v)

    def close(self):
        self.process.stdin.close()
        try:
            self.process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.reader.join(timeout=1)
        self.process.stdout.close()
        self.process.stderr.close()


class Routing(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.env = dict(os.environ, CODEX_PET_RUNTIME=self.tmp.name, CODEX_HOME=self.tmp.name)
        self.env.pop("CODEX_PET_SIDECAR", None)

    def port(self, *args):
        p = Port(args, self.env)
        self.addCleanup(p.close)
        return p

    def invoke_hook(self, thread, turn, kind="PermissionRequest", **extra):
        p = subprocess.Popen([CORE, "hook"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             text=True, env=self.env)
        v = {"session_id": thread, "turn_id": turn, "cwd": self.tmp.name, "hook_event_name": kind,
             "tool_name": "Bash", "tool_input": {"command": "pwd"}, **extra}
        p.stdin.write(json.dumps(v))
        p.stdin.close()
        self.addCleanup(self.close_hook, p)
        return p

    @staticmethod
    def close_hook(p):
        if p.poll() is None:
            p.kill()
        p.wait(timeout=3)
        p.stdout.close()
        p.stderr.close()

    def test_hooks_bound_to_connection_and_turn(self):
        hub = self.port("hub")
        hub.take(event="ready")
        t1,t2,u = str(uuid4()),str(uuid4()),str(uuid4())
        a = self.invoke_hook(t1,u)
        ca = hub.take(event="card", thread=t1)
        b = self.invoke_hook(t2,u)
        cb = hub.take(event="card", thread=t2)
        hub.send(action="answer", thread=t2, turn=u, card=ca["card"], decision="allow")
        hub.take(event="error", thread=t2)
        for p,t,card,d in [(b,t2,cb,"deny"),(a,t1,ca,"allow")]:
            hub.send(action="answer", thread=t, turn=u, card=card["card"], decision=d, clientRequest=d)
            hub.take(event="answered", thread=t, card=card["card"], clientRequest=d)
            self.assertEqual(p.wait(timeout=3), 0)
            out = json.loads(p.stdout.read())
            self.assertEqual(out["hookSpecificOutput"]["decision"], {"behavior": d})
        expired = self.invoke_hook(t1,u)
        card = hub.take(event="card", thread=t1)
        expired.kill()
        hub.take(event="remove", card=card["card"])
        hub.send(action="answer", thread=t1, turn=u, card=card["card"], decision="allow")
        hub.take(event="error")
        native = self.invoke_hook(t1,u)
        card = hub.take(event="card", thread=t1)
        hub.send(action="answer", thread=t1, turn=u, card=card["card"], decision="host")
        self.assertEqual(native.wait(timeout=3), 0)
        self.assertEqual(native.stdout.read(), "")

    def test_supplement_stays_on_original_turn(self):
        hub = self.port("hub")
        hub.take(event="ready")
        target, other, turn, later = [str(uuid4()) for _ in range(4)]

        def hook(thread, turn, event):
            proc = self.invoke_hook(thread, turn, event)
            self.assertEqual(proc.wait(timeout=3), 0)
            return proc.stdout.read()

        def submit(turn, client):
            hub.send(action="supplement",thread=target,turn=turn,text="test marker",clientRequest=client)

        hook(target,turn,"UserPromptSubmit")
        submit(turn,"first")
        hub.take(event="hookWaiting",clientRequest="first")
        self.assertEqual(hook(other,turn,"PostToolUse"), "")
        self.assertEqual(hook(target,later,"PostToolUse"), "")
        submit(turn,"duplicate")
        hub.take(event="error",clientRequest="duplicate")
        output = json.loads(hook(target,turn,"PostToolUse"))
        self.assertIn("test marker",output["hookSpecificOutput"]["additionalContext"])
        hub.take(event="hookWritten",thread=target,turn=turn,hook="PostToolUse",clientRequest="first")
        self.assertEqual(hook(target,turn,"Stop"), "")
        submit(turn,"too late")
        hub.take(event="error",clientRequest="too late")
        self.assertEqual(hook(target,turn,"PostToolUse"), "")
        hook(target,later,"UserPromptSubmit")
        submit(later,"interrupted")
        hub.take(event="hookWaiting",clientRequest="interrupted")
        hook(target,later,"Interrupt")
        hub.take(event="error",thread=target,turn=later,clientRequest="interrupted")
        self.assertEqual(hook(target,later,"Stop"), "")

    def test_hook_model_tracks_the_current_turn(self):
        hub = self.port("hub")
        hub.take(event="ready")
        thread, turn, later = [str(uuid4()) for _ in range(3)]

        def hook(turn, phase, **fields):
            proc = self.invoke_hook(thread, turn, phase, **fields)
            self.assertEqual(proc.wait(timeout=3), 0)

        hook(None, "SessionStart", model="gpt-6.2-astra")
        self.assertEqual(hub.take(event="session", thread=thread, turn=None)["model"], "gpt-6.2-astra")
        transcript = Path(self.tmp.name, "sessions", f"rollout-fixture-{thread}.jsonl")
        transcript.parent.mkdir()
        transcript.write_text(json.dumps({"type":"turn_context","payload":{"turn_id":turn,"effort":"high","model":"gpt-6.2-sol"}}) + "\n")
        hook(turn, "UserPromptSubmit", model="gpt-6.2-sol", transcript_path=str(transcript), service_tier="priority")
        snapshot = hub.take(event="session", thread=thread, turn=turn)
        self.assertEqual((snapshot["model"], snapshot["reasoningEffort"], snapshot["serviceTier"]), ("gpt-6.2-sol","high","priority"))
        hook(turn, "PostToolUse", service_tier="ultrafast")
        self.assertEqual(hub.take(event="sessionModel", thread=thread, turn=turn)["serviceTier"], "ultrafast")
        hook(turn, "PostToolUse", model="gpt-6.2-astra")
        self.assertEqual(hub.take(event="sessionModel", thread=thread, turn=turn)["model"], "gpt-6.2-astra")
        hook(turn, "Stop")
        self.assertEqual(hub.take(event="session", thread=thread, turn=turn)["model"], "gpt-6.2-astra")

        hook(later, "UserPromptSubmit", model=" ")
        self.assertIsNone(hub.take(event="session", thread=thread, turn=later)["model"])
        hook(turn, "PostToolUse", model="gpt-6.2-astra")
        hook(later, "PostToolUse", model="gpt-6.2-sol")
        snapshot = hub.take(event="sessionModel", thread=thread)
        self.assertEqual((snapshot["turn"], snapshot["model"]), (later, "gpt-6.2-sol"))

    def test_mcp_two_hosts_and_cancel(self):
        hub = self.port("hub")
        hub.take(event="ready")
        a,b = self.port("mcp"), self.port("mcp")
        def ask(p, prompt):
            p.send(jsonrpc="2.0", id=1, method="tools/call", params={"name":"ask_user","arguments":{"question":prompt}})
            return hub.take(event="card")
        a.send(jsonrpc="2.0",id="init",method="initialize",params={"protocolVersion":"2025-11-25"})
        self.assertEqual(a.take(id="init")["result"]["capabilities"], {"tools":{}})
        a.send(jsonrpc="2.0",id=2,method="tools/list")
        self.assertEqual(a.take(id=2)["result"]["tools"][0]["name"], "ask_user")
        ca,cb = ask(a,"A?"),ask(b,"B?")
        a.send(jsonrpc="2.0",method="notifications/cancelled",params={"requestId":1})
        hub.take(event="remove",card=ca["card"])
        hub.send(action="answer",thread=cb["thread"],turn=cb["turn"],card=cb["card"],answers={"answer":"来自 B"})
        result=b.take(id=1)["result"]
        self.assertEqual(result,{"content":[{"type":"text","text":"来自 B"}],"isError":False})

    @unittest.skipUnless(os.environ.get("CODEX_PET_TEST_CLI"), "set CODEX_PET_TEST_CLI for isolated Codex queue test")
    def test_real_queue(self):
        cli = os.environ["CODEX_PET_TEST_CLI"]
        self.env["CODEX_PET_CLI"] = cli
        # A real stored thread, created in a fresh CODEX_HOME without starting a turn.
        p = subprocess.Popen([cli,"app-server"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL,text=True,env=self.env,cwd=self.tmp.name)
        def rpc(i,method,params):
            p.stdin.write(json.dumps({"id":i,"method":method,"params":params})+"\n")
            p.stdin.flush()
            for line in p.stdout:
                v=json.loads(line)
                if v.get("id")==i:
                    self.assertNotIn("error",v)
                    return v["result"]
            self.fail("Codex disconnected")
        try:
            rpc(1,"initialize",{"clientInfo":{"name":"pet_fixture","version":"0.1"},"capabilities":{"experimentalApi":True}})
            p.stdin.write('{"method":"initialized"}\n')
            p.stdin.flush()
            t=rpc(2,"thread/start",{"cwd":self.tmp.name,"historyMode":"paginated"})["thread"]["id"]
            rpc(3,"thread/inject_items",{"threadId":t,"items":[{"type":"message","role":"user","content":[{"type":"input_text","text":"queue fixture"}]}]})
        finally:
            p.stdin.close()
            try:
                p.wait(timeout=6)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()
            p.stdout.close()
        hub=self.port("hub")
        hub.take(event="ready")
        turn=str(uuid4())
        ended=self.invoke_hook(t,turn,"Stop",last_assistant_message="fixture")
        hub.take(event="session",thread=t,text="fixture")
        self.assertEqual(ended.wait(timeout=2),0)
        hub.send(action="reply",clientRequest="queued-draft",thread=t,turn=turn,text="local queue fixture")
        receipt=hub.take(event="queued",thread=t,clientRequest="queued-draft")
        self.assertTrue(receipt["receipt"])

    def test_sidecar_native_requests(self):
        fake = Path(self.tmp.name) / "codex-fixture"
        shutil.copyfile(__file__,fake)
        fake.chmod(0o700)
        self.env["CODEX_PET_CLI"] = str(fake)
        pet = self.port("sidecar",self.tmp.name)
        ready = pet.take(event="session",thread=T,phase="ready")
        self.assertEqual((ready["reasoningEffort"],ready["serviceTier"]),("high","priority"))
        pet.send(action="reply",clientRequest="initial",thread=T,turn=None,text="start")
        pet.take(event="submitted",clientRequest="initial")
        change = pet.take(event="fileChange",thread=T,turn=U,item="edit")
        self.assertEqual(change["changes"][0]["diff"], "line one\nline two\n")
        approval=pet.take(event="card",kind="approval")
        question=pet.take(event="card",kind="question")
        self.assertEqual(question["questions"][0]["id"], "q")
        pet.take(event="notice")
        expired=pet.take(event="card",kind="question")
        pet.take(event="remove",card=expired["card"])
        pet.send(action="answer",thread=T,turn=U,card=expired["card"],answers={"q":"late"})
        pet.take(event="error")
        pet.send(action="answer",thread=T,turn="old",card=approval["card"],decision="allow")
        pet.take(event="error")
        pet.send(action="answer",thread=T,turn=U,card=question["card"],answers={"q":"甲"})
        pet.send(action="answer",thread=T,turn=U,card=approval["card"],decision="deny")
        pet.take(event="message",text="回到原请求")
        pet.send(action="reply",thread=T,turn=U,text="wrong receipt",clientRequest="wrong")
        pet.take(event="error",thread=T,clientRequest="wrong")
        pet.send(action="reply",thread=T,turn=U,text="steer")
        pet.take(event="submitted",thread=T,turn=U)
        pet.send(action="stop",thread=T,turn=U)
        pet.take(event="session",phase="interrupted")


if __name__ == "__main__":
    if sys.argv[1:2] == ["app-server"]:
        fake_server()
    elif sys.argv[1:2] == ["queue"]:
        thread = sys.argv[sys.argv.index("--thread") + 1]
        Path(os.environ["CODEX_PET_RUNTIME"], "queue-delivery").write_text(" ".join(sys.argv[2:]))
        print(f"Queued message {uuid4()} for thread {thread}.")
    else:
        unittest.main()
