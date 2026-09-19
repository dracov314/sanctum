import os
from dotenv import load_dotenv

load_dotenv()

DISCORD_BOT_TOKEN: str = os.environ["DISCORD_BOT_TOKEN"]
BOT_API_KEY: str = os.environ["BOT_API_KEY"]
SANCTUM_API_URL: str = os.environ.get("SANCTUM_API_URL", "http://api:8000/api")

DISCORD_DEV_GUILD_ID: str | None = os.environ.get("DISCORD_DEV_GUILD_ID") or None
