//! Sends the mails that Stalwart hands over in an MTA hook through the Gmail
//! API, so that an account can send as a Gmail address while Gmail only
//! allows sending, not reading. `gmail-send authorize <client file>` prints
//! the credentials for it.

mod authorize;
mod gmail;
mod hook;
mod metrics;

use std::{
    env, fs,
    path::Path,
    time::{Duration, Instant, SystemTime},
};

use anyhow::{Context, bail};
use tiny_http::Server;

use crate::{
    gmail::Gmail,
    hook::{Error, Response},
    metrics::Metrics,
};

fn main() -> anyhow::Result<()> {
    let arguments: Vec<String> = env::args().skip(1).collect();
    match arguments.as_slice() {
        [] => serve(),
        [command, client_file] if command == "authorize" => {
            authorize::authorize(Path::new(client_file))
        }
        _ => bail!("Usage: gmail-send [authorize <client file>]"),
    }
}

fn serve() -> anyhow::Result<()> {
    let listen = env::var("GMAIL_SEND_LISTEN").context("$GMAIL_SEND_LISTEN isn't set")?;
    let api = env::var("GMAIL_SEND_API").unwrap_or("https://gmail.googleapis.com".into());
    let credentials = Path::new(&env::var("CREDENTIALS_DIRECTORY")?).join("credentials");
    let credentials = serde_json::from_slice(&fs::read(credentials)?)?;
    let mut gmail = Gmail::new(credentials, api);
    let mut metrics = Metrics::new(env::var("GMAIL_SEND_METRICS").ok());
    let server = Server::http(listen).map_err(|error| anyhow::anyhow!(error))?;

    // A new access token every hour, which keeps the refresh token valid and
    // shows soon when it no longer is, and after a minute when it failed, like
    // before the network is up.
    let mut next_refresh = Instant::now();
    loop {
        if Instant::now() >= next_refresh {
            let wait = match gmail.refresh() {
                Ok(_) => {
                    metrics.refreshed = SystemTime::now();
                    60 * 60
                }
                Err(error) => {
                    eprintln!("{error}");
                    60
                }
            };
            next_refresh = Instant::now() + Duration::from_secs(wait);
        }
        // After each mail, and otherwise every minute.
        metrics.push();
        if let Some(request) = server.recv_timeout(Duration::from_secs(60))? {
            handle(&mut gmail, &mut metrics, request);
        }
    }
}

fn handle(gmail: &mut Gmail, metrics: &mut Metrics, mut request: tiny_http::Request) {
    let hook = match serde_json::from_reader::<_, hook::Request>(request.as_reader()) {
        Ok(hook) => hook,
        // Stalwart answers the client with a temporary error.
        Err(error) => {
            eprintln!("Not a hook request: {error}");
            let _ = request.respond(tiny_http::Response::empty(400));
            return;
        }
    };
    let result = hook::mail(&hook)
        .map_err(Error::Permanent)
        .and_then(|mail| gmail.send(&mail));
    metrics.count(&result);
    let response = match result {
        Ok(id) => {
            eprintln!("Sent {id}");
            Response::sent(&id)
        }
        Err(error) => {
            eprintln!("Not sent: {error}");
            Response::failed(error)
        }
    };
    let response = serde_json::to_string(&response).expect("serializable");
    if let Err(error) = request.respond(tiny_http::Response::from_string(response)) {
        eprintln!("Can't answer Stalwart: {error}");
    }
}
