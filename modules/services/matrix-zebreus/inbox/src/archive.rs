//! Every message that reaches me stays. When a bridge deletes a message or a
//! whole chat in Matrix, the archive only marks it.

use std::path::Path;

use matrix_sdk::{
    Client, LoopCtrl, Room, RoomState,
    room::MessagesOptions,
    ruma::{
        OwnedUserId, UserId,
        events::room::member::{MembershipState, StrippedRoomMemberEvent},
        uint,
    },
    sync::SyncResponse,
};
use rusqlite::{Connection, params};
use serde::Deserialize;

use crate::{App, BRIDGES, Shared};

pub fn open(path: &Path) -> rusqlite::Result<Connection> {
    let db = Connection::open(path)?;
    db.execute_batch(
        "PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS chats (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            network TEXT,
            deleted INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS messages (
            id TEXT PRIMARY KEY,
            chat TEXT NOT NULL REFERENCES chats,
            sender TEXT NOT NULL,
            time INTEGER NOT NULL,
            kind TEXT NOT NULL,
            body TEXT NOT NULL,
            -- deleted or disappeared
            gone TEXT,
            -- the message that this edit replaces
            replaces TEXT
        );
        CREATE INDEX IF NOT EXISTS messages_by_chat ON messages (chat, time);
        CREATE INDEX IF NOT EXISTS messages_by_time ON messages (time);
        CREATE INDEX IF NOT EXISTS edits ON messages (replaces);",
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

/// The bridges invite me to each chat.
pub async fn accept_bridge_invites(event: StrippedRoomMemberEvent, room: Room, client: Client) {
    let Some(own) = client.user_id() else { return };
    if event.content.membership == MembershipState::Invite
        && event.state_key == own
        && network(&event.sender, own).is_some()
    {
        // Joins can take a while, and the sync waits for its handlers.
        tokio::spawn(async move {
            if let Err(error) = room.join().await {
                tracing::warn!("couldn't join {}: {error}", room.room_id());
            }
        });
    }
}

/// Whatever came while I was down.
pub async fn archive_all(app: Shared) {
    for room in app.client.rooms() {
        archive(&app, &room).await;
    }
}

/// The chats that got events.
pub async fn synced(app: Shared, response: SyncResponse) -> LoopCtrl {
    let rooms = response.rooms;
    let joined = rooms.joined.iter().map(|(id, room)| (id, &room.timeline));
    let left = rooms.left.iter().map(|(id, room)| (id, &room.timeline));
    for (id, _) in joined
        .chain(left)
        .filter(|(_, timeline)| !timeline.events.is_empty())
    {
        if let Some(room) = app.client.get_room(id) {
            archive(&app, &room).await;
        }
    }
    LoopCtrl::Continue
}

async fn archive(app: &App, room: &Room) {
    if let Err(error) = catch_up(app, room).await {
        tracing::warn!("couldn't archive {}: {error:#}", room.room_id());
    }
}

/// An event as the homeserver hands it out.
#[derive(Deserialize)]
struct Event {
    event_id: String,
    #[serde(rename = "type")]
    kind: String,
    sender: OwnedUserId,
    origin_server_ts: u64,
    content: Content,
    /// What a redaction removes, before room version 11.
    redacts: Option<String>,
    #[serde(default)]
    unsigned: Unsigned,
}

#[derive(Deserialize)]
struct Content {
    msgtype: Option<String>,
    body: Option<String>,
    redacts: Option<String>,
    reason: Option<String>,
    #[serde(rename = "m.relates_to")]
    relates_to: Option<Relation>,
    /// What an edit changes the message to.
    #[serde(rename = "m.new_content")]
    new_content: Option<Box<Content>>,
}

#[derive(Deserialize)]
struct Relation {
    rel_type: Option<String>,
    event_id: Option<String>,
}

#[derive(Default, Deserialize)]
struct Unsigned {
    /// The redaction, if the message was gone before I saw it.
    redacted_because: Option<Box<Event>>,
}

impl Event {
    /// The message that an edit replaces, and the edited message. Otherwise
    /// the message itself.
    fn edit(&self) -> (Option<&str>, &Content) {
        match (&self.content.relates_to, &self.content.new_content) {
            (Some(relation), Some(new)) if relation.rel_type.as_deref() == Some("m.replace") => {
                (relation.event_id.as_deref(), new)
            }
            _ => (None, &self.content),
        }
    }

    /// How a redaction tells the message went.
    fn gone(&self) -> &'static str {
        if self.content.reason.as_deref() == Some("Message disappeared") {
            "disappeared"
        } else {
            "deleted"
        }
    }
}

/// Archives what the chat got since the archive last saw it, paging back from
/// the latest event to the first message that the archive already has. It
/// stores them together, so that an error leaves no gap behind.
async fn catch_up(app: &App, room: &Room) -> anyhow::Result<()> {
    let joined = match room.state() {
        _ if room.is_space() => return Ok(()),
        RoomState::Joined => true,
        RoomState::Left | RoomState::Banned => false,
        RoomState::Invited | RoomState::Knocked => return Ok(()),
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

    let mut messages = Vec::new();
    let mut gone = Vec::new();
    let mut from = None;
    'paging: loop {
        let mut options = MessagesOptions::backward();
        options.limit = uint!(100);
        options.from = from;
        let page = room.messages(options).await?;
        for event in &page.chunk {
            let Ok(event) = serde_json::from_str::<Event>(event.raw().json().get()) else {
                continue;
            };
            match event.kind.as_str() {
                "m.room.redaction" => {
                    if let Some(target) = event.redacts.as_ref().or(event.content.redacts.as_ref())
                    {
                        gone.push((target.clone(), event.gone()));
                    }
                }
                "m.room.message" | "m.sticker" => {
                    let known = app.archive.lock().unwrap().query_row(
                        "SELECT count(*) FROM messages WHERE id = ?1",
                        [&event.event_id],
                        |row| row.get::<_, bool>(0),
                    )?;
                    if known {
                        break 'paging;
                    }
                    let sender = match room.get_member_no_sync(&event.sender).await? {
                        Some(member) => member.name().to_owned(),
                        None => event.sender.to_string(),
                    };
                    messages.push((sender, event));
                }
                _ => {}
            }
        }
        match page.end {
            Some(end) if !page.chunk.is_empty() => from = Some(end),
            _ => break,
        }
    }

    let mut db = app.archive.lock().unwrap();
    let transaction = db.transaction()?;
    for (sender, event) in messages {
        let (replaces, content) = event.edit();
        transaction.execute(
            "INSERT OR IGNORE INTO messages (id, chat, sender, time, kind, body, gone, replaces)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            params![
                event.event_id,
                chat,
                sender,
                event.origin_server_ts,
                content.msgtype.as_ref().unwrap_or(&event.kind),
                content.body.as_deref().unwrap_or_default(),
                event
                    .unsigned
                    .redacted_because
                    .as_ref()
                    .map(|redaction| redaction.gone()),
                replaces,
            ],
        )?;
    }
    for (target, how) in gone {
        transaction.execute(
            "UPDATE messages SET gone = ?2 WHERE id = ?1 AND gone IS NULL",
            params![target, how],
        )?;
    }
    transaction.commit()?;
    Ok(())
}
