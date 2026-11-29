#include <jsc/jsc.h>

typedef void (*PlayhouseJSCallback)(GPtrArray *arguments, gpointer context);

static inline JSCValue *playhouse_jsc_function(JSCContext *context, const char *name,
                                               PlayhouseJSCallback callback, gpointer data, GDestroyNotify destroy) {
    return jsc_value_new_function_variadic(context, name, G_CALLBACK(callback), data, destroy, G_TYPE_NONE);
}

static inline JSCValue *playhouse_jsc_argument(GPtrArray *arguments, guint index) {
    return index < arguments->len ? g_ptr_array_index(arguments, index) : NULL;
}

static inline JSCValue *playhouse_jsc_array(JSCContext *context) {
    return jsc_value_new_array(context, G_TYPE_NONE);
}
