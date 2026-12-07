# Sanctum Discord bot

Optional companion bot. It relays dice rolls between a campaign's Session Room
and a Discord channel, logs session activity, and can record a voice channel.

The bot talks to Sanctum only over its HTTP API using a shared key — it never
touches the database directly.

## Setup

1. Create a Discord application + bot at
   <https://discord.com/developers/applications>, and copy its **bot token**.
   The bot needs the **Message Content** privileged intent.
2. In your Sanctum `.env`:

   ```sh
   DISCORD_BOT_TOKEN=your-bot-token
   BOT_API_KEY=$(openssl rand -hex 32)   # any shared secret; the api reads the same var
   ```

3. Start it alongside the stack:

   ```sh
   docker compose --profile bot up -d
   ```

4. Invite the bot to your server (OAuth2 → URL Generator → `bot` +
   `applications.commands` scopes; "Send Messages", plus "Connect" if you
   want voice recording). For recording in a private voice channel, give the
   bot View Channel + Connect on that channel.
5. In a campaign's settings in Sanctum, set the Discord guild + roll-relay
   channel IDs.

## Voice recording

`/record_start` in a voice channel (or the record button in the Session Room)
joins it and writes one 16 kHz mono WAV per speaker, all on one shared
timeline, plus a `manifest.json`. `/record_stop` saves it. Files land in the
`recordings` volume under `<server>/<date>-<channel>/`. Problems during a
recording (a speaker's audio stalling, the bot dropping from voice) are posted
to the channel the recording was started from; the bot rejoins on its own.

## Environment variables

| Var | Required | Notes |
|---|---|---|
| `DISCORD_BOT_TOKEN` | yes | Discord bot token |
| `BOT_API_KEY` | yes | Shared secret; must match the api service |
| `SANCTUM_API_URL` | no | Defaults to `http://api:8000/api` (in-compose) |
| `DISCORD_DEV_GUILD_ID` | no | Guild for instant slash-command sync while developing |
| `RECORDINGS_DIR` | no | Where recordings are written; defaults to `/recordings` |
