use serde_json::{Value, json};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

#[derive(Clone, Default, PartialEq)]
pub struct Model {
    pub name: Option<String>,
    pub effort: Option<String>,
    pub tier: Option<String>,
}

impl Model {
    pub fn read(v: &Value) -> Self {
        let text = |key: &str| {
            v[key]
                .as_str()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_owned)
        };
        Self {
            name: text("model"),
            effort: text("reasoningEffort")
                .or_else(|| text("reasoning_effort"))
                .or_else(|| text("effort")),
            tier: text("serviceTier").or_else(|| text("service_tier")),
        }
    }

    pub fn overlay(&mut self, current: Self) {
        if current.name.is_some() && self.name.is_some() && current.name != self.name {
            *self = current;
            return;
        }
        if current.name.is_some() {
            self.name = current.name;
        }
        if current.effort.is_some() {
            self.effort = current.effort;
        }
        if current.tier.is_some() {
            self.tier = current.tier;
        }
    }

    pub fn frame(&self, mut frame: Value) -> Value {
        frame["model"] = json!(self.name);
        frame["reasoningEffort"] = json!(self.effort);
        frame["serviceTier"] = json!(self.tier);
        frame
    }
}

// On hosts that only include the model in hook input, read the public turn_context metadata.
pub fn recorded(hook: &Value, home: &Path) -> Option<Model> {
    let thread = uuid::Uuid::parse_str(hook["session_id"].as_str()?).ok()?;
    let turn = hook["turn_id"].as_str()?;
    let path = Path::new(hook["transcript_path"].as_str()?)
        .canonicalize()
        .ok()?;
    if !path.starts_with(home.join("sessions").canonicalize().ok()?)
        || !path
            .file_name()?
            .to_str()?
            .ends_with(&format!("-{thread}.jsonl"))
    {
        return None;
    }
    let mut file = File::open(path).ok()?;
    let start = file.metadata().ok()?.len().saturating_sub(256 * 1024);
    file.seek(SeekFrom::Start(start)).ok()?;
    let mut tail = Vec::new();
    file.take(256 * 1024).read_to_end(&mut tail).ok()?;
    for line in tail.split(|&b| b == b'\n').rev() {
        if !line[..line.len().min(128)]
            .windows(14)
            .any(|s| s == b"\"turn_context\"")
        {
            continue;
        }
        let Ok(record) = serde_json::from_slice::<Value>(line) else {
            continue;
        };
        let p = &record["payload"];
        if record["type"] == "turn_context" && p["turn_id"] == turn {
            return Some(Model::read(p));
        }
    }
    None
}
