#include "bridge.h"
#include "embed.h"
#include "fpr.h"
#include <stdatomic.h>
#include <stdlib.h>

static atomic_flag started = ATOMIC_FLAG_INIT;
static void *host;
static int (*read_event)(void *, char **, size_t *);
static void (*publish_frame)(void *, const char *, size_t);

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

static V emit(V value) {
    const str_t *s = (const str_t *)value;
    publish_frame(host, (const char *)s->bytes, s->len);
    return V_UNIT;
}
FPR_FN_CSTACK(fpr_g_Host_x2eemit, emit, 1);

int counter_restartable(void) {
#ifdef FPR_EMBED_RESTARTABLE
    return 1;
#else
    return 0;
#endif
}

int counter_run(void *context, int (*read)(void *, char **, size_t *),
                void (*publish)(void *, const char *, size_t)) {
    if (!context || !read || !publish) return FPR_EMBED_INVALID_ARGUMENT;
    if (atomic_flag_test_and_set(&started)) return FPR_EMBED_ALREADY_RUN;
    host = context;
    read_event = read;
    publish_frame = publish;
    const char *argv[] = {"counter", NULL};
    int status = fpr_embed_run(1, argv);
    host = NULL;
    read_event = NULL;
    publish_frame = NULL;
#ifdef FPR_EMBED_RESTARTABLE
    atomic_flag_clear(&started);
#endif
    return status;
}
