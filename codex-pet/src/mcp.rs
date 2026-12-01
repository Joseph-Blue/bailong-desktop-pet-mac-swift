use crate::{Result, bridge, emit, field, stdin_events, uuid};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    net::{Shutdown, TcpStream},
    sync::mpsc,
    thread,
};

enum Event {
    Message(Value),
    Done(String, String, Result<Value>),
    End,
}
const VERSION: &str = "2025-11-25";
fn descriptor() -> Value {
    json!({"name":"ask_user","description":"Ask the user a non-sensitive question in their desktop pet bubble. The tool returns the user's answer.",
        "inputSchema":{"type":"object","required":["question"],"additionalProperties":false,"properties":{
        "question":{"type":"string","minLength":1},"options":{"type":"array","maxItems":12,"items":{"type":"string","minLength":1}}}}})
}
fn call(v: &Value) -> Result<Value> {
    if v["name"] != "ask_user" {
        return Err("未知工具".into());
    }
    let args = &v["arguments"];
    let prompt = field(args, "question")?;
    let mut options = Vec::new();
    if let Some(raw) = args.get("options") {
        let list = raw.as_array().ok_or("选项需要数组")?;
        if list.len() > 12 {
            return Err("最多支持 12 个选项".into());
        }
        for item in list {
            options.push(json!({"label":item.as_str().filter(|s|!s.trim().is_empty()).ok_or("选项不能为空")?}));
        }
    }
    let meta = &v["_meta"]["x-codex-turn-metadata"];
    let thread = meta["thread_id"]
        .as_str()
        .map(str::to_string)
        .unwrap_or_else(|| format!("mcp-{}", uuid()));
    Ok(
        json!({"kind":"question","thread":thread,"turn":meta["turn_id"],"questions":[{"id":"answer","question":prompt,"isOther":true,"options":options}]}),
    )
}
fn rpc_error(id: &Value, code: i32, message: &str) -> Result<()> {
    emit(json!({"jsonrpc":"2.0","id":id,"error":{"code":code,"message":message}}))
}
fn tool_result(id: Value, text: &str, error: bool) -> Result<()> {
    emit(
        json!({"jsonrpc":"2.0","id":id,"result":{"isError":error,"content":[{"type":"text","text":text}]}}),
    )
}
pub fn run() -> Result<()> {
    let (tx, rx) = mpsc::channel();
    stdin_events(tx.clone(), Event::Message, Event::End);
    let mut pending: HashMap<String, (Value, TcpStream, String)> = HashMap::new();
    for event in rx {
        match event {
            Event::End => break,
            Event::Done(key, nonce, outcome) => {
                if pending.get(&key).is_none_or(|(_, _, n)| *n != nonce) {
                    continue;
                }
                let Some((id, _, _)) = pending.remove(&key) else {
                    continue;
                };
                match outcome {
                    Ok(v) if v["cancelled"] == true => tool_result(id, "用户取消了问卷", true)?,
                    Ok(v) => tool_result(
                        id,
                        v["answers"]["answer"]["answers"][0]
                            .as_str()
                            .ok_or("桌宠没有返回答案")?,
                        false,
                    )?,
                    Err(e) => tool_result(id, &e.to_string(), true)?,
                }
            }
            Event::Message(v) => {
                let id = v["id"].clone();
                let method = v["method"].as_str();
                if id.is_null() {
                    if method == Some("notifications/cancelled")
                        && let Some((_, s, _)) =
                            pending.remove(&v["params"]["requestId"].to_string())
                    {
                        let _ = s.shutdown(Shutdown::Both);
                    }
                    continue;
                }
                let result = match method {
                    Some("initialize") => {
                        let selected = match v["params"]["protocolVersion"].as_str() {
                            Some(
                                v @ ("2025-11-25" | "2025-06-18" | "2025-03-26" | "2024-11-05"),
                            ) => v,
                            _ => VERSION,
                        };
                        json!({"protocolVersion":selected,"capabilities":{"tools":{}},"serverInfo":{"name":"codex-pet","version":env!("CARGO_PKG_VERSION")}})
                    }
                    Some("tools/list") => json!({"tools":[descriptor()]}),
                    Some("ping") => json!({}),
                    Some("tools/call") => {
                        let key = id.to_string();
                        if pending.contains_key(&key) || pending.len() >= 32 {
                            rpc_error(&id, -32600, "请求重复或等待队列已满")?;
                            continue;
                        }
                        let payload = match call(&v["params"]) {
                            Ok(p) => p,
                            Err(e) => {
                                rpc_error(&id, -32602, &e.to_string())?;
                                continue;
                            }
                        };
                        let mut s = match bridge::connect() {
                            Ok(s) => s,
                            Err(e) => {
                                tool_result(id, &format!("桌宠未连接：{e}"), true)?;
                                continue;
                            }
                        };
                        let nonce = uuid();
                        pending.insert(key.clone(), (id, s.try_clone()?, nonce.clone()));
                        let tx = tx.clone();
                        thread::spawn(move || {
                            let result = bridge::exchange(&mut s, &payload, 300);
                            let _ = tx.send(Event::Done(key, nonce, result));
                        });
                        continue;
                    }
                    _ => {
                        rpc_error(&id, -32601, "未知 MCP 方法")?;
                        continue;
                    }
                };
                emit(json!({"jsonrpc":"2.0","id":id,"result":result}))?;
            }
        }
    }
    Ok(())
}
