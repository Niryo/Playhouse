#include <canberra.h>

static inline int playhouse_play_sound(ca_context *context, const char *event, int muted) {
    if (muted) {
        return ca_context_play(context, 0, CA_PROP_EVENT_ID, event,
                               CA_PROP_CANBERRA_VOLUME, "-inf", NULL);
    }
    return ca_context_play(context, 0, CA_PROP_EVENT_ID, event, NULL);
}
