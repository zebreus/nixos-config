"""Reads the user's Signal and WhatsApp chats from inbox.zebre.us."""

import argparse
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime
from zoneinfo import ZoneInfo


def fetch(path, **query):
    query = urllib.parse.urlencode({key: value for key, value in query.items() if value is not None})
    request = urllib.request.Request(
        f"https://inbox.zebre.us/api/{path}?{query}",
        headers={"Authorization": f"Bearer {os.environ['INBOX_TOKEN']}"},
    )
    try:
        with urllib.request.urlopen(request) as response:
            return response.read()
    except urllib.error.HTTPError as error:
        sys.exit(f"{error.code}: {error.read().decode()}")


def get(path, **query):
    return json.loads(fetch(path, **query))


def time(milliseconds):
    return datetime.fromtimestamp(milliseconds / 1000, ZoneInfo("Europe/Berlin")).strftime("%Y-%m-%d %H:%M")


def text(value, length=80):
    value = " ".join(value.split())
    return json.dumps(value if len(value) <= length else value[:length] + "…", ensure_ascii=False)


def poll(start, related):
    """The question, and each answer with the latest votes of everyone who voted."""
    votes = {}
    for event in related:
        if event["type"] == "org.matrix.msc3381.poll.response":
            votes[event["sender"]] = event["content"].get("org.matrix.msc3381.poll.response", {}).get("answers", [])
    answers = []
    for answer in start.get("answers", []):
        voters = [voter for voter, chosen in votes.items() if answer["id"] in chosen]
        answers.append(f"{answer.get('org.matrix.msc1767.text', '')} ({len(voters)}{': ' if voters else ''}{', '.join(voters)})")
    ended = " (ended)" if any(event["type"] == "org.matrix.msc3381.poll.end" for event in related) else ""
    return f"[poll] {start.get('question', {}).get('org.matrix.msc1767.text', '')} {' / '.join(answers)}{ended}"


def describe(message, content):
    kind, msgtype, body = message["type"], content.get("msgtype"), content.get("body", "")
    if "org.matrix.msc3381.poll.start" in content:
        return poll(content["org.matrix.msc3381.poll.start"], message["related"])
    if kind == "m.room.encrypted":
        return "[couldn't be decrypted yet]"
    if msgtype == "m.location":
        return f"[location {content.get('geo_uri', '')}] {body}"
    if kind == "m.sticker" or msgtype in ("m.image", "m.video", "m.audio", "m.file"):
        name = content.get("filename") or body
        info = content.get("info", {})
        what = "voice message" if "org.matrix.msc3245.voice" in content else (msgtype or kind).removeprefix("m.")
        size = info.get("size")
        size = size and (f"{size} B" if size < 1000 else f"{size / 1000:.0f} kB" if size < 1000000 else f"{size / 1000000:.1f} MB")
        details = ", ".join(filter(None, [what, name, info.get("mimetype"), size, f"file {message['id']}"]))
        caption = body if body != name else ""
        return f"[{details}] {caption}".rstrip()
    if kind != "m.room.message":
        return f"[{kind}] {body}".rstrip()
    return body


def show(message, chat=""):
    versions = [message["content"], *message["edits"]]
    line = describe(message, versions[-1])
    if message["reply_to"]:
        line = f"(reply to {message['reply_to']['sender']}: {text(message['reply_to']['body'] or '')}) {line}"
    if len(versions) > 1:
        line += f" (edited, was: {', '.join(text(version.get('body', ''), 1000) for version in versions[:-1])})"
    reactions = [f"{event['content']['m.relates_to'].get('key')} {event['sender']}" for event in message["related"] if event["type"] == "m.reaction"]
    if reactions:
        line += f" (reactions: {', '.join(reactions)})"
    if message["gone"]:
        line += f" ({message['gone']})"
    print(f"{time(message['time'])} {chat}{message['sender']}: {line}")


def chats(arguments):
    for chat in get("chats")[: arguments.limit]:
        last = time(chat["last"]) if chat["last"] else "never"
        print(f"{last}  {chat['network'] or 'matrix'}  {chat['name']}  ({chat['id']})")


def read(arguments):
    chat = arguments.chat
    if not chat.startswith("!"):
        found = [each for each in get("chats") if chat.lower() in each["name"].lower()]
        if not found:
            sys.exit(f"No chat's name contains {chat!r}.")
        if len(found) > 1:
            names = "\n".join(f"{each['name']} ({each['id']})" for each in found)
            sys.exit(f"These chats' names contain {chat!r}. Use one of their IDs:\n{names}")
        chat = found[0]["id"]
    page = get(f"chats/{urllib.parse.quote(chat, safe='')}/messages", limit=arguments.limit, **{"from": arguments.before})
    for message in page["messages"]:
        show(message)
    if page["from"]:
        print(f"Earlier messages: --before {page['from']}")


def search(arguments):
    names = {chat["id"]: chat["name"] for chat in get("chats")}
    found = get("search", q=" ".join(arguments.words), **{"from": arguments.next})
    for message in found["messages"]:
        show(message, f"[{names.get(message['chat'], message['chat'])}] ")
    if found["from"]:
        print(f"More matches: --next {found['from']}")


def file(arguments):
    with open(arguments.path, "wb") as saved:
        saved.write(fetch(f"files/{urllib.parse.quote(arguments.id, safe='')}"))
    print(f"Saved to {arguments.path}")


parser = argparse.ArgumentParser(description=__doc__)
commands = parser.add_subparsers(required=True)
command = commands.add_parser("chats", help="the chats, the latest first")
command.add_argument("--limit", type=int, default=30)
command.set_defaults(run=chats)
command = commands.add_parser("read", help="a chat's last messages")
command.add_argument("chat", help="a chat's ID, or a part of its name")
command.add_argument("--limit", type=int, default=50)
command.add_argument("--before", help="the cursor from the end of the previous output")
command.set_defaults(run=read)
command = commands.add_parser("search", help="messages with these words")
command.add_argument("words", nargs="+")
command.add_argument("--next", help="the cursor from the end of the previous output")
command.set_defaults(run=search)
command = commands.add_parser("file", help="saves a message's file")
command.add_argument("id", help="the file's ID, as the message shows it")
command.add_argument("path", help="where to save it")
command.set_defaults(run=file)
arguments = parser.parse_args()
arguments.run(arguments)
