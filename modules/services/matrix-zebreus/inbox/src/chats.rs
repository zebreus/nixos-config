//! The read API: the chats, their messages, and search.

use axum::{
    Json,
    extract::{Path, Query, State},
    http::StatusCode,
};
use matrix_sdk::{
    Client, Room, RoomState,
    room::MessagesOptions,
    ruma::{
        OwnedRoomId, OwnedUserId, UserId,
        api::client::search::search_events::v3::{Categories, Criteria, Request},
        events::room::member::{MembershipState, StrippedRoomMemberEvent},
        serde::Raw,
    },
};
use serde::{Deserialize, Serialize};

use crate::{BRIDGES, Error, Shared};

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
        && let Err(error) = room.join().await
    {
        tracing::warn!("couldn't join {}: {error}", room.room_id());
    }
}

/// What the API tells about a message.
#[derive(Deserialize)]
struct Event {
    #[serde(rename = "type")]
    kind: String,
    sender: OwnedUserId,
    origin_server_ts: u64,
    room_id: Option<OwnedRoomId>,
    content: Content,
}

#[derive(Deserialize)]
struct Content {
    msgtype: Option<String>,
    body: Option<String>,
}

#[derive(Serialize)]
pub struct Message {
    #[serde(skip_serializing_if = "Option::is_none")]
    chat: Option<OwnedRoomId>,
    sender: String,
    /// Milliseconds since 1970.
    time: u64,
    /// m.text, m.image, m.audio, ...
    kind: String,
    body: String,
}

/// The messages among the events, without reactions, state and the like.
fn message<T>(raw: &Raw<T>) -> Option<Event> {
    let event: Event = serde_json::from_str(raw.json().get()).ok()?;
    (event.kind == "m.room.message" && event.content.body.is_some()).then_some(event)
}

impl Message {
    async fn new(room: &Room, event: Event) -> Self {
        let member = room.get_member_no_sync(&event.sender).await.ok().flatten();
        Message {
            chat: event.room_id,
            sender: member.map_or_else(
                || event.sender.to_string(),
                |member| member.name().to_owned(),
            ),
            time: event.origin_server_ts,
            kind: event.content.msgtype.unwrap_or_default(),
            body: event.content.body.unwrap_or_default(),
        }
    }
}

#[derive(Serialize)]
pub struct Chat {
    id: OwnedRoomId,
    name: String,
    network: Option<&'static str>,
    /// When the last message came, in milliseconds since 1970.
    last: Option<u64>,
}

/// The chats, the latest first.
pub async fn list(State(app): State<Shared>) -> Result<Json<Vec<Chat>>, Error> {
    let own = app.client.user_id().ok_or(anyhow::anyhow!("logged out"))?;
    let cache = app
        .client
        .event_cache()
        .ok_or(anyhow::anyhow!("no event cache"))?;
    let mut chats = Vec::new();
    for room in app.client.joined_rooms() {
        let (events, _) = cache.room(room.room_id()).await?;
        chats.push(Chat {
            id: room.room_id().to_owned(),
            name: room.display_name().await?.to_string(),
            network: room
                .creators()
                .into_iter()
                .flatten()
                .find_map(|creator| network(&creator, own)),
            last: events
                .rfind_map_event_in_memory_by(|event| {
                    message(event.raw()).map(|event| event.origin_server_ts)
                })
                .await?,
        });
    }
    chats.sort_by_key(|chat| std::cmp::Reverse(chat.last));
    Ok(Json(chats))
}

#[derive(Deserialize)]
pub struct Page {
    limit: Option<u16>,
    /// Where the previous page ended.
    from: Option<String>,
}

#[derive(Serialize)]
pub struct Messages {
    /// The oldest first.
    messages: Vec<Message>,
    /// For the page before, if there is one.
    from: Option<String>,
}

/// A chat's messages, a page at a time from the latest back.
pub async fn messages(
    State(app): State<Shared>,
    Path(id): Path<OwnedRoomId>,
    Query(page): Query<Page>,
) -> Result<Json<Messages>, Error> {
    let room = app
        .client
        .get_room(&id)
        .filter(|room| room.state() == RoomState::Joined)
        .ok_or(Error(StatusCode::NOT_FOUND, format!("no chat {id}")))?;
    let limit = page.limit.unwrap_or(50);
    let mut options = MessagesOptions::backward();
    options.limit = limit.into();
    options.from = page.from;
    let response = room.messages(options).await?;
    let mut messages = Vec::new();
    for event in response
        .chunk
        .iter()
        .rev()
        .filter_map(|event| message(event.raw()))
    {
        messages.push(Message::new(&room, event).await);
    }
    // Synapse hands out one for an empty page too, after a short one.
    let more = response.chunk.len() == usize::from(limit);
    Ok(Json(Messages {
        messages,
        from: response.end.filter(|_| more),
    }))
}

#[derive(Deserialize)]
pub struct Search {
    q: String,
    /// Where the previous page ended.
    from: Option<String>,
}

#[derive(Serialize)]
pub struct Found {
    messages: Vec<Message>,
    count: Option<u64>,
    /// For the next page, if there is one.
    from: Option<String>,
}

/// The messages with these words, the best matches first. The homeserver
/// searches, so it doesn't find what's encrypted.
pub async fn search(
    State(app): State<Shared>,
    Query(search): Query<Search>,
) -> Result<Json<Found>, Error> {
    let mut categories = Categories::new();
    categories.room_events = Some(Criteria::new(search.q));
    let mut request = Request::new(categories);
    request.next_batch = search.from;
    let found = app
        .client
        .send(request)
        .await?
        .search_categories
        .room_events;
    let mut messages = Vec::new();
    for event in found
        .results
        .iter()
        .filter_map(|result| message(result.result.as_ref()?))
    {
        let Some(room) = event
            .room_id
            .as_ref()
            .and_then(|id| app.client.get_room(id))
        else {
            continue;
        };
        messages.push(Message::new(&room, event).await);
    }
    Ok(Json(Found {
        messages,
        count: found.count.map(Into::into),
        from: found.next_batch,
    }))
}
