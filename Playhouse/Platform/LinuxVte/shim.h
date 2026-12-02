#include <vte/vte.h>
#include <sys/wait.h>

/// The task terminal on Linux: one VteTerminal per shell, the GTK counterpart of SwiftTerm's
/// terminal view on macOS. Callbacks carry an opaque Swift context.
typedef void (*playhouse_vte_spawned_fn)(void *context, int pid, const char *error);
typedef void (*playhouse_vte_exited_fn)(void *context, int exited, int code);
typedef void (*playhouse_vte_changed_fn)(void *context);

typedef struct {
    void *context;
    playhouse_vte_spawned_fn callback;
} PlayhouseVteSpawn;

/// A terminal the caller owns: the panel showing it can be destroyed and rebuilt while the
/// shell keeps running, so the widget is kept alive by this reference until it is released.
static inline GtkWidget *playhouse_vte_new(void) {
    GtkWidget *terminal = vte_terminal_new();
    g_object_ref_sink(terminal);
    vte_terminal_set_scrollback_lines(VTE_TERMINAL(terminal), 10000);
    vte_terminal_set_mouse_autohide(VTE_TERMINAL(terminal), TRUE);
    gtk_widget_set_hexpand(terminal, TRUE);
    gtk_widget_set_vexpand(terminal, TRUE);
    return terminal;
}

static inline void playhouse_vte_spawned_trampoline(VteTerminal *terminal, GPid pid, GError *error, gpointer data) {
    PlayhouseVteSpawn *spawn = data;
    spawn->callback(spawn->context, (int)pid, error ? error->message : NULL);
    g_free(spawn);
}

/// Starts `argv` (NULL-terminated, an absolute executable first) in `directory` with exactly
/// the environment `envv`, and reports the child's pid or the error.
static inline void playhouse_vte_spawn(GtkWidget *terminal, const char *directory, char **argv, char **envv,
                                       void *context, playhouse_vte_spawned_fn callback) {
    PlayhouseVteSpawn *spawn = g_new0(PlayhouseVteSpawn, 1);
    spawn->context = context;
    spawn->callback = callback;
    vte_terminal_spawn_async(VTE_TERMINAL(terminal), VTE_PTY_DEFAULT, directory, argv, envv,
                             G_SPAWN_DEFAULT, NULL, NULL, NULL, -1, NULL,
                             playhouse_vte_spawned_trampoline, spawn);
}

typedef struct {
    void *context;
    playhouse_vte_exited_fn exited;
} PlayhouseVteExit;

static inline void playhouse_vte_exited_trampoline(VteTerminal *terminal, gint status, gpointer data) {
    PlayhouseVteExit *handler = data;
    if (WIFEXITED(status))
        handler->exited(handler->context, 1, WEXITSTATUS(status));
    else
        handler->exited(handler->context, 0, 0);
}

/// Calls `exited` once the child shell exits, with its exit code when it exited normally.
static inline gulong playhouse_vte_connect_exited(GtkWidget *terminal, void *context, playhouse_vte_exited_fn exited) {
    PlayhouseVteExit *handler = g_new0(PlayhouseVteExit, 1);
    handler->context = context;
    handler->exited = exited;
    return g_signal_connect_data(terminal, "child-exited", G_CALLBACK(playhouse_vte_exited_trampoline), handler,
                                 (GClosureNotify)g_free, 0);
}

typedef struct {
    void *context;
    playhouse_vte_changed_fn changed;
} PlayhouseVteChanged;

static inline void playhouse_vte_changed_trampoline(VteTerminal *terminal, gpointer data) {
    PlayhouseVteChanged *handler = data;
    handler->changed(handler->context);
}

/// Calls `changed` whenever the visible text changes.
static inline gulong playhouse_vte_connect_contents_changed(GtkWidget *terminal, void *context, playhouse_vte_changed_fn changed) {
    PlayhouseVteChanged *handler = g_new0(PlayhouseVteChanged, 1);
    handler->context = context;
    handler->changed = changed;
    return g_signal_connect_data(terminal, "contents-changed", G_CALLBACK(playhouse_vte_changed_trampoline), handler,
                                 (GClosureNotify)g_free, 0);
}

static inline void playhouse_vte_disconnect(GtkWidget *terminal, gulong handler) {
    if (handler) g_signal_handler_disconnect(terminal, handler);
}

/// The scrollback and screen as the lines the shell wrote, soft-wrapped rows joined back; the
/// caller frees it with g_free.
static inline char *playhouse_vte_text(GtkWidget *terminal) {
    VteTerminal *vte = VTE_TERMINAL(terminal);
    glong rows = vte_terminal_get_row_count(vte);
    glong columns = vte_terminal_get_column_count(vte);
    GtkAdjustment *adjustment = gtk_scrollable_get_vadjustment(GTK_SCROLLABLE(terminal));
    glong first = adjustment ? (glong)gtk_adjustment_get_lower(adjustment) : 0;
    glong last = adjustment ? (glong)gtk_adjustment_get_upper(adjustment) : rows;
    if (last < first + rows) last = first + rows;
    return vte_terminal_get_text_range_format(vte, VTE_FORMAT_TEXT, first, 0, last, columns, NULL);
}

static inline GdkRGBA playhouse_vte_rgba(unsigned int rgb, double alpha) {
    GdkRGBA color = { ((rgb >> 16) & 0xFF) / 255.0f, ((rgb >> 8) & 0xFF) / 255.0f, (rgb & 0xFF) / 255.0f, (float)alpha };
    return color;
}

/// Installs a profile: foreground, background (with its opacity), cursor, selection and the
/// sixteen ANSI colors as 0xRRGGBB values.
static inline void playhouse_vte_set_theme(GtkWidget *terminal, unsigned int foreground, unsigned int background,
                                           double backgroundOpacity, unsigned int cursor, unsigned int selection,
                                           const unsigned int *ansi) {
    VteTerminal *vte = VTE_TERMINAL(terminal);
    GdkRGBA palette[16];
    for (int index = 0; index < 16; index++) palette[index] = playhouse_vte_rgba(ansi[index], 1);
    GdkRGBA fg = playhouse_vte_rgba(foreground, 1), bg = playhouse_vte_rgba(background, backgroundOpacity);
    vte_terminal_set_colors(vte, &fg, &bg, palette, 16);
    GdkRGBA caret = playhouse_vte_rgba(cursor, 1), selected = playhouse_vte_rgba(selection, 1);
    vte_terminal_set_color_cursor(vte, &caret);
    vte_terminal_set_color_highlight(vte, &selected);
}

/// The terminal's profile font: the system monospaced face at `points`.
static inline void playhouse_vte_set_font(GtkWidget *terminal, const char *description) {
    PangoFontDescription *font = pango_font_description_from_string(description);
    vte_terminal_set_font(VTE_TERMINAL(terminal), font);
    pango_font_description_free(font);
}

/// Moves the long-lived terminal into `container`, out of the panel that showed it before.
static inline void playhouse_vte_attach(GtkWidget *terminal, GtkWidget *container) {
    GtkWidget *parent = gtk_widget_get_parent(terminal);
    if (parent == container) return;
    if (parent) {
        if (GTK_IS_BOX(parent)) gtk_box_remove(GTK_BOX(parent), terminal);
        else gtk_widget_unparent(terminal);
    }
    gtk_box_append(GTK_BOX(container), terminal);
}

static inline void playhouse_vte_release(GtkWidget *terminal) {
    GtkWidget *parent = gtk_widget_get_parent(terminal);
    if (parent) {
        if (GTK_IS_BOX(parent)) gtk_box_remove(GTK_BOX(parent), terminal);
        else gtk_widget_unparent(terminal);
    }
    g_object_unref(terminal);
}
