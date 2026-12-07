"""Voice-recording requests between the Session Room and the bot.

In memory on purpose: the API is one process, and a lost request after an API
restart just means pressing the button again. The bot polls /bot/recording-
requests (it already polls the API every second for rolls) and reports back
through /bot/recording-status.
"""
from datetime import datetime, timezone

# campaign_id -> {"action": "start"|"stop", "by": name, "at": iso}
pending: dict[str, dict] = {}
# campaign_id -> {"recording": bool, "started_at": iso|None, "channel": str|None, "error": str|None}
status: dict[str, dict] = {}


def now() -> str:
    return datetime.now(timezone.utc).isoformat()
