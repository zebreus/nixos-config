//! `gmail-send authorize`: gets a refresh token for the gmail.send scope with
//! Google's flow for desktop apps, which redirects the browser to a port on
//! 127.0.0.1.

use std::{collections::HashMap, fs, io::Read, path::Path};

use anyhow::{Context, bail, ensure};
use serde::Deserialize;
use tiny_http::{Response, Server};

use crate::gmail::Credentials;

const SCOPE: &str = "https://www.googleapis.com/auth/gmail.send";

/// The JSON file of a desktop client in the Google Cloud console.
#[derive(Deserialize)]
struct ClientFile {
    installed: Client,
}

#[derive(Deserialize)]
struct Client {
    client_id: String,
    client_secret: String,
    auth_uri: String,
    token_uri: String,
}

/// Prints the credentials for the service as JSON.
pub fn authorize(client_file: &Path) -> anyhow::Result<()> {
    let ClientFile { installed: client } = serde_json::from_slice(&fs::read(client_file)?)
        .context("Not the JSON file of a desktop client")?;
    let server = Server::http("127.0.0.1:0").map_err(|error| anyhow::anyhow!(error))?;
    let redirect_uri = format!("http://{}", server.server_addr());
    let state = random()?;
    // PKCE, so that only this process can redeem the code.
    let verifier = random()?;
    let query = form_urlencoded::Serializer::new(String::new())
        .extend_pairs([
            ("client_id", client.client_id.as_str()),
            ("redirect_uri", &redirect_uri),
            ("response_type", "code"),
            ("scope", SCOPE),
            // With a refresh token, also when it was allowed before.
            ("access_type", "offline"),
            ("prompt", "consent"),
            ("state", &state),
            ("code_challenge", &verifier),
            ("code_challenge_method", "plain"),
        ])
        .finish();
    eprintln!("Open this and allow sending: {}?{query}", client.auth_uri);

    let code = loop {
        let request = server.recv()?;
        let parameters: HashMap<String, String> = request
            .url()
            .split_once('?')
            .map(|(_, query)| {
                form_urlencoded::parse(query.as_bytes())
                    .into_owned()
                    .collect()
            })
            .unwrap_or_default();
        // Like the browser asking for a favicon.
        if parameters.get("state") != Some(&state) {
            request.respond(Response::empty(404))?;
            continue;
        }
        request.respond(Response::from_string("Done, this tab can be closed."))?;
        match parameters.get("code") {
            Some(code) => break code.clone(),
            None => bail!("Google refused: {:?}", parameters.get("error")),
        }
    };

    #[derive(Deserialize)]
    struct Tokens {
        refresh_token: String,
        scope: String,
    }
    let Tokens {
        refresh_token,
        scope,
    } = ureq::post(&client.token_uri)
        .send_form([
            ("grant_type", "authorization_code"),
            ("code", &code),
            ("client_id", &client.client_id),
            ("client_secret", &client.client_secret),
            ("redirect_uri", &redirect_uri),
            ("code_verifier", &verifier),
        ])?
        .body_mut()
        .read_json()?;
    ensure!(
        scope == SCOPE,
        "Google granted {scope} instead of only {SCOPE}"
    );

    let credentials = Credentials {
        client_id: client.client_id,
        client_secret: client.client_secret,
        refresh_token,
        token_uri: client.token_uri,
    };
    println!("{}", serde_json::to_string(&credentials)?);
    Ok(())
}

/// 32 random bytes in hex.
fn random() -> anyhow::Result<String> {
    let mut bytes = [0; 32];
    fs::File::open("/dev/urandom")?.read_exact(&mut bytes)?;
    Ok(bytes.iter().map(|byte| format!("{byte:02x}")).collect())
}
