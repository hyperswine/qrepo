#ifndef FPR_SWIFTUI_COUNTER_H
#define FPR_SWIFTUI_COUNTER_H

#include <stddef.h>

int counter_run(void *host, int (*read)(void *, char **, size_t *),
                void (*publish)(void *, const char *, size_t));

int counter_restartable(void);

#endif
