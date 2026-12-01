// SPDX-License-Identifier: GPL-2.0-only
/*
 * lidar-fetch: one HTTPS GET with a verified certificate, body to standard
 * output. BusyBox wget does not check certificates, which is fine for files
 * whose checksum the image already knows (lidar-models) but not for an
 * update, where the checksum itself comes from the network.
 *
 * Usage: lidar-fetch [-l] [-p <file>] [-m <bytes>] https://host/path
 *   -l  do not follow a redirect: print where it points and exit
 *   -p  progress: "<received> <total>" in <file>, rewritten about once a
 *       second (total 0 if the server does not say)
 *   -m  give up on a body larger than this (default: no limit)
 *
 * Redirects are followed (5 at most, HTTPS only). Exit status 0 only if the
 * whole body arrived: 1 network or TLS error, 2 usage, 3 HTTP status other
 * than 200, 4 too large or cut short.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <netdb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>
#include <openssl/err.h>
#include <openssl/ssl.h>

#define CA_BUNDLE "/etc/ssl/certs/ca-certificates.crt"
#define TIMEOUT_S 30
#define MAX_REDIRECTS 5
#define HDR_MAX 16384

static const char *progress_file;
static long long max_bytes = -1;

static void die(int rc, const char *fmt, const char *a)
{
	fputs("lidar-fetch: ", stderr);
	fprintf(stderr, fmt, a);
	fputc('\n', stderr);
	exit(rc);
}

static void progress(long long got, long long total, int force)
{
	static time_t last;
	char tmp[512];
	time_t now;
	FILE *f;

	if (!progress_file)
		return;
	now = time(NULL);
	if (!force && now == last)
		return;
	last = now;
	snprintf(tmp, sizeof(tmp), "%s.tmp", progress_file);
	f = fopen(tmp, "w");
	if (!f)
		return;
	fprintf(f, "%lld %lld\n", got, total);
	fclose(f);
	rename(tmp, progress_file);
}

static int tcp_connect(const char *host, const char *port)
{
	struct addrinfo hints = { .ai_socktype = SOCK_STREAM }, *res, *ai;
	struct timeval tv = { .tv_sec = TIMEOUT_S };
	int fd = -1;

	if (getaddrinfo(host, port, &hints, &res))
		die(1, "cannot resolve %s", host);
	for (ai = res; ai; ai = ai->ai_next) {
		fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
		if (fd < 0)
			continue;
		setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
		setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
		if (!connect(fd, ai->ai_addr, ai->ai_addrlen))
			break;
		close(fd);
		fd = -1;
	}
	freeaddrinfo(res);
	if (fd < 0)
		die(1, "cannot connect to %s", host);
	return fd;
}

/* buffered reader on the TLS connection */
static SSL *ssl;
static unsigned char buf[65536];
static int buf_len, buf_pos;

static int fill(void)
{
	int n = SSL_read(ssl, buf, sizeof(buf));

	buf_pos = 0;
	buf_len = n > 0 ? n : 0;
	return buf_len;
}

static int get_byte(void)
{
	if (buf_pos >= buf_len && !fill())
		return -1;
	return buf[buf_pos++];
}

/* one header line without its line end; -1 at the end of the stream */
static int get_line(char *line, int size)
{
	int n = 0, c;

	while ((c = get_byte()) >= 0) {
		if (c == '\n') {
			if (n && line[n - 1] == '\r')
				n--;
			line[n] = 0;
			return n;
		}
		if (n < size - 1)
			line[n++] = c;
	}
	return -1;
}

static long long written;

/* up to n body bytes to standard output; returns what was there */
static long long copy(long long n, long long total)
{
	long long done = 0;

	while (n < 0 || done < n) {
		int have, w;

		if (buf_pos >= buf_len && !fill())
			break;
		have = buf_len - buf_pos;
		if (n >= 0 && have > n - done)
			have = n - done;
		if (max_bytes >= 0 && written + have > max_bytes)
			die(4, "%s", "the file is larger than allowed");
		for (w = 0; w < have;) {
			ssize_t r = write(1, buf + buf_pos + w, have - w);

			if (r < 0) {
				if (errno == EINTR)
					continue;
				die(1, "cannot write: %s", strerror(errno));
			}
			w += r;
		}
		buf_pos += have;
		done += have;
		written += have;
		progress(written, total, 0);
	}
	return done;
}

#define URL_MAX 8192	/* a release download redirects to a signed URL of about 2 KB */

/* https://host[:port]/path -> host, port, path; 0 if it is not that */
static int split_url(const char *url, char *host, int hsize, char *port, char *path, int psize)
{
	const char *p, *slash, *colon;
	int n;

	if (strncmp(url, "https://", 8))
		return 0;
	p = url + 8;
	slash = strchr(p, '/');
	n = slash ? slash - p : (int)strlen(p);
	if (n <= 0 || n >= hsize || memchr(p, '@', n))
		return 0;
	memcpy(host, p, n);
	host[n] = 0;
	strcpy(port, "443");
	colon = strchr(host, ':');
	if (colon) {
		if (strlen(colon + 1) > 5 || !colon[1])
			return 0;
		strcpy(port, colon + 1);
		host[colon - host] = 0;
	}
	if (snprintf(path, psize, "%s", slash ? slash : "/") >= psize)
		return 0;
	/* nothing that could end the request line early */
	for (p = path; *p; p++)
		if ((unsigned char)*p <= ' ' || *p == 0x7f)
			return 0;
	return 1;
}

int main(int argc, char **argv)
{
	static char url[URL_MAX], host[512], port[8], path[URL_MAX], line[HDR_MAX], req[URL_MAX + 1024];
	static char location[URL_MAX], next[URL_MAX];
	int opt, locate = 0, hop;
	SSL_CTX *ctx;

	while ((opt = getopt(argc, argv, "lp:m:")) != -1) {
		switch (opt) {
		case 'l': locate = 1; break;
		case 'p': progress_file = optarg; break;
		case 'm': max_bytes = atoll(optarg); break;
		default: return 2;
		}
	}
	if (optind + 1 != argc || strlen(argv[optind]) >= sizeof(url)) {
		fputs("usage: lidar-fetch [-l] [-p <file>] [-m <bytes>] https://host/path\n", stderr);
		return 2;
	}
	strcpy(url, argv[optind]);

	ctx = SSL_CTX_new(TLS_client_method());
	if (!ctx)
		die(1, "%s", "no TLS context");
	SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION);
	SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
	if (SSL_CTX_load_verify_locations(ctx, CA_BUNDLE, NULL) != 1)
		die(1, "%s: no CA certificates", CA_BUNDLE);

	for (hop = 0; hop <= MAX_REDIRECTS; hop++) {
		long long length = -1, got;
		int fd, status, chunked = 0;

		location[0] = 0;
		if (!split_url(url, host, sizeof(host), port, path, sizeof(path))) {
			url[100] = 0;	/* not all of a signed URL into a log */
			die(2, "not an https URL: %s", url);
		}
		fd = tcp_connect(host, port);
		ssl = SSL_new(ctx);
		if (!ssl || !SSL_set_fd(ssl, fd) || !SSL_set_tlsext_host_name(ssl, host) ||
		    !SSL_set1_host(ssl, host))
			die(1, "%s", "no TLS session");
		if (SSL_connect(ssl) != 1) {
			long v = SSL_get_verify_result(ssl);

			if (v != X509_V_OK)
				die(1, "certificate: %s", X509_verify_cert_error_string(v));
			die(1, "TLS handshake with %s failed", host);
		}
		snprintf(req, sizeof(req),
			 "GET %s HTTP/1.1\r\nHost: %s\r\nUser-Agent: lidar-fetch\r\n"
			 "Accept: */*\r\nConnection: close\r\n\r\n", path, host);
		if (SSL_write(ssl, req, strlen(req)) <= 0)
			die(1, "cannot send the request to %s", host);
		buf_len = buf_pos = 0;
		if (get_line(line, sizeof(line)) < 0 || sscanf(line, "HTTP/1.%*d %d", &status) != 1)
			die(1, "no HTTP answer from %s", host);
		for (;;) {
			int n = get_line(line, sizeof(line));

			if (n < 0)
				die(1, "answer from %s cut short", host);
			if (!n)
				break;
			if (!strncasecmp(line, "Content-Length:", 15))
				length = atoll(line + 15);
			else if (!strncasecmp(line, "Transfer-Encoding:", 18) && strcasestr(line + 18, "chunked"))
				chunked = 1;
			else if (!strncasecmp(line, "Location:", 9)) {
				const char *v = line + 9;

				while (*v == ' ')
					v++;
				if (snprintf(location, sizeof(location), "%s", v) >= (int)sizeof(location))
					die(1, "%s", "redirect too long");
			}
		}
		if (status >= 301 && status <= 308 && status != 304 && location[0]) {
			/* absolute, or a path on the same host */
			if (location[0] == '/' && location[1] != '/') {
				if (snprintf(next, sizeof(next), "https://%s%s%s%s", host,
					     strcmp(port, "443") ? ":" : "", strcmp(port, "443") ? port : "",
					     location) >= (int)sizeof(next))
					die(1, "%s", "redirect too long");
				strcpy(url, next);
			} else {
				strcpy(url, location);
			}
			if (locate) {
				puts(url);
				return 0;
			}
			SSL_free(ssl);
			close(fd);
			continue;
		}
		if (status != 200) {
			snprintf(line, sizeof(line), "%d", status);
			die(3, "HTTP status %s", line);
		}
		if (locate)
			die(3, "%s", "no redirect");
		if (max_bytes >= 0 && length > max_bytes)
			die(4, "%s", "the file is larger than allowed");
		if (chunked) {
			for (;;) {
				long long size;

				if (get_line(line, sizeof(line)) < 0)
					die(4, "%s", "download cut short");
				size = strtoll(line, NULL, 16);
				if (size <= 0)
					break;
				if (copy(size, 0) != size || get_line(line, sizeof(line)) < 0)
					die(4, "%s", "download cut short");
			}
		} else {
			got = copy(length, length > 0 ? length : 0);
			if (length >= 0 && got != length)
				die(4, "%s", "download cut short");
		}
		progress(written, length > 0 ? length : written, 1);
		return 0;
	}
	die(1, "%s", "too many redirects");
	return 1;
}
