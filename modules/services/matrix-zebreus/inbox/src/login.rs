//! The page's own login, with another password than the host's nginx asks
//! for, so that it takes both. Sessions last until the service restarts.

use axum::{
    Form,
    extract::{Request, State},
    http::{StatusCode, header},
    middleware::Next,
    response::{Html, IntoResponse, Redirect, Response},
};
use base64::prelude::{BASE64_URL_SAFE_NO_PAD, Engine};
use serde::Deserialize;

use crate::Shared;

fn page(error: &str) -> Html<String> {
    Html(format!(
        r#"<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>inbox</title></head><body><form method="post" action="/login"><p>{error}</p><input type="password" name="password" autocomplete="current-password" autofocus> <button>Log in</button></form></body></html>"#
    ))
}

/// Only logged-in sessions get past this. Others get the login page.
pub async fn session(State(app): State<Shared>, request: Request, next: Next) -> Response {
    let logged_in = request
        .headers()
        .get_all(header::COOKIE)
        .iter()
        .filter_map(|value| value.to_str().ok())
        .flat_map(|cookies| cookies.split(';'))
        .filter_map(|cookie| cookie.trim().strip_prefix("session="))
        .any(|id| app.sessions.lock().unwrap().contains(id));
    if logged_in {
        next.run(request).await
    } else if request.method() == "GET" {
        page("").into_response()
    } else {
        StatusCode::UNAUTHORIZED.into_response()
    }
}

#[derive(Deserialize)]
pub struct Login {
    password: String,
}

pub async fn log_in(State(app): State<Shared>, Form(login): Form<Login>) -> Response {
    if !bcrypt::verify(&login.password, &app.login_hash).unwrap_or(false) {
        return (StatusCode::UNAUTHORIZED, page("Wrong password.")).into_response();
    }
    let id = BASE64_URL_SAFE_NO_PAD.encode(rand::random::<[u8; 32]>());
    app.sessions.lock().unwrap().insert(id.clone());
    let cookie = format!("session={id}; HttpOnly; Secure; SameSite=Strict; Path=/");
    ([(header::SET_COOKIE, cookie)], Redirect::to("/")).into_response()
}
