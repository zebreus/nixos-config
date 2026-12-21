//! Sends the mails that Stalwart hands over in an MTA hook through the Gmail
//! API, so that an account can send as a Gmail address while Gmail only
//! allows sending, not reading. `gmail-send authorize <client file>` prints
//! the credentials for it.

mod authorize;
mod gmail;
mod hook;

use std::{env, fs, path::Path, time::Duration};

use anyhow::{Context, bail};
use tiny_http::Server;

use crate::{
    gmail::Gmail,
    hook::{Error, Response},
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
    let server = Server::http(listen).map_err(|error| anyhow::anyhow!(error))?;

    // At the start, and after a day without one, a new access token, which
    // keeps the refresh token valid and shows when it no longer is.
    refresh(&mut gmail);
    loop {
        match server.recv_timeout(Duration::from_secs(24 * 60 * 60))? {
            Some(request) => handle(&mut gmail, request),
            None => refresh(&mut gmail),
        }
    }
}

fn refresh(gmail: &mut Gmail) {
    if let Err(error) = gmail.refresh() {
        eprintln!("{error}");
    }
}

fn handle(gmail: &mut Gmail, mut request: tiny_http::Request) {
    let response = match serde_json::from_reader::<_, hook::Request>(request.as_reader()) {
        Ok(hook) => match hook::mail(&hook)
            .map_err(Error::Permanent)
            .and_then(|mail| gmail.send(&mail))
        {
            Ok(id) => {
                eprintln!("Sent {id}");
                Response::sent(&id)
            }
            Err(error) => {
                eprintln!("Not sent: {error}");
                Response::failed(error)
            }
        },
        // Stalwart answers the client with a temporary error.
        Err(error) => {
            eprintln!("Not a hook request: {error}");
            let _ = request.respond(tiny_http::Response::empty(400));
            return;
        }
    };
    let response = serde_json::to_string(&response).expect("serializable");
    if let Err(error) = request.respond(tiny_http::Response::from_string(response)) {
        eprintln!("Can't answer Stalwart: {error}");
    }
}
