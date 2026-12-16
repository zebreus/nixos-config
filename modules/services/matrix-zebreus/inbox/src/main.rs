//! My chats, read-only: the Signal and WhatsApp chats that the bridges deliver
//! to @inbox, archived for Hermes. A web page links and unlinks the bridges.

mod archive;
mod bridges;
mod chats;
mod login;

use std::{
    collections::{HashMap, HashSet},
    env, fs, io,
    path::PathBuf,
    sync::Mutex,
};

use anyhow::Context;
use axum::{
    Router,
    extract::{Request, State},
    http::{StatusCode, header},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{get, post},
};
use matrix_sdk::{
    Client, authentication::matrix::MatrixSession, config::SyncSettings, ruma::OwnedRoomId,
};

/// Matrix ids of the bridges' users start with the bridge's name.
const BRIDGES: [&str; 2] = ["whatsapp", "signal"];

struct App {
    client: Client,
    archive: Mutex<rusqlite::Connection>,
    /// The chats with events that the archive couldn't store or decrypt yet.
    behind: Mutex<HashSet<OwnedRoomId>>,
    http: reqwest::Client,
    /// What lets Hermes read.
    token: String,
    /// The bcrypt hash of the page's own password, and its sessions.
    login_hash: String,
    sessions: Mutex<HashSet<String>>,
    /// The QR codes or errors of the bridges that are being linked.
    linking: Mutex<HashMap<&'static str, bridges::Linking>>,
}

type Shared = std::sync::Arc<App>;

/// Errors become responses with their message.
struct Error(StatusCode, String);

impl<E: Into<anyhow::Error>> From<E> for Error {
    fn from(error: E) -> Self {
        Error(
            StatusCode::INTERNAL_SERVER_ERROR,
            format!("{:#}", error.into()),
        )
    }
}

impl IntoResponse for Error {
    fn into_response(self) -> Response {
        (self.0, self.1).into_response()
    }
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt::init();
    let var = |name| env::var(name).with_context(|| format!("${name}"));
    let state = PathBuf::from(var("STATE_DIRECTORY")?);
    let credentials = PathBuf::from(var("CREDENTIALS_DIRECTORY")?);

    let client = Client::builder()
        .homeserver_url(var("INBOX_HOMESERVER")?)
        .sqlite_store(state.join("store"), None)
        .build()
        .await?;
    let session = state.join("session.json");
    match fs::read(&session) {
        Ok(json) => {
            client
                .restore_session(serde_json::from_slice::<MatrixSession>(&json)?)
                .await?
        }
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            let password = fs::read_to_string(credentials.join("password"))?;
            client
                .matrix_auth()
                .login_username(var("INBOX_USER")?, password.trim())
                .initial_device_display_name("inbox")
                .await?;
            let session_json = serde_json::to_vec(
                &client
                    .matrix_auth()
                    .session()
                    .context("no session after login")?,
            )?;
            fs::write(&session, session_json)?;
        }
        Err(error) => return Err(error.into()),
    }

    let app = Shared::new(App {
        client: client.clone(),
        archive: Mutex::new(archive::open(&state.join("archive.sqlite"))?),
        behind: Mutex::default(),
        http: reqwest::Client::new(),
        token: var("INBOX_TOKEN")?,
        login_hash: fs::read_to_string(credentials.join("login"))?
            .trim()
            .to_owned(),
        sessions: Mutex::default(),
        linking: Mutex::default(),
    });
    let api = Router::new()
        .route("/chats", get(chats::list))
        .route("/chats/{id}/messages", get(chats::messages))
        .route("/search", get(chats::search))
        .route("/files/{id}", get(chats::file))
        .layer(middleware::from_fn_with_state(app.clone(), authorize));
    let routes = Router::new()
        .route("/", get(bridges::page))
        .route("/link/{bridge}", post(bridges::link))
        .route("/unlink/{bridge}/{login}", post(bridges::unlink))
        .layer(middleware::from_fn_with_state(app.clone(), login::session))
        .route("/login", post(login::log_in))
        .layer(middleware::from_fn(same_origin))
        .nest("/api", api)
        .with_state(app.clone());
    let listener = tokio::net::TcpListener::bind(var("INBOX_LISTEN")?).await?;

    tokio::spawn(archive::archive_all(app.clone()));
    let sync = client.sync_with_callback(SyncSettings::default(), |response| {
        archive::synced(app.clone(), response)
    });
    tokio::select! {
        result = sync => result?,
        result = axum::serve(listener, routes) => result?,
    }
    Ok(())
}

/// The API only answers to Hermes' token.
async fn authorize(State(app): State<Shared>, request: Request, next: Next) -> Response {
    let token = request
        .headers()
        .get(header::AUTHORIZATION)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.strip_prefix("Bearer "))
        .unwrap_or_default();
    // In constant time.
    let equal = token.len() == app.token.len()
        && token
            .bytes()
            .zip(app.token.bytes())
            .fold(0, |difference, (a, b)| difference | (a ^ b))
            == 0;
    if equal {
        next.run(request).await
    } else {
        StatusCode::UNAUTHORIZED.into_response()
    }
}

/// The page's buttons only work from the page itself, so other sites can't
/// press them with my browser's session.
async fn same_origin(request: Request, next: Next) -> Response {
    let from_page = request
        .headers()
        .get("sec-fetch-site")
        .is_some_and(|site| site == "same-origin");
    if request.method() == "GET" || from_page {
        next.run(request).await
    } else {
        StatusCode::FORBIDDEN.into_response()
    }
}
