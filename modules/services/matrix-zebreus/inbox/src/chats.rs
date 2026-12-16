//! The read API: the chats, their messages, and search, from the archive.

use axum::{
    Json,
    extract::{Path, Query, State},
    http::StatusCode,
};
use rusqlite::{Row, params, params_from_iter, types::Value};
use serde::{Deserialize, Serialize};

use crate::{Error, Shared};

#[derive(Serialize)]
pub struct Chat {
    id: String,
    name: String,
    network: Option<String>,
    /// When the last message came, in milliseconds since 1970.
    last: Option<u64>,
}

/// The chats, the latest first.
pub async fn list(State(app): State<Shared>) -> Result<Json<Vec<Chat>>, Error> {
    let db = app.archive.lock().unwrap();
    let chats = db
        .prepare(
            "SELECT id, name || iif(deleted, ' (deleted)', ''), network,
                (SELECT max(time) FROM messages WHERE chat = chats.id AND replaces IS NULL) AS last
            FROM chats ORDER BY last DESC",
        )?
        .query_map([], |row| {
            Ok(Chat {
                id: row.get(0)?,
                name: row.get(1)?,
                network: row.get(2)?,
                last: row.get(3)?,
            })
        })?
        .collect::<Result<_, _>>()?;
    Ok(Json(chats))
}

#[derive(Serialize)]
pub struct Message {
    #[serde(skip_serializing_if = "Option::is_none")]
    chat: Option<String>,
    sender: String,
    /// Milliseconds since 1970.
    time: u64,
    /// m.text, m.image, m.audio, ...
    kind: String,
    /// The latest text.
    body: String,
    /// The texts before edits, the oldest first.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    edited_from: Vec<String>,
    /// Deleted or disappeared since.
    #[serde(skip_serializing_if = "Option::is_none")]
    gone: Option<String>,
}

/// With the texts of the message and its edits.
const MESSAGE: &str = "rowid, chat, sender, time, kind, gone,
    (SELECT json_group_array(body ORDER BY time, rowid) FROM messages AS version
    WHERE version.id = messages.id OR version.replaces = messages.id)";

/// A message and its cursor.
fn message(row: &Row, chat: bool) -> rusqlite::Result<(i64, Message)> {
    let mut texts: Vec<String> =
        serde_json::from_str(&row.get::<_, String>(6)?).unwrap_or_default();
    Ok((
        row.get(0)?,
        Message {
            chat: if chat { row.get(1)? } else { None },
            sender: row.get(2)?,
            time: row.get(3)?,
            kind: row.get(4)?,
            body: texts.pop().unwrap_or_default(),
            edited_from: texts,
            gone: row.get(5)?,
        },
    ))
}

/// Those older than the message with the cursor in ?1, if there is one.
const BEFORE: &str =
    "(?1 IS NULL OR (time, rowid) < (SELECT time, rowid FROM messages WHERE rowid = ?1))";

#[derive(Deserialize)]
pub struct Page {
    limit: Option<u16>,
    /// Where the previous page ended.
    from: Option<i64>,
}

#[derive(Serialize)]
pub struct Messages {
    /// The oldest first.
    messages: Vec<Message>,
    /// For the page before, if there is one.
    from: Option<i64>,
}

/// A chat's messages, a page at a time from the latest back.
pub async fn messages(
    State(app): State<Shared>,
    Path(id): Path<String>,
    Query(page): Query<Page>,
) -> Result<Json<Messages>, Error> {
    let limit = page.limit.unwrap_or(50);
    let db = app.archive.lock().unwrap();
    let known = db.query_row("SELECT count(*) FROM chats WHERE id = ?1", [&id], |row| {
        row.get::<_, bool>(0)
    })?;
    if !known {
        return Err(Error(StatusCode::NOT_FOUND, format!("no chat {id}")));
    }
    let mut rows = db
        .prepare(&format!(
            "SELECT {MESSAGE} FROM messages WHERE chat = ?2 AND replaces IS NULL AND {BEFORE}
            ORDER BY time DESC, rowid DESC LIMIT ?3"
        ))?
        .query_map(params![page.from, id, limit], |row| message(row, false))?
        .collect::<Result<Vec<_>, _>>()?;
    let from = rows
        .last()
        .filter(|_| rows.len() == usize::from(limit))
        .map(|(cursor, _)| *cursor);
    rows.reverse();
    Ok(Json(Messages {
        messages: rows.into_iter().map(|(_, message)| message).collect(),
        from,
    }))
}

#[derive(Deserialize)]
pub struct Search {
    q: String,
    /// Where the previous page ended.
    from: Option<i64>,
}

#[derive(Serialize)]
pub struct Found {
    messages: Vec<Message>,
    /// For the next page, if there is one.
    from: Option<i64>,
}

/// The messages with all these words in one of their texts, the latest first.
pub async fn search(
    State(app): State<Shared>,
    Query(search): Query<Search>,
) -> Result<Json<Found>, Error> {
    const LIMIT: i64 = 20;
    // Anywhere in the text. LIKE ignores the case of ASCII letters only.
    let words = search.q.split_whitespace().map(|word| {
        let escaped = word
            .replace('\\', "\\\\")
            .replace('%', "\\%")
            .replace('_', "\\_");
        Value::from(format!("%{escaped}%"))
    });
    let mut values = vec![Value::from(search.from), Value::from(LIMIT)];
    values.extend(words);
    let matching: String = (3..=values.len())
        .map(|index| format!(" AND body LIKE ?{index} ESCAPE '\\'"))
        .collect();

    let db = app.archive.lock().unwrap();
    let rows = db
        .prepare(&format!(
            "SELECT {MESSAGE} FROM messages WHERE replaces IS NULL AND {BEFORE}
            AND EXISTS (SELECT TRUE FROM messages AS version
                WHERE (version.id = messages.id OR version.replaces = messages.id){matching})
            ORDER BY time DESC, rowid DESC LIMIT ?2"
        ))?
        .query_map(params_from_iter(&values), |row| message(row, true))?
        .collect::<Result<Vec<_>, _>>()?;
    let from = rows
        .last()
        .filter(|_| rows.len() as i64 == LIMIT)
        .map(|(cursor, _)| *cursor);
    Ok(Json(Found {
        messages: rows.into_iter().map(|(_, message)| message).collect(),
        from,
    }))
}
