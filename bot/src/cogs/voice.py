"""Voice recording for session transcripts.

/record_start joins the caller's voice channel and writes one WAV per speaker
(16 kHz mono, what offline recognizers want). Discord sends each speaker as
its own stream, so who-said-what comes for free. Every track is padded with
silence to the same wall-clock timeline, so a word at 1:02:13 in one track and
one at 1:02:15 in another really were two seconds apart: transcripts merge by
timestamp with no alignment step. Transcription runs afterwards, offline.
"""
import asyncio
import audioop  # deprecated, still in 3.12; audioop-lts on 3.13+
import json
import logging
import os
import re
import struct
import threading
import time
import wave
from datetime import datetime, timezone
from pathlib import Path

import discord
import httpx
from discord import app_commands
from discord.ext import commands, tasks, voice_recv

from .. import api_client, voice_dave
from ..api_client import SanctumAPIError

log = logging.getLogger(__name__)

RECORDINGS_DIR = Path(os.environ.get("RECORDINGS_DIR", "/recordings"))
RATE = 16000
# Gaps shorter than this are jitter, not silence: don't pad them.
PAD_THRESHOLD = RATE // 10


def _slug(s: str) -> str:
    return re.sub(r"[^A-Za-z0-9_-]+", "_", s).strip("_")[:40] or "x"


class _Track:
    def __init__(self, path: Path):
        self.path = path
        self.wav = wave.open(str(path), "wb")
        self.wav.setnchannels(1)
        self.wav.setsampwidth(2)
        self.wav.setframerate(RATE)
        self.samples = 0
        self.voiced = 0
        self.ratecv_state = None
        self.last_write = 0.0  # monotonic time of the last frame saved


class SessionRecorder(voice_recv.AudioSink):
    """One WAV per speaker on a shared timeline. write() runs on the packet
    router thread; the lock covers the stop that comes from the event loop."""

    def __init__(self, folder: Path, channel: discord.VoiceChannel):
        super().__init__()
        self.folder = folder
        self.t0 = time.monotonic()
        self.started_at = datetime.now(timezone.utc)
        self.tracks: dict[int, _Track] = {}
        self.names: dict[int, str] = {}
        self.lock = threading.Lock()
        self.closed = False
        self.channel_name = channel.name
        self.channel_id = channel.id
        self.incidents: list[str] = []  # shown in the stop message

    def wants_opus(self) -> bool:
        return False

    def write(self, user, data: voice_recv.VoiceData):
        if not data.pcm:
            return
        if user is not None:
            key, name, fname = user.id, user.display_name, f"{user.id}-{_slug(user.display_name)}.wav"
        else:
            # Discord didn't say whose stream this is. Keep the audio anyway, on
            # its own track (key = -ssrc), rather than dropping it.
            ssrc = getattr(data.packet, "ssrc", 0)
            key, name, fname = -ssrc, f"Unknown speaker (ssrc {ssrc})", f"unknown-{ssrc}.wav"
        mono = audioop.tomono(data.pcm, 2, 0.5, 0.5)
        with self.lock:
            if self.closed:
                return
            tr = self.tracks.get(key)
            if tr is None:
                tr = self.tracks[key] = _Track(self.folder / fname)
                self.names[key] = name
            pcm, tr.ratecv_state = audioop.ratecv(mono, 2, 1, 48000, RATE, tr.ratecv_state)
            n = len(pcm) // 2
            start = int((time.monotonic() - self.t0) * RATE) - n
            if start - tr.samples > PAD_THRESHOLD:
                gap = start - tr.samples
                tr.wav.writeframes(b"\x00\x00" * gap)
                tr.samples += gap
            tr.wav.writeframes(pcm)
            tr.samples += n
            tr.voiced += n
            tr.last_write = time.monotonic()

    def cleanup(self):
        # The library calls this whenever its reader stops, including when the
        # watchdog restarts listening mid-session. Files are closed only by
        # close() (record stop, or the bot giving up on rejoining voice).
        pass

    def write_manifest(self):
        with self.lock:
            if not self.closed:
                self._write_manifest()

    def close(self) -> dict:
        with self.lock:
            if not self.closed:
                self.closed = True
                for tr in self.tracks.values():
                    tr.wav.close()
                self._write_manifest()
        return self.summary()

    def summary(self) -> dict:
        return {uid: (self.names[uid], tr.voiced / RATE) for uid, tr in self.tracks.items()}

    def _write_manifest(self):
        manifest = {
            "started_at": self.started_at.isoformat(),
            "ended_at": datetime.now(timezone.utc).isoformat(),
            "channel": self.channel_name,
            "sample_rate": RATE,
            "note": "tracks share one timeline: sample 0 = started_at",
            "incidents": self.incidents,
            "tracks": [
                {"user_id": uid, "name": self.names[uid], "file": tr.path.name,
                 "seconds": round(tr.samples / RATE, 1), "voiced_seconds": round(tr.voiced / RATE, 1)}
                for uid, tr in self.tracks.items()
            ],
        }
        (self.folder / "manifest.json").write_text(json.dumps(manifest, indent=2))


def _fmt(sec: float) -> str:
    h, rem = divmod(int(sec), 3600)
    m, s = divmod(rem, 60)
    return f"{h}h {m}m" if h else f"{m}m {s}s"


class VoiceCog(commands.Cog, name="Voice"):
    def __init__(self, bot: commands.Bot):
        self.bot = bot
        self.recorders: dict[int, SessionRecorder] = {}  # guild_id -> recorder
        self.campaign_of: dict[int, str] = {}             # guild_id -> campaign started from Sanctum
        self.alert_channel: dict[int, int] = {}           # guild_id -> text channel for recording warnings
        self._alerted: dict[tuple, float] = {}            # (guild, key) -> last warning time
        self._health: dict[int, dict] = {}                # guild_id -> per-user watchdog state
        voice_dave.install()
        if not discord.opus.is_loaded():
            try:
                discord.opus.load_opus("libopus.so.0")
            except OSError as e:
                log.error("libopus not loadable, voice recording won't work: %s", e)
        self.poll_requests.start()
        self.watchdog.start()
        self.udp_keepalive.start()
        self._ka = 0

    def cog_unload(self):
        self.poll_requests.cancel()
        self.watchdog.cancel()
        self.udp_keepalive.cancel()
        for rec in self.recorders.values():
            rec.incidents.append("bot shut down while recording")
            rec.close()

    # ── shared start/stop ────────────────────────────────────────────────────

    async def _start(self, channel: discord.VoiceChannel, alert_channel_id: int | None = None) -> SessionRecorder:
        guild = channel.guild
        if guild.id in self.recorders:
            raise RuntimeError("already recording in this server")
        perms = channel.permissions_for(guild.me)
        if not (perms.view_channel and perms.connect):
            # Discord doesn't refuse a bot that can't join; it just never answers
            # and the connect times out 30 s later. Say why up front instead.
            raise RuntimeError(f"{guild.me.display_name} doesn't have permission to join {channel.name}. "
                               "Give it View Channel + Connect there, or record from another channel.")
        folder = RECORDINGS_DIR / _slug(guild.name) / f"{datetime.now(timezone.utc):%Y%m%d-%H%M}-{_slug(channel.name)}"
        folder.mkdir(parents=True, exist_ok=True)
        vc = guild.voice_client
        if vc is None:
            vc = await channel.connect(cls=voice_recv.VoiceRecvClient, self_deaf=False)
        elif vc.channel != channel:
            await vc.move_to(channel)
        rec = SessionRecorder(folder, channel)
        self._listen(vc, rec)
        self.recorders[guild.id] = rec
        self._health[guild.id] = {}
        if alert_channel_id:
            self.alert_channel[guild.id] = alert_channel_id
        log.info("Recording %s / %s -> %s", guild.name, channel.name, folder)
        return rec

    @staticmethod
    def _listen(vc, rec: SessionRecorder):
        vc.listen(rec, after=lambda err: log.warning("recording reader ended: %s", err) if err else None)

    async def _stop(self, guild: discord.Guild) -> tuple[SessionRecorder, dict] | None:
        rec = self.recorders.pop(guild.id, None)
        self._health.pop(guild.id, None)
        if rec is None:
            return None
        vc = guild.voice_client
        if vc is not None:
            if isinstance(vc, voice_recv.VoiceRecvClient) and vc.is_listening():
                vc.stop_listening()
            await vc.disconnect()
        summary = rec.close()
        log.info("Recording saved: %s %s", rec.folder, summary)
        await self._report(guild.id, False)
        return rec, summary

    async def _report(self, guild_id: int, recording: bool, *, rec: SessionRecorder | None = None,
                      error: str | None = None, campaign_id: str | None = None):
        cid = campaign_id or self.campaign_of.get(guild_id)
        if not cid:
            return
        if not recording:
            self.campaign_of.pop(guild_id, None)
        try:
            await api_client.post_recording_status(
                cid, recording, started_at=rec.started_at.isoformat() if rec else None,
                channel=rec.channel_name if rec else None, error=error)
        except (SanctumAPIError, httpx.HTTPError) as e:
            log.warning("recording status report failed: %s", e)

    @staticmethod
    def _start_msg(channel, by: str | None = None) -> str:
        who = f" (started by {by} from Sanctum)" if by else ""
        return (f"🔴 **Lorekeeper is recording voice in {channel.mention}** for the session transcript{who}. "
                "Use `/record_stop` or the Sanctum Session Room to end it.")

    @staticmethod
    def _stop_msg(rec: SessionRecorder, summary: dict) -> str:
        elapsed = time.monotonic() - rec.t0
        lines = [f"• **{name}** — {_fmt(sec)} of speech" for name, sec in sorted(summary.values(), key=lambda x: -x[1])]
        problems = ""
        if rec.incidents:
            problems = (f"\n⚠️ {len(rec.incidents)} recording problem(s) during the session:\n"
                        + "\n".join(f"  – {i}" for i in rec.incidents[:8]))
        return (f"⏹️ **Recording stopped** after {_fmt(elapsed)}.\n" + ("\n".join(lines) or "No one spoke.")
                + problems + "\nTranscript will be made offline from the saved audio.")

    # ── Sanctum Session Room buttons ─────────────────────────────────────────

    @tasks.loop(seconds=2)
    async def poll_requests(self):
        try:
            reqs = await api_client.get_recording_requests()
        except (SanctumAPIError, httpx.HTTPError) as e:
            log.debug("recording request poll failed: %s", e)
            return
        for req in reqs or []:
            try:
                await self._handle_request(req)
            except Exception as e:
                log.exception("recording request failed: %s", req)
                await self._report(0, False, error=str(e)[:200], campaign_id=req["campaign_id"])

    @poll_requests.before_loop
    async def _wait_ready(self):
        await self.bot.wait_until_ready()

    async def _handle_request(self, req: dict):
        guild = self.bot.get_guild(int(req["guild_id"] or 0))
        if guild is None:
            raise RuntimeError("Lorekeeper isn't in this campaign's Discord server")
        text = guild.get_channel(int(req["text_channel_id"])) if req.get("text_channel_id") else None
        if req["action"] == "start":
            channel = guild.get_channel(int(req["voice_channel_id"] or 0))
            if not isinstance(channel, discord.VoiceChannel):
                raise RuntimeError("the campaign's voice channel wasn't found")
            if guild.id in self.recorders:
                await self._report(guild.id, True, rec=self.recorders[guild.id], campaign_id=req["campaign_id"])
                return
            self.campaign_of[guild.id] = req["campaign_id"]
            rec = await self._start(channel, text.id if text else None)
            await self._report(guild.id, True, rec=rec)
            if text:
                await text.send(self._start_msg(channel, req.get("by")))
        else:
            self.campaign_of.setdefault(guild.id, req["campaign_id"])
            res = await self._stop(guild)
            if res is None:
                await self._report(guild.id, False, campaign_id=req["campaign_id"])
            elif text:
                await text.send(self._stop_msg(*res))

    # ── slash commands ───────────────────────────────────────────────────────

    @app_commands.command(name="record_start", description="Record this voice channel for a session transcript.")
    @app_commands.guild_only()
    async def record_start(self, interaction: discord.Interaction):
        voice = getattr(interaction.user, "voice", None)
        if not voice or not voice.channel:
            await interaction.response.send_message("Join the voice channel you want recorded first.", ephemeral=True)
            return
        if interaction.guild.id in self.recorders:
            await interaction.response.send_message("Already recording in this server. `/record_stop` first.", ephemeral=True)
            return
        await interaction.response.defer(thinking=True)
        try:
            await self._start(voice.channel, interaction.channel_id)
        except Exception as e:
            log.exception("record_start failed")
            await interaction.followup.send(f"Couldn't start recording: {e}")
            return
        await interaction.followup.send(self._start_msg(voice.channel))

    @app_commands.command(name="record_stop", description="Stop recording and save the session audio.")
    @app_commands.guild_only()
    async def record_stop(self, interaction: discord.Interaction):
        if interaction.guild.id not in self.recorders:
            await interaction.response.send_message("Not recording here.", ephemeral=True)
            return
        await interaction.response.defer(thinking=True)
        rec, summary = await self._stop(interaction.guild)
        await interaction.followup.send(self._stop_msg(rec, summary))

    @commands.Cog.listener()
    async def on_voice_state_update(self, member, before, after):
        """If the bot drops out of voice mid-recording, rejoin and keep writing the
        same files (same timeline). Only if that fails are the files closed."""
        if member.id != self.bot.user.id or after.channel is not None:
            return
        guild = member.guild
        rec = self.recorders.get(guild.id)
        if rec is None:
            return  # a normal stop: _stop already took it out
        log.warning("Bot left voice while recording %s; rejoining", rec.folder)
        await asyncio.sleep(2)
        if self.recorders.get(guild.id) is not rec:
            return
        if await self._rejoin(guild, rec, "Lorekeeper was dropped from voice"):
            return
        self.recorders.pop(guild.id, None)
        self._health.pop(guild.id, None)
        rec.incidents.append("dropped from voice and couldn't rejoin: recording ended early")
        rec.close()
        await self._alert(guild.id, "gone", "⚠️ **Recording ended early:** Lorekeeper was dropped from voice and "
                          "couldn't rejoin. What was recorded so far is saved. Start it again with `/record_start`.",
                          force=True)
        await self._report(guild.id, False, error="dropped from voice")

    async def _rejoin(self, guild: discord.Guild, rec: SessionRecorder, why: str) -> bool:
        channel = guild.get_channel(rec.channel_id)
        if not isinstance(channel, discord.VoiceChannel):
            return False
        for attempt in range(3):
            try:
                vc = guild.voice_client
                if vc is not None and not vc.is_connected():
                    await vc.disconnect(force=True)
                    vc = None
                if vc is None:
                    vc = await channel.connect(cls=voice_recv.VoiceRecvClient, self_deaf=False)
                if not vc.is_listening():
                    self._listen(vc, rec)
                rec.incidents.append(f"{datetime.now(timezone.utc):%H:%M} UTC: {why}; rejoined")
                await self._alert(guild.id, "rejoin", f"⚠️ {why}. Rejoined and still recording "
                                  "(a few seconds may be missing).", force=True)
                return True
            except Exception:
                log.exception("rejoin attempt %d failed", attempt + 1)
                await asyncio.sleep(3 * (attempt + 1))
        return False

    # ── watchdog ─────────────────────────────────────────────────────────────

    async def _alert(self, guild_id: int, key: str, text: str, *, force: bool = False, every: float = 900):
        """Post a recording warning where the recording was started (rate-limited per key)."""
        log.warning("recording alert [%s]: %s", key, text)
        now = time.monotonic()
        if not force and now - self._alerted.get((guild_id, key), -1e9) < every:
            return
        self._alerted[(guild_id, key)] = now
        cid = self.alert_channel.get(guild_id)
        channel = self.bot.get_channel(cid) if cid else None
        if channel is None:
            return
        try:
            await channel.send(text)
        except discord.HTTPException as e:
            log.warning("couldn't post recording alert: %s", e)

    @tasks.loop(seconds=5)
    async def udp_keepalive(self):
        """Discord stops sending audio to a client that has sent nothing for about
        five minutes, and a receive-only bot sends nothing. Send the 8-byte
        keepalive Discord's own clients send, every 5 s while recording."""
        for guild_id in list(self.recorders):
            guild = self.bot.get_guild(guild_id)
            vc = guild.voice_client if guild else None
            if vc is None or not vc.is_connected():
                continue
            try:
                self._ka = (self._ka + 1) % 2**32
                vc._connection.send_packet(struct.pack("<Q", self._ka))
            except Exception as e:
                log.debug("udp keepalive failed: %s", e)

    @udp_keepalive.before_loop
    async def _ka_ready(self):
        await self.bot.wait_until_ready()

    # Gateway voice events, logged so a lost speaker can be traced afterwards.
    @commands.Cog.listener()
    async def on_voice_member_speaking_state(self, member, ssrc, state):
        if self.recorders:
            log.info("voice: %s speaking-state %s ssrc=%s", getattr(member, "display_name", member), state, ssrc)

    @commands.Cog.listener()
    async def on_voice_member_connect(self, member):
        if self.recorders:
            log.info("voice: %s connected", getattr(member, "display_name", member))

    @commands.Cog.listener()
    async def on_voice_member_disconnect(self, member, ssrc):
        if self.recorders:
            log.info("voice: %s disconnected (ssrc=%s)", getattr(member, "display_name", member), ssrc)

    @tasks.loop(seconds=30)
    async def watchdog(self):
        for guild_id, rec in list(self.recorders.items()):
            try:
                await self._check(guild_id, rec)
            except Exception:
                log.exception("recording watchdog failed for guild %s", guild_id)

    @watchdog.before_loop
    async def _watchdog_ready(self):
        await self.bot.wait_until_ready()

    async def _check(self, guild_id: int, rec: SessionRecorder):
        guild = self.bot.get_guild(guild_id)
        vc = guild.voice_client if guild else None
        if guild is None or rec.closed:
            return
        health = self._health.setdefault(guild_id, {})
        if vc is None or not vc.is_connected():
            # discord.py reconnects voice by itself; step in only if it's still
            # down on the next check (about a minute).
            health["down"] = health.get("down", 0) + 1
            if health["down"] < 2:
                return
            health["down"] = 0
            if not await self._rejoin(guild, rec, "Lorekeeper lost its voice connection"):
                await self._alert(guild_id, "novc", "⚠️ **Recording problem:** Lorekeeper isn't connected to voice "
                                  "and couldn't rejoin. Use `/record_stop`, then `/record_start`.")
            return
        if not vc.is_listening():
            log.warning("reader stopped while recording %s; listening again", rec.folder)
            self._listen(vc, rec)
            rec.incidents.append(f"{datetime.now(timezone.utc):%H:%M} UTC: audio reader stopped; restarted")
            await self._alert(guild_id, "reader", "⚠️ The recorder stopped receiving audio and was restarted "
                              "(a few seconds may be missing). Still recording.")
            return

        health["down"] = 0
        now = time.monotonic()
        router = vc._reader.packet_router if vc._reader else None
        for m in vc.channel.members:
            if m.bot:
                continue
            ssrc = vc._get_ssrc_from_id(m.id)
            st = voice_dave.STATS.get(ssrc) if ssrc else None
            tr = rec.tracks.get(m.id)
            if st is None:
                continue
            h = health.setdefault(m.id, {"dave_fail": st["dave_fail"]})
            arriving = now - st["last_rx"] < 20
            saved_recently = tr is not None and now - tr.last_write < 60
            # Audio is reaching the bot but none of it is being saved for a minute.
            if arriving and not saved_recently and now - rec.t0 > 60:
                if router is not None:
                    dec = router.decoders.get(ssrc)
                    if dec is not None:
                        dec.reset()  # clears a wedged buffer/decoder
                rec.incidents.append(f"{datetime.now(timezone.utc):%H:%M} UTC: {m.display_name}'s audio was "
                                     "arriving but not being saved; reset their stream")
                await self._alert(guild_id, f"nosave:{m.id}", f"⚠️ **Recording problem:** {m.display_name}'s audio "
                                  "is reaching Lorekeeper but isn't being saved. Reset their stream; if this repeats, "
                                  f"{m.display_name} can leave and rejoin the voice channel.")
            # Lots of frames we can't decrypt since the last check.
            new_fail = st["dave_fail"] - h["dave_fail"]
            h["dave_fail"] = st["dave_fail"]
            if new_fail > 200:
                rec.incidents.append(f"{datetime.now(timezone.utc):%H:%M} UTC: {new_fail} undecryptable frames "
                                     f"from {m.display_name}")
                await self._alert(guild_id, f"dave:{m.id}", f"⚠️ **Recording problem:** Lorekeeper can't decrypt "
                                  f"{m.display_name}'s audio right now (Discord's voice encryption). If it keeps "
                                  f"happening, {m.display_name} can leave and rejoin the voice channel.")
        log.info("recording health %s: udp last %.0fs ago (keepalive echoes %d); %s", rec.folder.name,
                 now - voice_dave.LAST_UDP["t"], voice_dave.LAST_UDP["keepalive_echo"],
                 {f"{m.display_name}": (lambda st: f"rx {st['rx']} ({now - st['last_rx']:.0f}s ago) dave_fail {st['dave_fail']} "
                                                   f"old {st['old_drop']} resets {st['resets']}" if st else "no ssrc yet")(
                     voice_dave.STATS.get(vc._get_ssrc_from_id(m.id) or -1)) for m in vc.channel.members if not m.bot})
        unknown = [tr for k, tr in rec.tracks.items() if k < 0 and now - tr.last_write < 60]
        if unknown:
            await self._alert(guild_id, "unknown", "ℹ️ Some audio is coming from a speaker Discord didn't identify. "
                              "It's being saved to its own file, so nothing is lost.", every=3600)
        if int(now - rec.t0) // 30 % 10 == 0:  # every ~5 minutes: progress log + manifest
            rec.write_manifest()
            log.info("recording %s: %s", rec.folder.name, {
                rec.names[k]: f"{tr.voiced / RATE:.0f}s, last {now - tr.last_write:.0f}s ago"
                for k, tr in rec.tracks.items()})


async def setup(bot: commands.Bot):
    await bot.add_cog(VoiceCog(bot))
