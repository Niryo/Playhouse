#include <fontconfig/fontconfig.h>
#include <gtk/gtk.h>
#include <math.h>
#include <unistd.h>
#include <signal.h>
#include <glib-unix.h>
#include <dlfcn.h>
#include <string.h>
#include <malloc.h>

// Keep these GTK enum constants in C: GTK headers enter the Swift build through
// multiple Clang modules, which can hide the constants in whole-module builds.
static inline void playhouse_gtk_widget_fill_horizontally(GtkWidget *widget) {
    gtk_widget_set_halign(widget, GTK_ALIGN_FILL);
}

static inline GtkWidget *playhouse_gtk_vertical_box_new(void) {
    return gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
}

/// The identifier, label, description and help an atom gives its widget. AT-SPI shows a value
/// only on range widgets, so a caller passes another control's value as its description.
static inline void playhouse_gtk_accessibility(void *widget, const char *identifier,
                                              const char *label, const char *description, const char *help) {
    GtkBuildable *buildable = GTK_BUILDABLE(widget);
    GtkBuildableIface *builder = GTK_BUILDABLE_GET_IFACE(buildable);
    // GtkWidget exposes its buildable ID as its AT-SPI accessible identifier.
    if (builder->set_id && g_strcmp0(gtk_buildable_get_buildable_id(buildable), identifier) != 0)
        builder->set_id(buildable, identifier);
    GtkAccessible *accessible = GTK_ACCESSIBLE(widget);
    if (label)
        gtk_accessible_update_property(accessible, GTK_ACCESSIBLE_PROPERTY_LABEL, label, -1);
    else
        gtk_accessible_reset_property(accessible, GTK_ACCESSIBLE_PROPERTY_LABEL);
    if (description)
        gtk_accessible_update_property(accessible, GTK_ACCESSIBLE_PROPERTY_DESCRIPTION, description, -1);
    else
        gtk_accessible_reset_property(accessible, GTK_ACCESSIBLE_PROPERTY_DESCRIPTION);
    if (help)
        gtk_accessible_update_property(accessible, GTK_ACCESSIBLE_PROPERTY_HELP_TEXT, help, -1);
    else
        gtk_accessible_reset_property(accessible, GTK_ACCESSIBLE_PROPERTY_HELP_TEXT);
}

static inline void playhouse_gtk_accessibility_selection(GtkWidget *widget, int selected) {
    GtkAccessible *accessible = GTK_ACCESSIBLE(widget);
    if (selected < 0)
        gtk_accessible_reset_state(accessible, GTK_ACCESSIBLE_STATE_SELECTED);
    else
        gtk_accessible_update_state(accessible, GTK_ACCESSIBLE_STATE_SELECTED, selected, -1);
}

/// A bundled icon glyph (Resources/LinuxIcons) as a symbolic GtkSvg at a stroke weight from 1 to
/// 1000, where 400 draws the authored stroke. The caller owns the returned reference.
static inline GdkPaintable *playhouse_icon_svg_new(const void *data, size_t length, double weight) {
    GBytes *bytes = g_bytes_new(data, length);
    GtkSvg *svg = gtk_svg_new_from_bytes(bytes);
    g_bytes_unref(bytes);
    if (!svg)
        return NULL;
    gtk_svg_set_weight(svg, weight);
    return GDK_PAINTABLE(svg);
}

typedef void (*playhouse_drag_update_fn)(void *context, double x, double y);
typedef void (*playhouse_drag_end_fn)(void *context);
typedef void (*playhouse_release_fn)(void *context);

typedef struct {
    void *context;
    playhouse_drag_update_fn update;
    playhouse_drag_end_fn end;
    playhouse_release_fn release;
    graphene_point_t start;
} PlayhouseDragHandlers;

/// The gesture's current point in its window's coordinates.
static graphene_point_t playhouse_drag_point_in_root(GtkGestureDrag *gesture) {
    GtkWidget *widget = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(gesture));
    double x = 0, y = 0;
    gtk_gesture_get_point(GTK_GESTURE(gesture), gtk_gesture_get_last_updated_sequence(GTK_GESTURE(gesture)), &x, &y);
    graphene_point_t local = GRAPHENE_POINT_INIT((float)x, (float)y), root = local;
    gtk_widget_compute_point(widget, GTK_WIDGET(gtk_widget_get_root(widget)), &local, &root);
    return root;
}

static void playhouse_drag_began(GtkGestureDrag *gesture, double x, double y, gpointer data) {
    PlayhouseDragHandlers *handlers = data;
    handlers->start = playhouse_drag_point_in_root(gesture);
}

static void playhouse_drag_handlers_free(gpointer data) {
    PlayhouseDragHandlers *handlers = data;
    handlers->release(handlers->context);
    g_free(handlers);
}

static void playhouse_drag_updated(GtkGestureDrag *gesture, double x, double y, gpointer data) {
    PlayhouseDragHandlers *handlers = data;
    graphene_point_t point = playhouse_drag_point_in_root(gesture);
    handlers->update(handlers->context, point.x - handlers->start.x, point.y - handlers->start.y);
}

static void playhouse_drag_ended(GtkGestureDrag *gesture, double x, double y, gpointer data) {
    PlayhouseDragHandlers *handlers = data;
    handlers->end(handlers->context);
}

/// Adds a drag gesture to `widget` that reports the offset since the drag began and its end.
/// The offset is measured in the window, as SwiftUI's drag in the global space: a resize
/// handle moves with the edge it drags, so an offset in its own coordinates would shrink.
/// The context is released with the gesture.
static inline void playhouse_gtk_add_drag(GtkWidget *widget, void *context, playhouse_drag_update_fn update,
                                          playhouse_drag_end_fn end, playhouse_release_fn release) {
    GtkGesture *gesture = gtk_gesture_drag_new();
    PlayhouseDragHandlers *handlers = g_new0(PlayhouseDragHandlers, 1);
    handlers->context = context;
    handlers->update = update;
    handlers->end = end;
    handlers->release = release;
    g_object_set_data_full(G_OBJECT(gesture), "playhouse-drag", handlers, playhouse_drag_handlers_free);
    g_signal_connect(gesture, "drag-begin", G_CALLBACK(playhouse_drag_began), handlers);
    g_signal_connect(gesture, "drag-update", G_CALLBACK(playhouse_drag_updated), handlers);
    g_signal_connect(gesture, "drag-end", G_CALLBACK(playhouse_drag_ended), handlers);
    gtk_widget_add_controller(widget, GTK_EVENT_CONTROLLER(gesture));
}

static inline void gtk_accessible_update_property_value_text(GtkAccessible *accessible, const char *text) {
    gtk_accessible_update_property(accessible, GTK_ACCESSIBLE_PROPERTY_VALUE_TEXT, text, -1);
}

static inline void playhouse_gtk_set_accessible_id(GtkWidget *widget, const char *identifier) {
    GtkBuildable *buildable = GTK_BUILDABLE(widget);
    GtkBuildableIface *builder = GTK_BUILDABLE_GET_IFACE(buildable);
    if (builder->set_id && g_strcmp0(gtk_buildable_get_buildable_id(buildable), identifier) != 0)
        builder->set_id(buildable, identifier);
}

static inline void playhouse_gtk_set_accessible_label(GtkWidget *widget, const char *label) {
    gtk_accessible_update_property(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_PROPERTY_LABEL, label, -1);
}

/// An empty, pointer-transparent group that stands for one block of a rich label's text in the
/// accessibility tree (macOS's text view reports each Markdown block as an element of its own).
static inline GtkWidget *playhouse_accessible_text_block_new(void) {
    GtkWidget *block = g_object_new(GTK_TYPE_BOX, "accessible-role", GTK_ACCESSIBLE_ROLE_GROUP, NULL);
    gtk_widget_set_can_target(block, FALSE);
    gtk_widget_set_can_focus(block, FALSE);
    return block;
}

/// Takes the widget and everything inside it out of the accessibility tree, or puts it back.
static inline void playhouse_gtk_set_accessible_hidden(GtkWidget *widget, int hidden) {
    gtk_accessible_update_state(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_STATE_HIDDEN, hidden ? TRUE : FALSE, -1);
}

static inline void playhouse_gtk_set_accessible_description(GtkWidget *widget, const char *description) {
    gtk_accessible_update_property(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_PROPERTY_DESCRIPTION, description, -1);
}

/// The widget an accessibility modifier applied to `widget` describes. SwiftUI merges a view's
/// modifiers into one element, but a modifier applied outside a view's own container (an atom's
/// `if`/`else` wrapper) gets that container here: a container with no identifier stands for the
/// identified widget its chain of single children leads to.
static inline GtkWidget *playhouse_gtk_accessible_target(GtkWidget *widget) {
    if (gtk_buildable_get_buildable_id(GTK_BUILDABLE(widget)))
        return widget;
    GtkWidget *current = widget;
    for (int depth = 0; depth < 8; depth++) {
        GtkWidget *child = gtk_widget_get_first_child(current);
        if (!child || gtk_widget_get_next_sibling(child))
            return widget;
        if (gtk_buildable_get_buildable_id(GTK_BUILDABLE(child)))
            return child;
        current = child;
    }
    return widget;
}

static inline void playhouse_gtk_set_accessible_help(GtkWidget *widget, const char *help) {
    gtk_accessible_update_property(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_PROPERTY_HELP_TEXT, help, -1);
}

static inline void playhouse_gtk_set_accessible_value(GtkWidget *widget, const char *value) {
    gtk_accessible_update_property(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_PROPERTY_VALUE_TEXT, value, -1);
}

typedef void (*playhouse_signal_fn)(void *context);

typedef struct {
    void *context;
    playhouse_signal_fn callback;
} PlayhouseSignalHandler;

static void playhouse_signal_trampoline(GtkAdjustment *adjustment, gpointer data) {
    PlayhouseSignalHandler *handler = data;
    handler->callback(handler->context);
}

/// Connects `callback` to a GtkAdjustment signal ("value-changed" or "changed").
static inline gulong playhouse_connect_adjustment(GtkAdjustment *adjustment, const char *signal, void *context,
                                                  playhouse_signal_fn callback) {
    PlayhouseSignalHandler *handler = g_new0(PlayhouseSignalHandler, 1);
    handler->context = context;
    handler->callback = callback;
    return g_signal_connect_data(adjustment, signal, G_CALLBACK(playhouse_signal_trampoline), handler,
                                 (GClosureNotify)g_free, 0);
}

typedef void (*playhouse_scroll_fn)(void *context, double dy);

typedef struct {
    void *context;
    playhouse_scroll_fn callback;
    playhouse_release_fn release;
    gboolean consume;
} PlayhouseScrollHandler;

static gboolean playhouse_scroll_trampoline(GtkEventControllerScroll *controller, double dx, double dy, gpointer data) {
    PlayhouseScrollHandler *handler = data;
    handler->callback(handler->context, dy);
    return handler->consume && dy != 0;
}

/// The height SwiftCrossUI laid a widget out at (its size request).
static inline int playhouse_widget_height_request(GtkWidget *widget) {
    int height = -1;
    gtk_widget_get_size_request(widget, NULL, &height);
    return height;
}

static void playhouse_scroll_handler_destroy(gpointer data, GClosure *closure) {
    PlayhouseScrollHandler *handler = data;
    if (handler->release) handler->release(handler->context);
    g_free(handler);
}

/// Reports vertical wheel motion in the capture phase. A negative delta scrolls up.
/// Remove the watch with gtk_widget_remove_controller.
static inline GtkEventController *playhouse_add_scroll_watch(GtkWidget *widget, void *context, gboolean consume,
                                                              playhouse_release_fn release, playhouse_scroll_fn callback) {
    GtkEventController *controller = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_VERTICAL);
    gtk_event_controller_set_propagation_phase(controller, GTK_PHASE_CAPTURE);
    PlayhouseScrollHandler *handler = g_new0(PlayhouseScrollHandler, 1);
    handler->context = context;
    handler->callback = callback;
    handler->consume = consume;
    handler->release = release;
    g_signal_connect_data(controller, "scroll", G_CALLBACK(playhouse_scroll_trampoline), handler, playhouse_scroll_handler_destroy, 0);
    gtk_widget_add_controller(widget, controller);
    return controller;
}

// MARK: Wheel detents

static gboolean playhouse_scroll_wheel_adjustment(GtkAdjustment *adjustment, GtkPolicyType policy,
                                                   double detents) {
    if (detents == 0 || policy == GTK_POLICY_NEVER) return FALSE;
    double lower = gtk_adjustment_get_lower(adjustment);
    double page = gtk_adjustment_get_page_size(adjustment);
    double upper = gtk_adjustment_get_upper(adjustment) - page;
    if (page <= 0 || upper <= lower) return FALSE;
    double current = gtk_adjustment_get_value(adjustment);
    // Use GTK's distance per wheel detent, bounded by the document.
    double target = CLAMP(current + detents * pow(page, 2.0 / 3.0), lower, upper);
    gtk_adjustment_set_value(adjustment, target);
    return TRUE;
}

static gboolean playhouse_scroll_wheel(GtkEventControllerScroll *controller, double dx, double dy,
                                       GtkWidget *widget) {
    if (gtk_event_controller_scroll_get_unit(controller) != GDK_SCROLL_UNIT_WHEEL)
        return GDK_EVENT_PROPAGATE;
    // Nested scroll views use GTK's own handoff between the inner and outer adjustments.
    GtkNative *native = gtk_widget_get_native(widget);
    if (!native) return GDK_EVENT_PROPAGATE;
    for (GtkWidget *parent = gtk_widget_get_parent(widget); parent && gtk_widget_get_native(parent) == native;
         parent = gtk_widget_get_parent(parent)) {
        if (GTK_IS_SCROLLED_WINDOW(parent)) return GDK_EVENT_PROPAGATE;
    }
    GdkEvent *event = gtk_event_controller_get_current_event(GTK_EVENT_CONTROLLER(controller));
    double x, y, surfaceX, surfaceY;
    if (!event) return GDK_EVENT_PROPAGATE;
    if (!gdk_event_get_position(event, &x, &y) || !isfinite(x) || !isfinite(y)) {
        // GTK can deliver wheel detents without coordinates, including on X11.
        GdkSurface *surface = gtk_native_get_surface(native);
        GdkSeat *seat = gdk_event_get_seat(event);
        GdkDevice *pointer = seat ? gdk_seat_get_pointer(seat) : NULL;
        if (!surface || !pointer || !gdk_surface_get_device_position(surface, pointer, &x, &y, NULL))
            return GDK_EVENT_PROPAGATE;
    }
    gtk_native_get_surface_transform(native, &surfaceX, &surfaceY);
    GtkWidget *target = gtk_widget_pick(GTK_WIDGET(native), x - surfaceX, y - surfaceY, GTK_PICK_DEFAULT);
    if (!target || gtk_widget_get_ancestor(target, GTK_TYPE_SCROLLED_WINDOW) != widget)
        return GDK_EVENT_PROPAGATE;
    if (gtk_event_controller_get_current_event_state(GTK_EVENT_CONTROLLER(controller)) & GDK_SHIFT_MASK) {
        double vertical = dy;
        dy = dx;
        dx = vertical;
    }

    GtkScrolledWindow *scroll = GTK_SCROLLED_WINDOW(widget);
    GtkPolicyType horizontal, vertical;
    gtk_scrolled_window_get_policy(scroll, &horizontal, &vertical);
    gboolean handledHorizontally = playhouse_scroll_wheel_adjustment(
        gtk_scrolled_window_get_hadjustment(scroll), horizontal, dx);
    gboolean handledVertically = playhouse_scroll_wheel_adjustment(
        gtk_scrolled_window_get_vadjustment(scroll), vertical, dy);
    return handledHorizontally || handledVertically ? GDK_EVENT_STOP : GDK_EVENT_PROPAGATE;
}

/// A discrete wheel moves the document immediately and stops at its edge. Let GTK handle
/// touchpad and touchscreen gestures. Run after capture-phase handlers such as wheel zoom.
static inline void playhouse_scrolled_window_bound_wheel(GtkWidget *widget) {
    GtkEventController *controller = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES);
    g_signal_connect(controller, "scroll", G_CALLBACK(playhouse_scroll_wheel), widget);
    gtk_widget_add_controller(widget, controller);
}

typedef char *(*playhouse_drag_prepare_fn)(void *context);
typedef void (*playhouse_drop_motion_fn)(void *context);
typedef gboolean (*playhouse_drop_fn)(void *context, const char *value);

typedef struct {
    void *context;
    playhouse_drag_prepare_fn prepare;
    playhouse_release_fn release;
} PlayhouseDragSource;

static void playhouse_drag_source_free(gpointer data) {
    PlayhouseDragSource *source = data;
    source->release(source->context);
    g_free(source);
}

static GdkContentProvider *playhouse_drag_prepare(GtkDragSource *gesture, double x, double y, gpointer data) {
    PlayhouseDragSource *source = data;
    char *value = source->prepare(source->context);
    if (!value) return NULL;
    GdkContentProvider *provider = gdk_content_provider_new_typed(G_TYPE_STRING, value);
    free(value);
    return provider;
}

/// Makes `widget` a drag source whose content is the string `prepare` returns (malloc'd), or no drag for NULL.
static inline void playhouse_gtk_add_drag_source(GtkWidget *widget, void *context, playhouse_drag_prepare_fn prepare,
                                                 playhouse_release_fn release) {
    GtkDragSource *gesture = gtk_drag_source_new();
    gtk_drag_source_set_actions(gesture, GDK_ACTION_MOVE | GDK_ACTION_COPY);
    PlayhouseDragSource *source = g_new0(PlayhouseDragSource, 1);
    source->context = context;
    source->prepare = prepare;
    source->release = release;
    g_object_set_data_full(G_OBJECT(gesture), "playhouse-drag-source", source, playhouse_drag_source_free);
    g_signal_connect(gesture, "prepare", G_CALLBACK(playhouse_drag_prepare), source);
    // A button inside the source (a task card is one) claims the press in the bubble phase,
    // which would deny the drag; in the capture phase the source sees the press first and
    // claims it only once the pointer passes the drag threshold, so clicks still reach the button.
    gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(gesture), GTK_PHASE_CAPTURE);
    gtk_widget_add_controller(widget, GTK_EVENT_CONTROLLER(gesture));
}

typedef struct {
    void *context;
    playhouse_drop_motion_fn enter;
    playhouse_drop_motion_fn leave;
    playhouse_drop_fn drop;
    playhouse_release_fn release;
} PlayhouseDropTarget;

static void playhouse_drop_target_free(gpointer data) {
    PlayhouseDropTarget *target = data;
    target->release(target->context);
    g_free(target);
}

static GdkDragAction playhouse_drop_enter(GtkDropTarget *gesture, double x, double y, gpointer data) {
    PlayhouseDropTarget *target = data;
    target->enter(target->context);
    return GDK_ACTION_MOVE;
}

static void playhouse_drop_leave(GtkDropTarget *gesture, gpointer data) {
    PlayhouseDropTarget *target = data;
    target->leave(target->context);
}

static gboolean playhouse_drop_value(GtkDropTarget *gesture, const GValue *value, double x, double y, gpointer data) {
    PlayhouseDropTarget *target = data;
    if (!G_VALUE_HOLDS_STRING(value)) return FALSE;
    return target->drop(target->context, g_value_get_string(value));
}

/// Makes `widget` accept dropped strings.
static inline void playhouse_gtk_add_drop_target(GtkWidget *widget, void *context, playhouse_drop_motion_fn enter,
                                                 playhouse_drop_motion_fn leave, playhouse_drop_fn drop,
                                                 playhouse_release_fn release) {
    GtkDropTarget *gesture = gtk_drop_target_new(G_TYPE_STRING, GDK_ACTION_MOVE | GDK_ACTION_COPY);
    PlayhouseDropTarget *target = g_new0(PlayhouseDropTarget, 1);
    target->context = context;
    target->enter = enter;
    target->leave = leave;
    target->drop = drop;
    target->release = release;
    g_object_set_data_full(G_OBJECT(gesture), "playhouse-drop-target", target, playhouse_drop_target_free);
    g_signal_connect(gesture, "enter", G_CALLBACK(playhouse_drop_enter), target);
    g_signal_connect(gesture, "leave", G_CALLBACK(playhouse_drop_leave), target);
    g_signal_connect(gesture, "drop", G_CALLBACK(playhouse_drop_value), target);
    gtk_widget_add_controller(widget, GTK_EVENT_CONTROLLER(gesture));
}

// MARK: Desktop services

static GtkWindow *playhouse_active_window(void) {
    GApplication *application = g_application_get_default();
    if (application && GTK_IS_APPLICATION(application)) {
        GtkWindow *window = gtk_application_get_active_window(GTK_APPLICATION(application));
        if (window) return window;
    }
    GListModel *windows = gtk_window_get_toplevels();
    guint count = g_list_model_get_n_items(windows);
    for (guint index = 0; index < count; index++) {
        GtkWindow *window = g_list_model_get_item(windows, index);
        g_object_unref(window);
        if (gtk_widget_get_visible(GTK_WIDGET(window))) return window;
    }
    return NULL;
}

/// Whether the primary mouse button is down, read from the pointer over the active window
/// (GTK has no global button state; a drag in progress keeps the pointer's button mask).
static inline int playhouse_primary_button_down(void) {
    GtkWindow *window = playhouse_active_window();
    GdkSurface *surface = window ? gtk_native_get_surface(GTK_NATIVE(window)) : NULL;
    GdkSeat *seat = gdk_display_get_default_seat(gdk_display_get_default());
    GdkDevice *pointer = seat ? gdk_seat_get_pointer(seat) : NULL;
    if (!surface || !pointer) return 0;
    double x = 0, y = 0;
    GdkModifierType mask = 0;
    gdk_surface_get_device_position(surface, pointer, &x, &y, &mask);
    return (mask & GDK_BUTTON1_MASK) != 0;
}

static inline void playhouse_clipboard_set_text(const char *text) {
    GdkDisplay *display = gdk_display_get_default();
    if (display) gdk_clipboard_set_text(gdk_display_get_clipboard(display), text);
}

static inline void playhouse_clipboard_set_png(const void *bytes, gsize length) {
    GdkDisplay *display = gdk_display_get_default();
    if (!display) return;
    GBytes *data = g_bytes_new(bytes, length);
    GdkTexture *texture = gdk_texture_new_from_bytes(data, NULL);
    g_bytes_unref(data);
    if (!texture) return;
    gdk_clipboard_set_texture(gdk_display_get_clipboard(display), texture);
    g_object_unref(texture);
}

typedef struct {
    GMainLoop *loop;
    char *text;
    int choice;
} PlayhouseWait;

static void playhouse_clipboard_text_ready(GObject *source, GAsyncResult *result, gpointer data) {
    PlayhouseWait *wait = data;
    wait->text = gdk_clipboard_read_text_finish(GDK_CLIPBOARD(source), result, NULL);
    g_main_loop_quit(wait->loop);
}

/// The clipboard's text, read by waiting in a nested main loop; the caller frees it.
static inline char *playhouse_clipboard_text(void) {
    GdkDisplay *display = gdk_display_get_default();
    if (!display) return NULL;
    PlayhouseWait wait = { g_main_loop_new(NULL, FALSE), NULL, -1 };
    gdk_clipboard_read_text_async(gdk_display_get_clipboard(display), NULL, playhouse_clipboard_text_ready, &wait);
    g_main_loop_run(wait.loop);
    g_main_loop_unref(wait.loop);
    return wait.text;
}

/// Whether the clipboard holds an image. Another app offers one by its MIME type, this one
/// (`playhouse_clipboard_set_png`) by the texture type.
static inline gboolean playhouse_clipboard_has_image(void) {
    GdkDisplay *display = gdk_display_get_default();
    if (!display) return FALSE;
    GdkContentFormats *formats = gdk_clipboard_get_formats(gdk_display_get_clipboard(display));
    if (gdk_content_formats_contain_gtype(formats, GDK_TYPE_TEXTURE)) return TRUE;
    gsize count = 0;
    const char * const *types = gdk_content_formats_get_mime_types(formats, &count);
    for (gsize index = 0; index < count; index++) {
        if (g_str_has_prefix(types[index], "image/")) return TRUE;
    }
    return FALSE;
}

typedef void (*PlayhousePNGHandler)(void *context, const void *bytes, gsize length);

typedef struct {
    PlayhousePNGHandler handler;
    void *context;
} PlayhousePNGRead;

static void playhouse_clipboard_png_ready(GObject *source, GAsyncResult *result, gpointer data) {
    PlayhousePNGRead *read = data;
    GdkTexture *texture = gdk_clipboard_read_texture_finish(GDK_CLIPBOARD(source), result, NULL);
    GBytes *png = texture ? gdk_texture_save_to_png_bytes(texture) : NULL;
    if (texture) g_object_unref(texture);
    gsize length = 0;
    const void *bytes = png ? g_bytes_get_data(png, &length) : NULL;
    read->handler(read->context, bytes, length);
    if (png) g_bytes_unref(png);
    g_free(read);
}

/// Reads the clipboard's image without blocking and hands `handler` its PNG bytes (none when the
/// read fails); `handler` is called exactly once.
static inline void playhouse_clipboard_read_png(PlayhousePNGHandler handler, void *context) {
    GdkDisplay *display = gdk_display_get_default();
    if (!display) { handler(context, NULL, 0); return; }
    PlayhousePNGRead *read = g_new0(PlayhousePNGRead, 1);
    read->handler = handler;
    read->context = context;
    gdk_clipboard_read_texture_async(gdk_display_get_clipboard(display), NULL, playhouse_clipboard_png_ready, read);
}

/// The picture in `data`, scaled down to at most `max_side` pixels on its longer side and
/// encoded as JPEG at `quality` (0–100), as macOS sends a picture too large to attach as it is;
/// NULL when `data` isn't a picture. Transparent pixels are flattened onto white.
static inline GBytes *playhouse_image_encode_jpeg(const void *data, gsize length, int max_side, int quality) {
    GBytes *input = g_bytes_new(data, length);
    GInputStream *stream = g_memory_input_stream_new_from_bytes(input);
    g_bytes_unref(input);
    GdkPixbuf *full = gdk_pixbuf_new_from_stream(stream, NULL, NULL);
    g_object_unref(stream);
    if (!full) return NULL;
    int width = gdk_pixbuf_get_width(full), height = gdk_pixbuf_get_height(full);
    double scale = MIN(1.0, (double)max_side / MAX(width, height));
    int scaled_width = MAX(1, (int)(width * scale + 0.5)), scaled_height = MAX(1, (int)(height * scale + 0.5));
    GdkPixbuf *picture = gdk_pixbuf_get_has_alpha(full)
        ? gdk_pixbuf_composite_color_simple(full, scaled_width, scaled_height, GDK_INTERP_BILINEAR, 255, 8, 0xffffffff, 0xffffffff)
        : (scale < 1.0 ? gdk_pixbuf_scale_simple(full, scaled_width, scaled_height, GDK_INTERP_BILINEAR) : g_object_ref(full));
    g_object_unref(full);
    if (!picture) return NULL;
    char quality_text[8];
    g_snprintf(quality_text, sizeof quality_text, "%d", CLAMP(quality, 0, 100));
    gchar *buffer = NULL;
    gsize size = 0;
    gboolean saved = gdk_pixbuf_save_to_buffer(picture, &buffer, &size, "jpeg", NULL, "quality", quality_text, NULL);
    g_object_unref(picture);
    return saved ? g_bytes_new_take(buffer, size) : NULL;
}

static void playhouse_alert_chosen(GObject *source, GAsyncResult *result, gpointer data) {
    PlayhouseWait *wait = data;
    wait->choice = gtk_alert_dialog_choose_finish(GTK_ALERT_DIALOG(source), result, NULL);
    g_main_loop_quit(wait->loop);
}

/// Shows a modal alert over the active window and waits for a button; returns its index, or -1.
static inline int playhouse_alert(const char *title, const char *message, const char *cancel, const char *confirm) {
    GtkAlertDialog *dialog = gtk_alert_dialog_new("%s", title);
    if (message && *message) gtk_alert_dialog_set_detail(dialog, message);
    const char *buttons[3] = { cancel, confirm, NULL };
    if (!confirm) { buttons[0] = cancel; buttons[1] = NULL; }
    gtk_alert_dialog_set_buttons(dialog, buttons);
    gtk_alert_dialog_set_cancel_button(dialog, 0);
    gtk_alert_dialog_set_default_button(dialog, confirm ? 1 : 0);
    gtk_alert_dialog_set_modal(dialog, TRUE);
    PlayhouseWait wait = { g_main_loop_new(NULL, FALSE), NULL, -1 };
    gtk_alert_dialog_choose(dialog, playhouse_active_window(), NULL, playhouse_alert_chosen, &wait);
    g_main_loop_run(wait.loop);
    g_main_loop_unref(wait.loop);
    g_object_unref(dialog);
    return wait.choice;
}

typedef void (*playhouse_files_fn)(void *context, const char *const *paths, int count, gboolean cancelled);

typedef struct {
    void *context;
    playhouse_files_fn done;
    int mode;
} PlayhouseFileRequest;

static void playhouse_files_finish(GObject *source, GAsyncResult *result, gpointer data) {
    PlayhouseFileRequest *request = data;
    GtkFileDialog *dialog = GTK_FILE_DIALOG(source);
    GError *error = NULL;
    GPtrArray *paths = g_ptr_array_new_with_free_func(g_free);
    if (request->mode == 2) {
        GListModel *files = gtk_file_dialog_open_multiple_finish(dialog, result, &error);
        if (files) {
            for (guint index = 0; index < g_list_model_get_n_items(files); index++) {
                GFile *file = g_list_model_get_item(files, index);
                g_ptr_array_add(paths, g_file_get_path(file));
                g_object_unref(file);
            }
            g_object_unref(files);
        }
    } else {
        GFile *file = request->mode == 1 ? gtk_file_dialog_select_folder_finish(dialog, result, &error)
                                         : gtk_file_dialog_open_finish(dialog, result, &error);
        if (file) {
            g_ptr_array_add(paths, g_file_get_path(file));
            g_object_unref(file);
        }
    }
    request->done(request->context, (const char *const *)paths->pdata, (int)paths->len, error != NULL && paths->len == 0);
    if (error) g_error_free(error);
    g_ptr_array_unref(paths);
    g_free(request);
}

/// Opens GTK's file chooser: mode 0 one file, 1 a folder, 2 several files. `done` gets the paths.
static inline void playhouse_choose_files(const char *title, const char *accept, int mode, gboolean imagesOnly,
                                          const char *startingDirectory, void *context, playhouse_files_fn done) {
    GtkFileDialog *dialog = gtk_file_dialog_new();
    gtk_file_dialog_set_title(dialog, title);
    gtk_file_dialog_set_accept_label(dialog, accept);
    gtk_file_dialog_set_modal(dialog, TRUE);
    if (startingDirectory) {
        GFile *folder = g_file_new_for_path(startingDirectory);
        gtk_file_dialog_set_initial_folder(dialog, folder);
        g_object_unref(folder);
    }
    if (imagesOnly) {
        GtkFileFilter *filter = gtk_file_filter_new();
        gtk_file_filter_set_name(filter, "Images");
        gtk_file_filter_add_mime_type(filter, "image/*");
        GListStore *filters = g_list_store_new(GTK_TYPE_FILE_FILTER);
        g_list_store_append(filters, filter);
        gtk_file_dialog_set_filters(dialog, G_LIST_MODEL(filters));
        g_object_unref(filters);
        g_object_unref(filter);
    }
    PlayhouseFileRequest *request = g_new0(PlayhouseFileRequest, 1);
    request->context = context;
    request->done = done;
    request->mode = mode;
    GtkWindow *parent = playhouse_active_window();
    if (mode == 1) gtk_file_dialog_select_folder(dialog, parent, NULL, playhouse_files_finish, request);
    else if (mode == 2) gtk_file_dialog_open_multiple(dialog, parent, NULL, playhouse_files_finish, request);
    else gtk_file_dialog_open(dialog, parent, NULL, playhouse_files_finish, request);
    g_object_unref(dialog);
}

static inline gboolean playhouse_open_uri(const char *uri) {
    return g_app_info_launch_default_for_uri(uri, NULL, NULL);
}

/// The geometry of the monitor showing the active window, or of the display's first monitor
/// before a window is shown (macOS `NSScreen.visibleFrame`). Returns 0 when there is none.
static inline int playhouse_active_monitor_geometry(int *x, int *y, int *width, int *height) {
    GdkDisplay *display = gdk_display_get_default();
    if (!display) return 0;
    GtkWindow *window = playhouse_active_window();
    GdkSurface *surface = window ? gtk_native_get_surface(GTK_NATIVE(window)) : NULL;
    GdkMonitor *monitor = surface ? gdk_display_get_monitor_at_surface(display, surface) : NULL;
    if (!monitor) {
        GListModel *monitors = gdk_display_get_monitors(display);
        if (g_list_model_get_n_items(monitors) == 0) return 0;
        monitor = g_list_model_get_item(monitors, 0);
        g_object_unref(monitor);
    }
    GdkRectangle geometry;
    gdk_monitor_get_geometry(monitor, &geometry);
    *x = geometry.x;
    *y = geometry.y;
    *width = geometry.width;
    *height = geometry.height;
    return geometry.width > 0 && geometry.height > 0;
}

/// Widens the active window to `width` when it is narrower, keeping its height. A mapped GTK 4
/// window takes a new default size as a resize request.
static inline void playhouse_grow_active_window(int width) {
    GtkWindow *window = playhouse_active_window();
    if (!window || !gtk_widget_get_mapped(GTK_WIDGET(window))) return;
    int current = gtk_widget_get_width(GTK_WIDGET(window));
    if (current <= 0 || current >= width) return;
    gtk_window_set_default_size(window, width, gtk_widget_get_height(GTK_WIDGET(window)));
}

static inline void playhouse_present_active_window(void) {
    GtkWindow *window = playhouse_active_window();
    if (window) gtk_window_present(window);
}

/* Popups: menus, popovers and tooltips.
 *
 * Every GTK menu, popover and tooltip is a popup surface of its own. The theme draws it as a
 * rounded shape inside a transparent shadow margin (and, for a popover, beside a transparent
 * strip around its arrow), and GDK creates each popup window with a transparent background
 * until its first frame. On an X11 display without a compositing manager (Xvfb with openbox, a
 * bare window manager) transparency isn't composited, so all of that shows as opaque black:
 * black corners and margins around every popup, and a black block where a menu opens before
 * its rows are drawn. There, each popup window starts out in its own background color and is cut
 * to its outline with the X Shape extension, which needs no compositor: its rounded shape and a
 * popover's arrow, wherever GTK points it (`playhouse_popup_reshape`). A composited desktop keeps
 * GTK's own transparent popups, with their shadows. The colors, borders, sizes and menu rows below
 * follow macOS's menus, popovers and help tags in each appearance. */

typedef struct {
    guint32 background, tooltip_background;
} PlayhousePopupColors;

// Each Swift module that imports this header compiles its own copy of these functions, so their
// state lives on the display, never in a static.
static inline gboolean playhouse_popups_dark(GdkDisplay *display) {
    return !display || !g_object_get_data(G_OBJECT(display), "playhouse-popups-light");
}

static inline PlayhousePopupColors playhouse_popup_colors(GdkDisplay *display) {
    return playhouse_popups_dark(display) ? (PlayhousePopupColors){ 0x1e1e1e, 0x2b2e2f } : (PlayhousePopupColors){ 0xf6f6f6, 0xefefef };
}

static inline gboolean playhouse_display_composited(GdkDisplay *display) {
    return display && gdk_display_is_composited(display);
}

static void playhouse_popups_restyle(void) {
    GdkDisplay *display = gdk_display_get_default();
    if (!display) return;
    GtkCssProvider *provider = g_object_get_data(G_OBJECT(display), "playhouse-popups-css");
    if (!provider) {
        provider = gtk_css_provider_new();
        gtk_style_context_add_provider_for_display(display, GTK_STYLE_PROVIDER(provider), GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
        g_object_set_data_full(G_OBJECT(display), "playhouse-popups-css", provider, g_object_unref);
    }
    PlayhousePopupColors colors = playhouse_popup_colors(display);
    gboolean dark = playhouse_popups_dark(display);
    gchar *css = g_strdup_printf(
        // A popover and its arrow, outlined as a macOS popover; corners rounded as macOS rounds a
        // popover and a menu.
        "popover > contents, popover > arrow { background-color: #%06x; color: %s; border: 1px solid %s; }\n"
        "popover > contents { border-radius: 10px; }\n"
        // A menu: 5-point insets above and below its rows, as an NSMenu.
        "popover.menu > contents { padding: 5px 0; border-radius: 6px; }\n"
        // A row: 24 points tall, its highlight inset 5 points from the menu's sides, its title
        // 16 points from the menu's leading edge (39 after a leading icon).
        "popover.menu button.ph-menu-row { min-height: 24px; padding: 0 14px 0 11px; margin: 0 5px; border-radius: 4px;"
        " background: none; box-shadow: none; border: none; color: %s; }\n"
        "popover.menu button.ph-menu-row:hover, popover.menu button.ph-menu-row:focus-visible,"
        " popover.menu button.ph-menu-row:checked { background-color: %s; color: #ffffff; }\n"
        "popover.menu button.ph-menu-row:disabled { color: %s; }\n"
        "popover.menu button.ph-menu-row > box { border-spacing: 7px; }\n"
        "popover.menu button.ph-menu-row .ph-menu-row-leading { min-width: 16px; }\n"
        // A section's title, as an NSMenu's section header.
        "popover.menu label.title { font-size: 11px; font-weight: bold; color: %s; padding: 3px 16px 2px 16px; margin: 0; }\n"
        "popover.menu separator { margin: 5px 16px; min-height: 1px; background-color: %s; }\n"
        // A help tag.
        "tooltip.background { background-color: #%06x; color: %s; border: 1px solid %s; border-radius: 4px;"
        " padding: 1px 5px; box-shadow: none; }\n"
        "tooltip.background label { font-size: 11px; }\n"
        "tooltip.background > box { border-spacing: 0; }\n"
        // A window a sheet covers is dimmed, as macOS dims a sheet's window: its content at 40%
        // over a dark gray (measured from macOS's dark appearance: 0.4 × color + 13).
        "window.sheet-parent { background-color: %s; }\n"
        "window.sheet-parent > * { opacity: 0.4; }\n"
        // The insertion point in the accent color, as macOS draws it.
        "textview, textview > text, text { caret-color: %s; }\n",
        colors.background, dark ? "#f6f6f6" : "#1d1d1f", dark ? "rgba(255,255,255,0.25)" : "rgba(0,0,0,0.15)",
        dark ? "#f6f6f6" : "#1d1d1f",
        dark ? "#1d64d0" : "#2c91fb",
        dark ? "rgba(255,255,255,0.3)" : "rgba(0,0,0,0.3)",
        dark ? "rgba(255,255,255,0.45)" : "rgba(0,0,0,0.45)",
        dark ? "rgba(255,255,255,0.12)" : "rgba(0,0,0,0.1)",
        colors.tooltip_background, dark ? "#f2f2f2" : "#1d1d1f", dark ? "#424546" : "#c6c6c6",
        dark ? "#161616" : "#bfbfbf", dark ? "#0a84ff" : "#007aff");
    gchar *full = playhouse_display_composited(display) ? g_strdup(css) : g_strconcat(css,
        // Nothing to composite a shadow into: the popup is cut to its own outline instead.
        "popover > contents, tooltip.background { box-shadow: none; }\n", NULL);
    gtk_css_provider_load_from_string(provider, full);
    g_free(full);
    g_free(css);
}

/// Points a tooltip's popup at the pointer as a macOS help tag is: its top 19 points below the
/// pointer and its leading edge 20 points before it (as measured on macOS), flipped above it or
/// slid sideways to stay on the screen. GTK centers a
/// tooltip under the widget instead (within 32 points of the pointer), so a wide row's tooltip
/// ran past the window's leading edge, and it has no API to place one. Every present of a
/// tooltip's surface passes through here; other popups keep their layout.
typedef gboolean (*PlayhousePopupPresent)(GdkPopup *, int, int, GdkPopupLayout *);

static inline GQuark playhouse_popup_present_quark(void) {
    return g_quark_from_static_string("playhouse-popup-original-present");
}

/// GDK's own `present` for `type`: the one saved when its interface slot was wrapped, on it or
/// on the type it derives from.
static inline PlayhousePopupPresent playhouse_popup_original_present(GType type) {
    for (; type; type = g_type_parent(type)) {
        PlayhousePopupPresent original = (PlayhousePopupPresent)g_type_get_qdata(type, playhouse_popup_present_quark());
        if (original) return original;
    }
    return NULL;
}

static gboolean playhouse_popup_present(GdkPopup *popup, int width, int height, GdkPopupLayout *layout) {
    PlayhousePopupPresent original = playhouse_popup_original_present(G_OBJECT_TYPE(popup));
    GdkSurface *parent = g_object_get_data(G_OBJECT(popup), "playhouse-tooltip-surface") ? gdk_popup_get_parent(popup) : NULL;
    GdkSeat *seat = parent ? gdk_display_get_default_seat(gdk_surface_get_display(parent)) : NULL;
    GdkDevice *pointer = seat ? gdk_seat_get_pointer(seat) : NULL;
    double x, y;
    if (!pointer || !gdk_surface_get_device_position(parent, pointer, &x, &y, NULL))
        return original(popup, width, height, layout);
    GdkRectangle rect = { (int)round(x) - 20, (int)round(y), 1, 19 };
    GdkPopupLayout *placed = gdk_popup_layout_copy(layout);
    gdk_popup_layout_set_anchor_rect(placed, &rect);
    gdk_popup_layout_set_rect_anchor(placed, GDK_GRAVITY_SOUTH_WEST);
    gdk_popup_layout_set_surface_anchor(placed, GDK_GRAVITY_NORTH_WEST);
    gdk_popup_layout_set_anchor_hints(placed, GDK_ANCHOR_FLIP_Y | GDK_ANCHOR_SLIDE_X);
    gdk_popup_layout_set_offset(placed, 0, 0);
    gboolean presented = original(popup, width, height, placed);
    gdk_popup_layout_unref(placed);
    return presented;
}

/// The head of GDK's private `GdkPopupInterface` (gdk/gdkpopupprivate.h, unchanged since GTK
/// 4.0): its first slot after the type header is `present`.
typedef struct {
    GTypeInterface g_iface;
    gboolean (*present)(GdkPopup *, int, int, GdkPopupLayout *);
} PlayhousePopupInterfaceHead;

static void playhouse_popup_place_tooltips(GdkSurface *surface) {
    g_object_set_data(G_OBJECT(surface), "playhouse-tooltip-surface", GINT_TO_POINTER(1));
    // The slot's layout is known for GTK 4 (checked through 4.22); elsewhere GTK keeps placing it.
    if (gtk_get_major_version() != 4) return;
    GType type = G_OBJECT_TYPE(surface);
    PlayhousePopupInterfaceHead *iface = g_type_interface_peek(G_OBJECT_GET_CLASS(surface), GDK_TYPE_POPUP);
    // A type deriving from a wrapped one inherits the wrapper (or a copy of this function from
    // another module, which finds the same saved original): never save a wrapper as the original.
    if (!iface || g_type_get_qdata(type, playhouse_popup_present_quark()) || playhouse_popup_original_present(type)) return;
    g_type_set_qdata(type, playhouse_popup_present_quark(), (gpointer)iface->present);
    iface->present = playhouse_popup_present;
}

/// Starts an X11 popup window in its background color rather than transparent black, which a
/// display without a compositor shows until GTK draws the popup's first frame.
static void playhouse_popup_fill_window(GdkSurface *surface, guint32 rgb) {
    extern void *gdk_x11_display_get_xdisplay(GdkDisplay *display);
    extern unsigned long gdk_x11_surface_get_xid(GdkSurface *surface);
    GdkDisplay *display = gdk_surface_get_display(surface);
    GType x11 = g_type_from_name("GdkX11Display");
    if (!x11 || !g_type_is_a(G_OBJECT_TYPE(display), x11)) return;
    // GDK's X11 backend has loaded Xlib; looking it up keeps the app from linking it itself.
    int (*set_background)(void *, unsigned long, unsigned long) = (int (*)(void *, unsigned long, unsigned long))dlsym(RTLD_DEFAULT, "XSetWindowBackground");
    if (!set_background) return;
    unsigned long pixel = rgb | (gdk_display_is_rgba(display) ? 0xff000000ul : 0);
    set_background(gdk_x11_display_get_xdisplay(display), gdk_x11_surface_get_xid(surface), pixel);
}

/// An X rectangle (Xlib's `XRectangle`).
typedef struct {
    short x, y;
    unsigned short width, height;
} PlayhouseXRectangle;

/// What a popup's outline follows: its size, where it opened and (for a popover) what it points
/// at and where its content sits.
typedef struct {
    int width, height, x, y, content[4], pointing[4];
} PlayhousePopupGeometry;

/// The pixels of `width` × `height` inside a rounded rectangle, as a region.
static cairo_region_t *playhouse_rounded_region(int width, int height, double x, double y, double w, double h, double radius) {
    cairo_surface_t *image = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, MAX(width, 1), MAX(height, 1));
    cairo_t *cr = cairo_create(image);
    radius = MIN(radius, MIN(w, h) / 2);
    cairo_new_sub_path(cr);
    cairo_arc(cr, x + w - radius, y + radius, radius, -G_PI / 2, 0);
    cairo_arc(cr, x + w - radius, y + h - radius, radius, 0, G_PI / 2);
    cairo_arc(cr, x + radius, y + h - radius, radius, G_PI / 2, G_PI);
    cairo_arc(cr, x + radius, y + radius, radius, G_PI, 3 * G_PI / 2);
    cairo_close_path(cr);
    cairo_fill(cr);
    cairo_destroy(cr);
    cairo_region_t *region = gdk_cairo_region_create_from_surface(image);
    cairo_surface_destroy(image);
    return region;
}

/// Cuts an X11 popup window to its outline (the X Shape extension's bounding shape), so on a
/// display without a compositor nothing outside the popup's rounded shape and arrow is drawn:
/// that area shows what is under the popup, as a composited one does. A popover with an arrow
/// takes the outline GTK computes for its input region (its rounded content and its arrow, on
/// the side and at the point GTK placed it); a menu and a tooltip are their rounded content.
/// The outline is set again whenever the popup's geometry changes, so the arrow follows the
/// popover as it flips, slides or follows its anchor.
static void playhouse_popup_reshape(GdkFrameClock *clock, GtkWidget *widget) {
    extern void *gdk_x11_display_get_xdisplay(GdkDisplay *display);
    extern unsigned long gdk_x11_surface_get_xid(GdkSurface *surface);
    GdkSurface *surface = gtk_widget_get_mapped(widget) ? gtk_native_get_surface(GTK_NATIVE(widget)) : NULL;
    if (!surface) return;
    if (playhouse_display_composited(gdk_surface_get_display(surface))) {
        // A compositor started since the popup was cut: it draws GTK's transparent popup whole again.
        if (!g_object_get_data(G_OBJECT(widget), "playhouse-popup-shaped")) return;
        void (*combine_mask)(void *, unsigned long, int, int, int, unsigned long, int) =
            (void (*)(void *, unsigned long, int, int, int, unsigned long, int))dlsym(RTLD_DEFAULT, "XShapeCombineMask");
        if (combine_mask) combine_mask(gdk_x11_display_get_xdisplay(gdk_surface_get_display(surface)), gdk_x11_surface_get_xid(surface),
                                       0 /* ShapeBounding */, 0, 0, 0 /* None */, 0 /* ShapeSet */);
        g_object_set_data(G_OBJECT(widget), "playhouse-popup-shaped", NULL);
        return;
    }
    GtkPopover *popover = GTK_IS_POPOVER(widget) ? GTK_POPOVER(widget) : NULL;
    GtkWidget *content = popover ? gtk_widget_get_first_child(widget) : NULL;
    PlayhousePopupGeometry geometry = { gdk_surface_get_width(surface), gdk_surface_get_height(surface),
                                        gdk_popup_get_position_x(GDK_POPUP(surface)), gdk_popup_get_position_y(GDK_POPUP(surface)) };
    graphene_rect_t bounds = GRAPHENE_RECT_INIT(0, 0, geometry.width, geometry.height);
    double offset_x = 0, offset_y = 0;
    if (content && gtk_widget_compute_bounds(content, widget, &bounds)) {
        gtk_native_get_surface_transform(GTK_NATIVE(widget), &offset_x, &offset_y);
        bounds.origin.x += offset_x;
        bounds.origin.y += offset_y;
    }
    geometry.content[0] = (int)bounds.origin.x, geometry.content[1] = (int)bounds.origin.y;
    geometry.content[2] = (int)bounds.size.width, geometry.content[3] = (int)bounds.size.height;
    GdkRectangle pointing = { 0 };
    if (popover) gtk_popover_get_pointing_to(popover, &pointing);
    geometry.pointing[0] = pointing.x, geometry.pointing[1] = pointing.y, geometry.pointing[2] = pointing.width, geometry.pointing[3] = pointing.height;
    PlayhousePopupGeometry *shaped = g_object_get_data(G_OBJECT(widget), "playhouse-popup-shaped");
    if (shaped && memcmp(shaped, &geometry, sizeof geometry) == 0) return;
    // Xlib and libXext are GDK's X11 backend's own; looking them up keeps the app from linking them.
    typedef PlayhouseXRectangle *(*GetRectangles)(void *, unsigned long, int, int *, int *);
    typedef void (*CombineRectangles)(void *, unsigned long, int, int, int, PlayhouseXRectangle *, int, int, int);
    GetRectangles get_rectangles = (GetRectangles)dlsym(RTLD_DEFAULT, "XShapeGetRectangles");
    CombineRectangles combine = (CombineRectangles)dlsym(RTLD_DEFAULT, "XShapeCombineRectangles");
    int (*xfree)(void *) = (int (*)(void *))dlsym(RTLD_DEFAULT, "XFree");
    if (!get_rectangles || !combine || !xfree) return;

    void *xdisplay = gdk_x11_display_get_xdisplay(gdk_surface_get_display(surface));
    unsigned long xid = gdk_x11_surface_get_xid(surface);
    int scale = gdk_surface_get_scale_factor(surface);
    cairo_region_t *region;
    if (popover && gtk_popover_get_has_arrow(popover)) {
        // GTK's input region is the popover's outline: its rounded content and its arrow.
        int count = 0, ordering = 0;
        PlayhouseXRectangle *input = get_rectangles(xdisplay, xid, 2 /* ShapeInput */, &count, &ordering);
        region = cairo_region_create();
        for (int i = 0; i < count; i++) {
            cairo_rectangle_int_t rect = { input[i].x, input[i].y, input[i].width, input[i].height };
            cairo_region_union_rectangle(region, &rect);
        }
        if (input) xfree(input);
        if (count == 0) {
            cairo_region_destroy(region);
            return;
        }
        scale = 1;
    } else {
        double radius = popover ? (gtk_widget_has_css_class(widget, "menu") ? 6 : 10) : 4;
        region = playhouse_rounded_region(geometry.width, geometry.height, bounds.origin.x, bounds.origin.y,
                                          bounds.size.width, bounds.size.height, radius);
    }
    int n = cairo_region_num_rectangles(region);
    PlayhouseXRectangle *rects = g_new(PlayhouseXRectangle, MAX(n, 1));
    for (int i = 0; i < n; i++) {
        cairo_rectangle_int_t rect;
        cairo_region_get_rectangle(region, i, &rect);
        rects[i] = (PlayhouseXRectangle){ rect.x * scale, rect.y * scale, rect.width * scale, rect.height * scale };
    }
    combine(xdisplay, xid, 0 /* ShapeBounding */, 0, 0, rects, n, 0 /* ShapeSet */, 0 /* Unsorted */);
    g_free(rects);
    cairo_region_destroy(region);
    g_object_set_data_full(G_OBJECT(widget), "playhouse-popup-shaped", g_memdup2(&geometry, sizeof geometry), g_free);
}

static gboolean playhouse_popup_realize_hook(GSignalInvocationHint *hint, guint count, const GValue *values, gpointer data) {
    GObject *object = g_value_get_object(&values[0]);
    gboolean tooltip = g_strcmp0(G_OBJECT_TYPE_NAME(object), "GtkTooltipWindow") == 0;
    if (!tooltip && !GTK_IS_POPOVER(object)) return TRUE;
    GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(object));
    if (!surface) return TRUE;
    if (tooltip) {
        // macOS tooltips never take clicks: a tooltip shown below the pointer took the click
        // meant for a control that moved under it (a Worked for row's toggle once it expanded).
        cairo_region_t *empty = cairo_region_create();
        gdk_surface_set_input_region(surface, empty);
        cairo_region_destroy(empty);
        playhouse_popup_place_tooltips(surface);
    }
    if (!playhouse_display_composited(gdk_surface_get_display(surface))) {
        PlayhousePopupColors colors = playhouse_popup_colors(gdk_surface_get_display(surface));
        playhouse_popup_fill_window(surface, tooltip ? colors.tooltip_background : colors.background);
        // A new surface needs its outline set; the frame clock is its parent window's.
        g_object_set_data(object, "playhouse-popup-shaped", NULL);
        GdkFrameClock *clock = gdk_surface_get_frame_clock(surface);
        if (clock && g_object_get_data(object, "playhouse-popup-clock") != clock) {
            g_object_set_data(object, "playhouse-popup-clock", clock);
            g_signal_connect_object(clock, "after-paint", G_CALLBACK(playhouse_popup_reshape), object, 0);
        }
    }
    return TRUE;
}

static void playhouse_popups_composited_changed(GObject *display, GParamSpec *spec, gpointer data) {
    playhouse_popups_restyle();
}

/// Installs the popup handling above once for the default display.
static inline void playhouse_popups_install(void) {
    GdkDisplay *display = gdk_display_get_default();
    if (!display || g_object_get_data(G_OBJECT(display), "playhouse-popups")) return;
    g_object_set_data(G_OBJECT(display), "playhouse-popups", display);
    g_signal_add_emission_hook(g_signal_lookup("realize", GTK_TYPE_WIDGET), 0, playhouse_popup_realize_hook, NULL, NULL);
    g_signal_connect(display, "notify::composited", G_CALLBACK(playhouse_popups_composited_changed), NULL);
    playhouse_popups_restyle();
}

static void playhouse_menu_button_align_popup(GtkMenuButton *button, gpointer data) {
    GtkPopover *popover = gtk_menu_button_get_popover(button);
    GtkRoot *root = gtk_widget_get_root(GTK_WIDGET(button));
    graphene_rect_t bounds;
    if (!popover || !root || !gtk_widget_compute_bounds(GTK_WIDGET(button), GTK_WIDGET(root), &bounds)) return;
    // A popover not shown yet measures as nothing; its content measures as it will lay out.
    GtkWidget *content = gtk_popover_get_child(popover);
    int width = 0;
    if (content) gtk_widget_measure(content, GTK_ORIENTATION_HORIZONTAL, -1, NULL, &width, NULL, NULL);
    gboolean fits = bounds.origin.x + width <= gtk_widget_get_width(GTK_WIDGET(root));
    gtk_widget_set_halign(GTK_WIDGET(popover), fits ? GTK_ALIGN_START : GTK_ALIGN_END);
}

/// Opens a menu button's menu as a macOS pull-down or menu-bar menu: below the button with no
/// arrow, its leading edge under the button's, or its trailing edge under the button's when it
/// would otherwise run past the window's trailing edge. GTK centers it under the button and only
/// keeps it on the screen, so the app bar's Plugins menu ran past the window. The alignment is
/// chosen as each popup opens, from the mouse or the keyboard.
static inline void playhouse_menu_button_open_as_menu(GtkWidget *button) {
    GtkMenuButton *menu = GTK_MENU_BUTTON(button);
    GtkPopover *popover = gtk_menu_button_get_popover(menu);
    if (popover) gtk_popover_set_has_arrow(popover, FALSE);
    if (g_object_get_data(G_OBJECT(button), "playhouse-opens-as-menu")) return;
    g_object_set_data(G_OBJECT(button), "playhouse-opens-as-menu", button);
    gtk_menu_button_set_create_popup_func(menu, playhouse_menu_button_align_popup, NULL, NULL);
}

/// GTK draws what the app's own CSS leaves unstyled (entries, scrollbars, popovers, the window
/// buttons) from the theme in GtkSettings, which the desktop chooses: GNOME's XSETTINGS, a
/// settings.ini or the portal name its theme (adw-gtk3, Yaru, …) and its light or dark scheme. As
/// macOS draws every app from one system appearance, the app pins GTK's own built-in theme
/// (Adwaita, named Default, which GTK loads from its resources before any theme folder of that
/// name), so every desktop renders the same base; a value the application sets is one the
/// desktop's settings never overwrite, as libadwaita does. GTK_THEME, GTK's debugging override,
/// still wins, as it does over libadwaita. Idempotent; call it before the window's first frame.
static inline void playhouse_gtk_pin_theme(void) {
    GtkSettings *settings = gtk_settings_get_default();
    if (!settings || g_object_get_data(G_OBJECT(settings), "playhouse-theme-pinned")) return;
    g_object_set_data(G_OBJECT(settings), "playhouse-theme-pinned", settings);
    g_object_set(settings, "gtk-theme-name", "Default", NULL);
}

/// The app's Theme setting as GTK's color scheme, which picks the pinned theme's light or dark
/// variant for GTK's own widgets (SwiftCrossUI's GTK backend can't set a window's), and the
/// popups' colors. The application's value outranks the desktop's (the portal's), and it replaces
/// gtk-application-prefer-dark-theme, which GTK 4.24 deprecates. The theme is pinned first:
/// GTK 4.22 resets its theme's scheme when it loads a theme.
static inline void playhouse_gtk_set_color_scheme(gboolean dark) {
    playhouse_gtk_pin_theme();
    GtkSettings *settings = gtk_settings_get_default();
    if (settings) {
        g_object_set(settings, "gtk-interface-color-scheme",
                     dark ? GTK_INTERFACE_COLOR_SCHEME_DARK : GTK_INTERFACE_COLOR_SCHEME_LIGHT, NULL);
    }
    GdkDisplay *display = gdk_display_get_default();
    if (display) g_object_set_data(G_OBJECT(display), "playhouse-popups-light", dark ? NULL : GINT_TO_POINTER(1));
    playhouse_popups_install();
    playhouse_popups_restyle();
}

/// A selectable label never selects all its text as it takes the keyboard (a closing popover
/// hands it back), as macOS's text views keep their selection empty.
static inline void playhouse_gtk_disable_label_select_on_focus(void) {
    GtkSettings *settings = gtk_settings_get_default();
    if (settings) g_object_set(settings, "gtk-label-select-on-focus", FALSE, NULL);
}

/// Adds the fonts in `directory` to this process's fontconfig configuration (nothing is installed
/// on the system) and puts `monospace_family` first wherever the generic `monospace` family is
/// asked for: GTK's `.monospace` class, Pango markup and the terminal. Call it before GTK starts,
/// as Pango keeps the fonts it found. Returns 0 if fontconfig took neither.
static inline int playhouse_add_app_fonts(const char *directory, const char *monospace_family) {
    FcConfig *config = FcConfigGetCurrent();
    if (!config || !FcConfigAppFontAddDir(config, (const FcChar8 *)directory)) return 0;
    gchar *escaped = g_markup_escape_text(monospace_family, -1);
    // An alias's <prefer> would land after the system's own monospace choice; prepend_first
    // puts the family ahead of it.
    gchar *rules = g_strdup_printf(
        "<?xml version=\"1.0\"?><fontconfig><match target=\"pattern\">"
        "<test name=\"family\"><string>monospace</string></test>"
        "<edit name=\"family\" mode=\"prepend_first\" binding=\"strong\"><string>%s</string></edit>"
        "</match></fontconfig>", escaped);
    FcBool parsed = FcConfigParseAndLoadFromMemory(config, (const FcChar8 *)rules, FcTrue);
    g_free(rules);
    g_free(escaped);
    return parsed ? 1 : 0;
}

static inline void playhouse_quit_application(void) {
    GApplication *application = g_application_get_default();
    if (application) g_application_quit(application);
}

// MARK: Native text views

typedef gboolean (*playhouse_key_fn)(void *context, guint keyval, GdkModifierType state);

typedef struct {
    void *context;
    playhouse_key_fn pressed;
    playhouse_release_fn release;
} PlayhouseKeyHandler;

static void playhouse_key_handler_free(gpointer data) {
    PlayhouseKeyHandler *handler = data;
    handler->release(handler->context);
    g_free(handler);
}

static gboolean playhouse_key_pressed(GtkEventControllerKey *controller, guint keyval, guint keycode,
                                      GdkModifierType state, gpointer data) {
    PlayhouseKeyHandler *handler = data;
    return handler->pressed(handler->context, keyval, state);
}

/// Hands `widget`'s key presses to `pressed` before the widget sees them; TRUE consumes the key.
static inline void playhouse_gtk_add_key_handler(GtkWidget *widget, void *context, playhouse_key_fn pressed,
                                                 playhouse_release_fn release) {
    GtkEventController *controller = gtk_event_controller_key_new();
    gtk_event_controller_set_propagation_phase(controller, GTK_PHASE_CAPTURE);
    PlayhouseKeyHandler *handler = g_new0(PlayhouseKeyHandler, 1);
    handler->context = context;
    handler->pressed = pressed;
    handler->release = release;
    g_object_set_data_full(G_OBJECT(controller), "playhouse-key-handler", handler, playhouse_key_handler_free);
    g_signal_connect(controller, "key-pressed", G_CALLBACK(playhouse_key_pressed), handler);
    gtk_widget_add_controller(widget, controller);
}

static void playhouse_object_signal_trampoline(GObject *object, gpointer data) {
    PlayhouseSignalHandler *handler = data;
    handler->callback(handler->context);
}

static void playhouse_mark_set_trampoline(GtkTextBuffer *buffer, const GtkTextIter *location, GtkTextMark *mark,
                                          gpointer data) {
    if (mark != gtk_text_buffer_get_insert(buffer) && mark != gtk_text_buffer_get_selection_bound(buffer)) return;
    PlayhouseSignalHandler *handler = data;
    handler->callback(handler->context);
}

static void playhouse_focus_trampoline(GtkEventControllerFocus *controller, gpointer data) {
    PlayhouseSignalHandler *handler = data;
    handler->callback(handler->context);
}

/// Swapped handlers receive their data first, so one trampoline serves every signal shape.
static void playhouse_swapped_signal_trampoline(gpointer data) {
    PlayhouseSignalHandler *handler = data;
    handler->callback(handler->context);
}

/// Connects `callback` to any signal, ignoring its arguments ("changed", "notify::…" with its
/// GParamSpec, "items-changed" with its counts). The handler is connected swapped so its data
/// arrives first whatever the signal passes after the instance.
static inline gulong playhouse_connect_simple(gpointer object, const char *signal, void *context, playhouse_signal_fn callback) {
    PlayhouseSignalHandler *handler = g_new0(PlayhouseSignalHandler, 1);
    handler->context = context;
    handler->callback = callback;
    return g_signal_connect_data(object, signal, G_CALLBACK(playhouse_swapped_signal_trampoline), handler,
                                 (GClosureNotify)g_free, G_CONNECT_SWAPPED);
}

/// Connects `callback` to a text buffer's cursor and selection moves.
static inline gulong playhouse_connect_selection(GtkTextBuffer *buffer, void *context, playhouse_signal_fn callback) {
    PlayhouseSignalHandler *handler = g_new0(PlayhouseSignalHandler, 1);
    handler->context = context;
    handler->callback = callback;
    return g_signal_connect_data(buffer, "mark-set", G_CALLBACK(playhouse_mark_set_trampoline), handler,
                                 (GClosureNotify)g_free, 0);
}

/// Calls `entered` and `left` as keyboard focus enters and leaves `widget`.
static inline void playhouse_gtk_add_focus_handler(GtkWidget *widget, void *context, playhouse_signal_fn entered,
                                                   playhouse_signal_fn left) {
    GtkEventController *controller = gtk_event_controller_focus_new();
    PlayhouseSignalHandler *enter = g_new0(PlayhouseSignalHandler, 1);
    enter->context = context;
    enter->callback = entered;
    PlayhouseSignalHandler *leave = g_new0(PlayhouseSignalHandler, 1);
    leave->context = context;
    leave->callback = left;
    g_signal_connect_data(controller, "enter", G_CALLBACK(playhouse_focus_trampoline), enter, (GClosureNotify)g_free, 0);
    g_signal_connect_data(controller, "leave", G_CALLBACK(playhouse_focus_trampoline), leave, (GClosureNotify)g_free, 0);
    gtk_widget_add_controller(widget, controller);
}

/// The buffer's whole text; the caller frees it.
static inline char *playhouse_text_buffer_text(GtkTextBuffer *buffer) {
    GtkTextIter start, end;
    gtk_text_buffer_get_bounds(buffer, &start, &end);
    return gtk_text_buffer_get_text(buffer, &start, &end, FALSE);
}

/// The selection's character offsets; FALSE without a selection.
static inline gboolean playhouse_text_buffer_selection(GtkTextBuffer *buffer, int *start, int *end) {
    GtkTextIter first, last;
    gboolean selected = gtk_text_buffer_get_selection_bounds(buffer, &first, &last);
    *start = gtk_text_iter_get_offset(&first);
    *end = gtk_text_iter_get_offset(&last);
    return selected;
}

/// Moves the cursor to the end of the buffer.
static inline void playhouse_text_buffer_place_cursor_at_end(GtkTextBuffer *buffer) {
    GtkTextIter end;
    gtk_text_buffer_get_end_iter(buffer, &end);
    gtk_text_buffer_place_cursor(buffer, &end);
}

/// Reports `widget` to assistive tech as disabled (or not) while it stays sensitive and focusable.
static inline void playhouse_gtk_set_accessible_disabled(GtkWidget *widget, int disabled) {
    gtk_accessible_update_state(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_STATE_DISABLED, disabled ? TRUE : FALSE, -1);
}

/// Replaces the characters [start, end) with `text` and leaves the cursor after it, as typing would.
static inline void playhouse_text_buffer_replace(GtkTextBuffer *buffer, int start, int end, const char *text) {
    GtkTextIter first, last;
    gtk_text_buffer_get_iter_at_offset(buffer, &first, start);
    gtk_text_buffer_get_iter_at_offset(buffer, &last, end);
    gtk_text_buffer_begin_user_action(buffer);
    gtk_text_buffer_delete(buffer, &first, &last);
    gtk_text_buffer_insert(buffer, &first, text, -1);
    gtk_text_buffer_end_user_action(buffer);
    gtk_text_buffer_place_cursor(buffer, &first);
}

/// The first descendant of `root` (depth first) whose widget name is `name`.
static inline GtkWidget *playhouse_find_named_descendant(GtkWidget *root, const char *name) {
    for (GtkWidget *child = gtk_widget_get_first_child(root); child; child = gtk_widget_get_next_sibling(child)) {
        if (g_strcmp0(gtk_widget_get_name(child), name) == 0) return child;
        GtkWidget *found = playhouse_find_named_descendant(child, name);
        if (found) return found;
    }
    return NULL;
}

typedef struct {
    double anchor;
    gboolean placed;
} PlayhouseInitialScrollPosition;

static gboolean playhouse_scrolled_window_place_initial(GtkWidget *scrolled) {
    PlayhouseInitialScrollPosition *position = g_object_get_data(G_OBJECT(scrolled), "playhouse-initial-scroll-position");
    if (!position || position->placed) return TRUE;
    GtkAdjustment *adjustment = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(scrolled));
    double page = gtk_adjustment_get_page_size(adjustment);
    double lower = gtk_adjustment_get_lower(adjustment);
    double range = gtk_adjustment_get_upper(adjustment) - page - lower;
    if (page <= 0 || range <= 0) return FALSE;
    position->placed = TRUE;
    gtk_adjustment_set_value(adjustment, lower + position->anchor * range);
    GtkWidget *viewport = gtk_scrolled_window_get_child(GTK_SCROLLED_WINDOW(scrolled));
    if (GTK_IS_VIEWPORT(viewport)) {
        gtk_viewport_set_scroll_to_focus(GTK_VIEWPORT(viewport), FALSE);
        gtk_widget_queue_allocate(viewport);
    }
    return TRUE;
}

static gboolean playhouse_scrolled_window_place_initial_idle(gpointer data) {
    playhouse_scrolled_window_place_initial(GTK_WIDGET(data));
    return G_SOURCE_REMOVE;
}

static void playhouse_scrolled_window_schedule_initial(GtkWidget *scrolled) {
    PlayhouseInitialScrollPosition *position = g_object_get_data(G_OBJECT(scrolled), "playhouse-initial-scroll-position");
    if (!position->placed) {
        g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, playhouse_scrolled_window_place_initial_idle, g_object_ref(scrolled), g_object_unref);
    }
}

/// Starts at the requested fraction once the viewport has enough content to scroll.
static inline void playhouse_scrolled_window_initial_anchor(GtkWidget *scrolled, double anchor) {
    if (g_object_get_data(G_OBJECT(scrolled), "playhouse-initial-scroll-position")) return;
    PlayhouseInitialScrollPosition *position = g_new0(PlayhouseInitialScrollPosition, 1);
    position->anchor = anchor;
    g_object_set_data_full(G_OBJECT(scrolled), "playhouse-initial-scroll-position", position, g_free);
    GtkAdjustment *adjustment = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(scrolled));
    g_signal_connect_object(adjustment, "changed", G_CALLBACK(playhouse_scrolled_window_schedule_initial), scrolled, G_CONNECT_SWAPPED);
    playhouse_scrolled_window_schedule_initial(scrolled);
}

typedef struct {
    gboolean following;
    gboolean pending_layout;
} PlayhouseScrollEndFollow;

static void playhouse_scrolled_window_follow_end_value_changed(GtkWidget *scrolled) {
    PlayhouseScrollEndFollow *follow = g_object_get_data(G_OBJECT(scrolled), "playhouse-scroll-end-follow");
    GtkAdjustment *adjustment = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(scrolled));
    double end = gtk_adjustment_get_upper(adjustment) - gtk_adjustment_get_page_size(adjustment);
    if (!follow->pending_layout && gtk_adjustment_get_value(adjustment) < end - 1) {
        follow->following = FALSE;
    }
}

static gboolean playhouse_scrolled_window_follow_end_idle(gpointer data) {
    GtkWidget *scrolled = GTK_WIDGET(data);
    PlayhouseScrollEndFollow *follow = g_object_get_data(G_OBJECT(scrolled), "playhouse-scroll-end-follow");
    follow->pending_layout = FALSE;
    if (follow->following) {
        GtkAdjustment *adjustment = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(scrolled));
        double end = gtk_adjustment_get_upper(adjustment) - gtk_adjustment_get_page_size(adjustment);
        gtk_adjustment_set_value(adjustment, end);
    }
    return G_SOURCE_REMOVE;
}

static void playhouse_scrolled_window_follow_end_layout_changed(GtkWidget *scrolled) {
    PlayhouseScrollEndFollow *follow = g_object_get_data(G_OBJECT(scrolled), "playhouse-scroll-end-follow");
    if (follow->following && !follow->pending_layout) {
        follow->pending_layout = TRUE;
        g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, playhouse_scrolled_window_follow_end_idle, g_object_ref(scrolled), g_object_unref);
    }
}

/// Follows the transcript's growing scroll range until the reader scrolls away from the end.
static inline void playhouse_scrolled_window_follow_end(GtkWidget *scrolled) {
    PlayhouseScrollEndFollow *follow = g_object_get_data(G_OBJECT(scrolled), "playhouse-scroll-end-follow");
    if (!follow) {
        follow = g_new0(PlayhouseScrollEndFollow, 1);
        g_object_set_data_full(G_OBJECT(scrolled), "playhouse-scroll-end-follow", follow, g_free);
        GtkAdjustment *adjustment = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(scrolled));
        g_signal_connect_object(adjustment, "changed", G_CALLBACK(playhouse_scrolled_window_follow_end_layout_changed), scrolled, G_CONNECT_SWAPPED);
        g_signal_connect_object(adjustment, "value-changed", G_CALLBACK(playhouse_scrolled_window_follow_end_value_changed), scrolled, G_CONNECT_SWAPPED);
    }
    follow->following = TRUE;
    playhouse_scrolled_window_follow_end_layout_changed(scrolled);
}

/// Aligns the same fractional point of a named row and the viewport.
static inline gboolean playhouse_scrolled_window_align_named(GtkWidget *scrolled, const char *name, double anchor, const char *after_layout_of) {
    GtkWidget *target = playhouse_find_named_descendant(scrolled, name);
    GtkScrolledWindow *window = GTK_SCROLLED_WINDOW(scrolled);
    GtkWidget *viewport = gtk_scrolled_window_get_child(window);
    GtkWidget *content = GTK_IS_VIEWPORT(viewport) ? gtk_viewport_get_child(GTK_VIEWPORT(viewport)) : viewport;
    if (after_layout_of) {
        GtkWidget *inserted = playhouse_find_named_descendant(scrolled, after_layout_of);
        if (!inserted || !gtk_widget_get_mapped(inserted) || gtk_widget_get_height(inserted) <= 0) return FALSE;
    }
    graphene_rect_t bounds;
    // A mapped scroll marker can have zero height.
    if (!target || !content || !gtk_widget_get_mapped(target) || !gtk_widget_compute_bounds(target, content, &bounds)) return FALSE;
    GtkAdjustment *adjustment = gtk_scrolled_window_get_vadjustment(window);
    double page = gtk_adjustment_get_page_size(adjustment);
    if (page <= 0) return FALSE;
    gtk_adjustment_set_value(adjustment, bounds.origin.y + anchor * (bounds.size.height - page));
    return TRUE;
}

static inline gboolean playhouse_scrolled_window_scroll_to_named(GtkWidget *scrolled, const char *name) {
    GtkWidget *target = playhouse_find_named_descendant(scrolled, name);
    if (!target) return FALSE;
    graphene_point_t origin = GRAPHENE_POINT_INIT(0, 0), point;
    if (!gtk_widget_compute_point(target, scrolled, &origin, &point)) return FALSE;
    GtkAdjustment *adjustment = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(scrolled));
    gtk_adjustment_set_value(adjustment, gtk_adjustment_get_value(adjustment) + point.y);
    return TRUE;
}

/// Removes the tag named `name` from the whole buffer.
static inline void playhouse_text_buffer_clear_tag(GtkTextBuffer *buffer, const char *name) {
    GtkTextTag *tag = gtk_text_tag_table_lookup(gtk_text_buffer_get_tag_table(buffer), name);
    if (!tag) return;
    GtkTextIter start, end;
    gtk_text_buffer_get_bounds(buffer, &start, &end);
    gtk_text_buffer_remove_tag(buffer, tag, &start, &end);
}

/// Draws the characters [start, end) in `color` with a tag named `name`, created on first use.
static inline void playhouse_text_buffer_apply_color_tag(GtkTextBuffer *buffer, const char *name, const char *color, int start, int end) {
    GtkTextTag *tag = gtk_text_tag_table_lookup(gtk_text_buffer_get_tag_table(buffer), name);
    if (!tag) tag = gtk_text_buffer_create_tag(buffer, name, "foreground", color, NULL);
    GtkTextIter first, last;
    gtk_text_buffer_get_iter_at_offset(buffer, &first, start);
    gtk_text_buffer_get_iter_at_offset(buffer, &last, end);
    gtk_text_buffer_apply_tag(buffer, tag, &first, &last);
}

/// The height `widget` needs at `width`.
static inline int playhouse_widget_height_for_width(GtkWidget *widget, int width) {
    int minimum = 0, natural = 0;
    // GTK lays a widget out no narrower than its minimum width (it warns on each narrower
    // measure), so a narrower proposal, as a layout probe's 0 or 1, is answered at that width.
    int minimumWidth = 0;
    gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &minimumWidth, NULL, NULL, NULL);
    if (width < minimumWidth) width = minimumWidth;
    gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, width, &minimum, &natural, NULL, NULL);
    return natural;
}

/// A text view's text height at its current width, from its last line's validated place: right
/// after an edit its measured size still holds estimates for the lines GTK hasn't laid out yet.
static inline int playhouse_text_view_content_height(GtkWidget *widget) {
    GtkTextView *view = GTK_TEXT_VIEW(widget);
    GtkTextIter end;
    gtk_text_buffer_get_end_iter(gtk_text_view_get_buffer(view), &end);
    int y = 0, height = 0;
    gtk_text_view_get_line_yrange(view, &end, &y, &height);
    return y + height + gtk_text_view_get_top_margin(view) + gtk_text_view_get_bottom_margin(view);
}

/// The height of a text view's first line, as its font lays it out.
static inline int playhouse_text_view_line_height(GtkWidget *widget) {
    GtkTextView *view = GTK_TEXT_VIEW(widget);
    GtkTextIter start;
    gtk_text_buffer_get_start_iter(gtk_text_view_get_buffer(view), &start);
    int y = 0, height = 0;
    gtk_text_view_get_line_yrange(view, &start, &y, &height);
    return height;
}

static inline int playhouse_widget_natural_width(GtkWidget *widget) {
    int minimum = 0, natural = 0;
    gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &minimum, &natural, NULL, NULL);
    return natural;
}

static inline void playhouse_accessible_role_text(GtkWidget *widget) {}

static void playhouse_dump_widget(GtkWidget *widget, int depth, FILE *out) {
    graphene_rect_t bounds;
    GtkWidget *root = GTK_WIDGET(gtk_widget_get_root(widget));
    gboolean located = root && gtk_widget_compute_bounds(widget, root, &bounds);
    const char *identifier = gtk_buildable_get_buildable_id(GTK_BUILDABLE(widget));
    const char *name = gtk_widget_get_name(widget);
    int requestWidth = 0, requestHeight = 0, naturalWidth = 0, naturalHeight = 0, minimumWidth = 0, minimumHeight = 0;
    gtk_widget_get_size_request(widget, &requestWidth, &requestHeight);
    gtk_widget_measure(widget, GTK_ORIENTATION_HORIZONTAL, -1, &minimumWidth, &naturalWidth, NULL, NULL);
    gtk_widget_measure(widget, GTK_ORIENTATION_VERTICAL, -1, &minimumHeight, &naturalHeight, NULL, NULL);
    fprintf(out, "%*s%s(%.60s)@%p req=%dx%d min=%dx%d nat=%dx%d%s%s [%d,%d %dx%d]%s%s\n", depth * 2, "", G_OBJECT_TYPE_NAME(widget), name ? name : "", (void *)widget, requestWidth, requestHeight, minimumWidth, minimumHeight, naturalWidth, naturalHeight,
            identifier ? " #" : "", identifier ? identifier : "",
            located ? (int)bounds.origin.x : -1, located ? (int)bounds.origin.y : -1,
            gtk_widget_get_width(widget), gtk_widget_get_height(widget),
            gtk_widget_get_visible(widget) ? (gtk_widget_get_mapped(widget) ? (gtk_widget_get_child_visible(widget) ? "" : " child-invisible") : " unmapped") : " hidden",
            gtk_widget_get_overflow(widget) == GTK_OVERFLOW_HIDDEN ? " clips" : "");
    for (GtkWidget *child = gtk_widget_get_first_child(widget); child; child = gtk_widget_get_next_sibling(child))
        playhouse_dump_widget(child, depth + 1, out);
}

/// For finding where a GTK measure warning comes from (PLAYHOUSE_GTK_WARNING_TRACE): each "Trying to measure" warning also
/// prints the widget's ancestry (type, SwiftCrossUI view name, size request, width) to stderr.
static GLogWriterOutput playhouse_warning_trace_writer(GLogLevelFlags level, const GLogField *fields, gsize count, gpointer data) {
    for (gsize index = 0; index < count; index++) {
        if (strcmp(fields[index].key, "MESSAGE") != 0) continue;
        const char *message = fields[index].value;
        const char *at = message ? strstr(message, " 0x") : NULL;
        void *pointer = NULL;
        if (at && strstr(message, "Trying to measure") && sscanf(at + 1, "%p", &pointer) == 1 && pointer) {
            fprintf(stderr, "TRACE %s\n", message);
            // Down: the child reaching furthest right, as long as it decides the minimum width.
            GtkWidget *node = pointer;
            for (int level = 0; node && level < 1000; level++) {
                int nodeMinimum = 0;
                gtk_widget_measure(node, GTK_ORIENTATION_HORIZONTAL, -1, &nodeMinimum, NULL, NULL, NULL);
                GtkWidget *widest = NULL;
                int widestEdge = -1;
                for (GtkWidget *child = gtk_widget_get_first_child(node); child; child = gtk_widget_get_next_sibling(child)) {
                    if (!gtk_widget_should_layout(child)) continue;
                    int childMinimum = 0;
                    gtk_widget_measure(child, GTK_ORIENTATION_HORIZONTAL, -1, &childMinimum, NULL, NULL, NULL);
                    double x = 0, y = 0;
                    if (GTK_IS_FIXED(node)) gtk_fixed_get_child_position(GTK_FIXED(node), child, &x, &y);
                    int edge = (int)x + childMinimum;
                    if (edge > widestEdge) { widestEdge = edge; widest = child; }
                }
                int rw = 0, rh = 0;
                gtk_widget_get_size_request(node, &rw, &rh);
                // Only where the minimum outgrows the size request, so where the overflow starts.
                if (nodeMinimum > rw || !widest || widestEdge < nodeMinimum)
                    fprintf(stderr, "  v %s %s min=%d req=%dx%d widestChildEdge=%d\n", G_OBJECT_TYPE_NAME(node), gtk_widget_get_name(node),
                            nodeMinimum, rw, rh, widestEdge);
                if (!widest || widestEdge < nodeMinimum) {
                    fprintf(stderr, "    margins=%d,%d css:", gtk_widget_get_margin_start(node), gtk_widget_get_margin_end(node));
                    char **classes = gtk_widget_get_css_classes(node);
                    for (char **c = classes; c && *c; c++) fprintf(stderr, " %s", *c);
                    g_strfreev(classes);
                    fprintf(stderr, "\n");
                    for (GtkWidget *child = gtk_widget_get_first_child(node); child; child = gtk_widget_get_next_sibling(child)) {
                        int childMinimum = 0, childNatural = 0;
                        gtk_widget_measure(child, GTK_ORIENTATION_HORIZONTAL, -1, &childMinimum, &childNatural, NULL, NULL);
                        double x = 0, y = 0;
                        if (GTK_IS_FIXED(node)) gtk_fixed_get_child_position(GTK_FIXED(node), child, &x, &y);
                        graphene_rect_t bounds;
                        gboolean has = gtk_widget_compute_bounds(child, node, &bounds);
                        fprintf(stderr, "    child %s %s layout=%d pos=%.2f,%.2f min=%d nat=%d bounds=%s%.2f+%.2f\n", G_OBJECT_TYPE_NAME(child),
                                gtk_widget_get_name(child), gtk_widget_should_layout(child), x, y, childMinimum, childNatural,
                                has ? "" : "?", bounds.origin.x, bounds.size.width);
                    }
                    break;
                }
                node = widest;
            }
            int depth = 0;
            for (GtkWidget *w = pointer; w && depth < 40; w = gtk_widget_get_parent(w), depth++) {
                int rw = 0, rh = 0;
                gtk_widget_get_size_request(w, &rw, &rh);
                fprintf(stderr, "  %s %s req=%dx%d width=%d\n", G_OBJECT_TYPE_NAME(w), gtk_widget_get_name(w), rw, rh,
                        gtk_widget_get_width(w));
            }
        }
    }
    return g_log_writer_default(level, fields, count, data);
}

static inline void playhouse_install_warning_trace(void) {
    g_log_set_writer_func(playhouse_warning_trace_writer, NULL, NULL);
}

/// malloc's bytes in use and the size of its heaps, for telling a leak (the first grows) from
/// freed memory that stays mapped.
static inline void playhouse_malloc_stats(size_t *in_use, size_t *heap) {
    struct mallinfo2 info = mallinfo2();
    *in_use = info.uordblks + info.hblkhd;
    *heap = info.arena + info.hblkhd;
}

/// Writes every window's widget tree, with identifiers and window-relative bounds, to `path`.
static inline void playhouse_dump_windows(const char *path) {
    FILE *out = fopen(path, "w");
    if (!out) return;
    GListModel *windows = gtk_window_get_toplevels();
    for (guint index = 0; index < g_list_model_get_n_items(windows); index++) {
        GtkWidget *window = g_list_model_get_item(windows, index);
        GdkFrameClock *clock = gtk_widget_get_frame_clock(window);
        fprintf(out, "FRAMECLOCK %p frame=%lld\n", (void *)clock, clock ? (long long)gdk_frame_clock_get_frame_counter(clock) : -1LL);
        playhouse_dump_widget(window, 0, out);
        const char *pick = getenv("PLAYHOUSE_GTK_PICK");
        double pickX = 0, pickY = 0;
        if (pick && sscanf(pick, "%lf,%lf", &pickX, &pickY) == 2) {
            GtkWidget *picked = gtk_widget_pick(window, pickX, pickY, GTK_PICK_DEFAULT);
            fprintf(out, "PICK %.0f,%.0f:", pickX, pickY);
            for (GtkWidget *w = picked; w; w = gtk_widget_get_parent(w)) {
                const char *id = gtk_buildable_get_buildable_id(GTK_BUILDABLE(w));
                fprintf(out, " %s(%s)%s%s", G_OBJECT_TYPE_NAME(w), gtk_widget_get_name(w), id ? "#" : "", id ? id : "");
            }
            fprintf(out, "\n");
        }
        g_object_unref(window);
    }
    fclose(out);
}

// MARK: Offset box

/// A container drawing its one child moved by an offset, sized only by its own size request: the
/// offset never grows it, as SwiftUI's `offset` never changes layout.
/// `escapes`: the child may sit anywhere in its parent's space (SwiftUI's `position`), so every
/// ancestor up to the scroll view or window lets it draw and take the pointer outside its bounds.
typedef struct { double x, y; int escapes; } PlayhouseOffset;

static void playhouse_offset_box_measure(GtkWidget *widget, GtkOrientation orientation, int for_size,
                                         int *minimum, int *natural, int *minimum_baseline, int *natural_baseline) {
    *minimum = 0;
    *natural = 0;
}

static void playhouse_offset_box_allocate(GtkWidget *widget, int width, int height, int baseline) {
    GtkWidget *child = gtk_widget_get_first_child(widget);
    if (!child || !gtk_widget_should_layout(child)) return;
    PlayhouseOffset *offset = g_object_get_data(G_OBJECT(widget), "playhouse-offset");
    GtkRequisition minimum;
    gtk_widget_get_preferred_size(child, &minimum, NULL);
    graphene_point_t point = GRAPHENE_POINT_INIT(offset ? (float)offset->x : 0, offset ? (float)offset->y : 0);
    gtk_widget_allocate(child, minimum.width, minimum.height, -1, gsk_transform_translate(NULL, &point));
    // SwiftUI's offset never clips the moved view, but SwiftCrossUI's containers are GtkFixed,
    // which clip to their bounds: the wrappers holding only this box (and so sized like it) would
    // cut off whatever the offset moves outside it, and stop it taking the pointer there.
    if (offset && offset->escapes) {
        // A view positioned outside its parent (the transcript's selection actions above the
        // selected line) is unclipped up to the scroll view, which still clips it as on macOS,
        // stopping at a container that clips on purpose (`clipShape`).
        for (GtkWidget *parent = gtk_widget_get_parent(widget);
             parent && !GTK_IS_NATIVE(parent) && !GTK_IS_VIEWPORT(parent) && !GTK_IS_SCROLLED_WINDOW(parent)
                 && !g_object_get_data(G_OBJECT(parent), "playhouse-clips");
             parent = gtk_widget_get_parent(parent)) {
            if (gtk_widget_get_overflow(parent) != GTK_OVERFLOW_VISIBLE) gtk_widget_set_overflow(parent, GTK_OVERFLOW_VISIBLE);
        }
    } else if (offset && (offset->x != 0 || offset->y != 0)) {
        // As above, a container that clips on purpose (the Done drawer's resting sliver) stays clipped.
        for (GtkWidget *parent = gtk_widget_get_parent(widget);
             parent && gtk_widget_get_first_child(parent) == gtk_widget_get_last_child(parent) && !GTK_IS_NATIVE(parent)
                 && !g_object_get_data(G_OBJECT(parent), "playhouse-clips");
             parent = gtk_widget_get_parent(parent)) {
            if (gtk_widget_get_overflow(parent) != GTK_OVERFLOW_VISIBLE) gtk_widget_set_overflow(parent, GTK_OVERFLOW_VISIBLE);
        }
    }
}

static void playhouse_offset_box_dispose(GObject *object) {
    GtkWidget *child;
    while ((child = gtk_widget_get_first_child(GTK_WIDGET(object)))) gtk_widget_unparent(child);
    G_OBJECT_CLASS(g_type_class_peek_parent(G_OBJECT_GET_CLASS(object)))->dispose(object);
}

static gboolean playhouse_offset_box_contains(GtkWidget *widget, double x, double y) {
    return FALSE;
}

static void playhouse_offset_box_class_init(gpointer klass, gpointer data) {
    // Only its child takes clicks, as with SwiftCrossUI's containers.
    GTK_WIDGET_CLASS(klass)->contains = playhouse_offset_box_contains;
    GTK_WIDGET_CLASS(klass)->measure = playhouse_offset_box_measure;
    GTK_WIDGET_CLASS(klass)->size_allocate = playhouse_offset_box_allocate;
    G_OBJECT_CLASS(klass)->dispose = playhouse_offset_box_dispose;
}

static inline GType playhouse_offset_box_get_type(void) {
    static GType type = 0;
    if (type == 0) {
        GTypeInfo info = { sizeof(GtkWidgetClass), NULL, NULL, playhouse_offset_box_class_init, NULL, NULL,
                           sizeof(GtkWidget), 0, NULL, NULL };
        type = g_type_register_static(GTK_TYPE_WIDGET, "PlayhouseOffsetBox", &info, 0);
    }
    return type;
}

static inline GtkWidget *playhouse_offset_box_new(void) {
    GtkWidget *box = g_object_new(playhouse_offset_box_get_type(), NULL);
    g_object_set_data_full(G_OBJECT(box), "playhouse-offset", g_new0(PlayhouseOffset, 1), g_free);
    return box;
}

/// Marks the box's child as positioned anywhere in its parent's space (see `PlayhouseOffset`).
static inline void playhouse_offset_box_set_escapes(GtkWidget *box, int escapes) {
    PlayhouseOffset *offset = g_object_get_data(G_OBJECT(box), "playhouse-offset");
    if (offset->escapes != escapes) {
        offset->escapes = escapes;
        gtk_widget_queue_allocate(box);
    }
}

// MARK: Minimum box

/// A container GTK measures by its one child's minimum size, for its natural size too. SwiftCrossUI
/// sets each widget's size request to its laid-out size, so a popover holding one takes its
/// content's laid-out size, and follows it as it grows, rather than the natural width of its
/// widest text on one line.
static void playhouse_minimum_box_measure(GtkWidget *widget, GtkOrientation orientation, int for_size,
                                          int *minimum, int *natural, int *minimum_baseline, int *natural_baseline) {
    GtkWidget *child = gtk_widget_get_first_child(widget);
    int least = 0, ignored = 0;
    if (child && gtk_widget_should_layout(child)) gtk_widget_measure(child, orientation, for_size, &least, &ignored, NULL, NULL);
    *minimum = least;
    *natural = least;
}

static void playhouse_minimum_box_allocate(GtkWidget *widget, int width, int height, int baseline) {
    GtkWidget *child = gtk_widget_get_first_child(widget);
    if (child && gtk_widget_should_layout(child)) gtk_widget_allocate(child, width, height, -1, NULL);
}

static void playhouse_minimum_box_dispose(GObject *object) {
    GtkWidget *child;
    while ((child = gtk_widget_get_first_child(GTK_WIDGET(object)))) gtk_widget_unparent(child);
    G_OBJECT_CLASS(g_type_class_peek_parent(G_OBJECT_GET_CLASS(object)))->dispose(object);
}

static gboolean playhouse_minimum_box_contains(GtkWidget *widget, double x, double y) {
    return FALSE;
}

static void playhouse_minimum_box_class_init(gpointer klass, gpointer data) {
    // Only its child takes clicks, as with SwiftCrossUI's containers.
    GTK_WIDGET_CLASS(klass)->contains = playhouse_minimum_box_contains;
    GTK_WIDGET_CLASS(klass)->measure = playhouse_minimum_box_measure;
    GTK_WIDGET_CLASS(klass)->size_allocate = playhouse_minimum_box_allocate;
    G_OBJECT_CLASS(klass)->dispose = playhouse_minimum_box_dispose;
}

static inline GType playhouse_minimum_box_get_type(void) {
    static GType type = 0;
    if (type == 0) {
        GTypeInfo info = { sizeof(GtkWidgetClass), NULL, NULL, playhouse_minimum_box_class_init, NULL, NULL,
                           sizeof(GtkWidget), 0, NULL, NULL };
        type = g_type_register_static(GTK_TYPE_WIDGET, "PlayhouseMinimumBox", &info, 0);
    }
    return type;
}

/// A minimum box holding `child`.
static inline GtkWidget *playhouse_minimum_box_new(GtkWidget *child) {
    GtkWidget *box = g_object_new(playhouse_minimum_box_get_type(), NULL);
    if (child) gtk_widget_set_parent(child, box);
    return box;
}

/// Marks `widget` as clipping on purpose, so positioned descendants don't unclip it.
static inline void playhouse_mark_clips(GtkWidget *widget) {
    g_object_set_data(G_OBJECT(widget), "playhouse-clips", GINT_TO_POINTER(1));
    gtk_widget_set_overflow(widget, GTK_OVERFLOW_HIDDEN);
}

/// A Stack shadow can extend beyond its own bounds, up to the nearest clipping container.
static void playhouse_gtk_allow_stack_shadow(GtkWidget *widget) {
    for (GtkWidget *parent = gtk_widget_get_parent(widget);
         parent && !GTK_IS_NATIVE(parent) && !GTK_IS_VIEWPORT(parent) && !GTK_IS_SCROLLED_WINDOW(parent)
             && !g_object_get_data(G_OBJECT(parent), "playhouse-clips");
         parent = gtk_widget_get_parent(parent)) {
        if (gtk_widget_get_overflow(parent) != GTK_OVERFLOW_VISIBLE) {
            gtk_widget_set_overflow(parent, GTK_OVERFLOW_VISIBLE);
        }
    }
}

static void playhouse_gtk_stack_shadow_mapped(GtkWidget *widget, gpointer data) {
    playhouse_gtk_allow_stack_shadow(widget);
}

static inline gulong playhouse_gtk_track_stack_shadow(GtkWidget *widget) {
    return g_signal_connect(widget, "map", G_CALLBACK(playhouse_gtk_stack_shadow_mapped), NULL);
}

/// Lets a negatively padded view (`phGtkOverhang`) draw and take the pointer past its own bounds
/// and its ancestors', as `playhouse_gtk_allow_stack_shadow` does for a shadow. Idempotent.
static inline void playhouse_gtk_overhang(GtkWidget *widget) {
    if (gtk_widget_get_overflow(widget) != GTK_OVERFLOW_VISIBLE) gtk_widget_set_overflow(widget, GTK_OVERFLOW_VISIBLE);
    if (g_object_get_data(G_OBJECT(widget), "playhouse-overhang")) return;
    g_object_set_data(G_OBJECT(widget), "playhouse-overhang", GINT_TO_POINTER(1));
    playhouse_gtk_track_stack_shadow(widget);
    if (gtk_widget_get_mapped(widget)) playhouse_gtk_allow_stack_shadow(widget);
}

/// Marks a container clipped by a `clipShape` shape (see `playhouse_mark_clips`), remembering that
/// the shape set it, so `playhouse_unmark_shape_clips` lifts only a clip it set itself.
static inline void playhouse_mark_shape_clips(GtkWidget *widget) {
    if (!g_object_get_data(G_OBJECT(widget), "playhouse-clips")) {
        g_object_set_data(G_OBJECT(widget), "playhouse-shape-clips", GINT_TO_POINTER(1));
    }
    playhouse_mark_clips(widget);
}

/// Lets a container its clip shape marked draw outside its bounds again, for a shape reaching past
/// them (GTK clips only to a widget's bounds). A clip set by anything else stays.
static inline void playhouse_unmark_shape_clips(GtkWidget *widget) {
    if (!g_object_get_data(G_OBJECT(widget), "playhouse-shape-clips")) {
        if (g_object_get_data(G_OBJECT(widget), "playhouse-clips")) return;
    }
    g_object_set_data(G_OBJECT(widget), "playhouse-shape-clips", NULL);
    g_object_set_data(G_OBJECT(widget), "playhouse-clips", NULL);
    gtk_widget_set_overflow(widget, GTK_OVERFLOW_VISIBLE);
}

/// The size SwiftCrossUI laid the widget out at (its size request).
static inline void playhouse_widget_size_request(GtkWidget *widget, int *width, int *height) {
    gtk_widget_get_size_request(widget, width, height);
}

/// Turns the tooltips of `widget` and its descendants off (and back on), so a context menu opened
/// over them isn't covered by a tooltip hiding its items, as macOS hides tooltips while a menu is
/// open. Only the tooltips this turned off are turned back on.
static void playhouse_suppress_subtree_tooltips(GtkWidget *widget, gboolean suppressed) {
    for (GtkWidget *child = gtk_widget_get_first_child(widget); child; child = gtk_widget_get_next_sibling(child))
        playhouse_suppress_subtree_tooltips(child, suppressed);
    if (suppressed && gtk_widget_get_has_tooltip(widget)) {
        g_object_set_data(G_OBJECT(widget), "playhouse-tooltip-suppressed", GINT_TO_POINTER(1));
        gtk_widget_set_has_tooltip(widget, FALSE);
    } else if (!suppressed && g_object_get_data(G_OBJECT(widget), "playhouse-tooltip-suppressed")) {
        g_object_set_data(G_OBJECT(widget), "playhouse-tooltip-suppressed", NULL);
        gtk_widget_set_has_tooltip(widget, TRUE);
    }
}

static inline void playhouse_suppress_tooltips(GtkWidget *widget, gboolean suppressed) {
    g_object_set_data(G_OBJECT(widget), "playhouse-menu-open", suppressed ? GINT_TO_POINTER(1) : NULL);
    playhouse_suppress_subtree_tooltips(widget, suppressed);
    // A tooltip already showing is asked for again, and with nothing to show it closes.
    if (suppressed) gtk_widget_trigger_tooltip_query(widget);
}

/// Sets a widget's tooltip as `gtk_widget_set_tooltip_text`, except that under an open context
/// menu (see `playhouse_suppress_tooltips`) it stays off until the menu closes, so a re-render
/// while the menu is open doesn't bring back the tooltip the menu hid. GTK's tooltip is a popup
/// surface that takes pointer input on X11, so a tooltip shown below the pointer took the click
/// meant for a control that moved under it (a Worked for row's toggle once the row expanded).
/// macOS tooltips never take clicks, so every tooltip surface is made click-through as it is
/// realized, and placed and drawn as a macOS help tag (`playhouse_popups_install`).
static void playhouse_tooltip_pressed(GtkGestureClick *gesture, int presses, double x, double y, gpointer data) {
    GtkWidget *widget = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(gesture));
    g_object_set_data(G_OBJECT(widget), "playhouse-tooltip-pressed", GINT_TO_POINTER(1));
    gtk_widget_set_has_tooltip(widget, FALSE);
}

static void playhouse_tooltip_pointer_left(GtkEventControllerMotion *motion, gpointer data) {
    GtkWidget *widget = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(motion));
    if (!g_object_get_data(G_OBJECT(widget), "playhouse-tooltip-pressed")) return;
    g_object_set_data(G_OBJECT(widget), "playhouse-tooltip-pressed", NULL);
    const char *text = gtk_widget_get_tooltip_text(widget);
    if (text && *text && !g_object_get_data(G_OBJECT(widget), "playhouse-tooltip-suppressed")) gtk_widget_set_has_tooltip(widget, TRUE);
}

/// Refuses a help tag while a context menu is open over the widget. Turning the subtree's tags
/// off when the menu opens misses one a press had already hidden: the right-click that opened
/// the menu over a card's token badge hid its tag, so it wasn't marked suppressed, and the
/// pointer leaving the badge for the menu turned it back on over the menu's items.
static gboolean playhouse_tooltip_query(GtkWidget *widget, int x, int y, gboolean keyboard, GtkTooltip *tooltip,
                                        gpointer data) {
    for (GtkWidget *ancestor = widget; ancestor; ancestor = gtk_widget_get_parent(ancestor)) {
        if (g_object_get_data(G_OBJECT(ancestor), "playhouse-menu-open")) {
            g_signal_stop_emission_by_name(widget, "query-tooltip");
            return FALSE;
        }
    }
    return FALSE;
}

/// Sets `widget`'s help tag. As AppKit's: a press hides it, and it stays hidden until the
/// pointer leaves the widget. GTK showed it again at once when the press changed its text under
/// the pointer (an epic's "Show the epic's tasks" became "Hide…" over the counts it uncovered).
static inline void playhouse_set_tooltip_text(GtkWidget *widget, const char *text) {
    playhouse_popups_install();
    gtk_widget_set_tooltip_text(widget, text);
    if (!gtk_widget_get_has_tooltip(widget)) return;
    if (!g_object_get_data(G_OBJECT(widget), "playhouse-tooltip-press")) {
        g_object_set_data(G_OBJECT(widget), "playhouse-tooltip-press", GINT_TO_POINTER(1));
        GtkGesture *press = gtk_gesture_click_new();
        gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(press), 0);
        gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(press), GTK_PHASE_CAPTURE);
        g_signal_connect(press, "pressed", G_CALLBACK(playhouse_tooltip_pressed), NULL);
        gtk_widget_add_controller(widget, GTK_EVENT_CONTROLLER(press));
        GtkEventController *motion = gtk_event_controller_motion_new();
        g_signal_connect(motion, "leave", G_CALLBACK(playhouse_tooltip_pointer_left), NULL);
        gtk_widget_add_controller(widget, motion);
        g_signal_connect(widget, "query-tooltip", G_CALLBACK(playhouse_tooltip_query), NULL);
    }
    if (g_object_get_data(G_OBJECT(widget), "playhouse-tooltip-pressed")) {
        gtk_widget_set_has_tooltip(widget, FALSE);
        return;
    }
    for (GtkWidget *ancestor = widget; ancestor; ancestor = gtk_widget_get_parent(ancestor)) {
        if (g_object_get_data(G_OBJECT(ancestor), "playhouse-menu-open")) {
            g_object_set_data(G_OBJECT(widget), "playhouse-tooltip-suppressed", GINT_TO_POINTER(1));
            gtk_widget_set_has_tooltip(widget, FALSE);
            return;
        }
    }
}

/// Puts `child` in the box (replacing any other) and moves it by the offset.
static inline void playhouse_offset_box_set(GtkWidget *box, GtkWidget *child, double x, double y) {
    GtkWidget *current = gtk_widget_get_first_child(box);
    if (current != child) {
        if (current) gtk_widget_unparent(current);
        if (child) gtk_widget_set_parent(child, box);
    }
    PlayhouseOffset *offset = g_object_get_data(G_OBJECT(box), "playhouse-offset");
    if (offset->x != x || offset->y != y) {
        offset->x = x;
        offset->y = y;
        gtk_widget_queue_allocate(box);
    }
}

/// Where `widget`'s top leading corner is in its innermost scrolled window's visible area (SwiftUI's
/// `.scrollView` coordinate space). Returns 1 with the point, 0 when no scrolled window holds the
/// widget, and -1 when GTK can't place it yet (not in a window, not laid out).
static inline int playhouse_scroll_origin(GtkWidget *widget, double *x, double *y) {
    GtkWidget *scroller = gtk_widget_get_parent(widget);
    while (scroller && !GTK_IS_SCROLLED_WINDOW(scroller)) scroller = gtk_widget_get_parent(scroller);
    if (!scroller) return gtk_widget_get_root(widget) ? 0 : -1;
    if (!gtk_widget_get_mapped(scroller)) return -1;
    graphene_point_t origin = GRAPHENE_POINT_INIT(0, 0);
    graphene_point_t point;
    if (!gtk_widget_compute_point(widget, scroller, &origin, &point)) return -1;
    *x = point.x;
    *y = point.y;
    return 1;
}

static gboolean playhouse_popover_escape_pressed(GtkEventControllerKey *controller, guint keyval, guint keycode,
                                                 GdkModifierType state, gpointer popover) {
    if (keyval == GDK_KEY_Escape) g_object_set_data(G_OBJECT(popover), "playhouse-closed-by-key", GINT_TO_POINTER(1));
    return FALSE;
}

/// Records an Escape pressed in the popover, so its close isn't taken for an outside click.
static inline void playhouse_popover_track_escape(void *popover) {
    GtkEventController *keys = gtk_event_controller_key_new();
    gtk_event_controller_set_propagation_phase(keys, GTK_PHASE_CAPTURE);
    g_signal_connect(keys, "key-pressed", G_CALLBACK(playhouse_popover_escape_pressed), popover);
    gtk_widget_add_controller(GTK_WIDGET(popover), keys);
}

static gboolean playhouse_focus_idle(gpointer data) {
    GtkWidget *widget = data;
    if (gtk_widget_get_mapped(widget)) gtk_widget_grab_focus(widget);
    g_object_unref(widget);
    return G_SOURCE_REMOVE;
}

/// After an autohide popover closed on a click outside it, focuses the editable text under the
/// pointer: GDK swallows that click, while macOS delivers the click that closes a transient
/// popover to the view under it, so clicking a text field with a popover open starts typing there.
static inline void playhouse_popover_focus_text_under_pointer(void *popover, void *anchor) {
    if (g_object_get_data(G_OBJECT(popover), "playhouse-closed-by-key")) return;
    GtkRoot *root = gtk_widget_get_root(GTK_WIDGET(anchor));
    if (!root) return;
    GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(root));
    GdkSeat *seat = gdk_display_get_default_seat(gdk_display_get_default());
    GdkDevice *pointer = seat ? gdk_seat_get_pointer(seat) : NULL;
    if (!surface || !pointer) return;
    double x = 0, y = 0, dx = 0, dy = 0;
    if (!gdk_surface_get_device_position(surface, pointer, &x, &y, NULL)) return;
    gtk_native_get_surface_transform(GTK_NATIVE(root), &dx, &dy);
    GtkWidget *picked = gtk_widget_pick(GTK_WIDGET(root), x - dx, y - dy, GTK_PICK_DEFAULT);
    for (GtkWidget *widget = picked; widget; widget = gtk_widget_get_parent(widget)) {
        gboolean editable = GTK_IS_EDITABLE(widget) ||
            (GTK_IS_TEXT_VIEW(widget) && gtk_text_view_get_editable(GTK_TEXT_VIEW(widget)));
        if (editable && gtk_widget_get_focusable(widget)) {
            g_idle_add(playhouse_focus_idle, g_object_ref(widget));
            return;
        }
    }
}

/// The widget `popover` points at: its parent, unless `playhouse_popover_keep_anchor_in_window`
/// moved it out of a scroll view.
static GtkWidget *playhouse_popover_anchor(GtkWidget *popover) {
    GtkWidget *anchor = g_object_get_data(G_OBJECT(popover), "playhouse-popover-anchor");
    return anchor ? anchor : gtk_widget_get_parent(popover);
}

static gboolean playhouse_popover_outside_scroll(GtkEventControllerScroll *controller, double dx, double dy, gpointer data) {
    GtkWidget *popover = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(controller));
    GtkWidget *anchor = playhouse_popover_anchor(popover);
    GtkRoot *root = anchor ? gtk_widget_get_root(anchor) : NULL;
    GdkSeat *seat = gdk_display_get_default_seat(gdk_display_get_default());
    GdkDevice *pointer = seat ? gdk_seat_get_pointer(seat) : NULL;
    if (!root || !pointer || dy == 0) return FALSE;
    double x = 0, y = 0, sx = 0, sy = 0;
    GdkSurface *own = gtk_native_get_surface(GTK_NATIVE(popover));
    if (own && gdk_surface_get_device_position(own, pointer, &x, &y, NULL)) {
        gtk_native_get_surface_transform(GTK_NATIVE(popover), &sx, &sy);
        // Over the popover itself, its own content scrolls.
        if (gtk_widget_pick(popover, x - sx, y - sy, GTK_PICK_DEFAULT)) return FALSE;
    }
    GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(root));
    if (!surface || !gdk_surface_get_device_position(surface, pointer, &x, &y, NULL)) return FALSE;
    gtk_native_get_surface_transform(GTK_NATIVE(root), &sx, &sy);
    GtkWidget *picked = gtk_widget_pick(GTK_WIDGET(root), x - sx, y - sy, GTK_PICK_DEFAULT);
    for (GtkWidget *widget = picked; widget; widget = gtk_widget_get_parent(widget)) {
        if (!GTK_IS_SCROLLED_WINDOW(widget)) continue;
        GtkAdjustment *adjustment = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(widget));
        double page = gtk_adjustment_get_page_size(adjustment);
        // A wheel click moves as far as GtkScrolledWindow's own: the page size to the 2/3.
        double step = gtk_event_controller_scroll_get_unit(controller) == GDK_SCROLL_UNIT_WHEEL ? pow(page, 2.0 / 3.0) : 1;
        double lower = gtk_adjustment_get_lower(adjustment), upper = gtk_adjustment_get_upper(adjustment) - page;
        double value = gtk_adjustment_get_value(adjustment) + dy * step;
        gtk_adjustment_set_value(adjustment, value < lower ? lower : (value > upper ? upper : value));
        return TRUE;
    }
    return FALSE;
}

/// Scrolls the window's scroll view under the pointer when the wheel turns outside an open
/// autohide popover. Its grab delivers those events to the popover, while a macOS transient
/// popover lets the window under the pointer scroll and stays open.
static inline void playhouse_popover_forward_outside_scroll(void *popover) {
    GtkEventController *scroll = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_VERTICAL);
    gtk_event_controller_set_propagation_phase(scroll, GTK_PHASE_CAPTURE);
    g_signal_connect(scroll, "scroll", G_CALLBACK(playhouse_popover_outside_scroll), NULL);
    gtk_widget_add_controller(GTK_WIDGET(popover), scroll);
}

/// Stops the viewport inside `scrolled` from scrolling to the widget that takes the focus.
static inline void playhouse_scrolled_window_disable_scroll_to_focus(void *scrolled) {
    GtkWidget *child = gtk_scrolled_window_get_child(GTK_SCROLLED_WINDOW(scrolled));
    if (child && GTK_IS_VIEWPORT(child)) gtk_viewport_set_scroll_to_focus(GTK_VIEWPORT(child), FALSE);
}

/// Points `popover` at the part of its anchor inside the window, with the anchor where this
/// frame's layout puts it: inside a scroll view, at its place in the content less the scroll
/// offset, since the allocations still hold the offset of the last frame.
static void playhouse_popover_clamp_anchor(GtkWidget *popover) {
    GtkWidget *anchor = playhouse_popover_anchor(popover);
    GtkWidget *parent = gtk_widget_get_parent(popover);
    GtkRoot *root = anchor ? gtk_widget_get_root(anchor) : NULL;
    graphene_rect_t origin;
    if (!root || !parent || !gtk_widget_compute_bounds(parent, GTK_WIDGET(root), &origin)) return;
    graphene_rect_t bounds;
    GtkWidget *scrolled = gtk_widget_get_ancestor(anchor, GTK_TYPE_SCROLLED_WINDOW);
    GtkWidget *viewport = scrolled ? gtk_scrolled_window_get_child(GTK_SCROLLED_WINDOW(scrolled)) : NULL;
    GtkWidget *content = viewport && GTK_IS_VIEWPORT(viewport) ? gtk_viewport_get_child(GTK_VIEWPORT(viewport)) : NULL;
    graphene_rect_t inContent, frame;
    if (content && gtk_widget_is_ancestor(anchor, content) && gtk_widget_compute_bounds(anchor, content, &inContent)
        && gtk_widget_compute_bounds(scrolled, GTK_WIDGET(root), &frame)) {
        GtkScrolledWindow *window = GTK_SCROLLED_WINDOW(scrolled);
        bounds = inContent;
        bounds.origin.x += frame.origin.x - gtk_adjustment_get_value(gtk_scrolled_window_get_hadjustment(window));
        bounds.origin.y += frame.origin.y - gtk_adjustment_get_value(gtk_scrolled_window_get_vadjustment(window));
    } else if (!gtk_widget_compute_bounds(anchor, GTK_WIDGET(root), &bounds)) {
        return;
    }
    double width = gtk_widget_get_width(GTK_WIDGET(root)), height = gtk_widget_get_height(GTK_WIDGET(root));
    double left = bounds.origin.x, top = bounds.origin.y;
    double right = left + bounds.size.width, bottom = top + bounds.size.height;
    // Inside the window, at least a point of it, nearest where the anchor is.
    double x0 = left < 0 ? 0 : (left > width - 1 ? width - 1 : left);
    double y0 = top < 0 ? 0 : (top > height - 1 ? height - 1 : top);
    double x1 = right > width ? width : (right < x0 + 1 ? x0 + 1 : right);
    double y1 = bottom > height ? height : (bottom < y0 + 1 ? y0 + 1 : bottom);
    // In the popover's parent's coordinates.
    GdkRectangle rect = {
        (int)floor(x0 - origin.origin.x), (int)floor(y0 - origin.origin.y), (int)ceil(x1 - x0), (int)ceil(y1 - y0),
    };
    GdkRectangle current;
    // GTK fills in the default rectangle even when there is no explicit pointing rectangle.
    // Setting an equal rectangle on a visible popover presents its surface again.
    gtk_popover_get_pointing_to(GTK_POPOVER(popover), &current);
    if (!gdk_rectangle_equal(&current, &rect)) {
        gtk_popover_set_pointing_to(GTK_POPOVER(popover), &rect);
    }
}

static gboolean playhouse_popover_clamp_tick(GtkWidget *popover, GdkFrameClock *clock, gpointer data) {
    playhouse_popover_clamp_anchor(popover);
    return G_SOURCE_CONTINUE;
}

/// Keeps what an open popover points at inside its window. GTK can't place the popup against
/// an anchor scrolled out of the window and closes it, while a macOS popover stays open at the
/// window's edge. A popover inside a scroll view moves to the scroll view's parent, which
/// scrolling doesn't move: GTK places a popover again whenever its parent is laid out, and a
/// scroll view keeps its reader's place by scrolling during a layout pass, after this frame's
/// anchor was set. The anchor is set as each frame starts, after the frame's scrolling; setting
/// it places the popup at once, and during a layout pass the popover can measure as nearly
/// nothing, which GTK then closes as too small.
static inline void playhouse_popover_keep_anchor_in_window(void *popover) {
    GtkWidget *widget = GTK_WIDGET(popover);
    GtkWidget *anchor = gtk_widget_get_parent(widget);
    GtkWidget *scrolled = anchor ? gtk_widget_get_ancestor(anchor, GTK_TYPE_SCROLLED_WINDOW) : NULL;
    GtkWidget *host = scrolled ? gtk_widget_get_parent(scrolled) : NULL;
    if (host) {
        g_object_set_data_full(G_OBJECT(widget), "playhouse-popover-anchor", g_object_ref(anchor), g_object_unref);
        g_object_ref(widget);
        gtk_widget_unparent(widget);
        gtk_widget_set_parent(widget, host);
        g_object_unref(widget);
        playhouse_popover_clamp_anchor(widget);
    }
    gtk_widget_add_tick_callback(widget, playhouse_popover_clamp_tick, NULL, NULL);
}

static gboolean playhouse_popover_hide_hook(GSignalInvocationHint *hint, guint count, const GValue *values, gpointer data) {
    GObject *object = g_value_get_object(&values[0]);
    if (!GTK_IS_POPOVER(object) || !g_object_get_data(object, "playhouse-reopens")) return TRUE;
    GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(object));
    // An outside click hides the popup's surface first, and Escape is recorded: a popdown with
    // the surface still shown is GTK's own, as when it found the popup placed too small.
    gboolean byGtk = surface && gdk_surface_get_mapped(surface) && !g_object_get_data(object, "playhouse-closed-by-key");
    g_object_set_data(object, "playhouse-closed-by-layout", GINT_TO_POINTER(byGtk));
    return TRUE;
}

/// Marks `popover` to tell, when it closes, whether GTK closed it on its own rather than the
/// person (`playhouse_popover_closed_by_layout`). GTK pops a popover down when the popup it
/// placed is smaller than its content, which happens when its anchor scrolls away within a
/// layout pass; a macOS popover stays open then, so the view opens it again.
static inline void playhouse_popover_track_layout_close(void *popover) {
    GObject *display = G_OBJECT(gdk_display_get_default());
    if (!g_object_get_data(display, "playhouse-popover-hide-hook")) {
        g_object_set_data(display, "playhouse-popover-hide-hook", display);
        g_signal_add_emission_hook(g_signal_lookup("hide", GTK_TYPE_WIDGET), 0, playhouse_popover_hide_hook, NULL, NULL);
    }
    g_object_set_data(G_OBJECT(popover), "playhouse-reopens", GINT_TO_POINTER(1));
}

static inline gboolean playhouse_popover_closed_by_layout(void *popover) {
    gboolean closed = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(popover), "playhouse-closed-by-layout"));
    g_object_set_data(G_OBJECT(popover), "playhouse-closed-by-layout", NULL);
    return closed;
}

/* Keep only the origin of a button activation. No key codes or text are retained. */
typedef struct {
    int source;
    gint64 marked_at;
} PlayhouseButtonOrigin;

static inline PlayhouseButtonOrigin *playhouse_button_origin(void *button) {
    return g_object_get_data(G_OBJECT(button), "playhouse-button-origin");
}

static inline void playhouse_mark_button_origin(void *button, int source) {
    PlayhouseButtonOrigin *origin = playhouse_button_origin(button);
    if (!origin) return;
    origin->source = source;
    origin->marked_at = g_get_monotonic_time();
}

static gboolean playhouse_button_input(GtkEventControllerLegacy *controller, GdkEvent *event, gpointer data) {
    switch (gdk_event_get_event_type(event)) {
    case GDK_BUTTON_RELEASE:
    case GDK_TOUCH_END:
        playhouse_mark_button_origin(data, 1);
        break;
    case GDK_KEY_PRESS:
        switch (gdk_key_event_get_keyval(event)) {
        case GDK_KEY_Return:
        case GDK_KEY_KP_Enter:
            playhouse_mark_button_origin(data, 3);
            break;
        case GDK_KEY_space:
            playhouse_mark_button_origin(data, 2);
            break;
        default:
            break;
        }
        break;
    default:
        break;
    }
    return FALSE;
}

static inline void playhouse_track_button_origin(void *button) {
    if (playhouse_button_origin(button)) return;
    PlayhouseButtonOrigin *origin = g_new0(PlayhouseButtonOrigin, 1);
    g_object_set_data_full(G_OBJECT(button), "playhouse-button-origin", origin, g_free);
    GtkEventController *controller = gtk_event_controller_legacy_new();
    gtk_event_controller_set_propagation_phase(controller, GTK_PHASE_CAPTURE);
    g_signal_connect(controller, "event", G_CALLBACK(playhouse_button_input), button);
    gtk_widget_add_controller(GTK_WIDGET(button), controller);
}

static inline int playhouse_consume_button_origin(void *button) {
    PlayhouseButtonOrigin *origin = playhouse_button_origin(button);
    if (!origin) return 0;
    int source = g_get_monotonic_time() - origin->marked_at <= 500 * G_TIME_SPAN_MILLISECOND ? origin->source : 0;
    origin->source = 0;
    return source;
}

static gboolean playhouse_shortcut_button_activate(GtkWidget *widget, GVariant *args, gpointer data) {
    GtkWidget *button = data;
    if (!gtk_widget_get_mapped(button) || !gtk_widget_is_sensitive(button)) return FALSE;
    playhouse_mark_button_origin(button, 4);
    return gtk_widget_activate(button);
}

/// Gives `button` a window-wide keyboard shortcut (as SwiftUI's `keyboardShortcut`): `keyval`
/// with `modifiers` activates it while its window has focus. A unicode `character` (non-zero)
/// names the key instead of `keyval`; both zero removes the shortcut. Re-applying the same
/// shortcut keeps the existing controller.
static inline void playhouse_gtk_set_button_shortcut(void *button, guint keyval, guint32 character, GdkModifierType modifiers, int beforeFocus) {
    if (character != 0) keyval = gdk_unicode_to_keyval(character);
    GObject *object = G_OBJECT(button);
    guint current = GPOINTER_TO_UINT(g_object_get_data(object, "playhouse-shortcut-keyval"));
    guint currentModifiers = GPOINTER_TO_UINT(g_object_get_data(object, "playhouse-shortcut-modifiers"));
    GtkEventController *existing = g_object_get_data(object, "playhouse-shortcut-controller");
    if (existing && current == keyval && currentModifiers == (guint)modifiers) return;
    if (existing) {
        gtk_widget_remove_controller(GTK_WIDGET(button), existing);
        g_object_set_data(object, "playhouse-shortcut-controller", NULL);
    }
    g_object_set_data(object, "playhouse-shortcut-keyval", GUINT_TO_POINTER(keyval));
    g_object_set_data(object, "playhouse-shortcut-modifiers", GUINT_TO_POINTER((guint)modifiers));
    if (keyval == 0) return;
    GtkShortcut *shortcut = gtk_shortcut_new(gtk_keyval_trigger_new(keyval, modifiers),
                                             gtk_callback_action_new(playhouse_shortcut_button_activate, button, NULL));
    GtkEventController *controller = gtk_shortcut_controller_new();
    gtk_shortcut_controller_set_scope(GTK_SHORTCUT_CONTROLLER(controller), GTK_SHORTCUT_SCOPE_GLOBAL);
    // `beforeFocus` takes the key before the focused widget, as a macOS key equivalent, for a
    // chord the focused widget would otherwise keep (the terminal toggle's Ctrl+`, Stop's Ctrl+.,
    // which a text view keeps for its emoji chooser). Other shortcuts wait for the focused
    // widget, since on Linux their Ctrl chords (Ctrl+N, Ctrl+[) are also a shell's and a text
    // field's keys.
    if (beforeFocus) gtk_event_controller_set_propagation_phase(controller, GTK_PHASE_CAPTURE);
    gtk_shortcut_controller_add_shortcut(GTK_SHORTCUT_CONTROLLER(controller), shortcut);
    gtk_widget_add_controller(GTK_WIDGET(button), controller);
    g_object_set_data(object, "playhouse-shortcut-controller", controller);
}

static gboolean playhouse_default_button_return(GtkWidget *widget, GVariant *args, gpointer data) {
    GtkWidget *button = data;
    if (!gtk_widget_get_mapped(button) || !gtk_widget_is_sensitive(button)) return FALSE;
    GtkWidget *focus = gtk_root_get_focus(gtk_widget_get_root(button));
    // A text control keeps its own Return (its submit action).
    if (focus && (GTK_IS_EDITABLE(focus) || GTK_IS_TEXT_VIEW(focus))) return FALSE;
    playhouse_mark_button_origin(button, 3);
    return gtk_widget_activate(button);
}

/// Makes `button` its window's default button, as a macOS default button: Return activates it
/// even while another button has keyboard focus (GTK focuses a window's first control, which
/// would take Return itself), but not while a text control has focus. 0 removes the role.
static inline void playhouse_gtk_set_default_button(void *button, int enabled) {
    GObject *object = G_OBJECT(button);
    GtkEventController *existing = g_object_get_data(object, "playhouse-default-controller");
    if ((existing != NULL) == (enabled != 0)) return;
    if (existing) {
        gtk_widget_remove_controller(GTK_WIDGET(button), existing);
        g_object_set_data(object, "playhouse-default-controller", NULL);
        return;
    }
    GtkShortcut *shortcut = gtk_shortcut_new(gtk_keyval_trigger_new(GDK_KEY_Return, 0),
                                             gtk_callback_action_new(playhouse_default_button_return, button, NULL));
    GtkEventController *controller = gtk_shortcut_controller_new();
    gtk_shortcut_controller_set_scope(GTK_SHORTCUT_CONTROLLER(controller), GTK_SHORTCUT_SCOPE_GLOBAL);
    // Before the focused control, which would otherwise take Return.
    gtk_event_controller_set_propagation_phase(controller, GTK_PHASE_CAPTURE);
    gtk_shortcut_controller_add_shortcut(GTK_SHORTCUT_CONTROLLER(controller), shortcut);
    gtk_widget_add_controller(GTK_WIDGET(button), controller);
    g_object_set_data(object, "playhouse-default-controller", controller);
}

/// Every button holding the cancel role, so Escape can pick one when a window maps several.
/// Each object file that calls `playhouse_gtk_set_cancel_button` gets its own copy of this static,
/// so only `PHGtkButton.applyShortcut` (GTKAtomControls.swift) may call it.
static GPtrArray *playhouse_cancel_buttons = NULL;

static void playhouse_cancel_button_gone(gpointer data, GObject *gone) {
    if (playhouse_cancel_buttons) g_ptr_array_remove(playhouse_cancel_buttons, gone);
}

static int playhouse_widget_depth(GtkWidget *widget) {
    int depth = 0;
    for (GtkWidget *parent = gtk_widget_get_parent(widget); parent; parent = gtk_widget_get_parent(parent)) depth++;
    return depth;
}

static gboolean playhouse_cancel_button_escape(GtkWidget *widget, GVariant *args, gpointer data) {
    GtkWidget *button = data;
    if (!gtk_widget_get_mapped(button) || !gtk_widget_is_sensitive(button)) return FALSE;
    // On Linux a page (Settings, the Plugin Catalog) shares the main window with what it embeds,
    // so several cancel buttons can be mapped at once: the most deeply nested one, the innermost
    // view's close, takes Escape, as the page's own window would on macOS.
    GtkRoot *root = gtk_widget_get_root(button);
    GtkWidget *chosen = button;
    int chosenDepth = playhouse_widget_depth(button);
    for (guint index = 0; playhouse_cancel_buttons && index < playhouse_cancel_buttons->len; index++) {
        GtkWidget *other = g_ptr_array_index(playhouse_cancel_buttons, index);
        if (other == button || gtk_widget_get_root(other) != root) continue;
        if (!gtk_widget_get_mapped(other) || !gtk_widget_is_sensitive(other)) continue;
        int depth = playhouse_widget_depth(other);
        if (depth > chosenDepth) { chosen = other; chosenDepth = depth; }
    }
    playhouse_mark_button_origin(chosen, 5);
    return gtk_widget_activate(chosen);
}

/// Makes `button` its window's cancel button, as SwiftUI's `.cancelAction`: Escape activates it
/// from anywhere in its window. It runs after the focused control, so a control or popover that
/// takes Escape itself keeps it. 0 removes the role.
static inline void playhouse_gtk_set_cancel_button(void *button, int enabled) {
    GObject *object = G_OBJECT(button);
    GtkEventController *existing = g_object_get_data(object, "playhouse-cancel-controller");
    if ((existing != NULL) == (enabled != 0)) return;
    if (!playhouse_cancel_buttons) playhouse_cancel_buttons = g_ptr_array_new();
    if (existing) {
        gtk_widget_remove_controller(GTK_WIDGET(button), existing);
        g_object_set_data(object, "playhouse-cancel-controller", NULL);
        g_ptr_array_remove(playhouse_cancel_buttons, button);
        g_object_weak_unref(object, playhouse_cancel_button_gone, NULL);
        return;
    }
    g_ptr_array_add(playhouse_cancel_buttons, button);
    g_object_weak_ref(object, playhouse_cancel_button_gone, NULL);
    GtkShortcut *shortcut = gtk_shortcut_new(gtk_keyval_trigger_new(GDK_KEY_Escape, 0),
                                             gtk_callback_action_new(playhouse_cancel_button_escape, button, NULL));
    GtkEventController *controller = gtk_shortcut_controller_new();
    gtk_shortcut_controller_set_scope(GTK_SHORTCUT_CONTROLLER(controller), GTK_SHORTCUT_SCOPE_GLOBAL);
    gtk_shortcut_controller_add_shortcut(GTK_SHORTCUT_CONTROLLER(controller), shortcut);
    gtk_widget_add_controller(GTK_WIDGET(button), controller);
    g_object_set_data(object, "playhouse-cancel-controller", controller);
}

/// SwiftUI's onAppear for a row of a lazy stack: `appeared` runs each time `widget` comes into
/// its scroll view's visible area (or, outside a scroll view, each time it is mapped), rather
/// than when it is created. `release` frees `context` when the widget goes away.
typedef struct {
    void *context;
    playhouse_signal_fn appeared;
    playhouse_release_fn release;
    GtkAdjustment *adjustment;
    gboolean visible;
} PlayhouseScrollAppearance;

static void playhouse_scroll_appearance_free(gpointer data) {
    PlayhouseScrollAppearance *watch = data;
    watch->release(watch->context);
    g_free(watch);
}

static void playhouse_scroll_appearance_check(GtkWidget *widget) {
    PlayhouseScrollAppearance *watch = g_object_get_data(G_OBJECT(widget), "playhouse-scroll-appearance");
    if (!watch) return;
    gboolean visible = FALSE;
    if (gtk_widget_get_mapped(widget)) {
        GtkWidget *scrolled = gtk_widget_get_ancestor(widget, GTK_TYPE_SCROLLED_WINDOW);
        graphene_rect_t bounds;
        if (!scrolled) {
            visible = TRUE;
        } else if (gtk_widget_compute_bounds(widget, scrolled, &bounds)) {
            int height = gtk_widget_get_height(scrolled);
            GtkAdjustment *adjustment = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(scrolled));
            // Scrolled to its end, a row laid out past the content's measured height (GTK can
            // measure wrapped text a little short) is as far into view as it can come.
            // (Before the scroll view has its size, its adjustment is all zeros: not yet at an end.)
            double page = gtk_adjustment_get_page_size(adjustment);
            gboolean atEnd = page > 0 && gtk_adjustment_get_value(adjustment) + page >= gtk_adjustment_get_upper(adjustment) - 1;
            visible = bounds.origin.y + bounds.size.height > 0 && (bounds.origin.y < height || atEnd);
        }
    }
    gboolean appeared = visible && !watch->visible;
    watch->visible = visible;
    if (appeared) watch->appeared(watch->context);
}

static gboolean playhouse_scroll_appearance_idle(gpointer data) {
    playhouse_scroll_appearance_check(GTK_WIDGET(data));
    return G_SOURCE_REMOVE;
}

/// Checks once the current layout pass is over, when the widget has its position.
static void playhouse_scroll_appearance_schedule(GtkWidget *widget) {
    g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, playhouse_scroll_appearance_idle, g_object_ref(widget), g_object_unref);
}

static void playhouse_scroll_appearance_mapped(GtkWidget *widget, gpointer data) {
    PlayhouseScrollAppearance *watch = g_object_get_data(G_OBJECT(widget), "playhouse-scroll-appearance");
    GtkWidget *scrolled = gtk_widget_get_ancestor(widget, GTK_TYPE_SCROLLED_WINDOW);
    if (watch && scrolled && !watch->adjustment) {
        // Connected to the widget's lifetime, so a row that goes away stops checking.
        watch->adjustment = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(scrolled));
        g_signal_connect_object(watch->adjustment, "value-changed", G_CALLBACK(playhouse_scroll_appearance_check), widget, G_CONNECT_SWAPPED);
        g_signal_connect_object(watch->adjustment, "changed", G_CALLBACK(playhouse_scroll_appearance_schedule), widget, G_CONNECT_SWAPPED);
    }
    playhouse_scroll_appearance_schedule(widget);
}

static void playhouse_scroll_appearance_unmapped(GtkWidget *widget, gpointer data) {
    PlayhouseScrollAppearance *watch = g_object_get_data(G_OBJECT(widget), "playhouse-scroll-appearance");
    if (watch) watch->visible = FALSE;
}

static inline void playhouse_gtk_on_scroll_appearance(GtkWidget *widget, void *context, playhouse_signal_fn appeared,
                                                      playhouse_release_fn release) {
    PlayhouseScrollAppearance *watch = g_new0(PlayhouseScrollAppearance, 1);
    watch->context = context;
    watch->appeared = appeared;
    watch->release = release;
    g_object_set_data_full(G_OBJECT(widget), "playhouse-scroll-appearance", watch, playhouse_scroll_appearance_free);
    g_signal_connect(widget, "map", G_CALLBACK(playhouse_scroll_appearance_mapped), NULL);
    g_signal_connect(widget, "unmap", G_CALLBACK(playhouse_scroll_appearance_unmapped), NULL);
    if (gtk_widget_get_mapped(widget)) playhouse_scroll_appearance_mapped(widget, NULL);
}

typedef struct {
    void *context;
    playhouse_signal_fn reached;
    playhouse_release_fn release;
    gboolean scheduled;
} PlayhouseScrollStartWatch;

static void playhouse_scroll_start_free(gpointer data) {
    PlayhouseScrollStartWatch *watch = data;
    watch->release(watch->context);
    g_free(watch);
}

static gboolean playhouse_scroll_start_check(gpointer data) {
    GtkWidget *scrolled = GTK_WIDGET(data);
    PlayhouseScrollStartWatch *watch = g_object_get_data(G_OBJECT(scrolled), "playhouse-scroll-start-watch");
    watch->scheduled = FALSE;
    if (gtk_widget_get_mapped(scrolled) && playhouse_scrolled_window_place_initial(scrolled)) {
        GtkAdjustment *adjustment = gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(scrolled));
        if (gtk_adjustment_get_value(adjustment) <= gtk_adjustment_get_lower(adjustment) + 1) {
            watch->reached(watch->context);
        }
    }
    return G_SOURCE_REMOVE;
}

static void playhouse_scroll_start_schedule(GtkWidget *scrolled) {
    PlayhouseScrollStartWatch *watch = g_object_get_data(G_OBJECT(scrolled), "playhouse-scroll-start-watch");
    if (!watch->scheduled) {
        watch->scheduled = TRUE;
        // Let GtkScrolledWindow apply the input before reading its new adjustment.
        g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, playhouse_scroll_start_check, g_object_ref(scrolled), g_object_unref);
    }
}

static gboolean playhouse_scroll_start_on_wheel(GtkEventControllerScroll *controller, double dx, double dy, gpointer data) {
    if (dy < 0) playhouse_scroll_start_schedule(GTK_WIDGET(data));
    return FALSE;
}

static void playhouse_scroll_start_on_edge(GtkWidget *scrolled, GtkPositionType edge, gpointer data) {
    if (edge == GTK_POS_TOP) playhouse_scroll_start_schedule(scrolled);
}

static gboolean playhouse_scroll_start_on_key(GtkWidget *scrolled, GtkScrollType type, gboolean horizontal, gpointer data) {
    if (!horizontal && (type == GTK_SCROLL_STEP_UP || type == GTK_SCROLL_PAGE_UP || type == GTK_SCROLL_STEP_BACKWARD
        || type == GTK_SCROLL_PAGE_BACKWARD || type == GTK_SCROLL_START)) {
        playhouse_scroll_start_schedule(scrolled);
    }
    return FALSE;
}

/// Requests older content only when upward input reaches the scroll view's start.
static inline void playhouse_gtk_watch_scroll_start(GtkWidget *scrolled, void *context,
                                                  playhouse_signal_fn reached, playhouse_release_fn release) {
    if (g_object_get_data(G_OBJECT(scrolled), "playhouse-scroll-start-watch")) {
        release(context);
        return;
    }
    PlayhouseScrollStartWatch *watch = g_new0(PlayhouseScrollStartWatch, 1);
    watch->context = context;
    watch->reached = reached;
    watch->release = release;
    g_object_set_data_full(G_OBJECT(scrolled), "playhouse-scroll-start-watch", watch, playhouse_scroll_start_free);
    GtkEventController *wheel = gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_VERTICAL);
    gtk_event_controller_set_propagation_phase(wheel, GTK_PHASE_CAPTURE);
    g_signal_connect(wheel, "scroll", G_CALLBACK(playhouse_scroll_start_on_wheel), scrolled);
    gtk_widget_add_controller(scrolled, wheel);
    // Like wheel input, keyboard actions can arrive when the scroll view is already at its start.
    // Edge arrival also covers the last part of a kinetic scroll after input has stopped.
    g_signal_connect(scrolled, "scroll-child", G_CALLBACK(playhouse_scroll_start_on_key), NULL);
    g_signal_connect(scrolled, "edge-reached", G_CALLBACK(playhouse_scroll_start_on_edge), NULL);
}

// MARK: Hover-reveal scrollers

/// GTK fades an overlay scrollbar out (its opacity) a moment after the pointer stops; while the
/// pointer is over the scroll view, the opacity is held up instead.
static void playhouse_reveal_bar_opacity(GObject *bar, GParamSpec *pspec, gpointer data) {
    if (g_object_get_data(bar, "playhouse-reveal-hovered") && gtk_widget_get_opacity(GTK_WIDGET(bar)) < 1.0)
        gtk_widget_set_opacity(GTK_WIDGET(bar), 1.0);
}

static void playhouse_reveal_set(GtkWidget *window, gboolean hovered) {
    GtkWidget *bars[2] = {
        gtk_scrolled_window_get_vscrollbar(GTK_SCROLLED_WINDOW(window)),
        gtk_scrolled_window_get_hscrollbar(GTK_SCROLLED_WINDOW(window)),
    };
    for (int i = 0; i < 2; i++) {
        GtkWidget *bar = bars[i];
        if (!bar) continue;
        if (!g_object_get_data(G_OBJECT(bar), "playhouse-reveal-watched")) {
            g_object_set_data(G_OBJECT(bar), "playhouse-reveal-watched", GINT_TO_POINTER(1));
            g_signal_connect(bar, "notify::opacity", G_CALLBACK(playhouse_reveal_bar_opacity), NULL);
        }
        g_object_set_data(G_OBJECT(bar), "playhouse-reveal-hovered", GINT_TO_POINTER(hovered ? 1 : 0));
        gtk_widget_set_opacity(bar, hovered ? 1.0 : 0.0);
    }
}

/// Whether the pointer lies over `widget`: GTK also sends a leave when the widget under the
/// pointer changes as the view re-renders, with the pointer still over the scroll view.
static gboolean playhouse_pointer_inside(GtkWidget *widget) {
    GtkNative *native = gtk_widget_get_native(widget);
    GdkSurface *surface = native ? gtk_native_get_surface(native) : NULL;
    GdkSeat *seat = gdk_display_get_default_seat(gtk_widget_get_display(widget));
    GdkDevice *pointer = seat ? gdk_seat_get_pointer(seat) : NULL;
    double x, y, dx, dy;
    if (!surface || !pointer || !gdk_surface_get_device_position(surface, pointer, &x, &y, NULL)) return FALSE;
    gtk_native_get_surface_transform(native, &dx, &dy);
    graphene_point_t point = GRAPHENE_POINT_INIT((float)(x - dx), (float)(y - dy)), local;
    if (!gtk_widget_compute_point(GTK_WIDGET(native), widget, &point, &local)) return FALSE;
    return gtk_widget_contains(widget, local.x, local.y);
}

static void playhouse_reveal_update(GtkWidget *window, gboolean hovered) {
    if (GPOINTER_TO_INT(g_object_get_data(G_OBJECT(window), "playhouse-reveal-hovered")) == (hovered ? 1 : 0)) return;
    g_object_set_data(G_OBJECT(window), "playhouse-reveal-hovered", GINT_TO_POINTER(hovered ? 1 : 0));
    playhouse_reveal_set(window, hovered);
}

static void playhouse_reveal_enter(GtkEventControllerMotion *motion, double x, double y, gpointer data) {
    playhouse_reveal_update(gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(motion)), TRUE);
}

static void playhouse_reveal_leave(GtkEventControllerMotion *motion, gpointer data) {
    GtkWidget *window = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(motion));
    if (!playhouse_pointer_inside(window)) playhouse_reveal_update(window, FALSE);
}

static inline void playhouse_gtk_hover_reveal_scrollers(GtkWidget *content);

static void playhouse_reveal_realized(GtkWidget *content, gpointer data) {
    playhouse_gtk_hover_reveal_scrollers(content);
}

/// As macOS's `hoverRevealScrollers`: the scroll view enclosing `content` keeps its overlay
/// scrollbars shown while the pointer is over it and hides them once it leaves. Idempotent; a
/// `content` not yet in a scroll view installs once it is realized.
static inline void playhouse_gtk_hover_reveal_scrollers(GtkWidget *content) {
    GtkWidget *window = gtk_widget_get_ancestor(content, GTK_TYPE_SCROLLED_WINDOW);
    if (!window) {
        if (!g_object_get_data(G_OBJECT(content), "playhouse-reveal-pending")) {
            g_object_set_data(G_OBJECT(content), "playhouse-reveal-pending", GINT_TO_POINTER(1));
            g_signal_connect(content, "realize", G_CALLBACK(playhouse_reveal_realized), NULL);
        }
        return;
    }
    if (g_object_get_data(G_OBJECT(window), "playhouse-hover-reveal")) return;
    g_object_set_data(G_OBJECT(window), "playhouse-hover-reveal", GINT_TO_POINTER(1));
    GtkEventController *motion = gtk_event_controller_motion_new();
    g_signal_connect(motion, "enter", G_CALLBACK(playhouse_reveal_enter), NULL);
    g_signal_connect(motion, "motion", G_CALLBACK(playhouse_reveal_enter), NULL);
    g_signal_connect(motion, "leave", G_CALLBACK(playhouse_reveal_leave), NULL);
    gtk_widget_add_controller(window, motion);
}

/// Adds `css` to every widget on the default display, above the theme.
static inline void playhouse_gtk_add_app_css(const char *css) {
    GtkCssProvider *provider = gtk_css_provider_new();
    gtk_css_provider_load_from_string(provider, css);
    gtk_style_context_add_provider_for_display(gdk_display_get_default(), GTK_STYLE_PROVIDER(provider),
                                               GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_object_unref(provider);
}

static gboolean playhouse_window_shortcut_activated(GtkWidget *widget, GVariant *args, gpointer data) {
    PlayhouseSignalHandler *handler = data;
    handler->callback(handler->context);
    return TRUE;
}

/// Runs `callback` when `keyval` with `modifiers` is pressed anywhere in `widget`'s window, as a
/// macOS menu command's key equivalent does with no button to activate.
static inline void playhouse_gtk_add_window_shortcut(GtkWidget *widget, guint keyval, GdkModifierType modifiers,
                                                     void *context, playhouse_signal_fn callback) {
    PlayhouseSignalHandler *handler = g_new0(PlayhouseSignalHandler, 1);
    handler->context = context;
    handler->callback = callback;
    GtkShortcut *shortcut = gtk_shortcut_new(gtk_keyval_trigger_new(keyval, modifiers),
                                             gtk_callback_action_new(playhouse_window_shortcut_activated, handler, g_free));
    GtkEventController *controller = gtk_shortcut_controller_new();
    gtk_shortcut_controller_set_scope(GTK_SHORTCUT_CONTROLLER(controller), GTK_SHORTCUT_SCOPE_GLOBAL);
    gtk_shortcut_controller_add_shortcut(GTK_SHORTCUT_CONTROLLER(controller), shortcut);
    gtk_widget_add_controller(widget, controller);
}

/// Gives `widget`'s window a hidden titlebar before GTK realizes it: GTK then decorates the window
/// itself (client-side decorations) without its default header bar, and asks the window manager
/// for no frame, so the window's content (`PHGtkWindowTitleBar`) starts at its top edge. Without
/// a compositor GTK draws a solid frame around such a window instead of a shadow; the window's
/// content is drawn edge to edge, as a macOS window's is, so that frame is removed too.
static inline void playhouse_gtk_hide_window_titlebar(GtkWidget *widget) {
    GtkWindow *window = GTK_WINDOW(widget);
    if (gtk_window_get_titlebar(window) != NULL) return;
    if (gtk_widget_get_realized(widget)) {
        g_warning("playhouse_gtk_hide_window_titlebar: the window is already realized, so it keeps GTK's title bar");
        return;
    }
    GtkWidget *titlebar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
    gtk_widget_set_visible(titlebar, FALSE);
    gtk_window_set_titlebar(window, titlebar);
    gtk_widget_add_css_class(widget, "playhouse-own-titlebar");
    if (!g_object_get_data(G_OBJECT(gdk_display_get_default()), "playhouse-own-titlebar-css")) {
        g_object_set_data(G_OBJECT(gdk_display_get_default()), "playhouse-own-titlebar-css", GINT_TO_POINTER(1));
        playhouse_gtk_add_app_css("window.playhouse-own-titlebar.solid-csd { margin: 0; padding: 0; border: none; border-radius: 0; box-shadow: none; }");
    }
}

static gboolean playhouse_window_skip_debugging(GtkWindow *window, gboolean toggle, gpointer data) {
    // Not handled: the key goes on to the window's own shortcuts.
    g_signal_stop_emission_by_name(window, "enable-debugging");
    return FALSE;
}

static void playhouse_disable_inspector_keys_on_root(GtkWidget *widget, GParamSpec *pspec, gpointer data) {
    GtkRoot *root = gtk_widget_get_root(widget);
    if (!GTK_IS_WINDOW(root) || g_object_get_data(G_OBJECT(root), "playhouse-inspector-keys-off")) return;
    g_object_set_data(G_OBJECT(root), "playhouse-inspector-keys-off", GINT_TO_POINTER(1));
    g_signal_connect(root, "enable-debugging", G_CALLBACK(playhouse_window_skip_debugging), NULL);
}

/// GTK's own Ctrl+Shift+D and Ctrl+Shift+I open its Inspector (where no GSettings schema turns
/// them off), which takes those keys from the app: Ctrl+Shift+D is the Done archive's shortcut,
/// macOS's Shift-Command-D. `widget`'s window passes them on to its shortcuts instead.
static inline void playhouse_gtk_disable_inspector_keys(GtkWidget *widget) {
    playhouse_disable_inspector_keys_on_root(widget, NULL, NULL);
    g_signal_connect(widget, "notify::root", G_CALLBACK(playhouse_disable_inspector_keys_on_root), NULL);
}

/// A menu row's checkmark state, read as a checked control (macOS's checked menu item).
static inline void playhouse_gtk_accessibility_checked(GtkWidget *widget, int checked) {
    gtk_accessible_update_state(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_STATE_CHECKED, checked ? GTK_ACCESSIBLE_TRISTATE_TRUE : GTK_ACCESSIBLE_TRISTATE_FALSE, -1);
}

/// Escape anywhere in the window while `anchor` is mapped: the key controller sits on the window
/// (a capture-phase controller on a widget sees keys only while the focus is inside it, and the
/// monitor's own widget takes no room and never holds the focus), added on map, removed on unmap.
typedef void (*playhouse_escape_fn)(void *context);

typedef struct {
    void *context;
    playhouse_escape_fn escaped;
    playhouse_release_fn release;
    GtkEventController *controller;
    GtkWidget *root;
} PlayhouseEscapeMonitor;

static gboolean playhouse_escape_monitor_key(GtkEventControllerKey *controller, guint keyval, guint keycode, GdkModifierType state, gpointer data) {
    PlayhouseEscapeMonitor *monitor = data;
    if (keyval != GDK_KEY_Escape) return FALSE;
    monitor->escaped(monitor->context);
    // Taken, as macOS's monitor takes it: Escape doesn't also reach the focused control.
    return TRUE;
}

static void playhouse_escape_monitor_detach(PlayhouseEscapeMonitor *monitor) {
    if (monitor->controller && monitor->root) {
        gtk_widget_remove_controller(monitor->root, monitor->controller);
        g_object_remove_weak_pointer(G_OBJECT(monitor->root), (gpointer *)&monitor->root);
    }
    monitor->controller = NULL;
    monitor->root = NULL;
}

static void playhouse_escape_monitor_mapped(GtkWidget *anchor, gpointer data) {
    PlayhouseEscapeMonitor *monitor = data;
    playhouse_escape_monitor_detach(monitor);
    GtkRoot *root = gtk_widget_get_root(anchor);
    if (!root) return;
    monitor->root = GTK_WIDGET(root);
    g_object_add_weak_pointer(G_OBJECT(monitor->root), (gpointer *)&monitor->root);
    monitor->controller = gtk_event_controller_key_new();
    gtk_event_controller_set_propagation_phase(monitor->controller, GTK_PHASE_CAPTURE);
    g_signal_connect(monitor->controller, "key-pressed", G_CALLBACK(playhouse_escape_monitor_key), monitor);
    gtk_widget_add_controller(monitor->root, monitor->controller);
}

static void playhouse_escape_monitor_unmapped(GtkWidget *anchor, gpointer data) {
    playhouse_escape_monitor_detach(data);
}

static void playhouse_escape_monitor_free(gpointer data, GClosure *closure) {
    PlayhouseEscapeMonitor *monitor = data;
    playhouse_escape_monitor_detach(monitor);
    if (monitor->release) monitor->release(monitor->context);
    g_free(monitor);
}

static inline void playhouse_gtk_escape_monitor(GtkWidget *anchor, void *context, playhouse_escape_fn escaped, playhouse_release_fn release) {
    PlayhouseEscapeMonitor *monitor = g_new0(PlayhouseEscapeMonitor, 1);
    monitor->context = context;
    monitor->escaped = escaped;
    monitor->release = release;
    g_signal_connect(anchor, "map", G_CALLBACK(playhouse_escape_monitor_mapped), monitor);
    g_signal_connect_data(anchor, "unmap", G_CALLBACK(playhouse_escape_monitor_unmapped), monitor, playhouse_escape_monitor_free, 0);
    if (gtk_widget_get_mapped(anchor)) playhouse_escape_monitor_mapped(anchor, monitor);
}

/// Calls `clicked` when a mouse button is pressed outside the sheet window holding `anchor`, on
/// the window the sheet belongs to, as a click outside a macOS sheet dismisses it. A modal sheet
/// holds GTK's grab, so a press on its parent window is delivered through the sheet: the press is
/// told apart by the surface it happened on. `release` frees `context` with the monitor.
typedef struct {
    void *context;
    playhouse_escape_fn clicked;
    playhouse_release_fn release;
    GtkWidget *sheet;
    GtkWidget *parent;
    GtkEventController *sheetController;
    GtkEventController *parentController;
} PlayhouseSheetOutsideClick;

static void playhouse_sheet_outside_pressed(GtkGestureClick *gesture, int presses, double x, double y, gpointer data) {
    PlayhouseSheetOutsideClick *monitor = data;
    if (!monitor->sheet) return;
    GdkEvent *event = gtk_event_controller_get_current_event(GTK_EVENT_CONTROLLER(gesture));
    GdkSurface *surface = event ? gdk_event_get_surface(event) : NULL;
    if (surface && surface == gtk_native_get_surface(GTK_NATIVE(monitor->sheet))) return;
    monitor->clicked(monitor->context);
}

static GtkEventController *playhouse_sheet_outside_controller(GtkWidget *widget, PlayhouseSheetOutsideClick *monitor) {
    GtkGesture *gesture = gtk_gesture_click_new();
    gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(gesture), 0);
    gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(gesture), GTK_PHASE_CAPTURE);
    g_signal_connect(gesture, "pressed", G_CALLBACK(playhouse_sheet_outside_pressed), monitor);
    gtk_widget_add_controller(widget, GTK_EVENT_CONTROLLER(gesture));
    return GTK_EVENT_CONTROLLER(gesture);
}

static void playhouse_sheet_outside_detach(PlayhouseSheetOutsideClick *monitor) {
    if (monitor->sheet) {
        if (monitor->sheetController) gtk_widget_remove_controller(monitor->sheet, monitor->sheetController);
        g_object_remove_weak_pointer(G_OBJECT(monitor->sheet), (gpointer *)&monitor->sheet);
    }
    if (monitor->parent) {
        if (monitor->parentController) gtk_widget_remove_controller(monitor->parent, monitor->parentController);
        g_object_remove_weak_pointer(G_OBJECT(monitor->parent), (gpointer *)&monitor->parent);
    }
    monitor->sheet = monitor->parent = NULL;
    monitor->sheetController = monitor->parentController = NULL;
}

static void playhouse_sheet_outside_mapped(GtkWidget *anchor, gpointer data) {
    PlayhouseSheetOutsideClick *monitor = data;
    playhouse_sheet_outside_detach(monitor);
    GtkRoot *root = gtk_widget_get_root(anchor);
    if (!root || !GTK_IS_WINDOW(root)) return;
    monitor->sheet = GTK_WIDGET(root);
    g_object_add_weak_pointer(G_OBJECT(monitor->sheet), (gpointer *)&monitor->sheet);
    monitor->sheetController = playhouse_sheet_outside_controller(monitor->sheet, monitor);
    GtkWindow *parent = gtk_window_get_transient_for(GTK_WINDOW(root));
    if (parent) {
        monitor->parent = GTK_WIDGET(parent);
        g_object_add_weak_pointer(G_OBJECT(monitor->parent), (gpointer *)&monitor->parent);
        monitor->parentController = playhouse_sheet_outside_controller(monitor->parent, monitor);
    }
}

static void playhouse_sheet_outside_unmapped(GtkWidget *anchor, gpointer data) {
    playhouse_sheet_outside_detach(data);
}

static void playhouse_sheet_outside_free(gpointer data, GClosure *closure) {
    PlayhouseSheetOutsideClick *monitor = data;
    playhouse_sheet_outside_detach(monitor);
    if (monitor->release) monitor->release(monitor->context);
    g_free(monitor);
}

static inline void playhouse_gtk_sheet_outside_click(GtkWidget *anchor, void *context, playhouse_escape_fn clicked, playhouse_release_fn release) {
    PlayhouseSheetOutsideClick *monitor = g_new0(PlayhouseSheetOutsideClick, 1);
    monitor->context = context;
    monitor->clicked = clicked;
    monitor->release = release;
    g_signal_connect(anchor, "map", G_CALLBACK(playhouse_sheet_outside_mapped), monitor);
    g_signal_connect_data(anchor, "unmap", G_CALLBACK(playhouse_sheet_outside_unmapped), monitor, playhouse_sheet_outside_free, 0);
    if (gtk_widget_get_mapped(anchor)) playhouse_sheet_outside_mapped(anchor, monitor);
}

/// Calls `changed` with 1 as the pointer enters `widget` (or one of its children) and 0 as it
/// leaves, as SwiftCrossUI's `onHover` does without wrapping the widget in a hover target of its
/// own; `release` frees `context` with the controller.
typedef void (*playhouse_hover_fn)(void *context, int inside);

typedef struct {
    void *context;
    playhouse_hover_fn changed;
    playhouse_release_fn release;
} PlayhouseHoverHandler;

static void playhouse_hover_handler_free(gpointer data) {
    PlayhouseHoverHandler *handler = data;
    handler->release(handler->context);
    g_free(handler);
}

static void playhouse_hover_entered(GtkEventControllerMotion *controller, double x, double y, gpointer data) {
    PlayhouseHoverHandler *handler = data;
    handler->changed(handler->context, 1);
}

static void playhouse_hover_left(GtkEventControllerMotion *controller, gpointer data) {
    PlayhouseHoverHandler *handler = data;
    handler->changed(handler->context, 0);
}

static inline void playhouse_gtk_add_hover_handler(GtkWidget *widget, void *context, playhouse_hover_fn changed,
                                                   playhouse_release_fn release) {
    GtkEventController *controller = gtk_event_controller_motion_new();
    PlayhouseHoverHandler *handler = g_new0(PlayhouseHoverHandler, 1);
    handler->context = context;
    handler->changed = changed;
    handler->release = release;
    g_object_set_data_full(G_OBJECT(controller), "playhouse-hover-handler", handler, playhouse_hover_handler_free);
    g_signal_connect(controller, "enter", G_CALLBACK(playhouse_hover_entered), handler);
    g_signal_connect(controller, "leave", G_CALLBACK(playhouse_hover_left), handler);
    gtk_widget_add_controller(widget, controller);
}

// MARK: Performance log

/// The performance harness's event log (`scripts/linux/perf`), written only while the app runs
/// with PLAYHOUSE_LINUX_PERF set to its path. Each line is `<event> <monotonic µs> …`, on the
/// clock the harness reads, so it can time an input it sent to the frames that followed:
///   render <t> <toplevel|popup> <native type> <surface> <layouts> <commits> <texts> <gtk layout µs> <paint µs>
///                                   a frame that drew the surface finished, with the
///                                   SwiftCrossUI layout work done since the previous frame and
///                                   the time its frame clock spent in GTK's layout (measure and
///                                   allocate) and paint (snapshot and render) phases
///   surface-mapped <t> <kind> <type> <surface>, surface-unmapped …
///   map <t> <id> <x> <y> <w> <h> <native type>, unmap <t> <id>
///                                   a widget whose identifier starts with one of
///                                   PLAYHOUSE_LINUX_PERF_WATCH's comma-separated prefixes was
///                                   mapped (with its bounds in its window) or unmapped
///   mark <t> <name>                 a point the app reports itself (`playhouse_perf_mark`)
///   beat <t>                        the main loop is free (every 250 ms)
///   stall <start> <end>             the main loop ran nothing else for over 100 ms
///   where <t> <id> <x> <y> <w> <h> <native type>, then located <t>
///                                   on SIGHUP, every mapped watched widget's current bounds
///   ticker <t> <on|off>             SIGUSR1 stops the beats and stall checks, so they add no
///                                   wakeups while the harness measures idle CPU; SIGUSR2 resumes
typedef void (*playhouse_perf_stats_fn)(long *layouts, long *commits, long *texts);

typedef struct {
    FILE *out;
    char **watch;
    playhouse_perf_stats_fn stats;
    long layouts, commits, texts;
    gint64 phaseStart, layoutTime, paintTime;
    gpointer phaseClock;
    guint ticker;
    gint64 lastTick, lastBeat;
    const char *toplevelRendered, *popupRendered;
    GdkSurface *toplevelSurface, *popupSurface;
    GPtrArray *mapped;
} PlayhousePerfLog;

/// One log per process. Swift emits a header's static functions into each object file that
/// inlines them, so the state hangs off the display rather than a static variable.
static PlayhousePerfLog *playhouse_perf_log(void) {
    static PlayhousePerfLog none;
    GdkDisplay *display = gdk_display_get_default();
    PlayhousePerfLog *log = display ? g_object_get_data(G_OBJECT(display), "playhouse-perf-log") : NULL;
    return log ? log : &none;
}

static inline void playhouse_perf_mark(const char *name) {
    PlayhousePerfLog *log = playhouse_perf_log();
    if (log->out) fprintf(log->out, "mark %lld %s\n", (long long)g_get_monotonic_time(), name);
}

static const char *playhouse_perf_surface_kind(GdkSurface *surface) {
    return GDK_IS_POPUP(surface) ? "popup" : "toplevel";
}

/// GTK's own `render` handler stops the signal's emission, so a surface's drawing is seen from
/// an emission hook, and its frame is logged once the frame clock finishes the frame.
static gboolean playhouse_perf_rendering(GSignalInvocationHint *hint, guint count, const GValue *values, gpointer data) {
    PlayhousePerfLog *log = playhouse_perf_log();
    GdkSurface *surface = g_value_get_object(&values[0]);
    const char *type = g_object_get_data(G_OBJECT(surface), "playhouse-perf");
    if (GDK_IS_POPUP(surface)) {
        log->popupRendered = type ? type : "popup";
        log->popupSurface = surface;
    } else {
        log->toplevelRendered = type ? type : "toplevel";
        log->toplevelSurface = surface;
    }
    return TRUE;
}

/// Writes `<kind> <t> <id> <x> <y> <w> <h> <native type>` when the widget's identifier is watched.
static void playhouse_perf_write_bounds(PlayhousePerfLog *log, const char *kind, long long now, GtkWidget *widget) {
    const char *identifier = gtk_buildable_get_buildable_id(GTK_BUILDABLE(widget));
    if (!identifier) return;
    for (char **prefix = log->watch; *prefix; prefix++) {
        if (**prefix && g_str_has_prefix(identifier, *prefix)) {
            graphene_rect_t bounds;
            GtkWidget *native = GTK_WIDGET(gtk_widget_get_native(widget));
            if (!native || !gtk_widget_compute_bounds(widget, native, &bounds)) graphene_rect_init(&bounds, -1, -1, 0, 0);
            fprintf(log->out, "%s %lld %s %.0f %.0f %.0f %.0f %s\n", kind, now, identifier, bounds.origin.x, bounds.origin.y,
                    bounds.size.width, bounds.size.height, native ? G_OBJECT_TYPE_NAME(native) : "-");
            return;
        }
    }
}

/// Reports the watched widgets mapped since the last frame. An atom names its widget after
/// inserting it, so the identifier is read once the frame that shows it is done.
static void playhouse_perf_report_mapped(PlayhousePerfLog *log) {
    if (!log->mapped || !log->mapped->len) return;
    long long now = (long long)g_get_monotonic_time();
    for (guint index = 0; index < log->mapped->len; index++) {
        GtkWidget *widget = g_ptr_array_index(log->mapped, index);
        if (gtk_widget_get_mapped(widget)) playhouse_perf_write_bounds(log, "map", now, widget);
    }
    g_ptr_array_set_size(log->mapped, 0);
}

static void playhouse_perf_locate_widget(PlayhousePerfLog *log, long long now, GtkWidget *widget) {
    if (!gtk_widget_get_mapped(widget)) return;
    playhouse_perf_write_bounds(log, "where", now, widget);
    for (GtkWidget *child = gtk_widget_get_first_child(widget); child; child = gtk_widget_get_next_sibling(child))
        playhouse_perf_locate_widget(log, now, child);
}

/// SIGHUP: writes a `where` line with the current bounds of every mapped watched widget, then
/// `located`, so the harness finds controls without reading the accessibility tree (a client
/// reading it makes GTK send D-Bus updates for every change, which would slow what it measures).
static gboolean playhouse_perf_locate(gpointer data) {
    PlayhousePerfLog *log = playhouse_perf_log();
    long long now = (long long)g_get_monotonic_time();
    GListModel *windows = gtk_window_get_toplevels();
    for (guint index = 0; log->watch && index < g_list_model_get_n_items(windows); index++) {
        GtkWidget *window = g_list_model_get_item(windows, index);
        playhouse_perf_locate_widget(log, now, window);
        g_object_unref(window);
    }
    fprintf(log->out, "located %lld\n", now);
    return G_SOURCE_CONTINUE;
}

static void playhouse_perf_frame_painted(GdkFrameClock *clock, gpointer data) {
    PlayhousePerfLog *log = playhouse_perf_log();
    playhouse_perf_report_mapped(log);
    if (!log->toplevelRendered && !log->popupRendered) return;
    long layouts = 0, commits = 0, texts = 0;
    if (log->stats) log->stats(&layouts, &commits, &texts);
    long long now = (long long)g_get_monotonic_time();
    if (log->toplevelRendered)
        fprintf(log->out, "render %lld toplevel %s %p %ld %ld %ld %lld %lld\n", now, log->toplevelRendered, log->toplevelSurface,
                layouts - log->layouts, commits - log->commits, texts - log->texts,
                (long long)log->layoutTime, (long long)log->paintTime);
    if (log->popupRendered)
        fprintf(log->out, "render %lld popup %s %p %ld %ld %ld %lld %lld\n", now, log->popupRendered, log->popupSurface,
                log->toplevelRendered ? 0 : layouts - log->layouts, log->toplevelRendered ? 0 : commits - log->commits,
                log->toplevelRendered ? 0 : texts - log->texts,
                log->toplevelRendered ? 0 : (long long)log->layoutTime, log->toplevelRendered ? 0 : (long long)log->paintTime);
    log->layouts = layouts; log->commits = commits; log->texts = texts;
    log->layoutTime = log->paintTime = 0;
    log->toplevelRendered = log->popupRendered = NULL;
}

/// A frame clock phase starts (an emission hook, which runs before every handler, GDK's own
/// included) and ends (connected after them).
static gboolean playhouse_perf_phase_started(GSignalInvocationHint *hint, guint count, const GValue *values, gpointer data) {
    PlayhousePerfLog *log = playhouse_perf_log();
    log->phaseStart = g_get_monotonic_time();
    log->phaseClock = g_value_get_object(&values[0]);
    return TRUE;
}

static void playhouse_perf_phase_ended(GdkFrameClock *clock, gpointer data) {
    PlayhousePerfLog *log = playhouse_perf_log();
    // Only the followed clocks end a phase; another clock's start (one never followed) is dropped.
    if (!log->phaseStart || log->phaseClock != (gpointer)clock) return;
    gint64 elapsed = g_get_monotonic_time() - log->phaseStart;
    if (data) log->paintTime += elapsed; else log->layoutTime += elapsed;
    log->phaseStart = 0;
}

static void playhouse_perf_surface_mapped(GdkSurface *surface, GParamSpec *spec, gpointer data) {
    fprintf(playhouse_perf_log()->out, "surface-%s %lld %s %s %p\n", gdk_surface_get_mapped(surface) ? "mapped" : "unmapped",
            (long long)g_get_monotonic_time(), playhouse_perf_surface_kind(surface), (const char *)data, (void *)surface);
}

/// Follows the frames of a native widget's surface (a window, a popover) once.
static void playhouse_perf_follow_native(GtkWidget *widget) {
    GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(widget));
    if (!surface || g_object_get_data(G_OBJECT(surface), "playhouse-perf")) return;
    const char *type = g_intern_string(G_OBJECT_TYPE_NAME(widget));
    g_object_set_data(G_OBJECT(surface), "playhouse-perf", (gpointer)type);
    g_signal_connect(surface, "notify::mapped", G_CALLBACK(playhouse_perf_surface_mapped), (gpointer)type);
    // A popup may share its parent's frame clock; each clock is followed once.
    GdkFrameClock *clock = gdk_surface_get_frame_clock(surface);
    if (clock && !g_object_get_data(G_OBJECT(clock), "playhouse-perf")) {
        g_object_set_data(G_OBJECT(clock), "playhouse-perf", GINT_TO_POINTER(1));
        g_signal_connect_after(clock, "after-paint", G_CALLBACK(playhouse_perf_frame_painted), NULL);
        g_signal_connect_after(clock, "layout", G_CALLBACK(playhouse_perf_phase_ended), NULL);
        g_signal_connect_after(clock, "paint", G_CALLBACK(playhouse_perf_phase_ended), GINT_TO_POINTER(1));
    }
    fprintf(playhouse_perf_log()->out, "surface %lld %s %s %p\n", (long long)g_get_monotonic_time(),
            playhouse_perf_surface_kind(surface), type, (void *)surface);
}

static gboolean playhouse_perf_mapping(GSignalInvocationHint *hint, guint count, const GValue *values, gpointer data) {
    PlayhousePerfLog *log = playhouse_perf_log();
    if (!log->out) return TRUE;
    GtkWidget *widget = g_value_get_object(&values[0]);
    if (GTK_IS_NATIVE(widget)) playhouse_perf_follow_native(widget);
    if (!log->watch) return TRUE;
    if (!data) {
        g_ptr_array_add(log->mapped, g_object_ref(widget));
        return TRUE;
    }
    const char *identifier = gtk_buildable_get_buildable_id(GTK_BUILDABLE(widget));
    if (identifier) {
        for (char **prefix = log->watch; *prefix; prefix++) {
            if (**prefix && g_str_has_prefix(identifier, *prefix)) {
                fprintf(log->out, "unmap %lld %s\n", (long long)g_get_monotonic_time(), identifier);
                break;
            }
        }
    }
    return TRUE;
}

static gboolean playhouse_perf_tick(gpointer data) {
    PlayhousePerfLog *log = playhouse_perf_log();
    gint64 now = g_get_monotonic_time();
    if (log->lastTick && now - log->lastTick > 100000)
        fprintf(log->out, "stall %lld %lld\n", (long long)log->lastTick, (long long)now);
    if (now - log->lastBeat >= 250000) {
        fprintf(log->out, "beat %lld\n", (long long)now);
        log->lastBeat = now;
    }
    log->lastTick = now;
    return G_SOURCE_CONTINUE;
}

static gboolean playhouse_perf_toggle_ticker(gpointer data) {
    PlayhousePerfLog *log = playhouse_perf_log();
    gboolean on = GPOINTER_TO_INT(data);
    if (on && !log->ticker) {
        log->lastTick = 0;
        log->ticker = g_timeout_add(25, playhouse_perf_tick, NULL);
    } else if (!on && log->ticker) {
        g_source_remove(log->ticker);
        log->ticker = 0;
    }
    fprintf(log->out, "ticker %lld %s\n", (long long)g_get_monotonic_time(), on ? "on" : "off");
    return G_SOURCE_CONTINUE;
}

/// Starts the log at `path`, following every native surface from now on and the windows that
/// already exist. `watch` is the comma-separated identifier prefixes to report mapping for.
static inline void playhouse_perf_install(const char *path, const char *watch, playhouse_perf_stats_fn stats) {
    GdkDisplay *display = gdk_display_get_default();
    if (!display || g_object_get_data(G_OBJECT(display), "playhouse-perf-log")) return;
    FILE *out = fopen(path, "a");
    if (!out) return;
    PlayhousePerfLog *log = g_new0(PlayhousePerfLog, 1);
    log->out = out;
    log->mapped = g_ptr_array_new_with_free_func(g_object_unref);
    g_object_set_data(G_OBJECT(display), "playhouse-perf-log", log);
    setvbuf(log->out, NULL, _IOLBF, 0);
    log->watch = watch && *watch ? g_strsplit(watch, ",", -1) : NULL;
    log->stats = stats;
    if (stats) stats(&log->layouts, &log->commits, &log->texts);
    fprintf(log->out, "start %lld %d\n", (long long)g_get_monotonic_time(), (int)getpid());
    GType widget = GTK_TYPE_WIDGET;
    g_type_class_unref(g_type_class_ref(widget));
    g_signal_add_emission_hook(g_signal_lookup("map", widget), 0, playhouse_perf_mapping, NULL, NULL);
    g_signal_add_emission_hook(g_signal_lookup("unmap", widget), 0, playhouse_perf_mapping, GINT_TO_POINTER(1), NULL);
    g_type_class_unref(g_type_class_ref(GDK_TYPE_SURFACE));
    g_signal_add_emission_hook(g_signal_lookup("render", GDK_TYPE_SURFACE), 0, playhouse_perf_rendering, NULL, NULL);
    g_type_class_unref(g_type_class_ref(GDK_TYPE_FRAME_CLOCK));
    g_signal_add_emission_hook(g_signal_lookup("layout", GDK_TYPE_FRAME_CLOCK), 0, playhouse_perf_phase_started, NULL, NULL);
    g_signal_add_emission_hook(g_signal_lookup("paint", GDK_TYPE_FRAME_CLOCK), 0, playhouse_perf_phase_started, NULL, NULL);
    g_unix_signal_add(SIGUSR1, playhouse_perf_toggle_ticker, GINT_TO_POINTER(0));
    g_unix_signal_add(SIGUSR2, playhouse_perf_toggle_ticker, GINT_TO_POINTER(1));
    g_unix_signal_add(SIGHUP, playhouse_perf_locate, NULL);
    playhouse_perf_toggle_ticker(GINT_TO_POINTER(1));
    GListModel *windows = gtk_window_get_toplevels();
    for (guint index = 0; index < g_list_model_get_n_items(windows); index++) {
        GtkWidget *window = g_list_model_get_item(windows, index);
        if (gtk_widget_get_realized(window)) playhouse_perf_follow_native(window);
        g_object_unref(window);
    }
}
