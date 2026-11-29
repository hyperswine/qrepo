#ifndef QREPO_EDITOR_BRIDGE_H
#define QREPO_EDITOR_BRIDGE_H

#include <stddef.h>

/* Return 0 at EOF, or pass a malloc-owned event to the engine. The
 * view buffer is borrowed for the duration of its callback. */
typedef int (*qrepo_read_event)(void *context, char **bytes, size_t *size);
typedef void (*qrepo_publish_view)(void *context, const char *bytes, size_t size);

/* Run one editor session on this thread. The host supplies a worker. */
int qrepo_editor_run(const char *qr, void *context,
                     qrepo_read_event read, qrepo_publish_view publish);

int qrepo_editor_restartable(void);

#endif
