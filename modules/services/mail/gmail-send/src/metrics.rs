//! The bridge's metrics, which it pushes to an OpenTelemetry collector as
//! OTLP/HTTP JSON.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::json;
use ureq::Agent;

use crate::hook::Error;

pub struct Metrics {
    agent: Agent,
    /// The collector's endpoint for metrics, if any.
    url: Option<String>,
    start: SystemTime,
    /// When the bridge last got an access token, so the refresh token works.
    pub refreshed: SystemTime,
    sent: u64,
    temporary: u64,
    permanent: u64,
}

impl Metrics {
    pub fn new(url: Option<String>) -> Self {
        let agent = Agent::config_builder()
            .timeout_global(Some(Duration::from_secs(5)))
            .build()
            .new_agent();
        Self {
            agent,
            url,
            start: SystemTime::now(),
            refreshed: UNIX_EPOCH,
            sent: 0,
            temporary: 0,
            permanent: 0,
        }
    }

    pub fn count(&mut self, result: &Result<String, Error>) {
        *match result {
            Ok(_) => &mut self.sent,
            Err(Error::Temporary(_)) => &mut self.temporary,
            Err(Error::Permanent(_)) => &mut self.permanent,
        } += 1;
    }

    pub fn push(&self) {
        let Some(url) = &self.url else { return };
        let now = nanos(SystemTime::now());
        let mails: Vec<_> = [
            ("sent", self.sent),
            ("temporary", self.temporary),
            ("permanent", self.permanent),
        ]
        .into_iter()
        .map(|(result, count)| {
            json!({
                "attributes": [{ "key": "result", "value": { "stringValue": result } }],
                "startTimeUnixNano": nanos(self.start),
                "timeUnixNano": now,
                "asInt": count.to_string(),
            })
        })
        .collect();
        let refreshed = self
            .refreshed
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default();
        let body = json!({
            "resourceMetrics": [{
                "resource": {
                    "attributes": [{ "key": "service.name", "value": { "stringValue": "gmail-send" } }],
                },
                "scopeMetrics": [{
                    "metrics": [
                        {
                            "name": "gmail_send_mails",
                            "description": "The mails that Stalwart handed over, by whether Gmail sent them, or why not",
                            "sum": {
                                "aggregationTemporality": 2,
                                "isMonotonic": true,
                                "dataPoints": mails,
                            },
                        },
                        {
                            "name": "gmail_send_token_refreshed",
                            "description": "When the bridge last got an access token from Google, 0 if not since its start",
                            "unit": "s",
                            "gauge": {
                                "dataPoints": [{ "timeUnixNano": now, "asInt": refreshed.as_secs().to_string() }],
                            },
                        },
                    ],
                }],
            }],
        });
        if let Err(error) = self.agent.post(url).send_json(body) {
            eprintln!("Can't push the metrics: {error}");
        }
    }
}

/// OTLP's timestamps: nanoseconds since 1970, as a string.
fn nanos(time: SystemTime) -> String {
    time.duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos()
        .to_string()
}
