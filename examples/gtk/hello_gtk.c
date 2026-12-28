/* Opens a GTK3 window, paints a Cairo gradient + Pango label, waits, then exits.
 * Used by scripts/verify.sh to prove the full GTK3/Cairo/Pango stack renders
 * on the virtual display.
 *
 * Build: gcc hello_gtk.c -o hello_gtk $(pkg-config --cflags --libs gtk+-3.0)
 */
#include <gtk/gtk.h>
#include <pango/pangocairo.h>
#include <stdio.h>
#include <stdlib.h>

static gboolean on_draw(GtkWidget *widget, cairo_t *cr, gpointer data) {
    (void)data;
    int width = gtk_widget_get_allocated_width(widget);
    int height = gtk_widget_get_allocated_height(widget);

    cairo_pattern_t *pat = cairo_pattern_create_linear(0.0, 0.0, width, height);
    cairo_pattern_add_color_stop_rgb(pat, 0.0, 0.11, 0.24, 0.42);
    cairo_pattern_add_color_stop_rgb(pat, 0.5, 0.16, 0.49, 0.48);
    cairo_pattern_add_color_stop_rgb(pat, 1.0, 0.87, 0.58, 0.24);
    cairo_set_source(cr, pat);
    cairo_paint(cr);
    cairo_pattern_destroy(pat);

    cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.92);
    cairo_rectangle(cr, 32.0, 32.0, width - 64.0, height - 64.0);
    cairo_set_line_width(cr, 3.0);
    cairo_stroke(cr);

    PangoLayout *layout = pango_cairo_create_layout(cr);
    PangoFontDescription *desc = pango_font_description_from_string("DejaVu Sans Bold 18");
    pango_layout_set_font_description(layout, desc);
    pango_layout_set_text(layout, "GTK3 + Cairo + Pango  OK", -1);

    int tw = 0, th = 0;
    pango_layout_get_pixel_size(layout, &tw, &th);
    cairo_move_to(cr, (width - tw) / 2.0, (height - th) / 2.0);
    pango_cairo_show_layout(cr, layout);

    pango_font_description_free(desc);
    g_object_unref(layout);
    return FALSE;
}

static gboolean on_timeout(gpointer data) {
    (void)data;
    gtk_main_quit();
    return G_SOURCE_REMOVE;
}

int main(int argc, char **argv) {
    int hold_ms = 1500;
    if (argc > 1) hold_ms = atoi(argv[1]);
    if (hold_ms <= 0) hold_ms = 1500;

    if (!gtk_init_check(&argc, &argv)) {
        fprintf(stderr, "cannot initialize GTK display (is DISPLAY set?)\n");
        return 2;
    }

    const char *title = g_getenv("ARENA_WINDOW_TITLE");
    if (!title) title = "arena.libs GTK3 smoke test";

    GtkWidget *win = gtk_window_new(GTK_WINDOW_TOPLEVEL);
    gtk_window_set_title(GTK_WINDOW(win), title);
    gtk_window_set_default_size(GTK_WINDOW(win), 640, 400);
    g_signal_connect(win, "destroy", G_CALLBACK(gtk_main_quit), NULL);

    GtkWidget *area = gtk_drawing_area_new();
    g_signal_connect(area, "draw", G_CALLBACK(on_draw), NULL);
    gtk_container_add(GTK_CONTAINER(win), area);

    gtk_widget_show_all(win);
    g_timeout_add((guint)hold_ms, on_timeout, NULL);

    printf("gtk %u.%u.%u + cairo %s + pango %s mapped (640x400)\n",
           gtk_get_major_version(), gtk_get_minor_version(), gtk_get_micro_version(),
           cairo_version_string(), pango_version_string());
    fflush(stdout);

    gtk_main();
    return 0;
}
