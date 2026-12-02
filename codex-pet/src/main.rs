mod bridge;
mod external;
mod mcp;
mod model;
mod quota;
mod sidecar;

use serde_json::{Value, json};
use std::io::{self, BufRead, Write};
use std::sync::mpsc;
use std::thread;
use uuid::Uuid;

type Error = Box<dyn std::error::Error + Send + Sync>;
type Result<T> = std::result::Result<T, Error>;
const LIMIT: usize = 1024 * 1024;

fn field<'a>(v: &'a Value, key: &str) -> Result<&'a str> {
    v[key]
        .as_str()
        .filter(|s| !s.trim().is_empty())
        .ok_or_else(|| format!("缺少字段 {key}").into())
}
fn send(w: &mut impl Write, v: &Value) -> Result<()> {
    serde_json::to_writer(&mut *w, v)?;
    w.write_all(b"\n")?;
    w.flush()?;
    Ok(())
}
fn emit(v: Value) -> Result<()> {
    send(&mut io::stdout().lock(), &v)
}
fn read_frame(r: &mut impl BufRead) -> Result<Option<Value>> {
    use std::io::Read;
    let mut data = Vec::new();
    if r.take((LIMIT + 1) as u64).read_until(b'\n', &mut data)? == 0 {
        return Ok(None);
    }
    if data.len() > LIMIT {
        return Err("JSON 消息超出 1 MiB".into());
    }
    Ok(Some(serde_json::from_slice(&data)?))
}
fn uuid() -> String {
    Uuid::new_v4().to_string()
}
fn codex() -> std::ffi::OsString {
    std::env::var_os("CODEX_PET_CLI").unwrap_or_else(|| "codex".into())
}
fn stdin_events<T: Send + 'static>(tx: mpsc::Sender<T>, input: fn(Value) -> T, end: T) {
    thread::spawn(move || {
        let mut r = io::stdin().lock();
        loop {
            match read_frame(&mut r) {
                Ok(Some(v)) => {
                    if tx.send(input(v)).is_err() {
                        return;
                    }
                }
                Ok(None) => break,
                Err(e) => {
                    eprintln!("{e}");
                    break;
                }
            }
        }
        let _ = tx.send(end);
    });
}

// A visible card id is single-use. The owner keeps the actual socket or typed RPC id.
fn validate_answer(questions: &Value, answers: &Value) -> Result<Value> {
    let questions = questions.as_array().ok_or("问卷格式错误")?;
    let map = answers.as_object().ok_or("缺少答案")?;
    if questions.is_empty() || map.len() != questions.len() {
        return Err("请回答所有问题".into());
    }
    let mut result = serde_json::Map::new();
    for q in questions {
        let id = field(q, "id")?;
        let answer = field(answers, id)?;
        if !q["isOther"].as_bool().unwrap_or(false)
            && let Some(options) = q["options"].as_array().filter(|o| !o.is_empty())
            && !options.iter().any(|o| o["label"] == answer)
        {
            return Err("请选择题目提供的选项".into());
        }
        result.insert(id.into(), json!({"answers":[answer]}));
    }
    Ok(Value::Object(result))
}

fn main() {
    let args: Vec<_> = std::env::args().skip(1).collect();
    let r = match args.first().map(String::as_str) {
        Some("hub") => external::run(),
        Some("quota") => quota::run(),
        Some("sidecar") if (2..=3).contains(&args.len()) => {
            sidecar::run(&args[1], args.get(2).map(String::as_str))
        }
        Some("hook") => external::hook(),
        Some("hooks-config") => external::config(),
        Some("mcp") => mcp::run(),
        _ => Err(
            "用法：codex-pet-core hub | sidecar <工作目录> [会话 ID] | hook | hooks-config | mcp | quota"
                .into(),
        ),
    };
    if let Err(e) = r {
        if matches!(args.first().map(String::as_str), Some("hub" | "sidecar")) {
            let _ = emit(serde_json::json!({"event":"error","message":e.to_string()}));
        }
        eprintln!("{e}");
        std::process::exit(1);
    }
}
