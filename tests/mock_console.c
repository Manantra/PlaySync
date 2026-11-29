// SPDX-License-Identifier: GPL-3.0-or-later
#include <string.h>

int sceSystemServiceGetAppIdOfRunningBigApp(void) { return 42; }
int sceSystemServiceGetAppTitleId(int app, char *title) {
    if (app != 42) return -1;
    strcpy(title, "PPSA12345");
    return 0;
}
