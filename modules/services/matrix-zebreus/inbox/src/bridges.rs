//! The page that links Signal and WhatsApp to @inbox, through the bridges'
//! provisioning API, as @inbox.

use std::fmt::Write;

use anyhow::{Context, bail, ensure};
use axum::{
    extract::{Path, State},
    http::StatusCode,
    response::{Html, Redirect},
};
use qrcode::{QrCode, render::svg};
use reqwest::Method;
use serde::{Deserialize, de::DeserializeOwned};

use crate::{App, BRIDGES, Error, Shared};

/// A bridge that is being linked.
pub enum Linking {
    /// What the phone scans, once the bridge has it.
    Qr(Option<String>),
    Failed(String),
}

#[derive(Deserialize)]
struct Whoami {
    logins: Vec<Login>,
}

#[derive(Deserialize)]
struct Login {
    id: String,
    name: String,
    state: LoginState,
}

#[derive(Deserialize)]
struct LoginState {
    state_event: String,
    #[serde(default)]
    message: String,
}

#[derive(Deserialize)]
struct Step {
    login_id: String,
    #[serde(rename = "type")]
    kind: String,
    step_id: String,
    display_and_wait: Option<Display>,
}

#[derive(Deserialize)]
struct Display {
    data: Option<String>,
}

impl App {
    /// Calls the bridge's provisioning API, which the host's nginx serves
    /// below the homeserver's.
    async fn provision<T: DeserializeOwned>(
        &self,
        bridge: &str,
        method: Method,
        path: &str,
    ) -> anyhow::Result<T> {
        let mut url = self.client.homeserver();
        url.set_path(&format!("/_matrix/provision/{bridge}/v3/{path}"));
        let response = self
            .http
            .request(method, url)
            .bearer_auth(self.client.access_token().context("logged out")?)
            .query(&[(
                "user_id",
                self.client.user_id().context("logged out")?.as_str(),
            )])
            .send()
            .await?;
        let status = response.status();
        if !status.is_success() {
            bail!("{bridge} answered {status}: {}", response.text().await?);
        }
        Ok(response.json().await?)
    }

    /// Shows each QR code as the bridge makes it, until my phone scanned one.
    async fn link(&self, bridge: &'static str) -> anyhow::Result<()> {
        let mut step: Step = self
            .provision(bridge, Method::POST, "login/start/qr")
            .await?;
        while step.kind == "display_and_wait" {
            let qr = step.display_and_wait.and_then(|display| display.data);
            self.linking.lock().unwrap().insert(bridge, Linking::Qr(qr));
            let path = format!(
                "login/step/{}/{}/display_and_wait",
                step.login_id, step.step_id
            );
            step = self.provision(bridge, Method::POST, &path).await?;
        }
        ensure!(
            step.kind == "complete",
            "{bridge} wants a step of type {}, which this page can't do",
            step.kind
        );
        Ok(())
    }
}

fn bridge(name: &str) -> Result<&'static str, Error> {
    BRIDGES
        .into_iter()
        .find(|bridge| *bridge == name)
        .ok_or(Error(StatusCode::NOT_FOUND, format!("no bridge {name}")))
}

pub async fn link(State(app): State<Shared>, Path(name): Path<String>) -> Result<Redirect, Error> {
    let bridge = bridge(&name)?;
    {
        let mut linking = app.linking.lock().unwrap();
        if matches!(linking.get(bridge), Some(Linking::Qr(_))) {
            return Ok(Redirect::to("/"));
        }
        linking.insert(bridge, Linking::Qr(None));
    }
    tokio::spawn(async move {
        match app.link(bridge).await {
            Ok(()) => app.linking.lock().unwrap().remove(bridge),
            Err(error) => app
                .linking
                .lock()
                .unwrap()
                .insert(bridge, Linking::Failed(format!("{error:#}"))),
        };
    });
    Ok(Redirect::to("/"))
}

pub async fn unlink(
    State(app): State<Shared>,
    Path((name, login)): Path<(String, String)>,
) -> Result<Redirect, Error> {
    let bridge = bridge(&name)?;
    let _: serde::de::IgnoredAny = app
        .provision(bridge, Method::POST, &format!("logout/{login}"))
        .await?;
    Ok(Redirect::to("/"))
}

fn escape(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}

/// Each bridge's logins, or its QR code while it is being linked.
pub async fn page(State(app): State<Shared>) -> Result<Html<String>, Error> {
    let mut body = String::new();
    let mut waiting = false;
    for bridge in BRIDGES {
        write!(body, "<h2>{bridge}</h2>")?;
        match app.provision::<Whoami>(bridge, Method::GET, "whoami").await {
            Ok(whoami) => {
                for login in whoami.logins {
                    write!(
                        body,
                        r#"<form method="post" action="/unlink/{bridge}/{}"><p>{} is {} {} <button>Unlink</button></p></form>"#,
                        escape(&login.id),
                        escape(&login.name),
                        escape(&login.state.state_event),
                        escape(&login.state.message),
                    )?;
                }
            }
            Err(error) => write!(body, "<p>{}</p>", escape(&format!("{error:#}")))?,
        }
        match app.linking.lock().unwrap().get(bridge) {
            Some(Linking::Qr(qr)) => {
                waiting = true;
                match qr {
                    Some(qr) => body.push_str(
                        &QrCode::new(qr)?
                            .render::<svg::Color>()
                            .min_dimensions(320, 320)
                            .build(),
                    ),
                    None => body.push_str("<p>Waiting for the QR code…</p>"),
                }
            }
            failed => {
                if let Some(Linking::Failed(error)) = failed {
                    write!(body, "<p>{}</p>", escape(error))?;
                }
                write!(
                    body,
                    r#"<form method="post" action="/link/{bridge}"><button>Link</button></form>"#
                )?;
            }
        }
    }
    // While a QR code is up, the page shows the next one.
    let refresh = if waiting {
        r#"<meta http-equiv="refresh" content="2">"#
    } else {
        ""
    };
    let user = app
        .client
        .user_id()
        .map(|user| user.to_string())
        .unwrap_or_default();
    Ok(Html(format!(
        r#"<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">{refresh}<title>inbox</title></head><body><h1>{user}</h1>{body}</body></html>"#
    )))
}
