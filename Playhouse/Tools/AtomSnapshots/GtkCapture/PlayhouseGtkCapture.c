#include "PlayhouseGtkCapture.h"
#include <gtk/gtk.h>
#include <stdlib.h>

typedef struct {
    GtkWidget *widget;
    char *filename;
    int width;
    int height;
    int scale;
    gboolean wait_for_images;
    unsigned int attempts;
} Capture;

// An asset icon is a GtkImage that stays empty until its picture decodes off the GTK thread.
static gboolean has_empty_image(GtkWidget *widget) {
    if (GTK_IS_IMAGE(widget) && gtk_image_get_storage_type(GTK_IMAGE(widget)) == GTK_IMAGE_EMPTY) return TRUE;
    for (GtkWidget *child = gtk_widget_get_first_child(widget); child; child = gtk_widget_get_next_sibling(child)) {
        if (has_empty_image(child)) return TRUE;
    }
    return FALSE;
}

static gboolean capture_frame(gpointer data) {
    Capture *capture = data;
    GtkWidget *widget = capture->widget;
    // Content taller than the fixture's frame overflows it, as a fixed SwiftUI frame lets it on
    // macOS; the capture keeps the frame's top and crops the rest (the viewport below).
    if (!gtk_widget_get_mapped(widget) || gtk_widget_get_width(widget) != capture->width ||
        gtk_widget_get_height(widget) < capture->height) {
        if (++capture->attempts < 250) return G_SOURCE_CONTINUE;
        g_printerr("Timed out waiting for GTK capture %s: requested %dx%d, allocated %dx%d, mapped=%d\n",
                   capture->filename, capture->width, capture->height,
                   gtk_widget_get_width(widget), gtk_widget_get_height(widget), gtk_widget_get_mapped(widget));
        exit(EXIT_FAILURE);
    }
    if (capture->wait_for_images && has_empty_image(widget)) {
        if (++capture->attempts < 250) return G_SOURCE_CONTINUE;
        g_printerr("Timed out waiting for GTK capture %s: an asset image never decoded\n", capture->filename);
        exit(EXIT_FAILURE);
    }

    // The reference specimens have no initial text selection or editing focus.
    // GTK may assign both when the snapshot window opens.
    GtkRoot *root = gtk_widget_get_root(widget);
    GtkWidget *focus = root ? gtk_root_get_focus(root) : NULL;
    if (GTK_IS_LABEL(focus) && gtk_label_get_selection_bounds(GTK_LABEL(focus), NULL, NULL)) {
        gtk_label_select_region(GTK_LABEL(focus), 0, 0);
        return G_SOURCE_CONTINUE;
    }
    if (GTK_IS_EDITABLE(focus) || GTK_IS_TEXT_VIEW(focus)) {
        if (GTK_IS_EDITABLE(focus)) {
            gtk_editable_select_region(GTK_EDITABLE(focus), 0, 0);
        }
        gtk_root_set_focus(root, NULL);
        return G_SOURCE_CONTINUE;
    }

    GdkPaintable *paintable = gtk_widget_paintable_new(widget);
    GtkSnapshot *snapshot = gtk_snapshot_new();
    gtk_snapshot_scale(snapshot, capture->scale, capture->scale);
    gdk_paintable_snapshot(paintable, GDK_SNAPSHOT(snapshot), gtk_widget_get_width(widget), gtk_widget_get_height(widget));
    GskRenderNode *node = gtk_snapshot_free_to_node(snapshot);
    gboolean saved = FALSE;
    if (node) {
        GtkNative *native = gtk_widget_get_native(widget);
        GskRenderer *renderer = gtk_native_get_renderer(native);
        graphene_rect_t viewport = GRAPHENE_RECT_INIT(
            0, 0, capture->width * capture->scale, capture->height * capture->scale
        );
        GdkTexture *texture = gsk_renderer_render_texture(renderer, node, &viewport);
        saved = gdk_texture_save_to_png(texture, capture->filename);
        g_object_unref(texture);
        gsk_render_node_unref(node);
    }
    g_object_unref(paintable);
    if (!saved) g_printerr("Could not save widget capture to %s\n", capture->filename);
    exit(saved ? EXIT_SUCCESS : EXIT_FAILURE);
}

int playhouse_capture_widget(void *widget, const char *filename, int width, int height, int scale, int wait_for_images) {
    if (!widget || !filename || width <= 0 || height <= 0 || scale <= 0) return 0;
    Capture *capture = g_new0(Capture, 1);
    capture->widget = g_object_ref(GTK_WIDGET(widget));
    capture->filename = g_strdup(filename);
    capture->width = width;
    capture->height = height;
    capture->scale = scale;
    capture->wait_for_images = wait_for_images != 0;
    g_timeout_add(30, capture_frame, capture);
    return 1;
}
