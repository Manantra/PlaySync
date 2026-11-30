# SPDX-License-Identifier: GPL-3.0-or-later
ifndef PS5_PAYLOAD_SDK
$(error Set PS5_PAYLOAD_SDK to the installed PS5 Payload SDK)
endif
include $(PS5_PAYLOAD_SDK)/toolchain/prospero.mk

.PHONY: all clean test-build
all: PlaySync.elf

PlaySync.elf: playsync.c
	$(CC) -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra -Werror -O2 -o $@ $< -lSceSystemService

test-build:
	$(CC) -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra -Werror -O2 -DPLAYSYNC_PORT=8002 -DPLAYSYNC_TEST_SECONDS=120 -o PlaySync-test.elf playsync.c -lSceSystemService

clean:
	$(RM) PlaySync.elf PlaySync-test.elf

# Experimental, separate from the hardware-tested release binary.
.PHONY: auth-test-build
auth-test-build:
	$(CC) -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra -Werror -O2 -DPLAYSYNC_PORT=8002 -DPLAYSYNC_TEST_SECONDS=120 -o PlaySync-auth-test.elf auth/service.c auth/vendor/monocypher.c -lSceSystemService
