#include <math.h>
#include <gtk/gtk.h>
#include <poppler/glib/poppler.h>

typedef struct {
    char *uri;
    int page_index;
    int page_count;
    cairo_surface_t *image;
    GtkWidget *drawing;
    GtkWidget *previous;
    GtkWidget *next;
    GtkWidget *position;
} PHArtifactPDF;

typedef struct {
    char *uri;
    int page_index;
    int page_count;
    cairo_surface_t *image;
} PHArtifactPDFPage;

static inline void ph_artifact_pdf_free(gpointer data) {
    PHArtifactPDF *state = data;
    if (state->image) cairo_surface_destroy(state->image);
    g_free(state->uri);
    g_free(state);
}

static inline void ph_artifact_pdf_page_free(gpointer data) {
    PHArtifactPDFPage *page = data;
    if (page->image) cairo_surface_destroy(page->image);
    g_free(page->uri);
    g_free(page);
}

static inline void ph_artifact_pdf_draw(
    GtkDrawingArea *area, cairo_t *context, int width, int height, gpointer data
) {
    PHArtifactPDF *state = data;
    if (!state->image) return;
    int page_width = cairo_image_surface_get_width(state->image);
    int page_height = cairo_image_surface_get_height(state->image);
    double scale = MIN((double)width / page_width, (double)height / page_height);
    cairo_translate(context, (width - page_width * scale) / 2, (height - page_height * scale) / 2);
    cairo_scale(context, scale, scale);
    cairo_set_source_surface(context, state->image, 0, 0);
    cairo_paint(context);
}

static inline void ph_artifact_pdf_render(
    GTask *task, gpointer source, gpointer data, GCancellable *cancellable
) {
    PHArtifactPDFPage *request = data;
    PopplerDocument *document = poppler_document_new_from_file(request->uri, NULL, NULL);
    if (document) {
        request->page_count = poppler_document_get_n_pages(document);
        PopplerPage *page = poppler_document_get_page(document, request->page_index);
        if (page) {
            double width, height;
            poppler_page_get_size(page, &width, &height);
            if (width > 0 && height > 0 && isfinite(width) && isfinite(height)) {
                double scale = 1600 / MAX(width, height);
                int pixels_wide = MAX(1, (int)(width * scale));
                int pixels_high = MAX(1, (int)(height * scale));
                request->image = cairo_image_surface_create(CAIRO_FORMAT_RGB24, pixels_wide, pixels_high);
                cairo_t *context = cairo_create(request->image);
                cairo_set_source_rgb(context, 1, 1, 1);
                cairo_paint(context);
                cairo_scale(context, scale, scale);
                poppler_page_render(page, context);
                cairo_destroy(context);
            }
            g_object_unref(page);
        }
        g_object_unref(document);
    }
    g_task_return_boolean(task, request->image != NULL);
}

static inline void ph_artifact_pdf_ready(GObject *root, GAsyncResult *result, gpointer data) {
    PHArtifactPDF *state = g_object_get_data(root, "ph-pdf");
    if (!gtk_widget_get_parent(GTK_WIDGET(root))) return;
    if (!g_task_propagate_boolean(G_TASK(result), NULL)) {
        gtk_label_set_text(GTK_LABEL(state->position), "Preview unavailable");
        return;
    }
    PHArtifactPDFPage *page = g_task_get_task_data(G_TASK(result));
    if (state->image) cairo_surface_destroy(state->image);
    state->image = cairo_surface_reference(page->image);
    state->page_index = page->page_index;
    state->page_count = page->page_count;
    char *position = g_strdup_printf("%d / %d", state->page_index + 1, state->page_count);
    gtk_label_set_text(GTK_LABEL(state->position), position);
    g_free(position);
    gtk_widget_set_sensitive(state->previous, state->page_index > 0);
    gtk_widget_set_sensitive(state->next, state->page_index + 1 < state->page_count);
    gtk_widget_queue_draw(state->drawing);
}

static inline void ph_artifact_pdf_load(GtkWidget *root, int index) {
    PHArtifactPDF *state = g_object_get_data(G_OBJECT(root), "ph-pdf");
    PHArtifactPDFPage *request = g_new0(PHArtifactPDFPage, 1);
    request->page_index = index;
    request->uri = g_strdup(state->uri);
    gtk_widget_set_sensitive(state->previous, FALSE);
    gtk_widget_set_sensitive(state->next, FALSE);
    GTask *task = g_task_new(root, NULL, ph_artifact_pdf_ready, NULL);
    g_task_set_task_data(task, request, ph_artifact_pdf_page_free);
    g_task_run_in_thread(task, ph_artifact_pdf_render);
    g_object_unref(task);
}

static inline void ph_artifact_pdf_page(GtkButton *button, gpointer root) {
    PHArtifactPDF *state = g_object_get_data(G_OBJECT(root), "ph-pdf");
    int index = state->page_index + (GTK_WIDGET(button) == state->previous ? -1 : 1);
    if (index >= 0 && index < state->page_count) ph_artifact_pdf_load(GTK_WIDGET(root), index);
}

static inline void ph_artifact_pdf_start(GtkWidget *root, gpointer unused) {
    ph_artifact_pdf_load(root, 0);
}

static inline GtkWidget *ph_artifact_pdf_view(const char *uri) {
    GtkWidget *root = gtk_box_new(GTK_ORIENTATION_VERTICAL, 4);
    GtkWidget *controls = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6);
    gtk_widget_set_halign(controls, GTK_ALIGN_CENTER);
    PHArtifactPDF *state = g_new0(PHArtifactPDF, 1);
    state->uri = g_strdup(uri);
    state->drawing = gtk_drawing_area_new();
    state->previous = gtk_button_new_with_label("Previous page");
    state->next = gtk_button_new_with_label("Next page");
    state->position = gtk_label_new("Loading preview…");
    gtk_widget_set_vexpand(state->drawing, TRUE);
    gtk_drawing_area_set_draw_func(GTK_DRAWING_AREA(state->drawing), ph_artifact_pdf_draw, state, NULL);
    g_object_set_data_full(G_OBJECT(root), "ph-pdf", state, ph_artifact_pdf_free);
    g_signal_connect(state->previous, "clicked", G_CALLBACK(ph_artifact_pdf_page), root);
    g_signal_connect(state->next, "clicked", G_CALLBACK(ph_artifact_pdf_page), root);
    g_signal_connect(root, "map", G_CALLBACK(ph_artifact_pdf_start), NULL);
    gtk_box_append(GTK_BOX(controls), state->previous);
    gtk_box_append(GTK_BOX(controls), state->position);
    gtk_box_append(GTK_BOX(controls), state->next);
    gtk_box_append(GTK_BOX(root), controls);
    gtk_box_append(GTK_BOX(root), state->drawing);
    return root;
}
