#include "bridge.h"
#include "embed.h"
#include "fpr.h"
#include <stdatomic.h>
#include <stdlib.h>

void qrepo_close(void);

static atomic_flag started = ATOMIC_FLAG_INIT;
static void *host;
static qrepo_read_event read_event;
static qrepo_publish_view publish_view;

static V next_event(V unit) {
    (void)unit;
    char *bytes = NULL;
    size_t size = 0;
    if (!read_event(host, &bytes, &size)) return fpr_mkresult(1, "eof");
    V result = fpr_mkresultn(0, bytes, size);
    free(bytes);
    return result;
}
FPR_FN_CSTACK(fpr_g_Host_x2enext, next_event, 1);

static V emit_view(V value) {
    const str_t *s = (const str_t *)value;
    publish_view(host, (const char *)s->bytes, s->len);
    return V_UNIT;
}
FPR_FN_CSTACK(fpr_g_Host_x2eemit, emit_view, 1);

int qrepo_editor_restartable(void) {
#ifdef FPR_EMBED_RESTARTABLE
    return 1;
#else
    return 0;
#endif
}

int qrepo_editor_run(const char *qr, void *context,
                     qrepo_read_event read, qrepo_publish_view publish) {
    if (!qr || !read || !publish) return FPR_EMBED_INVALID_ARGUMENT;
    if (atomic_flag_test_and_set(&started)) return FPR_EMBED_ALREADY_RUN;
    host = context;
    read_event = read;
    publish_view = publish;
    const char *argv[] = {"qrepo-editor-engine", qr, NULL};
    int status = fpr_embed_run(2, argv);
    qrepo_close();
    host = NULL;
    read_event = NULL;
    publish_view = NULL;
#ifdef FPR_EMBED_RESTARTABLE
    atomic_flag_clear(&started);
#endif
    return status;
}
