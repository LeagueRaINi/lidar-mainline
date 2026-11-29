// SPDX-License-Identifier: GPL-2.0-only
/*
 * lidar-aux: plays the 3.5 mm line input on the speaker (aux service).
 *
 * Listens to the line input all the time (lidar_linein through a plug, 48
 * kHz stereo, 10 ms periods) and plays it into lidar_speaker while music
 * arrives there, as the aux input of a speaker does: at the system volume,
 * through the speaker tuning, mixed with other sounds. The phone's volume
 * sets the level, the Echo's volume works on top.
 *
 * A gate on the level of 100 ms windows decides: both channels, above 300
 * Hz (a 2nd-order high-pass, for the gate only), so the hum of a connected
 * jack, mostly below 300 Hz, counts for little. Measured on the device, the
 * full band at the driver's PGA gain of 12 dB: music from a phone at 50-70
 * % volume -14 to -20 dBFS, the jack connected to a paused phone -65 to
 * -73 dBFS (hum), nothing plugged in -71 to -78 dBFS.
 *
 *   open   3 windows in a row (300 ms) above -50 dBFS: 15 dB over the
 *          loudest hum even without the high-pass, so a connected but
 *          paused phone never opens it, and still far below music at a low
 *          phone volume (music loses a few dB in the high-pass, hum much
 *          more). The click of a plug going in is shorter than 300 ms.
 *   close  10 s in a row below -58 dBFS: 7 dB over the loudest hum without
 *          the high-pass, so it closes when the music stops, also if
 *          playback raises the hum; below quiet passages, and the gaps
 *          between songs are shorter than 10 s.
 *
 * The gate takes 300 ms to open, so the last 320 ms are kept and playback
 * starts with them: the start of the music is not cut. That is the latency
 * from then on, up to 80 ms of it in the speaker's buffer. The line input
 * and the speaker run on the codec's clock, so it does not drift; should it
 * grow 100 ms beyond that (the speaker stalled), the backlog is dropped. The
 * sound fades in over 10 ms when the gate opens and out over 20 ms when it
 * closes; then the speaker device is closed, so dmix and the amplifier can
 * idle (the volume service's keep-alive, if on, holds the output open
 * anyway).
 *
 * TV mode (-m tv, for a TV's line output, where the picture must not run
 * ahead of the sound): no gate and no pre-roll. The input plays all the
 * time, silence included, with 24 ms in the speaker's buffer, the least
 * that holds without gaps on both speaker paths: lidar-aux tops the buffer
 * up once per 10 ms capture period, and with the speaker tuning dmix feeds
 * snd-aloop, whose position moves in steps of lidar-dsp's 8 ms periods, so
 * up to 18 ms can go between two top-ups (10 ms plus one step); 24 ms
 * leaves 6 ms to spare. lidar-aux runs SCHED_FIFO (below lidar-dsp) so it
 * is not held up by other work. From the line input to the speaker that is
 * about 26 ms on the plain path (24 ms plus the ADC and DAC filters and
 * the transfers). The speaker tuning adds about 50 ms: 8 ms for the step
 * through snd-aloop, 18 ms of look-ahead in its compressor and limiter, and
 * 24 ms of lidar-dsp's own output buffer (3 of its 8 ms periods ahead),
 * about 76 ms in all. Should the speaker run dry (an xrun), playback starts
 * again 24 ms behind the input, faded in; should it fall 20 ms behind, the
 * backlog is dropped. Two devices with the same settings play the same
 * input within about a millisecond of each other on the plain path; with
 * the tuning the snd-aloop step can put up to 8 ms between them.
 *
 * While the capture runs the driver keeps the jack connected as an input.
 * With the Output Route control at Line Out the jack is the output and the
 * capture is silent: nothing plays.
 *
 * Usage: lidar-aux [-v] [-m auto|tv] [-i capture-device] [-o playback-device]
 *   -v  the gate's level (above 300 Hz) and state on stderr, once a second
 *   -m  auto (default): play while music arrives; tv: always, low latency
 */
#include <alsa/asoundlib.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <sched.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#define RATE		48000
#define PERIOD		480		/* 10 ms */
#define WIN		4800		/* 100 ms gate windows */
#define OPEN_DB		-50.0f
#define OPEN_WINS	3		/* 300 ms */
#define CLOSE_DB	-58.0f
#define CLOSE_WINS	100		/* 10 s */
#define PREROLL		(OPEN_WINS * WIN + 2 * PERIOD)	/* 320 ms: the latency */
#define SLACK		4800		/* 100 ms over it before the backlog is dropped */
#define PLAY_FILL	3840		/* 80 ms in the speaker's buffer */
#define TV_FILL		1152		/* TV mode: 24 ms, the whole latency */
#define TV_SLACK	960		/* 20 ms */
#define FADE_IN		480		/* 10 ms */
#define FADE_OUT	960		/* 20 ms */
#define RING		RATE		/* 1 s of history */
#define CHUNK		960
#define BACKOFF_MAX	30		/* s between attempts to open a device */
#define DC_POLE		0.999f		/* DC blocker: -3 dB at about 8 Hz */
#define GATE_HZ		300.0f		/* the gate's high-pass */

static volatile sig_atomic_t quit;
static int kmsg = -1, verbose, tv;

/* the line input, DC removed: wpos frames captured, rpos frames played */
static int16_t ring[RING * 2];
static uint64_t wpos, rpos;
/* frames from capture to the speaker, and how far beyond before a drop */
static snd_pcm_sframes_t latency = PREROLL, slack = SLACK;
static const char *play_dev = "lidar_speaker";
static snd_pcm_t *play;
static snd_pcm_sframes_t play_fill;
static float gain, gain_step;	/* gain_step per frame: > 0 fading in, < 0 out */
static int closing, closing_ticks;

/* Butterworth high-pass (RBJ biquad), transposed direct form II */
struct hp { float b0, b1, b2, a1, a2, s1[2], s2[2]; };

static void hp_init(struct hp *f, float hz)
{
	float w = 2 * (float)M_PI * hz / RATE, cw = cosf(w), alpha = sinf(w) / sqrtf(2), a0 = 1 + alpha;

	f->b0 = (1 + cw) / 2 / a0;
	f->b1 = -(1 + cw) / a0;
	f->b2 = f->b0;
	f->a1 = -2 * cw / a0;
	f->a2 = (1 - alpha) / a0;
	f->s1[0] = f->s1[1] = f->s2[0] = f->s2[1] = 0;
}

static float hp_run(struct hp *f, int c, float x)
{
	float y = f->b0 * x + f->s1[c];

	f->s1[c] = f->b1 * x - f->a1 * y + f->s2[c];
	f->s2[c] = f->b2 * x - f->a2 * y;
	return y;
}

static void say(const char *fmt, ...)
{
	char buf[200];
	va_list ap;
	int n = snprintf(buf, sizeof(buf), "lidar-aux: ");

	va_start(ap, fmt);
	n += vsnprintf(buf + n, sizeof(buf) - n, fmt, ap);
	va_end(ap);
	if (n >= (int)sizeof(buf))
		n = sizeof(buf) - 1;
	if (write(kmsg >= 0 ? kmsg : 2, buf, n) < 0) {
		/* nowhere else to report it */
	}
}

static float clampf(float v, float lo, float hi) { return v < lo ? lo : v > hi ? hi : v; }

/* S16_LE stereo at RATE, period and buffer as near as the device allows */
static int setup(snd_pcm_t *pcm, snd_pcm_uframes_t period, snd_pcm_uframes_t buffer)
{
	snd_pcm_hw_params_t *hw;
	int err;

	snd_pcm_hw_params_alloca(&hw);
	if ((err = snd_pcm_hw_params_any(pcm, hw)) < 0 ||
	    (err = snd_pcm_hw_params_set_access(pcm, hw, SND_PCM_ACCESS_RW_INTERLEAVED)) < 0 ||
	    (err = snd_pcm_hw_params_set_format(pcm, hw, SND_PCM_FORMAT_S16_LE)) < 0 ||
	    (err = snd_pcm_hw_params_set_channels(pcm, hw, 2)) < 0 ||
	    (err = snd_pcm_hw_params_set_rate(pcm, hw, RATE, 0)) < 0 ||
	    (err = snd_pcm_hw_params_set_period_size_near(pcm, hw, &period, NULL)) < 0 ||
	    (err = snd_pcm_hw_params_set_buffer_size_near(pcm, hw, &buffer)) < 0)
		return err;
	/* the default software parameters start a stream with its first
	 * frame and stop it on an xrun */
	return snd_pcm_hw_params(pcm, hw);
}

static snd_pcm_t *pcm_open(const char *dev, snd_pcm_stream_t stream, int mode,
			   snd_pcm_uframes_t period, snd_pcm_uframes_t buffer, int *err)
{
	snd_pcm_t *pcm;

	*err = snd_pcm_open(&pcm, dev, stream, mode);
	if (*err < 0)
		return NULL;
	*err = setup(pcm, period, buffer);
	if (*err < 0) {
		snd_pcm_close(pcm);
		return NULL;
	}
	return pcm;
}

/* ---- playback ---- */

static void play_close(void)
{
	snd_pcm_drop(play);
	snd_pcm_close(play);
	play = NULL;
	closing = 0;
}

static int play_open(void)
{
	snd_pcm_uframes_t buffer, period;
	int err;

	play = pcm_open(play_dev, SND_PCM_STREAM_PLAYBACK, SND_PCM_NONBLOCK, 1024, 8192, &err);
	if (!play)
		return err;
	snd_pcm_get_params(play, &buffer, &period);
	play_fill = tv ? TV_FILL : PLAY_FILL;
	if (play_fill > (snd_pcm_sframes_t)(buffer - period))
		play_fill = buffer - period;
	rpos = wpos - (wpos < (uint64_t)latency ? wpos : (uint64_t)latency);
	gain = 0;
	gain_step = 1.0f / FADE_IN;
	closing = 0;
	return 0;
}

/* TV mode after an xrun: again the latency behind the input, faded in */
static void play_rewind(void)
{
	if (!tv || gain_step < 0)
		return;
	rpos = wpos - (wpos < (uint64_t)latency ? wpos : (uint64_t)latency);
	gain = 0;
	gain_step = 1.0f / FADE_IN;
	if (verbose)
		fprintf(stderr, "lidar-aux: underrun, playing again %d ms behind\n",
			(int)(latency * 1000 / RATE));
}

/*
 * Keeps play_fill frames in the speaker's buffer, from the history; flush:
 * the fade-out only, before the stream is drained. Once faded out, the
 * stream plays to its end and is closed.
 */
static void pump(int flush)
{
	static int16_t tmp[CHUNK * 2];
	snd_pcm_sframes_t delay, want;
	int err = snd_pcm_delay(play, &delay);

	if (closing) {
		/* played out: the stream ran dry (-EPIPE) */
		if (err < 0 || delay <= 0 || ++closing_ticks > 50)
			play_close();
		return;
	}
	if (err < 0) {
		if (verbose)
			fprintf(stderr, "lidar-aux: playback %s\n", snd_strerror(err));
		if (snd_pcm_recover(play, err, 1) < 0) {
			say("%s: %s\n", play_dev, snd_strerror(err));
			play_close();
			return;
		}
		delay = 0;
		play_rewind();
	}
	if (delay < 0)
		delay = 0;
	if (wpos - rpos + delay > (uint64_t)(latency + slack)) {
		rpos = wpos - (delay < latency ? latency - delay : 0);
		if (gain_step > 0)
			gain = 0;
		if (verbose)
			fprintf(stderr, "lidar-aux: behind, dropped the backlog\n");
	}
	want = flush ? FADE_OUT : play_fill - delay;
	if (want > (snd_pcm_sframes_t)(wpos - rpos))
		want = wpos - rpos;
	while (want > 0) {
		int i = rpos % RING, k = want;
		snd_pcm_sframes_t w;
		float g = gain;

		if (k > CHUNK)
			k = CHUNK;
		if (k > RING - i)
			k = RING - i;
		for (int j = 0; j < k; j++) {
			g = clampf(g + gain_step, 0, 1);
			tmp[2 * j] = (int16_t)lrintf(ring[2 * (i + j)] * g);
			tmp[2 * j + 1] = (int16_t)lrintf(ring[2 * (i + j) + 1] * g);
		}
		w = snd_pcm_writei(play, tmp, k);
		if (w == -EAGAIN)
			break;
		if (w < 0) {
			if (snd_pcm_recover(play, (int)w, 1) < 0) {
				say("%s: %s\n", play_dev, snd_strerror((int)w));
				play_close();
				return;
			}
			play_rewind();
			break;
		}
		/* the ramp is linear: where it is after the w frames written */
		gain = clampf(gain + gain_step * w, 0, 1);
		rpos += w;
		want -= w;
		if (w < k)
			break;
	}
	if (gain_step < 0 && gain <= 0) {
		closing = 1;
		closing_ticks = 0;
	}
}

/* fade out what plays, let it play to its end and close */
static void play_stop(void)
{
	if (!play)
		return;
	if (!closing) {
		gain_step = -1.0f / FADE_OUT;
		pump(1);
	}
	if (play) {
		snd_pcm_nonblock(play, 0);
		snd_pcm_drain(play);
		snd_pcm_close(play);
		play = NULL;
		closing = 0;
	}
}

static void on_signal(int sig) { (void)sig; quit = 1; }

int main(int argc, char **argv)
{
	const char *cap_dev = "plug:lidar_linein";
	int opt;

	while ((opt = getopt(argc, argv, "vm:i:o:")) != -1) {
		switch (opt) {
		case 'v': verbose = 1; break;
		case 'm':
			if (strcmp(optarg, "auto") && strcmp(optarg, "tv"))
				goto usage;
			tv = !strcmp(optarg, "tv");
			break;
		case 'i': cap_dev = optarg; break;
		case 'o': play_dev = optarg; break;
		default:
			goto usage;
		}
	}
	kmsg = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
	signal(SIGTERM, on_signal);
	signal(SIGINT, on_signal);
	if (tv) {
		/* below lidar-dsp (50), which it feeds */
		struct sched_param sp = { .sched_priority = 45 };

		latency = TV_FILL;
		slack = TV_SLACK;
		mlockall(MCL_CURRENT | MCL_FUTURE);
		if (sched_setscheduler(0, SCHED_FIFO, &sp) < 0)
			say("no SCHED_FIFO, TV mode may have gaps\n");
	}

	static int16_t buf[PERIOD * 2];
	snd_pcm_t *cap = NULL;
	int backoff = 1, said = 0, stalls = 0;
	int above = 0, below = 0, play_wait = 0, play_backoff = 1, play_said = 0;
	int win_n = 0, v_wins = 0;
	double sumsq = 0, v_sum = 0;
	float dc_x[2] = { 0 }, dc_y[2] = { 0 }, v_max = -120;
	struct hp gate_hp;

	while (!quit) {
		if (!cap) {
			int err;

			cap = pcm_open(cap_dev, SND_PCM_STREAM_CAPTURE, 0, PERIOD, 8 * PERIOD, &err);
			if (!cap) {
				if (!said)
					say("%s: %s, retrying\n", cap_dev, snd_strerror(err));
				said = 1;
				sleep(backoff);
				backoff = backoff * 2 > BACKOFF_MAX ? BACKOFF_MAX : backoff * 2;
				continue;
			}
			dc_x[0] = dc_x[1] = dc_y[0] = dc_y[1] = 0;
			hp_init(&gate_hp, GATE_HZ);
			sumsq = 0;
			win_n = above = below = stalls = 0;
		}
		/* a capture stream starts with its first read, and this waits
		 * before reading: start it (after opening, after a recovery) */
		if (snd_pcm_state(cap) == SND_PCM_STATE_PREPARED)
			snd_pcm_start(cap);
		int w = snd_pcm_wait(cap, 1000);
		if (w == 0 && ++stalls < 3)
			continue;
		/* no data for 3 s: the device is gone or stuck */
		snd_pcm_sframes_t n = w > 0 ? snd_pcm_readi(cap, buf, PERIOD) : w < 0 ? w : -EIO;
		if (n == 0 || n == -EAGAIN)
			continue;
		if (n < 0) {
			if (n != -EIO && snd_pcm_recover(cap, (int)n, 1) == 0) {
				if (verbose)
					fprintf(stderr, "lidar-aux: capture %s\n", snd_strerror((int)n));
				continue;
			}
			say("%s: %s, opening it again\n", cap_dev, snd_strerror((int)n));
			snd_pcm_close(cap);
			cap = NULL;
			play_stop();
			sleep(backoff);
			backoff = backoff * 2 > BACKOFF_MAX ? BACKOFF_MAX : backoff * 2;
			continue;
		}
		stalls = 0;
		backoff = 1;
		said = 0;

		/* into the history, DC removed; the gate's level, above 300 Hz */
		for (int i = 0, r = wpos % RING; i < n; i++) {
			for (int c = 0; c < 2; c++) {
				float x = buf[2 * i + c], y = x - dc_x[c] + DC_POLE * dc_y[c];
				float h = hp_run(&gate_hp, c, y);

				dc_x[c] = x;
				dc_y[c] = y;
				sumsq += h * h;
				ring[2 * r + c] = (int16_t)lrintf(clampf(y, -32768, 32767));
			}
			if (++r == RING)
				r = 0;
		}
		wpos += n;
		win_n += n;

		if (win_n >= WIN) {
			float db = 10 * log10f(fmaxf((float)(sumsq / (2.0 * win_n) / (32768.0 * 32768.0)), 1e-12f));

			sumsq = 0;
			win_n = 0;
			above = db > OPEN_DB ? above + 1 : 0;
			below = db < CLOSE_DB ? below + 1 : 0;
			if (!play) {
				if ((tv || above >= OPEN_WINS) && --play_wait <= 0) {
					int err = play_open();

					if (err < 0) {
						if (!play_said)
							say("%s: %s, retrying\n", play_dev, snd_strerror(err));
						play_said = 1;
						play_wait = play_backoff * 10;	/* windows */
						play_backoff = play_backoff * 2 > BACKOFF_MAX ?
							       BACKOFF_MAX : play_backoff * 2;
					} else {
						play_said = 0;
						play_wait = 0;
						play_backoff = 1;
						say(tv ? "TV mode, playing the line input\n" :
						    "music on the line input, playing\n");
					}
				}
			} else if (!tv && gain_step > 0 && below >= CLOSE_WINS) {
				gain_step = -1.0f / FADE_OUT;
				say("line input silent for 10 s, stopping\n");
			}
			if (verbose) {
				v_sum += db;
				if (db > v_max)
					v_max = db;
				if (++v_wins == 10) {
					fprintf(stderr, "lidar-aux: %6.1f dBFS (loudest 100 ms %6.1f), %s",
						v_sum / v_wins, v_max,
						!play ? "idle" : closing ? "closing" :
						gain_step < 0 ? "fading out" : "playing");
					if (play && !closing) {
						snd_pcm_sframes_t d;

						if (snd_pcm_delay(play, &d) < 0 || d < 0)
							d = 0;
						fprintf(stderr, ", latency %d ms",
							(int)((wpos - rpos + d) * 1000 / RATE));
					}
					fputc('\n', stderr);
					v_wins = 0;
					v_sum = 0;
					v_max = -120;
				}
			}
		}
		if (play)
			pump(0);
	}
	play_stop();
	if (cap)
		snd_pcm_close(cap);
	return 0;
usage:
	fprintf(stderr, "usage: lidar-aux [-v] [-m auto|tv] [-i capture-device] [-o playback-device]\n");
	return 2;
}
