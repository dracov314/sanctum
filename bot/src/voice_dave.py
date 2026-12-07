"""DAVE (Discord's end-to-end voice encryption) for discord-ext-voice-recv.

voice-recv strips the transport encryption but not DAVE. The keys are in the
davey.DaveSession discord.py already holds, so this swaps in a
PacketDecoder._decode_packet that strips DAVE first and never lets a bad frame
raise (it falls back to packet-loss concealment). FEC is dropped: the next
buffered frame is still encrypted, and PLC is fine for transcription.
"""
import logging
import time

from discord.opus import Decoder, OpusError
from discord.ext.voice_recv import opus as vr_opus
from discord.ext.voice_recv import router as vr_router
from discord.ext.voice_recv import reader as vr_reader
from discord.ext.voice_recv.buffer import HeapJitterBuffer

try:
    import davey
except ImportError:  # discord.py installed without the [voice] extra
    davey = None

log = logging.getLogger("lorekeeper.voice")

# Per-ssrc health counters, read by the recording watchdog (cogs/voice.py).
# rx = packets that reached the router, dave_fail = frames we couldn't decrypt,
# old_drop = packets the jitter buffer threw away as "old", resets = times we
# un-stuck a buffer, remapped = times we worked out an unknown ssrc's speaker.
STATS: dict[int, dict] = {}


def stat(ssrc: int) -> dict:
    st = STATS.get(ssrc)
    if st is None:
        st = STATS[ssrc] = {"rx": 0, "last_rx": 0.0, "dave_fail": 0, "old_drop": 0, "resets": 0, "remapped": 0}
    return st


# After this many "old" packets in a row the buffer is stuck: the sender restarted
# its sequence numbers (reconnect, network change) and every new packet now looks
# older than the last one we played, so the library would drop that speaker for
# the rest of the session. 25 packets = half a second of speech.
STUCK_AFTER = 25
# An ssrc nobody has claimed: try to decrypt it as each person in the channel,
# at most once per this many packets (the right key proves who it is).
REMAP_EVERY = 50


def _dave_strip(dec: "vr_opus.PacketDecoder", packet) -> bytes | None:
    """The frame's plain opus bytes, or None if it can't be decrypted."""
    data = packet.decrypted_data
    if davey is None or not data or packet.is_silence():
        return data
    vc = dec.sink.voice_client
    state = getattr(vc, "_connection", None)
    if not getattr(state, "dave_protocol_version", 0):
        return data  # not an E2EE call
    session = getattr(state, "dave_session", None)
    if session is None or not session.ready:
        return None
    user_id = dec._cached_id or vc._get_id_from_ssrc(dec.ssrc)
    if user_id is None:
        return _try_remap(dec, vc, session, data)
    try:
        return session.decrypt(int(user_id), davey.MediaType.audio, bytes(data))
    except BaseException as e:  # pyo3 panics are BaseExceptions
        if isinstance(e, (KeyboardInterrupt, SystemExit)):
            raise
        if "UnencryptedWhenPassthroughDisabled" in (str(e) or repr(e)):
            return data
        dec._dave_drops = getattr(dec, "_dave_drops", 0) + 1
        stat(dec.ssrc)["dave_fail"] += 1
        if dec._dave_drops == 1 or dec._dave_drops % 250 == 0:
            log.warning("DAVE: %d undecryptable frame(s) on ssrc %s: %s", dec._dave_drops, dec.ssrc, e)
        return None


def _try_remap(dec, vc, session, data) -> bytes | None:
    """Discord didn't tell us whose stream this is (it re-announces speakers only
    sometimes after a reconnect). Under DAVE only the speaker's own key decrypts
    the frame, so trying each person in the channel identifies them."""
    n = dec._remap_tries = getattr(dec, "_remap_tries", 0) + 1
    if n % REMAP_EVERY != 1:
        return None
    channel = getattr(vc, "channel", None)
    me = vc.guild.me.id if vc.guild and vc.guild.me else None
    for member in getattr(channel, "members", []) or []:
        if member.bot or member.id == me:
            continue
        try:
            plain = session.decrypt(int(member.id), davey.MediaType.audio, bytes(data))
        except BaseException as e:
            if isinstance(e, (KeyboardInterrupt, SystemExit)):
                raise
            continue
        log.warning("Recovered speaker for unknown ssrc %s: %s (%s)", dec.ssrc, member.display_name, member.id)
        stat(dec.ssrc)["remapped"] += 1
        dec._cached_id = member.id
        try:
            vc._add_ssrc(member.id, dec.ssrc)
        except Exception:
            log.exception("could not record the recovered ssrc mapping")
        return plain
    return None


def _decode_packet(self, packet):
    assert self._decoder is not None
    if packet:
        data = _dave_strip(self, packet)
        if data is not None:
            try:
                return packet, self._decoder.decode(data, fec=False)
            except OpusError as e:
                log.debug("opus decode failed on ssrc %s: %s", self.ssrc, e)
    try:
        return packet, self._decoder.decode(None, fec=False)
    except OpusError:
        return packet, b"\x00" * Decoder.FRAME_SIZE


_orig_push = HeapJitterBuffer.push


def _push(self, packet) -> bool:
    ok = _orig_push(self, packet)
    if ok:
        self._old_run = 0
        return True
    ssrc = getattr(packet, "ssrc", 0)
    st = stat(ssrc)
    st["old_drop"] += 1
    self._old_run = getattr(self, "_old_run", 0) + 1
    if self._old_run < STUCK_AFTER:
        return False
    log.warning("Jitter buffer stuck on ssrc %s (%d old packets in a row, last played seq %s, now %s): resetting",
                ssrc, self._old_run, self._last_tx_seq, getattr(packet, "sequence", "?"))
    st["resets"] += 1
    self._old_run = 0
    self.reset()
    return _orig_push(self, packet)


_orig_feed = vr_router.PacketRouter.feed_rtp


def _feed_rtp(self, packet) -> None:
    st = stat(packet.ssrc)
    st["rx"] += 1
    st["last_rx"] = time.monotonic()
    if packet.ssrc in self._dropped_ssrcs and not packet.is_silence():
        # The library ignores a stream after its owner disconnects until Discord
        # re-announces it, which doesn't always happen. Let it through: a fresh
        # decoder (and the DAVE remap above) works out who it is.
        try:
            self._dropped_ssrcs.remove(packet.ssrc)
        except ValueError:
            pass
        log.info("Re-admitting audio from dropped ssrc %s", packet.ssrc)
    return _orig_feed(self, packet)


_orig_callback = vr_reader.AudioReader.callback
LAST_UDP = {"t": 0.0, "keepalive_echo": 0}


def _callback(self, packet_data: bytes) -> None:
    LAST_UDP["t"] = time.monotonic()
    if len(packet_data) == 8:
        # Echo of our own UDP keepalive (cogs/voice.py), not audio.
        LAST_UDP["keepalive_echo"] += 1
        return
    return _orig_callback(self, packet_data)


def install() -> None:
    vr_opus.PacketDecoder._decode_packet = _decode_packet
    vr_reader.AudioReader.callback = _callback
    HeapJitterBuffer.push = _push
    vr_router.PacketRouter.feed_rtp = _feed_rtp
