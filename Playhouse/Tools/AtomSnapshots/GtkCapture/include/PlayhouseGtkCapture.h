// With wait_for_images, the capture also waits until no GtkImage in the widget is still empty.
int playhouse_capture_widget(void *widget, const char *filename, int width, int height, int scale, int wait_for_images);
