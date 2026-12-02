// SPDX-License-Identifier: GPL-2.0
// bt-set-addr: MGMT_OP_SET_PUBLIC_ADDRESS on an unconfigured controller.
// usage: bt-set-addr <index> <AA:BB:CC:DD:EE:FF>
#include <errno.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#define AF_BLUETOOTH_	31
#define BTPROTO_HCI_	1
#define HCI_DEV_NONE	0xffff
#define HCI_CHANNEL_CONTROL 3
#define MGMT_OP_SET_PUBLIC_ADDRESS 0x0039
#define MGMT_EV_CMD_COMPLETE 0x0001
#define MGMT_EV_CMD_STATUS 0x0002

struct sockaddr_hci { unsigned short family, dev, channel; };

int main(int argc, char **argv)
{
	struct sockaddr_hci sa = { AF_BLUETOOTH_, HCI_DEV_NONE, HCI_CHANNEL_CONTROL };
	uint8_t buf[64], ba[6];
	unsigned int b[6];
	int s, idx, i;

	if (argc != 3 || sscanf(argv[2], "%x:%x:%x:%x:%x:%x",
				&b[0], &b[1], &b[2], &b[3], &b[4], &b[5]) != 6) {
		fprintf(stderr, "usage: %s <index> <addr>\n", argv[0]);
		return 2;
	}
	idx = atoi(argv[1]);
	for (i = 0; i < 6; i++)
		ba[i] = b[5 - i];	/* little endian on the wire */

	s = socket(AF_BLUETOOTH_, SOCK_RAW | SOCK_CLOEXEC, BTPROTO_HCI_);
	if (s < 0 || bind(s, (struct sockaddr *)&sa, sizeof(sa))) {
		perror("mgmt socket");
		return 1;
	}
	buf[0] = MGMT_OP_SET_PUBLIC_ADDRESS & 0xff; buf[1] = MGMT_OP_SET_PUBLIC_ADDRESS >> 8;
	buf[2] = idx & 0xff; buf[3] = idx >> 8;
	buf[4] = 6; buf[5] = 0;
	memcpy(buf + 6, ba, 6);
	if (write(s, buf, 12) != 12) {
		perror("write");
		return 1;
	}
	for (;;) {
		struct pollfd p = { s, POLLIN, 0 };
		ssize_t n;
		uint16_t ev, op;

		if (poll(&p, 1, 5000) <= 0) {
			fprintf(stderr, "no reply\n");
			return 1;
		}
		n = read(s, buf, sizeof(buf));
		if (n < 9)
			continue;
		ev = buf[0] | buf[1] << 8;
		if (ev != MGMT_EV_CMD_COMPLETE && ev != MGMT_EV_CMD_STATUS)
			continue;
		op = buf[6] | buf[7] << 8;
		if (op != MGMT_OP_SET_PUBLIC_ADDRESS)
			continue;
		printf("set public address: status 0x%02x\n", buf[8]);
		return buf[8] ? 1 : 0;
	}
}
