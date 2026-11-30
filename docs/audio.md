# Audio

[Documentation](README.md) · [Project README](../README.md)

## System volume

`lidar-volume` (the `volume` service) owns one speaker volume and mute, applied
to the codec's `PCM Playback Volume` in 0.5 dB steps up to the safety cap.
Volume 0 is silence: the codec's lowest step (-63.5 dB) is still audible, so
0 mutes like the mute flag (in `lidar-dsp`'s samples with the speaker tuning,
otherwise through the codec's DAC-to-driver switches). Everything that
changes volume feeds the same state:

- **Bluetooth phone** (`bluetooth` service): the phone's volume buttons and
  slider set the level, and changes made on the Echo move the phone's
  slider (see Bluetooth speaker).
- **AirPlay sender** (`airplay` extra): the same with the volume slider of
  an iPhone, iPad or Mac, while it plays (see AirPlay receiver).
- **Volume buttons:** 3 dB per press; holding repeats after 0.4 s, one step
  every 0.15 s. A short 520 Hz tone plays at the new level on the press and,
  after a hold, once at the final level, as on stock.
- **Command line:** `lidar-volume get | set <percent> | up | down | mute |
  unmute | toggle`.

With the `ring` service, every change shows as a white arc on the LED ring
(the leading LED dims in between, so each step is visible; while the speaker
is muted the same arc shows dimmed, so the level it comes back at stays
visible), which goes back to the ring's normal state 2 s after the last
change.

The service also holds the speaker output open with a silent stream, as stock
keeps its output open between sounds. Measured with the Echo's own mics:
every time the codec stream starts or stops, it clicks, either because the
SoC stops the DAC's clocks or, if the amplifier is muted around that,
because the amplifier's mute pin itself clicks when it switches. With the
stream held open, sounds start at once and without clicks. Expect a faint
amplifier hiss, as on stock.

Without the `volume` service the speaker stays at the test image's base level
(-40 dB).

## Speaker tuning

Fire OS does not play audio flat: its audio library (`libasp.so`) runs every
speaker stream through a chain configured by
`/system/vendor/etc/audio-algorithms/AFE.cfg`. The `dsp` service runs the
same chain, reverse engineered from that library, on the owner's own copy of
these files (from `system_a` or lidar's copy of them, see
[Files from Fire OS](services.md#files-from-fire-os), at boot; nothing is redistributed):

1. the volume, applied digitally before everything else, as on stock;
2. a 2048-tap FIR equalizer chosen by the level (`EQ_50/90/100.cfg`): the
   speaker's response correction plus loudness compensation, +10 dB of bass
   up to -23.5 dB, +5 dB up to -4 dB, none above; a level change crosses
   zones with a 400 ms crossfade;
3. the parametric EQ (`ParametricEQ.cfg`: bass shelves +3 dB at 70 Hz and
   +9 dB at 110 Hz, -3 dB at 160 Hz);
4. the owner's tone settings, if any (`dsp bass`, `mid`, `treble`, ±6 dB:
   the three bands of stock's own user EQ, which Fire OS ships flat) and
   `dsp boost` (0 to 6 dB of gain);
5. the multiband compressor/limiter (`MBCL.cfg`): +6 dB in, four bands
   (100/220/5000 Hz Linkwitz-Riley crossovers), a slow RMS compressor and a
   2 ms look-ahead peak limiter per band, a full-band limiter, a hard clip;
6. both channels mixed to mono for the single speaker, or one of them
   (`speaker channel`, see [Line-in](#line-in)).

So with the service on, the same volume percentage is noticeably louder and
fuller than without, as on stock, and the compressor only works hard near
full volume. The limiters keep the output below digital full scale; the
safety cap still applies, since the codec sits at the cap and the volume is
taken off digitally. The line-out jack gets none of it, as on stock: while
the `Output Route` control is `Line Out`, `lidar-dsp` passes the plain
stereo stream at the system volume (it follows the control and crossfades
in 20 ms), so another speaker on the jack tunes it with its own tuning.

Tone and boost sit in front of the compressor/limiter, so whatever is set,
every band and the sum stay below full scale: more bass or boost makes the
compressors work harder instead of the speaker. Near full volume a boost
therefore adds little; at low and middle volumes it is the full 6 dB.
`lidar-feature set dsp bass 3` applies at once while the tuning runs
(`lidar-dsp` re-reads the settings on SIGHUP and crossfades to them in 20
ms, without clicks), otherwise when it next starts; a tuning without a
multiband compressor leaves tone and boost off, since nothing would limit
them. With all four at 0 the output is bit for bit that of the tuning
alone. Verified
on the PC: response as set, output identical with all at 0, peaks capped at
full scale with everything at +6, no step larger than the signal's own on a
change.

How it runs: the mixed speaker stream (dmix) goes into `snd-aloop`, clocked
by the codec, and `lidar-dsp` processes it in 8 ms frames into the codec
(32 bit). `lidar-volume` writes the level to `/run/lidar-dsp/volume` and
parks the codec at the cap only while `lidar-dsp` runs and reports that its
output is live, so a stopped DSP can only make the speaker quieter. While
it is stopped, sound clients wait; init restarts it. `lidar-dsp` holds the
codec open all the time, so `volume keepalive off` makes no difference with
it. It adds about 50 ms of latency (8 ms through `snd-aloop`, 18 ms of
look-ahead in the compressor and limiter, 24 ms of its own output buffer)
and takes about 13% of one core at 1.3 GHz. Without the `volume` service or
the tuning files the speaker stays on the plain path. Toggling the service
takes effect on the next boot.

Verified: the impulse response at low level matches the stock FIR and EQ
times the MBCL band gains (+11 dB below 100 Hz, +8 dB above 220 Hz), the
limiter keeps full-scale noise below 1.0, and on the device the processed
stream arrives at the codec as computed offline. By ear, against the plain
path at the same volume: clearly fuller, closer to stock, without
distortion, clicks or dropouts.

## Bluetooth speaker

With the `bluetooth` service, phones pair with the Echo and play on its
speaker (A2DP sink, SBC and AAC). `bluetoothd` (BlueZ) runs the stack,
`bluealsa` the audio transport, and `bluealsa-aplay` plays every connected
phone into `lidar_speaker`: at the system volume, through the speaker
tuning, mixed with other sounds (`lidar-bluetooth`).

- **Pairing mode:** hold the action button 3 s (or "Pairing mode" in the
  web interface, or `lidar-bluetooth pair`). The Echo is then visible and
  pairable for `bluetooth pair_seconds` (120 s), a blue arc circles on the
  LED ring and a soft double blip sounds every 3 s. Playback pauses: a
  connected phone gets an AVRCP Pause, the web interface's player pauses
  and so does an AirPlay sender in a session (`airplay` extra); nothing
  resumes it afterwards. Pairing needs no PIN. The first phone that
  pairs (also again, after it forgot the Echo) ends the mode with two blue
  flashes and a rising chime. Holding the button 3 s again (or "Stop
  pairing", or `lidar-bluetooth pair stop`) ends it early; that, or nobody
  pairing in time, ends it with a falling tone. The sounds play at the
  system volume, not while it is muted, and `bluetooth sound off` turns
  them off.
- **Connections:** a paired phone is trusted and can connect at any time,
  without pairing mode; the chime greets it. Outside pairing mode the Echo
  is neither visible nor pairable, and a phone that is not trusted is
  disconnected and removed as soon as it opens an audio stream (the kernel
  lets a phone that pairs without bonding through, so trust is the gate).
  The Echo itself never connects to a phone: not at boot, and not after
  the link was lost (BlueZ's `ReconnectAttempts` is 0).
- **Volume:** the phone's volume (AVRCP absolute volume) is the system
  volume (without the `volume` service, bluealsa scales the phone's audio
  by it instead). Changes on the phone go to `lidar-volume` (with the volume arc on
  the ring), and the volume buttons and the web interface move the phone's
  slider. The phone answers a change with its own rounding of it (an iPhone
  has 16 steps); `lidar-volume` takes what comes back from the phone within
  1.5 s of its own write as that echo and ignores it. A real change on the
  phone inside those 1.5 s is lost the same way; the next one counts again.
- Pairing keys live in `/var/lib/bluetooth`, bound from the booted slot
  (`lidar-feature keep`). Paired phones are listed and removed in the web
  interface or with `lidar-bluetooth devices` and `lidar-bluetooth forget
  <address>`.
- `bluetoothd`, `bluealsa`, `bluealsa-aplay` and the pairing agent
  (`bt-agent`, NoInputNoOutput) log to the kernel log, prefixed with their
  names. Remote-control keys a phone sends (AVRCP) reach Linux input through
  `uinput`.
- Verified on hardware with an iPhone: pairing with the action button
  (ring and sounds), ending pairing mode by a second hold and in the web
  interface, playback paused by pairing mode, the chime on connecting, AAC
  playback, volume both ways, connecting again after a reboot without
  pairing mode.

## AirPlay receiver

With the `airplay` extra, iPhones, iPads and Macs on the same Wi-Fi network
find the Echo as an AirPlay speaker, named `airplay name` (`lidar`), and
play on it: into `lidar_speaker`, at the system volume, through the speaker
tuning, mixed with other sounds (`lidar-airplay`). The receiver is Shairport
Sync 5.6.3, an open-source AirPlay 2 compatible implementation that is not
affiliated with Apple, built for AirPlay 2 only
(`tools/lidar-airplay/build.sh`). There is no password: anyone on the Wi-Fi
network can play.

- **What runs:** once the boot is done and only on Wi-Fi, three processes
  under init. `avahi-daemon` announces the receiver over mDNS on `wlan0`
  only, as `lidar.local` (the system has no host name of its own; a second
  Echo becomes `lidar-2.local`), and publishes nothing else (no workstation
  or hardware records; avahi's example SSH services are not in the image).
  `nqptp` keeps the PTP clock AirPlay 2 synchronises to (UDP 319 and 320,
  shared with shairport-sync in `/dev/shm`). `shairport-sync` takes the
  sessions: RTSP on TCP 7000, and TCP and UDP ports per session. Only the
  announcement is limited to Wi-Fi; these ports answer on every interface,
  the USB network included. The D-Bus system bus runs for it as for
  Bluetooth. If `wlan0` is not there 10 s after the boot is done, they say
  so once and look for it every 30 s. A daemon that stops within 10 s is
  started again only after 10 s. All three log to the kernel log, prefixed
  with their names.
- **Its own user:** shairport-sync, which parses what anyone on the Wi-Fi
  sends, runs as the user `shairport` in the group `audio` (`su-exec`),
  not as root. For that, the speaker's dmix (`ipc_perm 0660`, `ipc_gid
  audio`) and `/dev/snd` are open to the group; every other sound client
  runs as root as before. Its audio threads keep the real-time priority
  (2 to 4) they asked for as root: the real-time limit of the process is
  raised to 5 before it drops to its user. The D-Bus name
  `org.gnome.ShairportSync` may only be owned by that user and called only
  by root. Its hooks (volume,
  play, session start and end) only write a line into a FIFO of its own
  (`/run/lidar-airplay/hooks.fifo`); the root part of `lidar-airplay`
  checks each line and passes it on to `lidar-volume` and
  `lidar-bluetooth`.
- **Sound:** ALAC (real-time streams) and AAC (buffered streams, such as
  Apple Music's) are decoded by an FFmpeg reduced to those decoders and its
  resampler, linked into `shairport-sync`. It converts 44.1 kHz streams to
  the mix's 48 kHz itself (better than the plug device's linear
  resampler), plays 16-bit stereo and keeps in sync with the sender's clock
  by "vernier" interpolation, shairport-sync's choice for small processors.
  Only stereo is offered (no 5.1 or 7.1 to decode and mix down for one
  speaker). With the speaker tuning it starts 50 ms earlier, what
  `lidar-dsp` adds after the mix and ALSA does not report, so a video on
  the sender stays in sync; whether the tuning runs is decided at boot,
  before AirPlay starts, so this is always the right offset.
- **Identity:** the device ID senders know the Echo by comes from
  `wlan0`'s MAC address, so it stays the same across reboots.
  shairport-sync derives its pairing key from that device ID too (its
  design upstream): anyone who knows the MAC address can work the key out,
  so it proves nothing and is no secret.
- **Volume:** the sender's slider is the system volume, as with Bluetooth.
  shairport-sync leaves the samples alone (`ignore_volume_control`) and
  hands every change to `lidar-volume` (`airplay <dB>`: -30 at the bottom
  of the slider, 0 at the top, -144 muted), which maps the slider linearly
  onto its range: the bottom is volume 0 (silent), the top the cap of
  `volume max_attenuation`, so a sender at full volume never goes past the
  cap. With the default cap (`max_attenuation 0`) the top is Amazon's
  maximum: set the cap if full volume is too loud. A sender's mute sets
  the mute flag and keeps the level. While a session runs, the volume
  buttons, Bluetooth and the web interface move the sender's slider
  through shairport-sync's D-Bus interface (`SetAirplayVolume`; mute as
  -144); what comes back from the sender within 1.5 s of that write is
  taken as its echo and ignored. A session counts as running from the
  start of play until 10 s after it stops; a change made on the Echo in
  between goes to the sender when it plays again.
- **At the start of a session the sender's volume wins**, as with a
  Bluetooth phone that connects: a sender sets its own volume when it
  starts, and the Echo follows its slider, up to the cap. Without the
  `volume` service shairport-sync scales the samples by the sender's
  volume instead.
- **Together with other sources:** everything is mixed (dmix). When a
  sender starts to play, Bluetooth phones get an AVRCP Pause and the web
  player pauses, as for pairing mode (`lidar-bluetooth media pause`);
  nothing resumes them. The aux input, system sounds, alarms and the
  assistant's voice play along. A Bluetooth phone or the song library
  started while AirPlay plays is mixed with it; pause one of them.
  `lidar-bluetooth media` (and with it the assistant's "pause", "next" and
  so on, and pairing mode) reaches the sender too while a session runs.
  shairport-sync's D-Bus property `RemoteControl.Available` reads false
  with an iPhone, but `Pause` and `SetAirplayVolume` reach it.
- `lidar-airplay status` says whether the receiver runs, its name and the
  sender of a session. `airplay name` applies at once: shairport-sync
  restarts with it, which ends a session that plays. A `%` in the name is
  left out: shairport-sync would replace `%h`, `%H`, `%v` and `%V` with the
  host name or its version, and has no way to escape them.
- With the `thread` extra on `wlan0`, otbr-agent's own mDNS responder and
  avahi-daemon both use UDP port 5353 there: multicast reaches both, but a
  unicast query or reply reaches only one of them. Not tried yet (Home
  Assistant must still find the border router, an iPhone the Echo); if it
  fails, otbr-agent would have to publish through avahi (`OTBR_MDNS=avahi`).
- Verified on hardware with an iPhone, with shairport-sync still as root:
  avahi-daemon, nqptp and shairport-sync start, avahi only on `wlan0`; the
  iPhone sees "lidar" and plays cleanly; volume both ways (its slider moves
  the Echo, the Echo's buttons move its slider); `Pause` over D-Bus pauses
  the iPhone. shairport-sync takes 14 MB of memory and about 2% of the CPU
  while it plays (`lidar-dsp` 4%). Not yet on hardware: shairport-sync as
  its own user, the hooks through the FIFO, the sender's mute, a change
  sent when play starts again.

## Sound display

With the `visualizer` extra, the LED ring shows what the speaker plays
(`lidar-viz`). It listens to the AFE's loopback of the DAC input
(`hw:amazonlidar,2`), so every source counts: Bluetooth, AirPlay, the web
player, system sounds. 40 frames per second.

The loopback is taken after the speaker tuning and before the codec: with
`dsp`, `lidar-dsp` has already applied the system volume (up to the cap);
on the direct path the codec applies it afterwards. `lidar-viz` adds what
is missing from `/run/lidar-volume.state`, so both paths look the same.

- `level` (default) shows the last 43 ms against a reference that follows
  the loudest recent level and sinks 6 dB in 4 s: at the reference the arc
  is full, 18 dB below it dark. Music after the speaker tuning's
  compressor varies only a few dB around its average, so a fixed scale
  barely moved; this way every beat shows, at any volume. The arc rises
  within a few frames and falls back over about 0.3 s, so it swings with
  the beat rather than flickering. Each frame first reads whatever audio
  piled up, so the display is never behind.
- `spectrum` runs a 2048-point FFT and measures each band against its own
  reference level, which follows the loudest recent level and halves in
  4 s, so it looks the same at any volume.
- The ring service's own displays win: while `lidar-ring` shows the privacy
  red, the volume arc, pairing or the wake overlay it holds `/run/lidar-ring.busy`, and
  `lidar-viz` keeps off the ring. Brightness follows the light sensor as the
  rest of the ring (`/run/lidar-ring.level`).
- Dark while the speaker is muted, at volume 0, and while nothing plays
  (silence is judged before the volume). Dark too while one of our own
  sounds plays (volume tone, Bluetooth sounds, the wake chime, a ringing timer or alarm):
  whatever plays one writes the time it ends, in seconds since boot, to
  `/run/lidar-viz.quiet` (the later end wins).
- Verified on hardware: both styles with music over Bluetooth, the volume
  arc, mute, privacy red and pairing taking the ring and handing it back.

## Line-in

The 3.5 mm jack also works as a line input, as on stock: the speaker's
codec (TLV320AIC32x4) digitizes it. Record from `lidar_linein` (48 kHz,
stereo, shared like the microphones), for example
`arecord -D plug:lidar_linein -f S16_LE -r 48000 -c 2 in.wav`; the raw
device is `hw:amazonlidar,3`.

With the `aux` service (core, on by default), `lidar-aux` plays the line
input on the speaker, into `lidar_speaker` like Bluetooth: at the system
volume, through the speaker tuning, mixed with other sounds. The phone's
or TV's volume sets the level, the Echo's volume works on top. `aux mode`
picks how (the service switch stays the way to turn it off):

- `auto` (default), for a phone or a music player: a gate on the level
  above 300 Hz (the hum of a connected jack lies mostly below) decides:
  300 ms above -50 dBFS starts playback, 10 s below -58 dBFS stops it.
  Measured over the full band at the PGA gain below: music from a phone at
  50-70 % arrives at -14 to -20 dBFS, a connected but paused phone hums at
  -65 to -73 dBFS, an empty jack reads -71 to -78 dBFS. Playback starts
  with the last 320 ms, so the start of the music is not cut, and stays that
  far behind; it fades in and out and closes the speaker device when it
  stops. Verified on hardware: music at -25 dBFS (phone and Echo at 30 %)
  opens it, 304 ms behind; it closes 10 s after the music; the idle input
  reads -83 to -89 dBFS.
- `tv`, for a TV, where the sound must keep up with the picture: no gate,
  the input plays all the time (silence included, so the amplifier stays
  on), with 24 ms in the speaker's buffer, the least that plays without
  gaps on both speaker paths. `lidar-aux` runs with real-time priority. From
  the jack to the speaker that is about 26 ms on the plain path and about
  76 ms with the speaker tuning (see above). After an underrun it starts
  again 24 ms behind the input, faded in. Not yet measured on hardware.

`lidar-feature set aux mode tv` applies at once (init restarts `lidar-aux`
in the new mode). `lidar-aux -v` shows the input level, the state and the
latency once a second.

`speaker channel` picks what the speaker plays of a stereo stream, from
every source (aux, Bluetooth, the web player, system sounds): `stereo`
(default) mixes both channels, as one speaker has to; `left` or `right`
plays only that channel, on woofer and tweeter alike. `speaker output` is
the `Output Route` control: `speaker`, or `jack` for the 3.5 mm jack as a
line output. Both apply at once and again at boot (`lidar-feature apply`
sets the card's `Speaker Channel` and `Output Route` controls). The codec
picks the channel in front of its crossover filters (its DAC data path),
so the plain path and the tuned one follow the same control, and
`lidar-dsp` makes the same mix itself, so the reference the wake word's
echo canceller hears is what the speaker plays. The jack always gets plain
stereo.

One Echo cannot play its speaker and its jack at once: the codec has one
stereo DAC, and the speaker needs both of its channels (left for the
woofer, right for the tweeter, through the crossover in the DAC), while the
jack hangs off the same DAC through the headphone drivers. The output route
switches between them, and with `jack` the jack is no longer an input, so
the aux input is off (it records silence).

A stereo pair for a TV: split the TV's analogue line output (or headphone
output at a fixed level) with a 3.5 mm Y cable into the jacks of two
Echos, and set on both `aux mode tv` and the same `dsp` service state
(the tuning changes the latency), on one `speaker channel left`, on the
other `speaker channel right`. Both run on the same input, so they stay
together: on the plain path within about a millisecond, with the tuning
within the 8 ms steps of `snd-aloop`. The TV's volume sets the level, so
the two Echo volumes should match. 26 ms (76 ms with the tuning) of audio
delay is well below what viewers notice: by ITU-R BT.1359, sound that
lags the picture by up to about 125 ms is not detected, and a TV that
delays its picture for its own processing takes up part of it.

- The jack is an input only while the `Output Route` control is `Speaker`.
  With `Line Out` it is the output and a recording is silent. While a
  recording runs, the jack is switched over to the codec's inputs and
  connected, as on stock, and disconnected again when it ends; nothing
  needs to be set for that.
- The level: `PGA Level Volume` 24 (12 dB, 6 dB more than stock), the ADC unmuted.
  `PGA Level Volume` (0 to 47.5 dB) and `ADC Level Volume` (-12 to +20 dB)
  change it.
- The line input shares the codec's connection with the speaker and so its
  sample width: 16 bit, 32 bit with the speaker tuning. `lidar_linein` is
  set up for the one in use. A raw `hw:amazonlidar,3` recording in the
  other width fails while the speaker is open, and while it runs the
  speaker may fail to start.
