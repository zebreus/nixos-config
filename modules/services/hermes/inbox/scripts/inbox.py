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


def get(path, **query):
    query = urllib.parse.urlencode({key: value for key, value in query.items() if value is not None})
    request = urllib.request.Request(
        f"https://inbox.zebre.us/api/{path}?{query}",
        headers={"Authorization": f"Bearer {os.environ['INBOX_TOKEN']}"},
    )
    try:
        with urllib.request.urlopen(request) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        sys.exit(f"{error.code}: {error.read().decode()}")


def time(milliseconds):
    return datetime.fromtimestamp(milliseconds / 1000, ZoneInfo("Europe/Berlin")).strftime("%Y-%m-%d %H:%M")


def show(message, chat=""):
    kind = message["kind"].removeprefix("m.")
    body = message["body"] if kind in ("text", "notice", "emote") or not message["body"] else f"[{kind}] {message['body']}"
    was = ", ".join(json.dumps(text, ensure_ascii=False) for text in message.get("edited_from", []))
    edited = f" (edited, was: {was})" if was else ""
    gone = f" ({message['gone']})" if "gone" in message else ""
    print(f"{time(message['time'])} {chat}{message['sender']}: {body}{edited}{gone}")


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
arguments = parser.parse_args()
arguments.run(arguments)
