#include "window_title_bar.h"

static void find_window_controls(GtkWidget* widget, gpointer data) {
  auto** controls = static_cast<GtkWidget**>(data);
  if (GTK_IS_BUTTON(widget)) {
    GtkStyleContext* style = gtk_widget_get_style_context(widget);
    const char* names[] = {"minimize", "maximize", "close"};
    for (guint i = 0; i < G_N_ELEMENTS(names); ++i) {
      if (gtk_style_context_has_class(style, names[i])) controls[i] = widget;
    }
  }
  if (GTK_IS_CONTAINER(widget)) {
    gtk_container_forall(GTK_CONTAINER(widget), find_window_controls, data);
  }
}

static guint background_pixel(GtkWidget* bar) {
  cairo_surface_t* surface =
      cairo_image_surface_create(CAIRO_FORMAT_RGB24, 1, 1);
  cairo_t* canvas = cairo_create(surface);
  gtk_render_background(gtk_widget_get_style_context(bar), canvas, 0, 0, 1, 1);
  cairo_surface_flush(surface);
  const auto* pixel =
      reinterpret_cast<const guint32*>(cairo_image_surface_get_data(surface));
  const guint rgb = *pixel & 0xFFFFFF;
  cairo_destroy(canvas);
  cairo_surface_destroy(surface);
  return rgb;
}

static void check_close_cross(GtkWidget* button) {
  GtkStyleContext* style = gtk_widget_get_style_context(button);
  const GtkStateFlags states[] = {GTK_STATE_FLAG_PRELIGHT,
                                  GTK_STATE_FLAG_ACTIVE};
  for (auto state : states) {
    gtk_widget_set_state_flags(button, state, FALSE);
    GdkRGBA ink;
    gtk_style_context_get_color(style, gtk_widget_get_state_flags(button),
                                &ink);
    g_assert_cmpfloat(ink.red, >, 2 * ink.green);
    g_assert_cmpfloat(ink.red, >, 2 * ink.blue);
    g_assert_cmpfloat(ink.alpha, ==, 1);
    gtk_widget_unset_state_flags(button, state);
    gtk_style_context_get_color(style, gtk_widget_get_state_flags(button),
                                &ink);
    g_assert_cmpfloat(ink.red, ==, ink.green);
    g_assert_cmpfloat(ink.red, ==, ink.blue);
  }
}

static void compact_window_title_bar() {
  GtkWidget* window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  gtk_window_set_default_size(GTK_WINDOW(window), 800, 600);
  set_window_title_bar(GTK_WINDOW(window));
  gtk_window_set_title(GTK_WINDOW(window), "Caldo");
  gtk_widget_show(window);
  gtk_test_widget_wait_for_draw(window);

  GtkWidget* bar = gtk_window_get_titlebar(GTK_WINDOW(window));
  g_assert_true(GTK_IS_HEADER_BAR(bar));
  g_assert_cmpstr(gtk_window_get_title(GTK_WINDOW(window)), ==, "Caldo");
  GtkWidget* title = gtk_header_bar_get_custom_title(GTK_HEADER_BAR(bar));
  g_assert_true(GTK_IS_BOX(title));
  GList* title_children = gtk_container_get_children(GTK_CONTAINER(title));
  g_assert_null(title_children);
  g_assert_cmpint(gtk_widget_get_allocated_height(bar), ==, 24);

  // GTK's native controls all belong to the trailing end in this order.
  GtkWidget* controls[] = {nullptr, nullptr, nullptr};
  find_window_controls(bar, controls);
  const gint bar_width = gtk_widget_get_allocated_width(bar);
  gint previous_x = bar_width / 2;
  for (GtkWidget* button : controls) {
    g_assert_nonnull(button);
    g_assert_true(gtk_widget_get_mapped(button));
    g_assert_cmpint(gtk_widget_get_allocated_width(button), ==, 36);
    gint x = 0;
    g_assert_true(
        gtk_widget_translate_coordinates(button, bar, 0, 0, &x, nullptr));
    g_assert_cmpint(x, >, previous_x);
    previous_x = x;
  }
  const gint close_width = gtk_widget_get_allocated_width(controls[2]);
  g_assert_cmpint(bar_width - previous_x - close_width, <=, 2);

  g_assert_cmphex(background_pixel(bar), ==, 0x1A1A1B);
  set_window_title_bar_ground(GTK_WINDOW(window), 0xE7EFF8, FALSE);
  g_assert_cmphex(background_pixel(bar), ==, 0xE7EFF8);
  GtkStyleContext* button_style = gtk_widget_get_style_context(controls[2]);
  GdkRGBA icon;
  gtk_style_context_get_color(button_style, GTK_STATE_FLAG_NORMAL, &icon);
  g_assert_cmpfloat(icon.red, ==, 0);
  check_close_cross(controls[2]);

  set_window_title_bar_ground(GTK_WINDOW(window), 0x203040, TRUE);
  g_assert_cmphex(background_pixel(bar), ==, 0x203040);
  gtk_style_context_get_color(button_style, GTK_STATE_FLAG_NORMAL, &icon);
  g_assert_cmpfloat(icon.red, ==, 1);
  check_close_cross(controls[2]);

  // The decoration follows the normal GtkWindow close path.
  const guint close_timeout = g_timeout_add_seconds(
      2, [](gpointer) -> gboolean { g_error("Window did not close"); },
      nullptr);
  g_signal_connect_swapped(window, "destroy", G_CALLBACK(gtk_main_quit),
                           nullptr);
  gtk_button_clicked(GTK_BUTTON(controls[2]));
  gtk_main();
  g_source_remove(close_timeout);
}

int main(int argc, char** argv) {
  gtk_test_init(&argc, &argv, nullptr);
  g_test_add_func("/linux/window-title-bar/compact", compact_window_title_bar);
  return g_test_run();
}
