//! One monitor per frontend. The host supplies Codex responses over its existing connection.
use crate::{Result, emit, stdin_events};
use serde::Serialize;
use serde_json::{Value, json};
use std::sync::mpsc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

#[derive(Serialize, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
struct Window {
    pool: String,
    name: String,
    role: &'static str,
    minutes: Option<f64>,
    remaining: Option<f64>,
    resets_at: Option<f64>,
    monthly: bool,
}

fn windows(value: &Value, account_plan: Option<&str>) -> Vec<Window> {
    let mut pools: Vec<_> = value["rateLimitsByLimitId"]
        .as_object()
        .into_iter()
        .flatten()
        .map(|(id, v)| (id.as_str(), v))
        .collect();
    if pools.is_empty() && value["rateLimits"].is_object() {
        let v = &value["rateLimits"];
        pools.push((v["limitId"].as_str().unwrap_or("codex"), v));
    }
    pools.sort_by_key(|(id, _)| (*id != "codex", *id));
    let shared_plan = pools
        .iter()
        .filter_map(|(_, pool)| pool["planType"].as_str())
        .find(|plan| *plan != "unknown");
    let mut result = Vec::new();
    for (id, pool) in pools {
        let plan = match pool["planType"].as_str() {
            None => account_plan.or(shared_plan),
            Some("unknown" | "business" | "team" | "pro" | "edu" | "sci") => {
                account_plan.or(pool["planType"].as_str())
            }
            plan => plan,
        };
        let monthly = matches!(plan, Some("free" | "free_workspace" | "go"));
        let mut periods = Vec::new();
        for role in ["primary", "secondary", "individualLimit"] {
            let w = &pool[role];
            if !w.is_object() {
                continue;
            }
            let remaining = if role == "individualLimit" {
                w["remainingPercent"].as_f64()
            } else {
                w["usedPercent"].as_f64().map(|used| 100.0 - used)
            };
            periods.push(Window {
                pool: id.into(),
                name: pool["limitName"].as_str().unwrap_or(id).into(),
                role,
                minutes: w["windowDurationMins"].as_f64(),
                remaining: remaining.map(|v| v.clamp(0., 100.)),
                resets_at: w["resetsAt"].as_f64(),
                monthly: monthly && role != "individualLimit",
            });
        }
        if monthly && periods.iter().filter(|w| w.monthly).count() > 1 {
            let longest = periods
                .iter()
                .filter(|w| w.monthly)
                .max_by(|a, b| a.minutes.unwrap_or(0.).total_cmp(&b.minutes.unwrap_or(0.)))
                .unwrap()
                .role;
            periods.retain(|w| !w.monthly || w.role == longest);
        }
        result.extend(periods);
    }
    result
}

#[derive(Default)]
struct Monitor {
    windows: Vec<Window>,
    observed: Option<f64>,
    error: Option<String>,
    provider: Option<String>,
    heading: Option<String>,
    credit_summary: Option<String>,
    stale_at: Option<f64>,
    scope: u64,
    interval: Option<Duration>,
    poll_at: Option<Instant>,
    reset_at: Option<f64>,
}

fn now() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs_f64()
}

impl Monitor {
    fn next_reset(&self, time: f64) -> Option<f64> {
        self.windows
            .iter()
            .filter_map(|w| w.resets_at)
            .filter(|t| *t > time)
            .min_by(f64::total_cmp)
    }
    fn publish(&mut self, time: f64) -> Result<()> {
        self.reset_at = self.next_reset(time);
        let expiry = self.observed.map(|t| {
            t + 2.
                * self
                    .interval
                    .unwrap_or(Duration::from_secs(60))
                    .as_secs_f64()
        });
        self.stale_at = expiry.filter(|t| *t > time);
        let stale = self.error.is_some() || expiry.is_some_and(|t| time >= t);
        let windows = self
            .windows
            .iter()
            .map(|window| {
                let mut row = json!(window);
                row["severity"] = json!(match window.remaining {
                    None => "unknown",
                    Some(0.) => "exhausted",
                    Some(p) if p <= 5. => "critical",
                    Some(p) if p <= 10. => "low",
                    _ => "normal",
                });
                row["awaitingReset"] = json!(window.resets_at.is_some_and(|t| time >= t));
                row
            })
            .collect::<Vec<_>>();
        emit(
            json!({"event":"quota","scope":self.scope,"windows":windows,"provider":self.provider,"heading":self.heading,
                    "creditSummary":self.credit_summary,"observedAt":self.observed,"error":self.error,"stale":stale}),
        )
    }
    fn refresh(&mut self) -> Result<()> {
        self.poll_at = self.interval.map(|i| Instant::now() + i);
        emit(json!({"event":"refresh","scope":self.scope}))
    }
    fn accept(&mut self, v: Value) -> Result<()> {
        let scope = v["scope"].as_u64().ok_or("缺少额度查询范围")?;
        if v["action"] == "configure" {
            if self.scope != scope {
                *self = Self {
                    scope,
                    ..Default::default()
                };
            }
            self.interval = v["intervalSeconds"]
                .as_u64()
                .filter(|s| *s > 0)
                .map(|s| Duration::from_secs(s.clamp(60, 3600)));
            self.poll_at = self.interval.map(|i| Instant::now() + i);
            self.publish(now())?;
            if v["refresh"] == true {
                self.refresh()?;
            }
            return Ok(());
        }
        if self.scope != scope {
            return Ok(());
        }
        match v["action"].as_str() {
            Some("snapshot") => {
                self.windows = windows(&v["value"], v["plan"].as_str());
                self.observed = v["fetchedAt"].as_f64();
                self.error = None;
                self.credit_summary = v["creditSummary"].as_str().map(String::from);
                self.heading = v["heading"].as_str().map(String::from);
                self.provider = v["provider"].as_str().map(String::from);
            }
            Some("failure") => self.error = v["message"].as_str().map(String::from),
            _ => return Err("未知额度操作".into()),
        }
        self.publish(now())
    }
}

pub fn run() -> Result<()> {
    let (tx, rx) = mpsc::channel();
    stdin_events(tx, Some, None);
    let mut m = Monitor::default();
    loop {
        let time = now();
        let transition = m
            .reset_at
            .into_iter()
            .chain(m.stale_at)
            .min_by(f64::total_cmp)
            .map(|t| Duration::from_secs_f64((t - time).clamp(0., 86400.)));
        let poll = m
            .poll_at
            .map(|t| t.saturating_duration_since(Instant::now()));
        let next = transition.into_iter().chain(poll).min();
        let command = if let Some(wait) = next {
            match rx.recv_timeout(wait) {
                Ok(v) => v,
                Err(mpsc::RecvTimeoutError::Timeout) => {
                    let time = now();
                    let reset_due = m.reset_at.is_some_and(|t| t <= time);
                    if reset_due || m.stale_at.is_some_and(|t| t <= time) {
                        m.publish(time)?;
                    }
                    if m.poll_at.is_some_and(|t| t <= Instant::now())
                        || reset_due && m.interval.is_some()
                    {
                        m.refresh()?;
                    }
                    continue;
                }
                Err(_) => break,
            }
        } else {
            rx.recv()?
        };
        match command {
            Some(v) => m.accept(v)?,
            None => break,
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn pools_precision_unknown_and_elapsed_reset() {
        let v = json!({"rateLimitsByLimitId":{
            "other":{"primary":{"usedPercent":100}},
            "codex":{"primary":{"usedPercent":8.25,"resetsAt":5},"secondary":{}}
        }});
        let m = Monitor {
            windows: windows(&v, None),
            ..Default::default()
        };
        assert_eq!(m.windows[0].pool, "codex");
        assert_eq!(m.next_reset(4.), Some(5.));
        assert_eq!(m.next_reset(5.), None);
        assert_eq!(m.windows[0].remaining, Some(91.75));
        assert_eq!(m.windows[1].remaining, None);
        assert_eq!(m.windows[2].remaining, Some(0.));
    }
    #[test]
    fn unlabelled_pool_inherits_monthly_plan() {
        let value = json!({"rateLimitsByLimitId":{
            "codex":{"planType":"go"},
            "other":{"primary":{"windowDurationMins":300},"secondary":{"windowDurationMins":43200}}}});
        let periods = windows(&value, None);
        assert_eq!(periods.len(), 1);
        assert!(periods[0].monthly);
        assert_eq!(periods[0].role, "secondary");
    }
    #[test]
    fn monthly_and_individual_windows() {
        let v = json!({"rateLimits":{"primary":{"usedPercent":100,"windowDurationMins":300},
            "secondary":{"usedPercent":1,"windowDurationMins":43200},"individualLimit":{"remainingPercent":17}}});
        let w = windows(&v, Some("go"));
        assert_eq!(w.len(), 2);
        assert!(w[0].monthly);
        assert_eq!(w[0].remaining, Some(99.));
        assert_eq!(w[1].remaining, Some(17.));
    }
}
