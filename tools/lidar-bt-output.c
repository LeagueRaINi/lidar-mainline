// SPDX-License-Identifier: GPL-2.0-only
/*
 * LIDAR Bluetooth playback worker.
 *
 * Receives stereo PCM before speaker attenuation from lidar-dsp.
 * Independent Bluetooth volume and mute are owned by BlueALSA.
 * Bluetooth transport failures must never stall the codec clock.
 */

#include <alsa/asoundlib.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <errno.h>
#include <unistd.h>

#define RATE        48000
#define FRAME       384
#define BT_SOCKET   "/run/lidar-bt-output.sock"
#define BT_TARGET   "/run/lidar-bt-output.target"

static volatile sig_atomic_t stop;

static void on_signal(int sig)
{
	(void)sig;
	stop = 1;
}

static int valid_mac(const char *s)
{
	if (strlen(s) != 17)
		return 0;

	for (int i = 0; i < 17; i++) {
		if (i % 3 == 2) {
			if (s[i] != ':')
				return 0;
		} else if (!isxdigit((unsigned char)s[i])) {
			return 0;
		}
	}
	return 1;
}

static int selected(const char *mac)
{
	char target[32];
	FILE *f = fopen(BT_TARGET, "r");

	if (!f)
		return 0;

	int ok = fgets(target, sizeof(target), f) != NULL;
	fclose(f);

	if (!ok)
		return 0;

	target[strcspn(target, "\r\n")] = 0;
	return strcasecmp(target, mac) == 0;
}

static snd_pcm_t *open_pcm(const char *mac)
{
	char device[128];
	snd_pcm_t *pcm = NULL;
	int err;

	snprintf(device, sizeof(device),
		 "bluealsa:DEV=%s,PROFILE=a2dp", mac);

	err = snd_pcm_open(&pcm, device,
			   SND_PCM_STREAM_PLAYBACK,
			   SND_PCM_NONBLOCK);
	if (err < 0)
		goto fail;

	err = snd_pcm_set_params(pcm,
				 SND_PCM_FORMAT_S16_LE,
				 SND_PCM_ACCESS_RW_INTERLEAVED,
				 2, RATE, 1, 120000);
	if (err < 0)
		goto fail;

	fprintf(stderr, "lidar-bt-output: opened %s\n", device);
	return pcm;

fail:
	fprintf(stderr, "lidar-bt-output: %s: %s\n",
		device, snd_strerror(err));
	if (pcm)
		snd_pcm_close(pcm);
	return NULL;
}

static int open_socket(void)
{
	struct sockaddr_un addr = {
		.sun_family = AF_UNIX,
		.sun_path = BT_SOCKET,
	};

	int fd = socket(AF_UNIX,
			SOCK_DGRAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
	if (fd < 0)
		return -1;

	unlink(BT_SOCKET);
	umask(077);

	if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
		close(fd);
		return -1;
	}

	return fd;
}

int main(int argc, char **argv)
{
	snd_pcm_t *pcm = NULL;
	int fd = -1;
	int16_t samples[2 * FRAME];
	unsigned long packets = 0, dropped = 0, xruns = 0;

	if (argc != 2 || !valid_mac(argv[1])) {
		fprintf(stderr,
			"usage: lidar-bt-output MAC\n");
		return 2;
	}

	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);
	signal(SIGPIPE, SIG_IGN);

	if (!selected(argv[1])) {
		fprintf(stderr,
			"lidar-bt-output: target not selected\n");
		return 1;
	}

	pcm = open_pcm(argv[1]);
	if (!pcm)
		return 1;

	fd = open_socket();
	if (fd < 0) {
		perror("lidar-bt-output: socket");
		snd_pcm_close(pcm);
		return 1;
	}

	fprintf(stderr, "lidar-bt-output: receiving PCM\n");

	while (!stop && selected(argv[1])) {
		struct pollfd pfd = {
			.fd = fd,
			.events = POLLIN,
		};

		int ret = poll(&pfd, 1, 100);

		if (ret < 0) {
			if (errno == EINTR)
				continue;
			break;
		}

		if (!ret)
			continue;

		ssize_t bytes = recv(fd, samples,
				     sizeof(samples), MSG_TRUNC);

		if (bytes != sizeof(samples))
			continue;

		packets++;

		snd_pcm_uframes_t done = 0;

		while (done < FRAME && !stop) {
			snd_pcm_sframes_t n;

			n = snd_pcm_writei(pcm,
					   samples + 2 * done,
					   FRAME - done);

			if (n > 0) {
				done += n;
				continue;
			}

			if (n == -EINTR)
				continue;

			if (n == -EAGAIN || n == 0) {
				dropped++;
				break;
			}

			if (n == -EPIPE) {
				xruns++;
				if (snd_pcm_prepare(pcm) < 0)
					goto out;
				break;
			}

			fprintf(stderr,
				"lidar-bt-output: playback: %s\n",
				snd_strerror(n));
			goto out;
		}

		if (packets % 1250 == 0)
			fprintf(stderr,
				"lidar-bt-output: packets=%lu dropped=%lu xruns=%lu\n",
				packets, dropped, xruns);
	}

out:
	fprintf(stderr,
		"lidar-bt-output: stopped packets=%lu dropped=%lu xruns=%lu\n",
		packets, dropped, xruns);

	unlink(BT_SOCKET);
	close(fd);
	snd_pcm_drop(pcm);
	snd_pcm_close(pcm);

	return 0;
}
