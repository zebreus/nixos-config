//! Every event that reaches me stays, decrypted as soon as I can. When a bridge
//! deletes a message or a whole chat in Matrix, the archive only marks it.

use std::path::Path;

use anyhow::Context;
use matrix_sdk::{
    LoopCtrl, Room, RoomState,
    deserialized_responses::TimelineEvent,
    room::MessagesOptions,
    ruma::{EventId, OwnedEventId, OwnedUserId, UserId, serde::Raw, uint},
    sync::SyncResponse,
};
use rusqlite::{Connection, params};
use serde::{Deserialize, de::IgnoredAny};

use crate::{App, BRIDGES, Shared};

pub fn open(path: &Path) -> rusqlite::Result<Connection> {
    let db = Connection::open(path)?;
    db.execute_batch(
        r#"PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS chats (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            network TEXT,
            deleted INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS events (
            chat TEXT NOT NULL REFERENCES chats,
            -- The sender's name then.
            sender TEXT NOT NULL,
            -- As the homeserver hands it out, decrypted.
            json TEXT NOT NULL,
            -- The rest is from the JSON, for queries.
            id TEXT NOT NULL AS (json ->> 'event_id') STORED,
            type TEXT NOT NULL AS (json ->> 'type') STORED,
            state_key TEXT AS (json ->> 'state_key') STORED,
            time INTEGER NOT NULL AS (json ->> 'origin_server_ts') STORED,
            -- What an edit, reaction, vote or redaction is about.
            target TEXT AS (coalesce(
                json ->> '$.content."m.relates_to".event_id',
                json ->> 'redacts',
                json ->> '$.content.redacts'
            )) STORED,
            relation TEXT AS (json ->> '$.content."m.relates_to".rel_type') STORED,
            -- What search looks at, as of this version of a message.
            text TEXT AS (concat_ws(' ',
                coalesce(json ->> '$.content."m.new_content".body', json ->> '$.content.body'),
                coalesce(json ->> '$.content."m.new_content".filename', json ->> '$.content.filename')
            )) STORED
        );
        CREATE UNIQUE INDEX IF NOT EXISTS events_by_id ON events (id);
        CREATE INDEX IF NOT EXISTS events_by_chat ON events (chat, time);
        CREATE INDEX IF NOT EXISTS events_by_time ON events (time);
        CREATE INDEX IF NOT EXISTS events_by_target ON events (target);"#,
    )?;
    Ok(db)
}

/// The bridge whose user this is.
fn network(user: &UserId, own: &UserId) -> Option<&'static str> {
    (user.server_name() == own.server_name())
        .then(|| {
            BRIDGES
                .into_iter()
                .find(|bridge| user.localpart().starts_with(bridge))
        })
        .flatten()
}

/// Whatever came while I was down.
pub async fn archive_all(app: Shared) {
    for room in app.client.rooms() {
        archive(&app, &room).await;
    }
}

/// The chats that got events or invited me, and those that I couldn't archive
/// completely before.
pub async fn synced(app: Shared, response: SyncResponse) -> LoopCtrl {
    let rooms = response.rooms;
    let joined = rooms.joined.iter().map(|(id, room)| (id, &room.timeline));
    let left = rooms.left.iter().map(|(id, room)| (id, &room.timeline));
    let mut ids = app.behind.lock().unwrap().clone();
    ids.extend(
        joined
            .chain(left)
            .filter(|(_, timeline)| !timeline.events.is_empty())
            .map(|(id, _)| id.clone()),
    );
    ids.extend(rooms.invited.into_keys());
    for id in ids {
        if let Some(room) = app.client.get_room(&id) {
            archive(&app, &room).await;
        }
    }
    LoopCtrl::Continue
}

async fn archive(app: &App, room: &Room) {
    let complete = catch_up(app, room).await.unwrap_or_else(|error| {
        tracing::warn!("couldn't archive {}: {error:#}", room.room_id());
        false
    });
    let mut behind = app.behind.lock().unwrap();
    if complete {
        behind.remove(room.room_id());
    } else {
        behind.insert(room.room_id().to_owned());
    }
}

#[derive(Deserialize)]
struct Event {
    event_id: OwnedEventId,
    sender: OwnedUserId,
    #[serde(default)]
    unsigned: Unsigned,
}

#[derive(Default, Deserialize)]
struct Unsigned {
    /// The redaction, if the event was gone before I saw it.
    redacted_because: Option<IgnoredAny>,
}

/// Archives what the chat got since the archive last saw it, paging back from
/// the latest event to the first that the archive already has. It stores them
/// together, so that an error leaves no gap behind. Says whether I can read
/// all of the chat's events.
async fn catch_up(app: &App, room: &Room) -> anyhow::Result<bool> {
    let joined = match room.state() {
        _ if room.is_space() => return Ok(true),
        RoomState::Joined => true,
        RoomState::Left | RoomState::Banned => false,
        // The bridges invite me to each chat. Its events come with the join.
        RoomState::Invited => {
            let inviter = room.invite_details().await?.inviter_id;
            if network(&inviter, room.own_user_id()).is_some() {
                room.join().await?;
            }
            return Ok(true);
        }
        RoomState::Knocked => return Ok(true),
    };
    let chat = room.room_id().as_str();
    // Also when its events are gone: the bridges only leave a chat when they
    // delete it.
    let name = room.display_name().await?.to_string();
    let network = room
        .creators()
        .into_iter()
        .flatten()
        .find_map(|creator| network(&creator, room.own_user_id()));
    app.archive.lock().unwrap().execute(
        "INSERT INTO chats (id, name, network, deleted) VALUES (?1, ?2, ?3, ?4)
        ON CONFLICT (id) DO UPDATE SET name = iif(?4, name, ?2), deleted = ?4",
        params![chat, name, network, !joined],
    )?;

    let mut events = Vec::new();
    let mut from = None;
    'paging: loop {
        let mut options = MessagesOptions::backward();
        options.limit = uint!(100);
        options.from = from;
        let page = room.messages(options).await?;
        let more = !page.chunk.is_empty();
        for event in page.chunk {
            let parsed: Event = event.raw().deserialize_as_unchecked()?;
            let known = app.archive.lock().unwrap().query_row(
                "SELECT count(*) FROM events WHERE id = ?1",
                [parsed.event_id.as_str()],
                |row| row.get::<_, bool>(0),
            )?;
            if known {
                break 'paging;
            }
            let sender = match room.get_member_no_sync(&parsed.sender).await? {
                Some(member) => member.name().to_owned(),
                None => parsed.sender.to_string(),
            };
            let event = match parsed.unsigned.redacted_because {
                Some(_) => unredacted(app, room, &parsed.event_id)
                    .await
                    .unwrap_or_else(|error| {
                        tracing::debug!("{} stays redacted: {error:#}", parsed.event_id);
                        event
                    }),
                None => event,
            };
            events.push((sender, event.raw().json().get().to_owned()));
        }
        match page.end {
            Some(end) if more => from = Some(end),
            _ => break,
        }
    }

    {
        let mut db = app.archive.lock().unwrap();
        let transaction = db.transaction()?;
        // The oldest first, for those with the same time.
        for (sender, json) in events.iter().rev() {
            transaction.execute(
                "INSERT OR IGNORE INTO events (chat, sender, json) VALUES (?1, ?2, ?3)",
                params![chat, sender, json],
            )?;
        }
        transaction.commit()?;
    }
    decrypt_stored(app, room).await
}

/// The event as it was before its redaction, if the homeserver still has it
/// and lets me see it (MSC2815), decrypted if it can be.
async fn unredacted(app: &App, room: &Room, id: &EventId) -> anyhow::Result<TimelineEvent> {
    let mut url = app.client.homeserver();
    url.path_segments_mut()
        .map_err(|()| anyhow::anyhow!("odd homeserver URL"))?
        .pop_if_empty()
        .extend([
            "_matrix",
            "client",
            "v3",
            "rooms",
            room.room_id().as_str(),
            "event",
            id.as_str(),
        ]);
    url.query_pairs_mut()
        .append_pair("fi.mau.msc2815.include_unredacted_content", "true");
    let event: Raw<_> = app
        .http
        .get(url)
        .bearer_auth(app.client.access_token().context("logged out")?)
        .send()
        .await?
        .error_for_status()?
        .json()
        .await?;
    Ok(match room.decrypt_event(event.cast_ref_unchecked(), None).await {
        Ok(decrypted) if !decrypted.kind.is_utd() => decrypted,
        _ => TimelineEvent::from_plaintext(event),
    })
}

/// Decrypts what came before its room key. Says whether I can read all of the
/// chat's events now; those that were redacted before I saw them can never be.
async fn decrypt_stored(app: &App, room: &Room) -> anyhow::Result<bool> {
    let encrypted = app
        .archive
        .lock()
        .unwrap()
        .prepare(
            "SELECT rowid, json FROM events WHERE chat = ?1 AND type = 'm.room.encrypted'
            AND json -> '$.content.ciphertext' IS NOT NULL",
        )?
        .query_map([room.room_id().as_str()], |row| {
            Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?))
        })?
        .collect::<Result<Vec<_>, _>>()?;
    let mut readable = true;
    for (rowid, json) in encrypted {
        let event = room.decrypt_event(&serde_json::from_str(&json)?, None).await?;
        if event.kind.is_utd() {
            readable = false;
        } else {
            app.archive.lock().unwrap().execute(
                "UPDATE events SET json = ?2 WHERE rowid = ?1",
                params![rowid, event.raw().json().get()],
            )?;
        }
    }
    Ok(readable)
}
