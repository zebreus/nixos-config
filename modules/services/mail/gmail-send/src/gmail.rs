//! Sending through the Gmail API, with an OAuth client's refresh token for the
//! gmail.send scope.

use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use ureq::Agent;

use crate::hook::Error;

/// What `gmail-send authorize` gives.
#[derive(Serialize, Deserialize)]
pub struct Credentials {
    pub client_id: String,
    pub client_secret: String,
    pub refresh_token: String,
    pub token_uri: String,
}

pub struct Gmail {
    agent: Agent,
    /// Usually https://gmail.googleapis.com.
    api: String,
    credentials: Credentials,
    /// The access token, until shortly before it expires.
    token: Option<(String, Instant)>,
}

impl Gmail {
    pub fn new(credentials: Credentials, api: String) -> Self {
        let agent = Agent::config_builder()
            .http_status_as_error(false)
            // Twice this is below Stalwart's timeout for the hook (../module.nix).
            .timeout_global(Some(Duration::from_secs(60)))
            .build()
            .new_agent();
        Self {
            agent,
            api,
            credentials,
            token: None,
        }
    }

    /// Gets a new access token. Google drops refresh tokens that aren't used
    /// for six months.
    pub fn refresh(&mut self) -> Result<&str, Error> {
        #[derive(Deserialize)]
        struct Token {
            access_token: String,
            expires_in: u64,
        }
        let Credentials {
            client_id,
            client_secret,
            refresh_token,
            token_uri,
        } = &self.credentials;
        let mut response = self
            .agent
            .post(token_uri)
            .send_form([
                ("grant_type", "refresh_token"),
                ("client_id", client_id),
                ("client_secret", client_secret),
                ("refresh_token", refresh_token),
            ])
            .map_err(|error| Error::Temporary(format!("Can't reach Google: {error}")))?;
        let body = response.body_mut().read_to_string().unwrap_or_default();
        if !response.status().is_success() {
            // Also when the refresh token was revoked: the mail waits in the
            // client until there's a new one.
            return Err(Error::Temporary(format!(
                "Google gave no access token ({}): {body}",
                response.status()
            )));
        }
        let token: Token = serde_json::from_str(&body)
            .map_err(|error| Error::Temporary(format!("Google's token is unreadable: {error}")))?;
        let expiry = Instant::now() + Duration::from_secs(token.expires_in.saturating_sub(60));
        Ok(&self.token.insert((token.access_token, expiry)).0)
    }

    /// Sends the mail, and returns its ID in Gmail.
    pub fn send(&mut self, mail: &[u8]) -> Result<String, Error> {
        let token = match &self.token {
            Some((token, expiry)) if Instant::now() < *expiry => token.clone(),
            _ => self.refresh()?.to_owned(),
        };
        let mut response = self
            .agent
            .post(format!(
                "{}/upload/gmail/v1/users/me/messages/send?uploadType=media",
                self.api
            ))
            .header("Authorization", format!("Bearer {token}"))
            .header("Content-Type", "message/rfc822")
            .send(mail)
            .map_err(|error| Error::Temporary(format!("Can't reach Gmail: {error}")))?;
        let status = response.status();
        let body = response.body_mut().read_to_string().unwrap_or_default();

        #[derive(Deserialize)]
        struct Sent {
            id: String,
        }
        #[derive(Deserialize)]
        struct Failure {
            error: Description,
        }
        #[derive(Deserialize)]
        struct Description {
            message: String,
        }
        if status.is_success() {
            // Sent, even if the answer is odd: the client mustn't send it again.
            return Ok(serde_json::from_str::<Sent>(&body)
                .map_or_else(|_| "an unknown ID".into(), |sent| sent.id));
        }
        let message = format!(
            "Gmail answered {status}: {}",
            serde_json::from_str::<Failure>(&body).map_or(body, |failure| failure.error.message)
        );
        // The access token was revoked, the next mail gets a new one.
        if status == 401 {
            self.token = None;
        }
        Err(
            if status.is_server_error() || status == 429 || status == 401 {
                Error::Temporary(message)
            } else {
                Error::Permanent(message)
            },
        )
    }
}
