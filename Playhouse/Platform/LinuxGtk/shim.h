#include <gtk/gtk.h>

static inline void playhouse_gtk_accessibility(void *widget, const char *identifier,
                                              const char *label, const char *description) {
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
}

static inline void playhouse_gtk_accessibility_selection(GtkWidget *widget, int selected) {
    GtkAccessible *accessible = GTK_ACCESSIBLE(widget);
    if (selected < 0)
        gtk_accessible_reset_state(accessible, GTK_ACCESSIBLE_STATE_SELECTED);
    else
        gtk_accessible_update_state(accessible, GTK_ACCESSIBLE_STATE_SELECTED, selected, -1);
}
