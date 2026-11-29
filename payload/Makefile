# SPDX-License-Identifier: GPL-3.0-or-later
ifndef PS5_PAYLOAD_SDK
$(error Set PS5_PAYLOAD_SDK to the installed PS5 Payload SDK)
endif
include $(PS5_PAYLOAD_SDK)/toolchain/prospero.mk

.PHONY: all clean
all: PlaySync.elf

PlaySync.elf: playsync.c
	$(CC) -std=c11 -D_DEFAULT_SOURCE -Wall -Wextra -Werror -O2 -o $@ $< -lSceSystemService

clean:
	$(RM) PlaySync.elf
