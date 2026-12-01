use crate::{Result, codex, emit, field, read_frame, send, stdin_events, uuid, validate_answer};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    io::BufReader,
    process::{Child, ChildStdin, Command, Stdio},
    sync::mpsc,
    thread,
};

enum Event {
    Wire(Value),
    Ui(Value),
    End,
    Closed(String),
}
struct Process(Child);
impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

struct Card {
    rpc: Value,
    turn: String,
    method: String,
    params: Value,
    allowed: Vec<String>,
}
struct PendingCall {
    method: String,
    client: Value,
    expected_turn: Value,
}
struct Session {
    out: ChildStdin,
    cwd: String,
    thread: String,
    turn: Value,
    active: bool,
    next: u64,
    model: crate::model::Model,
    calls: HashMap<u64, PendingCall>,
    cards: HashMap<String, Card>,
    files: HashMap<String, Value>,
}
impl Session {
    fn request(&mut self, method: &str, params: Value, client: &Value) -> Result<()> {
        self.next += 1;
        send(
            &mut self.out,
            &json!({"id":self.next,"method":method,"params":params}),
        )?;
        self.calls.insert(
            self.next,
            PendingCall {
                method: method.into(),
                client: client.clone(),
                expected_turn: params["expectedTurnId"].clone(),
            },
        );
        Ok(())
    }
    fn show(&self, phase: &str) -> Result<()> {
        emit(self.model.frame(
            json!({"event":"session","source":"sidecar","thread":self.thread,"turn":self.turn,
            "cwd":self.cwd,"phase":phase,"reply":true,"active":self.active}),
        ))
    }
    fn remove(&mut self, id: &str) -> Result<()> {
        if self.cards.remove(id).is_some() {
            emit(json!({"event":"remove","card":id}))?;
        }
        Ok(())
    }
    fn clear(&mut self) -> Result<()> {
        for id in self.cards.keys().cloned().collect::<Vec<_>>() {
            self.remove(&id)?;
        }
        self.files.clear();
        Ok(())
    }
    fn response(&mut self, v: &Value) -> Result<()> {
        let Some(PendingCall {
            method,
            client,
            expected_turn,
        }) = v["id"].as_u64().and_then(|id| self.calls.remove(&id))
        else {
            return Ok(());
        };
        if let Some(error) = v.get("error") {
            let msg = error["message"].as_str().unwrap_or("Codex 返回错误");
            if method == "initialize" || method == "thread/start" || method == "thread/resume" {
                return Err(format!("{method}：{msg}").into());
            }
            return emit(
                json!({"event":"error","thread":self.thread,"clientRequest":client,"message":format!("{method}：{msg}")}),
            );
        }
        let result = &v["result"];
        match method.as_str() {
            "initialize" => {
                send(&mut self.out, &json!({"method":"initialized"}))?;
                if self.thread.is_empty() {
                    self.request("thread/start", json!({"cwd":self.cwd}), &Value::Null)
                } else {
                    self.request(
                        "thread/resume",
                        json!({"threadId":self.thread,"cwd":self.cwd}),
                        &Value::Null,
                    )
                }
            }
            "thread/start" | "thread/resume" => {
                if method == "thread/resume" {
                    if result["thread"]["id"] != self.thread {
                        return Err("恢复的会话与所选会话不一致".into());
                    }
                    if let Some(last) = result["thread"]["turns"]
                        .as_array()
                        .and_then(|turns| turns.last())
                    {
                        self.turn = last["id"].clone();
                        self.active = last["status"] == "inProgress";
                    }
                }
                self.model = crate::model::Model::read(result);
                self.thread = field(&result["thread"], "id")?.into();
                self.show(if self.active { "working" } else { "ready" })
            }
            "turn/start" => {
                let turn = field(&result["turn"], "id")?;
                if self.turn != turn {
                    self.turn = json!(turn);
                    self.active = true;
                    self.show("working")?;
                }
                emit(
                    json!({"event":"submitted","thread":self.thread,"turn":turn,"clientRequest":client}),
                )
            }
            "turn/steer" => {
                if result["turnId"] != expected_turn {
                    return emit(
                        json!({"event":"error","thread":self.thread,"clientRequest":client,
                        "message":"Codex 插话回执与原轮次不匹配"}),
                    );
                }
                emit(
                    json!({"event":"submitted","thread":self.thread,"turn":expected_turn,"clientRequest":client}),
                )
            }
            _ => Ok(()),
        }
    }
    fn server_request(&mut self, method: &str, id: &Value, p: &Value) -> Result<()> {
        let reply_error = |s: &mut Self, msg: &str| {
            send(
                &mut s.out,
                &json!({"id":id,"error":{"code":-32601,"message":msg}}),
            )
        };
        if p["threadId"] != self.thread
            || self.thread.is_empty()
            || !self.active
            || self.turn != p["turnId"]
        {
            return reply_error(self, "No matching active pet turn");
        }
        let mut allowed = vec![];
        let mut detail = Value::Null;
        let kind = match method {
            "item/tool/requestUserInput" => {
                let Some(questions) = p["questions"].as_array() else {
                    return reply_error(self, "Invalid questionnaire");
                };
                if questions.is_empty() || questions.iter().any(|q| q["isSecret"] == true) {
                    send(&mut self.out, &json!({"id":id,"result":{"answers":{}}}))?;
                    return emit(
                        json!({"event":"notice","thread":self.thread,"message":"此问卷已跳过"}),
                    );
                }
                "question"
            }
            "item/commandExecution/requestApproval"
            | "item/fileChange/requestApproval"
            | "item/permissions/requestApproval" => {
                detail = match method {
                    "item/commandExecution/requestApproval" => {
                        json!({"command":p["command"],"cwd":p["cwd"],"reason":p["reason"],"network":p["networkApprovalContext"],"permissions":p["additionalPermissions"]})
                    }
                    "item/fileChange/requestApproval" => {
                        json!({"changes":self.files.get(field(p,"itemId")?),"grantRoot":p["grantRoot"],"reason":p["reason"]})
                    }
                    _ => {
                        json!({"permissions":p["permissions"],"cwd":p["cwd"],"reason":p["reason"]})
                    }
                };
                let visible = match method {
                    "item/commandExecution/requestApproval" => {
                        p["command"].as_str().is_some_and(|s| !s.is_empty())
                            || !p["networkApprovalContext"].is_null()
                    }
                    "item/fileChange/requestApproval" => {
                        detail["changes"].as_array().is_some_and(|a| !a.is_empty())
                    }
                    _ => p["permissions"].is_object(),
                };
                for (name, decision) in [
                    ("allow", "accept"),
                    ("deny", "decline"),
                    ("cancel", "cancel"),
                ] {
                    if name == "allow" && !visible {
                        continue;
                    }
                    if name == "cancel" && method == "item/permissions/requestApproval" {
                        continue;
                    }
                    if let Some(opts) = p["availableDecisions"].as_array()
                        && !opts.iter().any(|o| o == decision)
                    {
                        continue;
                    }
                    allowed.push(name.into());
                }
                if allowed.is_empty() {
                    return reply_error(self, "No supported approval decision");
                }
                "approval"
            }
            _ => return reply_error(self, "Unsupported pet server request"),
        };
        let card = uuid();
        let turn = field(p, "turnId")?.to_owned();
        emit(
            json!({"event":"card","card":card,"thread":self.thread,"turn":turn,"kind":kind,
            "questions":p["questions"],"allowed":allowed,"detail":detail,"method":method}),
        )?;
        self.cards.insert(
            card,
            Card {
                rpc: id.clone(),
                turn,
                method: method.into(),
                allowed,
                params: p.clone(),
            },
        );
        Ok(())
    }
    fn wire(&mut self, v: Value) -> Result<()> {
        let Some(method) = v["method"].as_str() else {
            return self.response(&v);
        };
        let p = &v["params"];
        if let Some(id) = v.get("id") {
            return self.server_request(method, id, p);
        }
        if self.thread.is_empty() || p["threadId"] != self.thread {
            return Ok(());
        }
        match method {
            "turn/started" => {
                let turn = field(&p["turn"], "id")?;
                if self.turn != turn {
                    self.clear()?;
                }
                self.turn = json!(turn);
                self.active = true;
                self.show("working")
            }
            "turn/completed" if self.turn == p["turn"]["id"] => {
                self.active = false;
                self.clear()?;
                let status = field(&p["turn"], "status")?;
                emit(
                    self.model.frame(json!({"event":"session","source":"sidecar","thread":self.thread,"turn":self.turn,
                    "cwd":self.cwd,"phase":status,"reply":true,"active":false,"message":p["turn"]["error"]["message"]})),
                )?;
                if let Some(msg) = p["turn"]["error"]["message"].as_str() {
                    emit(json!({"event":"error","thread":self.thread,"message":msg}))?;
                }
                Ok(())
            }
            "serverRequest/resolved" => {
                if let Some(key) = self
                    .cards
                    .iter()
                    .find(|(_, c)| c.rpc == p["requestId"])
                    .map(|(k, _)| k.clone())
                {
                    self.remove(&key)?;
                }
                Ok(())
            }
            "item/started"
                if self.active && p["turnId"] == self.turn && p["item"]["type"] == "fileChange" =>
            {
                self.files.insert(
                    field(&p["item"], "id")?.into(),
                    p["item"]["changes"].clone(),
                );
                Ok(())
            }
            "item/fileChange/patchUpdated" if self.active && p["turnId"] == self.turn => {
                self.files
                    .insert(field(p, "itemId")?.into(), p["changes"].clone());
                Ok(())
            }
            "item/completed" if self.active && p["turnId"] == self.turn => {
                let item = &p["item"];
                if item["type"] == "agentMessage" {
                    emit(
                        json!({"event":"message","thread":self.thread,"turn":self.turn,"text":field(item,"text")?,"item":item["id"],"phase":item["phase"]}),
                    )?;
                } else if item["type"] == "fileChange"
                    && let Some(id) = item["id"].as_str()
                {
                    let cached = self.files.remove(id);
                    if item["status"] == "completed" {
                        let changes = item["changes"]
                            .as_array()
                            .or_else(|| cached.as_ref()?.as_array());
                        if let Some(changes) = changes {
                            emit(
                                json!({"event":"fileChange","thread":self.thread,"turn":self.turn,
                                        "item":id,"changes":changes}),
                            )?;
                        }
                    }
                }
                Ok(())
            }
            _ => Ok(()),
        }
    }
    fn ui(&mut self, v: Value) -> Result<()> {
        if self.thread.is_empty() || v["thread"] != self.thread || v["turn"] != self.turn {
            return Err("原会话或轮次已变更".into());
        }
        match field(&v, "action")? {
            "reply" => {
                let input = json!([{"type":"text","text":field(&v,"text")?,"text_elements":[]}]);
                if !self.active && self.calls.values().any(|call| call.method == "turn/start") {
                    return Err("轮次正在启动".into());
                }
                if self.active {
                    self.request(
                        "turn/steer",
                        json!({"threadId":self.thread,"expectedTurnId":self.turn,"input":input}),
                        &v["clientRequest"],
                    )
                } else {
                    self.request(
                        "turn/start",
                        json!({"threadId":self.thread,"input":input}),
                        &v["clientRequest"],
                    )
                }
            }
            "stop" if self.active => self.request(
                "turn/interrupt",
                json!({"threadId":self.thread,"turnId":self.turn}),
                &v["clientRequest"],
            ),
            "answer" => {
                let id = field(&v, "card")?;
                let card = self
                    .cards
                    .get(id)
                    .filter(|c| self.active && self.turn == c.turn)
                    .ok_or("原请求已结束")?;
                let result = if card.method == "item/tool/requestUserInput" {
                    if v["decision"] == "cancel" {
                        json!({"answers":{}})
                    } else {
                        json!({"answers":validate_answer(&card.params["questions"],&v["answers"])?})
                    }
                } else {
                    let d = field(&v, "decision")?;
                    if !card.allowed.iter().any(|s| s == d) {
                        return Err("该审批未提供此选项".into());
                    }
                    if card.method == "item/permissions/requestApproval" {
                        json!({"permissions": if d=="allow"{card.params["permissions"].clone()}else{json!({})},"scope":"turn"})
                    } else {
                        json!({"decision":match d{"allow"=>"accept","deny"=>"decline",_=>"cancel"}})
                    }
                };
                send(&mut self.out, &json!({"id":card.rpc,"result":result}))?;
                if !v["clientRequest"].is_null() {
                    emit(
                        json!({"event":"answered","thread":self.thread,"card":id,"clientRequest":v["clientRequest"]}),
                    )?;
                }
                self.remove(id)
            }
            _ => Err("当前会话不支持此操作".into()),
        }
    }
}

pub fn run(cwd: &str, resume: Option<&str>) -> Result<()> {
    let cwd = std::fs::canonicalize(cwd)?;
    if !cwd.is_dir() {
        return Err("工作区需要目录".into());
    }
    let mut process = Process(
        Command::new(codex())
            .args(["app-server", "--listen", "stdio://"])
            .current_dir(&cwd)
            .env("CODEX_PET_SIDECAR", "1")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()?,
    );
    let stdout = process.0.stdout.take().ok_or("缺少 app-server 输出")?;
    let mut session = Session {
        out: process.0.stdin.take().ok_or("缺少 app-server 输入")?,
        cwd: cwd.to_string_lossy().into(),
        thread: resume.unwrap_or_default().into(),
        turn: Value::Null,
        active: false,
        next: 0,
        calls: HashMap::new(),
        cards: HashMap::new(),
        files: HashMap::new(),
        model: Default::default(),
    };
    let (tx, rx) = mpsc::channel();
    let reader = tx.clone();
    thread::spawn(move || {
        let mut r = BufReader::new(stdout);
        loop {
            match read_frame(&mut r) {
                Ok(Some(v)) => {
                    if reader.send(Event::Wire(v)).is_err() {
                        return;
                    }
                }
                Ok(None) => {
                    let _ = reader.send(Event::Closed("Codex 连接已关闭".into()));
                    break;
                }
                Err(e) => {
                    let _ = reader.send(Event::Closed(e.to_string()));
                    break;
                }
            }
        }
    });
    stdin_events(tx, Event::Ui, Event::End);
    session.request("initialize",json!({"clientInfo":{"name":"codex_pet","title":"Codex Pet","version":env!("CARGO_PKG_VERSION")},"capabilities":{"experimentalApi":true}}), &Value::Null)?;
    for event in rx {
        match event {
            Event::Wire(v) => session.wire(v)?,
            Event::Ui(v) => {
                let client = v["clientRequest"].clone();
                if let Err(e) = session.ui(v) {
                    emit(
                        json!({"event":"error","thread":session.thread,"clientRequest":client,"message":e.to_string()}),
                    )?;
                }
            }
            Event::End => break,
            Event::Closed(e) => return Err(e.into()),
        }
    }
    Ok(())
}
