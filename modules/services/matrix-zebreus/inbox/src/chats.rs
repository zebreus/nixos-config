//! The read API: the chats, their messages and files, and search, from the
//! archive.

use axum::{
    Json,
    extract::{Path, Query, State},
    http::{StatusCode, header},
    response::IntoResponse,
};
use matrix_sdk::{
    media::{MediaFormat, MediaRequestParameters},
    ruma::events::room::MediaSource,
};
use rusqlite::{Connection, OptionalExtension, Params, params, params_from_iter, types::Value};
use serde::{Deserialize, Serialize};
use serde_json::value::RawValue;

use crate::{Error, Shared};

/// The events that are messages of their own: no state, and nothing that
/// belongs to another message, like edits, reactions, votes or redactions.
/// Those that were redacted before I saw them lost what they belonged to.
const MESSAGES: &str = "state_key IS NULL AND (relation IS NULL OR relation = 'm.thread')
    AND type NOT IN ('m.room.redaction', 'm.reaction',
        'org.matrix.msc3381.poll.response', 'org.matrix.msc3381.poll.end')";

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
        .prepare(&format!(
            "SELECT id, name || iif(deleted, ' (deleted)', ''), network,
                (SELECT time FROM events WHERE chat = chats.id AND {MESSAGES}
                ORDER BY time DESC LIMIT 1) AS last
            FROM chats ORDER BY last DESC"
        ))?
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

/// A message's cursor, and the message with what belongs to it, as JSON.
const MESSAGE: &str = r#"rowid, json_object(
    'id', id,
    'chat', chat,
    'sender', sender,
    'time', time,
    'type', type,
    'content', json -> 'content',
    -- The contents that edits replaced it with, the oldest first.
    'edits', (SELECT json_group_array(edit.json -> '$.content."m.new_content"'
            ORDER BY edit.time, edit.rowid)
        FROM events AS edit WHERE edit.target = events.id AND edit.relation = 'm.replace'),
    'gone', (SELECT iif(redaction.json ->> '$.content.reason' = 'Message disappeared',
            'disappeared', 'deleted')
        FROM events AS redaction
        WHERE redaction.target = events.id AND redaction.type = 'm.room.redaction'),
    'reply_to', (SELECT json_object('sender', replied.sender, 'body', replied.json ->> '$.content.body')
        FROM events AS replied
        WHERE replied.id = events.json ->> '$.content."m.relates_to"."m.in_reply_to".event_id'),
    -- Reactions, votes and the like, unless they were taken back.
    'related', (SELECT json_group_array(json_object('sender', related.sender, 'time', related.time,
            'type', related.type, 'content', related.json -> 'content')
            ORDER BY related.time, related.rowid)
        FROM events AS related
        WHERE related.target = events.id AND related.relation IN ('m.annotation', 'm.reference')
        AND NOT EXISTS (SELECT TRUE FROM events AS redaction
            WHERE redaction.target = related.id AND redaction.type = 'm.room.redaction'))
)"#;

/// Those older than the message with the cursor in ?1, if there is one.
const BEFORE: &str =
    "(?1 IS NULL OR (time, rowid) < (SELECT time, rowid FROM events WHERE rowid = ?1))";

#[derive(Serialize)]
pub struct Messages {
    messages: Vec<Box<RawValue>>,
    /// For the next page, if there is one.
    from: Option<i64>,
}

/// The messages that a query with MESSAGE selects, and the cursor for the next
/// page if this one is full.
fn messages_page(
    db: &Connection,
    query: &str,
    values: impl Params,
    limit: usize,
) -> Result<Messages, Error> {
    let rows = db
        .prepare(query)?
        .query_map(values, |row| Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?)))?
        .collect::<Result<Vec<_>, _>>()?;
    let from = rows
        .last()
        .filter(|_| rows.len() == limit)
        .map(|(cursor, _)| *cursor);
    let messages = rows
        .into_iter()
        .map(|(_, message)| RawValue::from_string(message))
        .collect::<Result<_, _>>()?;
    Ok(Messages { messages, from })
}

#[derive(Deserialize)]
pub struct Page {
    limit: Option<u16>,
    /// Where the previous page ended.
    from: Option<i64>,
}

/// A chat's messages, a page at a time from the latest back, the oldest first.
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
    let mut messages = messages_page(
        &db,
        &format!(
            "SELECT {MESSAGE} FROM events WHERE chat = ?2 AND {MESSAGES} AND {BEFORE}
            ORDER BY time DESC, rowid DESC LIMIT ?3"
        ),
        params![page.from, id, limit],
        limit.into(),
    )?;
    messages.messages.reverse();
    Ok(Json(messages))
}

#[derive(Deserialize)]
pub struct Search {
    q: String,
    /// Where the previous page ended.
    from: Option<i64>,
}

/// The messages with all these words in their text or file name, before or
/// after an edit, the latest first.
pub async fn search(
    State(app): State<Shared>,
    Query(search): Query<Search>,
) -> Result<Json<Messages>, Error> {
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
        .map(|index| format!(" AND text LIKE ?{index} ESCAPE '\\'"))
        .collect();

    let db = app.archive.lock().unwrap();
    let found = messages_page(
        &db,
        &format!(
            "SELECT {MESSAGE} FROM events WHERE {MESSAGES} AND {BEFORE}
            AND id IN (SELECT iif(relation = 'm.replace', target, id) FROM events
                WHERE TRUE{matching})
            ORDER BY time DESC, rowid DESC LIMIT ?2"
        ),
        params_from_iter(&values),
        LIMIT as usize,
    )?;
    Ok(Json(found))
}

#[derive(Deserialize)]
struct File {
    #[serde(flatten)]
    source: MediaSource,
    info: Option<FileInfo>,
}

#[derive(Deserialize)]
struct FileInfo {
    mimetype: Option<String>,
}

/// A message's file, as of its latest edit, decrypted.
pub async fn file(
    State(app): State<Shared>,
    Path(id): Path<String>,
) -> Result<impl IntoResponse, Error> {
    let content: Option<String> = app
        .archive
        .lock()
        .unwrap()
        .query_row(
            r#"SELECT coalesce(
                (SELECT edit.json -> '$.content."m.new_content"' FROM events AS edit
                WHERE edit.target = events.id AND edit.relation = 'm.replace'
                ORDER BY edit.time DESC, edit.rowid DESC LIMIT 1),
                json -> 'content')
            FROM events WHERE id = ?1"#,
            [&id],
            |row| row.get(0),
        )
        .optional()?;
    let no_file = || Error(StatusCode::NOT_FOUND, format!("no file in {id}"));
    let file: File = serde_json::from_str(&content.ok_or_else(no_file)?).map_err(|_| no_file())?;
    let request = MediaRequestParameters {
        source: file.source,
        format: MediaFormat::File,
    };
    let bytes = app.client.media().get_media_content(&request, false).await?;
    let mimetype = file
        .info
        .and_then(|info| info.mimetype)
        .unwrap_or_else(|| "application/octet-stream".to_owned());
    Ok(([(header::CONTENT_TYPE, mimetype)], bytes))
}
