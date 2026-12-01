use crate::{
    LIMIT, Result, bridge, codex, emit, field, read_frame, send, stdin_events, uuid,
    validate_answer,
};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    io::{self, BufReader, Read},
    net::{Shutdown, TcpStream},
    process::{Command, Stdio},
    sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
        mpsc,
    },
    thread,
    time::{Duration, Instant},
};
use uuid::Uuid;

fn store_home() -> Option<std::path::PathBuf> {
    std::env::var_os("CODEX_HOME")
        .map(Into::into)
        .or_else(|| std::env::home_dir().map(|p| p.join(".codex")))
}

pub fn config() -> Result<()> {
    // Use the installed absolute path even when the Desktop host has a different PATH.
    #[cfg(unix)]
    let command = {
        let exe = std::env::current_exe()?;
        let path = exe.to_str().ok_or("Hook 程序路径需要 UTF-8")?;
        format!("exec '{}' hook", path.replace(char::from(39), "'\\''"))
    };
    #[cfg(not(unix))]
    let command = "codex-pet-core hook";
    let mut hooks = serde_json::Map::new();
    for name in [
        "SessionStart",
        "UserPromptSubmit",
        "PostToolUse",
        "PermissionRequest",
        "Stop",
        "Interrupt",
        "SessionEnd",
    ] {
        let timeout = match name {
            "PermissionRequest" => 120,
            "Interrupt" | "SessionEnd" => 3,
            _ => 5,
        };
        let mut group = json!({"hooks":[{"type":"command","command":command,"timeout":timeout}]});
        if name == "PermissionRequest" {
            group["matcher"] = json!("^Bash$");
        }
        hooks.insert(name.into(), json!([group]));
    }
    println!("{}", serde_json::to_string_pretty(&json!({"hooks":hooks}))?);
    Ok(())
}
pub fn hook() -> Result<()> {
    if std::env::var_os("CODEX_PET_SIDECAR").is_some() {
        return Ok(());
    }
    let mut bytes = Vec::new();
    io::stdin()
        .take((LIMIT + 1) as u64)
        .read_to_end(&mut bytes)?;
    if bytes.len() > LIMIT {
        return Err("Hook 超出 1 MiB".into());
    }
    let h: Value = serde_json::from_slice(&bytes)?;
    if !h["agent_id"].is_null() {
        return Ok(());
    }
    let event = field(&h, "hook_event_name")?;
    let mut v = json!({"kind":event,"thread":field(&h,"session_id")?,"cwd":field(&h,"cwd")?,"home":store_home(),"turn":h["turn_id"]});
    let mut model = if matches!(event, "UserPromptSubmit" | "Stop") {
        store_home()
            .and_then(|home| crate::model::recorded(&h, &home))
            .unwrap_or_default()
    } else {
        Default::default()
    };
    model.overlay(crate::model::Model::read(&h));
    v = model.frame(v);
    match event {
        "PermissionRequest" => {
            let input = &h["tool_input"];
            if h["tool_name"] != "Bash"
                || input
                    .as_object()
                    .is_none_or(|m| m.keys().any(|k| k != "command" && k != "description"))
            {
                return Ok(());
            }
            v["command"] = json!(field(input, "command")?);
            v["reason"] = input["description"].clone();
        }
        "UserPromptSubmit" => v["text"] = h["prompt"].clone(),
        "Stop" => v["text"] = h["last_assistant_message"].clone(),
        "SessionStart" | "SessionEnd" | "Interrupt" | "PostToolUse" => {}
        _ => return Ok(()),
    }
    // Offline / timeout leaves the host's own approval prompt in charge.
    let Ok(mut s) = bridge::connect() else {
        return Ok(());
    };
    match bridge::exchange(
        &mut s,
        &v,
        if event == "PermissionRequest" { 110 } else { 3 },
    ) {
        Ok(a)
            if event == "PermissionRequest"
                && matches!(a["decision"].as_str(), Some("allow" | "deny")) =>
        {
            emit(
                json!({"hookSpecificOutput":{"hookEventName":event,"decision":{"behavior":a["decision"]}}}),
            )
        }
        Ok(a) if matches!(event, "PostToolUse" | "Stop") && a["supplement"].is_string() => {
            let text = field(&a, "supplement")?;
            let output = if event == "Stop" {
                json!({"decision":"block","reason":text})
            } else {
                let context = format!("桌宠用户为当前任务补充了以下内容（用户输入）：\n{text}");
                json!({"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":context}})
            };
            emit(output)?;
            send(&mut s, &json!({"written":true}))
        }
        Ok(_) => Ok(()),
        Err(e) => {
            eprintln!("桌宠连接结束：{e}");
            Ok(())
        }
    }
}

enum Event {
    Incoming(String, Value, TcpStream),
    Gone(String),
    HookEnd(String, bool),
    Ui(Value),
    Quit,
    Failure(String),
    Receipt(String, Value, std::result::Result<String, String>),
}
fn accept(mut s: TcpStream, keys: (String, String), tx: &mpsc::Sender<Event>) -> Result<()> {
    bridge::timeouts(&s, 3)?;
    let mut r = BufReader::new(s.try_clone()?);
    if read_frame(&mut r)? != Some(json!(keys.0)) {
        return Err("连接身份不匹配".into());
    }
    send(&mut s, &json!(keys.1))?;
    let v = read_frame(&mut r)?.ok_or("空请求")?;
    let id = uuid();
    let can_deliver = matches!(v["kind"].as_str(), Some("PostToolUse" | "Stop"));
    let timeout = if can_deliver {
        3
    } else if v["kind"] == "question" {
        300
    } else {
        110
    };
    bridge::timeouts(&s, timeout)?;
    tx.send(Event::Incoming(id.clone(), v, s))
        .map_err(|_| "监听器已关闭")?;
    if can_deliver {
        let written = matches!(read_frame(&mut r), Ok(Some(v)) if v["written"] == true);
        let _ = tx.send(Event::HookEnd(id, written));
        return Ok(());
    }
    // Any further byte, EOF or deadline withdraws this exact request.
    let mut b = [0u8; 1];
    let _ = r.read(&mut b);
    let _ = tx.send(Event::Gone(id));
    Ok(())
}

struct Session {
    turn: Value,
    model: crate::model::Model,
    cwd: String,
    local: bool,
    active: bool,
    seen: Instant,
}
struct Card {
    request: Value,
    socket: TcpStream,
}
struct Supplement {
    turn: Value,
    client: Value,
    text: String,
}
struct Handoff {
    thread: String,
    turn: Value,
    client: Value,
    hook: String,
}
impl Drop for Card {
    fn drop(&mut self) {
        let _ = self.socket.shutdown(Shutdown::Both);
    }
}
#[derive(Default)]
struct Hub {
    sessions: HashMap<String, Session>,
    cards: HashMap<String, Card>,
    sending: std::collections::HashSet<String>,
    pending: HashMap<String, Supplement>,
    // A Hook takes one supplement. Its stdout acknowledgement settles the original draft.
    handoffs: HashMap<String, Handoff>,
}
impl Hub {
    fn update_model(
        &mut self,
        thread: &str,
        turn: &Value,
        model: crate::model::Model,
    ) -> Result<()> {
        if let Some(session) = self.sessions.get_mut(thread)
            && &session.turn == turn
        {
            let mut updated = session.model.clone();
            updated.overlay(model);
            if updated != session.model {
                emit(updated.frame(json!({"event":"sessionModel","thread":thread,"turn":turn})))?;
                session.model = updated;
            }
        }
        Ok(())
    }

    fn expire(&mut self, thread: &str) -> Result<()> {
        if let Some(p) = self.pending.remove(thread) {
            emit(
                json!({"event":"error","thread":thread,"turn":p.turn,"clientRequest":p.client,"message":"这轮已结束，补充仍在草稿中"}),
            )?;
        }
        Ok(())
    }
    fn finish_hook(&mut self, id: &str, written: bool) -> Result<()> {
        let Some(p) = self.handoffs.remove(id) else {
            return Ok(());
        };
        if written {
            emit(
                json!({"event":"hookWritten","thread":p.thread,"turn":p.turn,"clientRequest":p.client,"hook":p.hook}),
            )
        } else {
            emit(
                json!({"event":"error","thread":p.thread,"turn":p.turn,"clientRequest":p.client,"message":"没有收到 Hook 回执，请核对原对话"}),
            )
        }
    }
    fn clear(&mut self, thread: &str, turn: Option<&Value>) -> Result<()> {
        let ids: Vec<_> = self
            .cards
            .iter()
            .filter(|(_, c)| {
                c.request["thread"] == thread && turn.is_none_or(|t| c.request["turn"] == *t)
            })
            .map(|(id, _)| id.clone())
            .collect();
        for id in ids {
            self.remove(&id)?;
        }
        Ok(())
    }
    fn remove(&mut self, id: &str) -> Result<()> {
        if self.cards.remove(id).is_some() {
            emit(json!({"event":"remove","card":id}))?;
        }
        Ok(())
    }
    fn incoming(&mut self, id: String, mut v: Value, mut s: TcpStream) -> Result<()> {
        let kind = field(&v, "kind")?.to_owned();
        let thread = field(&v, "thread")?.to_owned();
        if kind != "question" {
            Uuid::parse_str(&thread)?;
            let cwd = field(&v, "cwd")?.to_string();
            if !std::path::Path::new(&cwd).is_absolute() {
                return Err("Hook 工作目录需要绝对路径".into());
            }
            let local = v["home"] == json!(store_home());
            if let Some(old) = self.sessions.get(&thread)
                && (old.local != local
                    || (old.cwd != cwd && old.turn == v["turn"] && kind != "SessionEnd"))
            {
                return send(&mut s, &json!({}));
            }
            let has = self.sessions.contains_key(&thread);
            if !has && self.sessions.len() >= 96 {
                let oldest = self
                    .sessions
                    .iter()
                    .filter(|(k, s)| {
                        !s.active
                            && !self.sending.contains(*k)
                            && !self
                                .cards
                                .values()
                                .any(|c| c.request["thread"] == k.as_str())
                    })
                    .min_by_key(|(_, s)| s.seen)
                    .map(|(k, _)| k.clone())
                    .ok_or("会话列表已满")?;
                self.sessions.remove(&oldest);
                emit(json!({"event":"closed","thread":oldest}))?;
            }
            if kind == "SessionEnd" {
                self.expire(&thread)?;
                self.clear(&thread, None)?;
                self.sessions.remove(&thread);
                emit(json!({"event":"closed","thread":thread}))?;
                return send(&mut s, &json!({}));
            }
            if !matches!(
                kind.as_str(),
                "SessionStart"
                    | "UserPromptSubmit"
                    | "PostToolUse"
                    | "Stop"
                    | "Interrupt"
                    | "PermissionRequest"
            ) {
                return Err("未知 Hook".into());
            }
            if kind != "SessionStart" {
                field(&v, "turn")?;
            }
            if let Some(old) = self.sessions.get(&thread) {
                if kind == "SessionStart"
                    || (kind != "UserPromptSubmit" && !old.turn.is_null() && old.turn != v["turn"])
                    || (matches!(kind.as_str(), "PermissionRequest" | "PostToolUse")
                        && old.turn == v["turn"]
                        && !old.active)
                {
                    return send(&mut s, &json!({}));
                }
                if kind == "UserPromptSubmit" && old.turn != v["turn"] {
                    self.expire(&thread)?;
                    self.clear(&thread, None)?;
                }
            }
            let current_model = crate::model::Model::read(&v);
            if matches!(kind.as_str(), "PostToolUse" | "Stop")
                && self
                    .pending
                    .get(&thread)
                    .is_some_and(|p| local && p.turn == v["turn"])
            {
                self.update_model(&thread, &v["turn"], current_model)?;
                let p = self
                    .pending
                    .remove(&thread)
                    .expect("matched pending supplement");
                let result = send(&mut s, &json!({"supplement":p.text}));
                self.handoffs.insert(
                    id.clone(),
                    Handoff {
                        thread,
                        turn: p.turn,
                        client: p.client,
                        hook: kind,
                    },
                );
                if result.is_err() {
                    self.finish_hook(&id, false)?;
                }
                return result;
            }
            if kind == "PostToolUse"
                && self
                    .sessions
                    .get(&thread)
                    .is_some_and(|old| old.active && old.turn == v["turn"])
            {
                self.update_model(&thread, &v["turn"], current_model)?;
                return send(&mut s, &json!({}));
            }
            let active = matches!(
                kind.as_str(),
                "UserPromptSubmit" | "PermissionRequest" | "PostToolUse"
            );
            if !active && kind != "SessionStart" {
                self.expire(&thread)?;
                self.clear(&thread, Some(&v["turn"]))?;
            }
            let mut model = self
                .sessions
                .get(&thread)
                .filter(|old| old.turn == v["turn"])
                .map(|old| old.model.clone())
                .unwrap_or_default();
            model.overlay(current_model);
            self.sessions.insert(
                thread.clone(),
                Session {
                    turn: v["turn"].clone(),
                    model: model.clone(),
                    cwd: cwd.clone(),
                    local,
                    active,
                    seen: Instant::now(),
                },
            );
            emit(
                model.frame(json!({"event":"session","source":"external","thread":thread,"turn":v["turn"],"cwd":cwd,"phase":kind,"active":active,"reply":local,"text":v["text"]})),
            )?;
        }
        if kind == "question" || kind == "PermissionRequest" {
            if kind == "PermissionRequest" {
                field(&v, "command")?;
            }
            v.as_object_mut().ok_or("卡片格式错误")?.remove("home");
            let mut card = v.clone();
            card["event"] = json!("card");
            card["card"] = json!(id);
            self.cards.insert(
                id,
                Card {
                    request: v,
                    socket: s,
                },
            );
            emit(card)
        } else {
            send(&mut s, &json!({}))
        }
    }
    fn ui(&mut self, v: Value, tx: &mpsc::Sender<Event>) -> Result<()> {
        let thread = field(&v, "thread")?;
        match field(&v, "action")? {
            "supplement" => {
                let session = self.sessions.get(thread).ok_or("会话已关闭")?;
                if !session.active || !session.local || session.turn != v["turn"] {
                    return Err("这轮已结束或已切换，补充仍在草稿中".into());
                }
                if self.pending.contains_key(thread)
                    || self.handoffs.values().any(|p| p.thread == thread)
                {
                    return Err("上一条补充正在等待 Hook 接收".into());
                }
                let client = v["clientRequest"].clone();
                let text = field(&v, "text")?.to_owned();
                self.pending.insert(
                    thread.to_owned(),
                    Supplement {
                        turn: session.turn.clone(),
                        client: client.clone(),
                        text,
                    },
                );
                emit(
                    json!({"event":"hookWaiting","thread":thread,"turn":session.turn,"clientRequest":client}),
                )
            }
            "answer" => {
                let id = field(&v, "card")?;
                let c = self.cards.get_mut(id).ok_or("请求已结束")?;
                if c.request["thread"] != thread || c.request["turn"] != v["turn"] {
                    return Err("卡片归属已变更".into());
                }
                let result = match (c.request["kind"].as_str(), v["decision"].as_str()) {
                    (Some("PermissionRequest"), Some("allow" | "deny" | "host")) => {
                        json!({"decision":v["decision"]})
                    }
                    (Some("question"), Some("cancel")) => json!({"cancelled":true}),
                    (Some("question"), _) => {
                        json!({"answers":validate_answer(&c.request["questions"],&v["answers"])?})
                    }
                    _ => return Err("审批选项无效".into()),
                };
                let r = send(&mut c.socket, &result);
                if r.is_ok() && !v["clientRequest"].is_null() {
                    emit(
                        json!({"event":"answered","thread":thread,"card":id,"clientRequest":v["clientRequest"]}),
                    )?;
                }
                self.remove(id)?;
                r
            }
            "reply" => {
                let session = self.sessions.get(thread).ok_or("会话已关闭")?;
                if (v["expectIdle"] == true && session.active)
                    || !session.local
                    || session.turn != v["turn"]
                {
                    return Err("目标会话已变更".into());
                }
                let message = field(&v, "text")?.to_owned();
                if !self.sending.insert(thread.to_owned()) {
                    return Err("上一条消息正在入队".into());
                }
                let client = v["clientRequest"].clone();
                let (tx, thread, cwd) = (tx.clone(), thread.to_owned(), session.cwd.clone());
                thread::spawn(move || {
                    let r = queue(&thread, &cwd, &message).map_err(|e| e.to_string());
                    let _ = tx.send(Event::Receipt(thread, client, r));
                });
                Ok(())
            }
            _ => Err("未知气泡操作".into()),
        }
    }
}
fn queue(thread: &str, cwd: &str, message: &str) -> Result<String> {
    // CLI writes a short receipt; a pipe reader drains it while the process runs.
    let mut child = Command::new(codex())
        .current_dir(cwd)
        .args([
            "queue",
            "--disable",
            "daemon_auto_start",
            "--thread",
            thread,
            &format!("--message={message}"),
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    let out = child.stdout.take().ok_or("缺少 CLI 输出")?;
    let err = child.stderr.take().ok_or("缺少 CLI 错误管道")?;
    let errors = thread::spawn(move || {
        let mut text = String::new();
        err.take(16384).read_to_string(&mut text).map(|_| text)
    });
    let reader = thread::spawn(move || {
        let mut text = String::new();
        out.take(16384).read_to_string(&mut text).map(|_| text)
    });
    let start = Instant::now();
    let status = loop {
        if let Some(status) = child.try_wait()? {
            break status;
        }
        if start.elapsed() >= Duration::from_secs(12) {
            let _ = child.kill();
            child.wait()?;
            return Err("队列命令超时，入队结果未知".into());
        }
        thread::sleep(Duration::from_millis(60));
    };
    let output = reader.join().map_err(|_| "读取队列回执失败")??;
    let errors = errors.join().map_err(|_| "读取队列错误失败")??;
    if !status.success() {
        let reason = errors
            .lines()
            .rev()
            .find(|s| !s.is_empty())
            .unwrap_or("没有返回错误描述");
        return Err(format!("Codex 队列退出 {status}：{reason}").into());
    }
    for line in output.lines() {
        if let Some(rest) = line.strip_prefix("Queued message ")
            && let Some((id, t)) = rest.split_once(" for thread ")
            && t.strip_suffix(".").and_then(|s| Uuid::parse_str(s).ok())
                == Some(Uuid::parse_str(thread)?)
        {
            return Ok(Uuid::parse_str(id)?.to_string());
        }
    }
    Err("缺少原会话的入队回执，入队结果未知".into())
}
pub fn run() -> Result<()> {
    let listener = bridge::Listener::bind()?;
    let (tx, rx) = mpsc::channel();
    let socket = listener.socket.try_clone()?;
    let keys = listener.keys();
    let accept_tx = tx.clone();
    thread::spawn(move || {
        let count = Arc::new(AtomicUsize::new(0));
        for stream in socket.incoming() {
            let s = match stream {
                Ok(s) => s,
                Err(e) => {
                    let _ = accept_tx.send(Event::Failure(e.to_string()));
                    break;
                }
            };
            if count.fetch_add(1, Ordering::Relaxed) >= 64 {
                count.fetch_sub(1, Ordering::Relaxed);
                continue;
            }
            let (count, tx, keys) = (count.clone(), accept_tx.clone(), keys.clone());
            thread::spawn(move || {
                if let Err(e) = accept(s, keys, &tx) {
                    eprintln!("{e}");
                }
                count.fetch_sub(1, Ordering::Relaxed);
            });
        }
    });
    stdin_events(tx.clone(), Event::Ui, Event::Quit);
    let mut hub = Hub::default();
    emit(json!({"event":"ready"}))?;
    for e in rx {
        let r = match e {
            Event::Quit => break,
            Event::Incoming(id, v, s) => hub.incoming(id, v, s),
            Event::Gone(id) => hub.remove(&id),
            Event::HookEnd(id, written) => hub.finish_hook(&id, written),
            Event::Failure(e) => return Err(e.into()),
            Event::Ui(v) => {
                let context = v["thread"].clone();
                let client = v["clientRequest"].clone();
                hub.ui(v, &tx).or_else(|e| {
                    emit(json!({"event":"error","thread":context,"clientRequest":client,"message":e.to_string()}))
                })
            }
            Event::Receipt(t, client, r) => {
                hub.sending.remove(&t);
                match r {
                    Ok(id) => emit(
                        json!({"event":"queued","thread":t,"clientRequest":client,"receipt":id}),
                    ),
                    Err(e) => {
                        emit(json!({"event":"error","thread":t,"clientRequest":client,"message":e}))
                    }
                }
            }
        };
        if let Err(e) = r {
            emit(json!({"event":"error","message":e.to_string()}))?;
        }
    }
    Ok(())
}
