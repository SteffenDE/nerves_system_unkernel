// SPDX-FileCopyrightText: None
// SPDX-License-Identifier: Apache-2.0
//
// unkernel-hw: virtual GPIO lines and LEDs for Nerves on unkernel, shown on
// the host page.
//
// At start it creates, with the kernel's own drivers:
//
//   - a gpio-sim chip (configfs) with 28 lines named GPIO0..GPIO27, so
//     programs use it through the GPIO character device, unchanged
//     (circuits_gpio: GPIO.open(17, :output) or GPIO.open("GPIO17", ...));
//   - user-space LEDs (/dev/uleds) "ACT" and "PWR" in /sys/class/leds, like a
//     Raspberry Pi's, for Delux and other LED class users.
//
// Then it connects to the host over vsock (CID 2, port 7101) and reports
// changes as JSON objects, one per line:
//
//   {"type":"state","lines":[LINE...],"leds":[LED...]}  after connecting
//   {"type":"line","line":LINE}   a line was requested, reconfigured,
//                                 released, or an output changed value
//   {"type":"led","led":LED}      an LED's brightness changed
//
//   LINE: {"line":N,"label":"GPIO17","used":true,"direction":"output",
//          "bias":"pull-up","consumer":"...","value":1}
//   LED:  {"name":"ACT","brightness":0,"max":255}
//
// The host sends {"type":"gpio","op":"press"|"release","line":N}: a press
// sets the line's simulated pull to its active level (low when the consumer
// asked for a pull-up, else high), a release back; the kernel turns that
// into edge events for the consumer.
//
// Without a host listening it retries with a growing delay (up to 10 s).
// Usage: unkernel-hw [-f] (stay in the foreground; default: fork).

#include <errno.h>
#include <fcntl.h>
#include <linux/gpio.h>
#include <linux/uleds.h>
#include <sys/socket.h> // before linux/vm_sockets.h, which needs struct sockaddr
#include <linux/vm_sockets.h>
#include <poll.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define NLINES 28
#define HOST_PORT 7101
#define CONFIGFS "/sys/kernel/config"
#define SIM CONFIGFS "/gpio-sim/unkernel"

struct line {
	int used;
	int output;
	char bias[16];
	char consumer[GPIO_MAX_NAME_SIZE + 1];
	int value;
	int pressed;
};

struct led {
	const char *name;
	int fd;
	int brightness;
};

static struct line lines[NLINES];
static struct led leds[] = {{"ACT", -1, 0}, {"PWR", -1, 0}};
#define NLEDS (int)(sizeof(leds) / sizeof(leds[0]))
#define LED_MAX 255

static char sim_dir[256]; // /sys/devices/platform/gpio-sim.N/gpiochipM
static int chip_fd = -1;
static int host_fd = -1;
static char inbuf[4096];
static size_t inlen;

static void logmsg(const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	fprintf(stderr, "unkernel-hw: ");
	vfprintf(stderr, fmt, ap);
	fprintf(stderr, "\n");
	va_end(ap);
}

static int write_file(const char *path, const char *value)
{
	int fd = open(path, O_WRONLY);
	if (fd < 0)
		return -1;
	ssize_t n = write(fd, value, strlen(value));
	close(fd);
	return n < 0 ? -1 : 0;
}

static int read_file(const char *path, char *buf, size_t size)
{
	int fd = open(path, O_RDONLY);
	if (fd < 0)
		return -1;
	ssize_t n = read(fd, buf, size - 1);
	close(fd);
	if (n < 0)
		return -1;
	while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == ' '))
		n--;
	buf[n] = 0;
	return 0;
}

// --- gpio-sim -------------------------------------------------------------

static int setup_gpio_sim(void)
{
	char path[256], name[32], dev[64], chip[64];

	mkdir(CONFIGFS, 0755);
	if (access(CONFIGFS "/gpio-sim", F_OK) != 0 && mount("none", CONFIGFS, "configfs", 0, NULL) != 0 &&
	    errno != EBUSY) {
		logmsg("cannot mount configfs: %s", strerror(errno));
		return -1;
	}
	if (mkdir(SIM, 0755) != 0 && errno != EEXIST) {
		logmsg("cannot create %s: %s (no gpio-sim in this kernel?)", SIM, strerror(errno));
		return -1;
	}
	mkdir(SIM "/bank0", 0755);
	snprintf(path, sizeof(path), "%d", NLINES);
	write_file(SIM "/bank0/num_lines", path);
	write_file(SIM "/bank0/label", "unkernel-gpio");
	for (int i = 0; i < NLINES; i++) {
		snprintf(path, sizeof(path), SIM "/bank0/line%d", i);
		mkdir(path, 0755);
		snprintf(path, sizeof(path), SIM "/bank0/line%d/name", i);
		snprintf(name, sizeof(name), "GPIO%d", i);
		write_file(path, name);
	}
	if (write_file(SIM "/live", "1") != 0 && errno != EBUSY) {
		logmsg("cannot enable the gpio-sim chip: %s", strerror(errno));
		return -1;
	}
	if (read_file(SIM "/dev_name", dev, sizeof(dev)) != 0 ||
	    read_file(SIM "/bank0/chip_name", chip, sizeof(chip)) != 0) {
		logmsg("cannot read the gpio-sim device names");
		return -1;
	}
	snprintf(sim_dir, sizeof(sim_dir), "/sys/devices/platform/%s/%s", dev, chip);
	snprintf(path, sizeof(path), "/dev/%s", chip);
	chip_fd = open(path, O_RDWR | O_CLOEXEC);
	if (chip_fd < 0) {
		logmsg("cannot open %s: %s", path, strerror(errno));
		return -1;
	}
	logmsg("GPIO lines GPIO0..GPIO%d on %s", NLINES - 1, path);
	return 0;
}

static int sim_value(int i)
{
	char path[320], buf[8];
	snprintf(path, sizeof(path), "%s/sim_gpio%d/value", sim_dir, i);
	return read_file(path, buf, sizeof(buf)) == 0 ? atoi(buf) : 0;
}

static void sim_pull(int i, int high)
{
	char path[320];
	snprintf(path, sizeof(path), "%s/sim_gpio%d/pull", sim_dir, i);
	write_file(path, high ? "pull-up" : "pull-down");
}

static void read_line_info(int i, struct gpio_v2_line_info *info)
{
	struct line *l = &lines[i];
	l->used = !!(info->flags & GPIO_V2_LINE_FLAG_USED);
	l->output = !!(info->flags & GPIO_V2_LINE_FLAG_OUTPUT);
	snprintf(l->bias, sizeof(l->bias), "%s",
		 info->flags & GPIO_V2_LINE_FLAG_BIAS_PULL_UP     ? "pull-up"
		 : info->flags & GPIO_V2_LINE_FLAG_BIAS_PULL_DOWN ? "pull-down"
		 : info->flags & GPIO_V2_LINE_FLAG_BIAS_DISABLED  ? "disabled"
								  : "none");
	snprintf(l->consumer, sizeof(l->consumer), "%s", info->consumer);
	l->value = sim_value(i);
}

static void watch_lines(void)
{
	for (int i = 0; i < NLINES; i++) {
		struct gpio_v2_line_info info = {.offset = i};
		if (ioctl(chip_fd, GPIO_V2_GET_LINEINFO_WATCH_IOCTL, &info) == 0)
			read_line_info(i, &info);
	}
}

// --- LEDs -----------------------------------------------------------------

static void setup_leds(void)
{
	for (int i = 0; i < NLEDS; i++) {
		struct uleds_user_dev dev = {.max_brightness = LED_MAX};
		snprintf(dev.name, sizeof(dev.name), "%s", leds[i].name);
		int fd = open("/dev/uleds", O_RDWR | O_CLOEXEC);
		if (fd < 0 || write(fd, &dev, sizeof(dev)) != sizeof(dev)) {
			logmsg("cannot create LED %s: %s", leds[i].name, strerror(errno));
			if (fd >= 0)
				close(fd);
			continue;
		}
		leds[i].fd = fd;
	}
}

// --- host link ------------------------------------------------------------

static void host_send(const char *buf, size_t len)
{
	if (host_fd < 0)
		return;
	while (len > 0) {
		ssize_t n = write(host_fd, buf, len);
		if (n < 0 && errno == EINTR)
			continue;
		if (n <= 0) {
			close(host_fd);
			host_fd = -1;
			return;
		}
		buf += n;
		len -= (size_t)n;
	}
}

static int json_line(char *out, size_t size, int i)
{
	struct line *l = &lines[i];
	if (!l->used)
		return snprintf(out, size, "{\"line\":%d,\"label\":\"GPIO%d\",\"used\":false}", i, i);
	char consumer[2 * sizeof(l->consumer)];
	size_t k = 0;
	for (const char *c = l->consumer; *c && k + 2 < sizeof(consumer); c++) {
		if (*c == '"' || *c == '\\')
			consumer[k++] = '\\';
		consumer[k++] = (*c >= 32 && *c < 127) ? *c : '?';
	}
	consumer[k] = 0;
	return snprintf(out, size,
			"{\"line\":%d,\"label\":\"GPIO%d\",\"used\":true,\"direction\":\"%s\","
			"\"bias\":\"%s\",\"consumer\":\"%s\",\"value\":%d}",
			i, i, l->output ? "output" : "input", l->bias, consumer, l->value);
}

static void send_line(int i)
{
	char buf[512];
	int n = snprintf(buf, sizeof(buf), "{\"type\":\"line\",\"line\":");
	n += json_line(buf + n, sizeof(buf) - n, i);
	n += snprintf(buf + n, sizeof(buf) - n, "}\n");
	host_send(buf, (size_t)n);
}

static void send_led(int i)
{
	char buf[128];
	int n = snprintf(buf, sizeof(buf), "{\"type\":\"led\",\"led\":{\"name\":\"%s\",\"brightness\":%d,\"max\":%d}}\n",
			 leds[i].name, leds[i].brightness, LED_MAX);
	host_send(buf, (size_t)n);
}

static void send_state(void)
{
	static char buf[16384];
	int n = snprintf(buf, sizeof(buf), "{\"type\":\"state\",\"lines\":[");
	int first = 1;
	for (int i = 0; i < NLINES; i++) {
		if (!lines[i].used)
			continue;
		n += snprintf(buf + n, sizeof(buf) - n, first ? "" : ",");
		n += json_line(buf + n, sizeof(buf) - n, i);
		first = 0;
	}
	n += snprintf(buf + n, sizeof(buf) - n, "],\"leds\":[");
	first = 1;
	for (int i = 0; i < NLEDS; i++) {
		if (leds[i].fd < 0)
			continue;
		n += snprintf(buf + n, sizeof(buf) - n, "%s{\"name\":\"%s\",\"brightness\":%d,\"max\":%d}",
			      first ? "" : ",", leds[i].name, leds[i].brightness, LED_MAX);
		first = 0;
	}
	n += snprintf(buf + n, sizeof(buf) - n, "]}\n");
	host_send(buf, (size_t)n);
}

static void host_connect(void)
{
	int fd = socket(AF_VSOCK, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (fd < 0)
		return;
	struct sockaddr_vm addr = {.svm_family = AF_VSOCK, .svm_cid = VMADDR_CID_HOST, .svm_port = HOST_PORT};
	if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
		close(fd);
		return;
	}
	host_fd = fd;
	inlen = 0;
	send_state();
}

// A press drives the line to its active level: low under a pull-up.
static void press(int i, int down)
{
	struct line *l = &lines[i];
	if (i < 0 || i >= NLINES || l->pressed == down)
		return;
	l->pressed = down;
	int active_high = strcmp(l->bias, "pull-up") != 0;
	sim_pull(i, down ? active_high : !active_high);
}

static void host_input(void)
{
	ssize_t n = read(host_fd, inbuf + inlen, sizeof(inbuf) - 1 - inlen);
	if (n <= 0) {
		close(host_fd);
		host_fd = -1;
		for (int i = 0; i < NLINES; i++)
			press(i, 0);
		return;
	}
	inlen += (size_t)n;
	inbuf[inlen] = 0;
	char *start = inbuf, *nl;
	while ((nl = strchr(start, '\n'))) {
		*nl = 0;
		const char *op = strstr(start, "\"op\":\"");
		const char *line = strstr(start, "\"line\":");
		if (op && line && strstr(start, "\"type\":\"gpio\"")) {
			int i = atoi(line + 7);
			if (!strncmp(op + 6, "press\"", 6))
				press(i, 1);
			else if (!strncmp(op + 6, "release\"", 8))
				press(i, 0);
		}
		start = nl + 1;
	}
	inlen = strlen(start);
	memmove(inbuf, start, inlen);
	if (inlen >= sizeof(inbuf) - 1)
		inlen = 0; // an overlong line: drop it
}

// --- main loop ------------------------------------------------------------

static long long now_ms(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

int main(int argc, char **argv)
{
	if (!(argc > 1 && !strcmp(argv[1], "-f")) && fork() > 0)
		return 0;

	int have_gpio = setup_gpio_sim() == 0;
	if (have_gpio)
		watch_lines();
	setup_leds();

	long long retry_at = 0, backoff = 500;
	for (;;) {
		if (host_fd < 0 && now_ms() >= retry_at) {
			host_connect();
			if (host_fd < 0) {
				retry_at = now_ms() + backoff;
				backoff = backoff * 2 > 10000 ? 10000 : backoff * 2;
			} else {
				backoff = 500;
			}
		}

		struct pollfd fds[2 + NLEDS];
		int nfds = 0, chip_i = -1, host_i = -1, led_i[NLEDS];
		if (have_gpio) {
			chip_i = nfds;
			fds[nfds++] = (struct pollfd){.fd = chip_fd, .events = POLLIN};
		}
		if (host_fd >= 0) {
			host_i = nfds;
			fds[nfds++] = (struct pollfd){.fd = host_fd, .events = POLLIN};
		}
		for (int i = 0; i < NLEDS; i++) {
			led_i[i] = -1;
			if (leds[i].fd >= 0) {
				led_i[i] = nfds;
				fds[nfds++] = (struct pollfd){.fd = leds[i].fd, .events = POLLIN};
			}
		}

		// Output values have no change notification: poll them at 50 Hz.
		if (poll(fds, nfds, 20) < 0 && errno != EINTR)
			return 1;

		if (chip_i >= 0 && (fds[chip_i].revents & POLLIN)) {
			struct gpio_v2_line_info_changed ev;
			while (read(chip_fd, &ev, sizeof(ev)) == sizeof(ev)) {
				int i = (int)ev.info.offset;
				if (i >= NLINES)
					continue;
				read_line_info(i, &ev.info);
				if (!lines[i].used)
					lines[i].pressed = 0;
				send_line(i);
				struct pollfd p = {.fd = chip_fd, .events = POLLIN};
				if (poll(&p, 1, 0) <= 0)
					break;
			}
		}
		if (host_i >= 0 && host_fd >= 0 && (fds[host_i].revents & (POLLIN | POLLHUP | POLLERR)))
			host_input();
		for (int i = 0; i < NLEDS; i++) {
			if (led_i[i] < 0 || !(fds[led_i[i]].revents & POLLIN))
				continue;
			int b;
			if (read(leds[i].fd, &b, sizeof(b)) == sizeof(b) && b != leds[i].brightness) {
				leds[i].brightness = b;
				send_led(i);
			}
		}
		if (have_gpio) {
			for (int i = 0; i < NLINES; i++) {
				if (!lines[i].used)
					continue;
				int v = sim_value(i);
				if (v != lines[i].value) {
					lines[i].value = v;
					send_line(i);
				}
			}
		}
	}
}
