use serde_json::{Value, json};
use std::io::{BufRead, BufReader, Write};
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

#[test]
fn scheduled_reset_failure_and_scope_switch() {
    let mut core = Command::new(env!("CARGO_BIN_EXE_codex-pet-core"))
        .arg("quota")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = core.stdin.take().unwrap();
    let output = core.stdout.take().unwrap();
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        for line in BufReader::new(output).lines() {
            let frame: Value = serde_json::from_str(&line.unwrap()).unwrap();
            if tx.send(frame).is_err() {
                break;
            }
        }
    });
    let mut send = |v: Value| writeln!(input, "{v}").unwrap();
    let read = || rx.recv_timeout(Duration::from_secs(5)).unwrap();

    send(json!({"action":"configure","scope":1,"intervalSeconds":60,"refresh":true}));
    assert_eq!(read()["event"], "quota");
    assert_eq!(read()["event"], "refresh");
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs_f64();
    send(
        json!({"action":"snapshot","scope":1,"fetchedAt":now,"heading":"ChatGPT 订阅 · Pro 100","creditSummary":"剩余额度重置卡：2张\n可用点数：123.50","value":{
            "rateLimits":{"primary":{"usedPercent":96,"resetsAt":now + 0.4}}
        }}),
    );
    assert_eq!(read()["windows"][0]["awaitingReset"], false);
    let reset = read();
    assert_eq!(reset["windows"][0]["remaining"], 4.);
    assert_eq!(reset["windows"][0]["awaitingReset"], true);
    assert_eq!(reset["windows"][0]["severity"], "critical");
    assert_eq!(read()["event"], "refresh");
    send(json!({"action":"failure","scope":1,"message":"offline"}));
    let failure = read();
    assert_eq!(failure["stale"], true);
    assert_eq!(failure["creditSummary"], "剩余额度重置卡：2张\n可用点数：123.50");
    assert_eq!(failure["heading"], "ChatGPT 订阅 · Pro 100");
    assert!((failure["observedAt"].as_f64().unwrap() - now).abs() < 0.00001);
    assert_eq!(failure["windows"][0]["remaining"], 4.);

    send(json!({"action":"configure","scope":2,"intervalSeconds":0}));
    let cleared = read();
    assert_eq!(cleared["windows"], json!([]));
    assert!(cleared["heading"].is_null());
    assert!(cleared["creditSummary"].is_null());
    send(
        json!({"action":"snapshot","scope":1,"value":{"rateLimits":{"primary":{"usedPercent":0}}}}),
    );
    send(json!({"action":"snapshot","scope":2,"fetchedAt":now-180.,"provider":"API","value":{}}));
    let provider = read();
    assert_eq!(provider["scope"], 2);
    assert_eq!(provider["provider"], "API");
    assert_eq!(provider["windows"], json!([]));
    assert_eq!(provider["stale"], true);
    drop(input);
    assert!(core.wait().unwrap().success());
}
