#include "window_title_bar.h"

static void window_outline(cairo_t* cr, double x, double y, double w,
                           double h) {
  cairo_arc(cr, x + w - 1, y + 1, 1, -G_PI_2, 0);
  cairo_arc(cr, x + w - 1, y + h - 1, 1, 0, G_PI_2);
  cairo_arc(cr, x + 1, y + h - 1, 1, G_PI_2, G_PI);
  cairo_arc(cr, x + 1, y + 1, 1, G_PI, 3 * G_PI_2);
  cairo_close_path(cr);
}

static gboolean draw_control(GtkWidget* image, cairo_t* cr, gpointer data) {
  GtkWidget* button = gtk_widget_get_parent(image);
  GtkStyleContext* style = gtk_widget_get_style_context(button);
  GdkRGBA ink;
  gtk_style_context_get_color(style, gtk_widget_get_state_flags(button), &ink);
  gdk_cairo_set_source_rgba(cr, &ink);
  cairo_translate(cr, gtk_widget_get_allocated_width(image) / 2.0,
                  gtk_widget_get_allocated_height(image) / 2.0);
  cairo_set_line_width(cr, 1.25);
  cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND);
  if (gtk_style_context_has_class(style, "close")) {
    cairo_move_to(cr, -4, -4);
    cairo_line_to(cr, 4, 4);
    cairo_move_to(cr, 4, -4);
    cairo_line_to(cr, -4, 4);
  } else if (gtk_style_context_has_class(style, "minimize")) {
    cairo_move_to(cr, -4.5, 3.5);
    cairo_line_to(cr, 4.5, 3.5);
  } else if (gtk_style_context_has_class(style, "maximize")) {
    if (gtk_window_is_maximized(GTK_WINDOW(gtk_widget_get_toplevel(button)))) {
      window_outline(cr, -4.25, -1.75, 7, 6.25);
      cairo_move_to(cr, -1.25, -4.25);
      cairo_arc(cr, 4.25, -3.25, 1, -G_PI_2, 0);
      cairo_line_to(cr, 5.25, 1.75);
    } else {
      window_outline(cr, -4.5, -4, 9, 8);
    }
  } else {
    return FALSE;
  }
  cairo_stroke(cr);
  return TRUE;
}

// GTK can rebuild the decorations when the window changes state. Keep its
// buttons and their actions, replacing only the drawing of each new image.
static void style_control(GtkWidget* widget, gpointer data) {
  if (GTK_IS_IMAGE(widget) && GTK_IS_BUTTON(gtk_widget_get_parent(widget))) {
    if (!g_object_get_data(G_OBJECT(widget), "caldo-control")) {
      g_signal_connect(widget, "draw", G_CALLBACK(draw_control), nullptr);
      g_object_set_data(G_OBJECT(widget), "caldo-control", GINT_TO_POINTER(1));
    }
  } else if (GTK_IS_CONTAINER(widget)) {
    gtk_container_forall(GTK_CONTAINER(widget), style_control, nullptr);
  }
}

void set_window_title_bar(GtkWindow* window) {
  GtkWidget* bar = gtk_header_bar_new();
  gtk_widget_set_direction(bar, GTK_TEXT_DIR_LTR);
  gtk_header_bar_set_has_subtitle(GTK_HEADER_BAR(bar), FALSE);
  gtk_header_bar_set_decoration_layout(GTK_HEADER_BAR(bar),
                                       ":minimize,maximize,close");
  gtk_header_bar_set_show_close_button(GTK_HEADER_BAR(bar), TRUE);
  g_object_set(bar, "spacing", 0, nullptr);
  g_signal_connect(bar, "size-allocate",
                   G_CALLBACK(+[](GtkWidget* widget, GtkAllocation*, gpointer) {
                     style_control(widget, nullptr);
                   }),
                   nullptr);

  // An empty custom title keeps the title available to the system switcher
  // while GTK handles the decoration buttons and draggable title area.
  gtk_header_bar_set_custom_title(GTK_HEADER_BAR(bar),
                                  gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0));
  gtk_style_context_add_class(gtk_widget_get_style_context(bar),
                              "caldo-titlebar");
  GtkCssProvider* css = gtk_css_provider_new();
  g_object_set_data_full(G_OBJECT(bar), "caldo-titlebar-css", css,
                         g_object_unref);
  gtk_style_context_add_provider_for_screen(
      gtk_window_get_screen(window), GTK_STYLE_PROVIDER(css),
      GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  g_signal_connect(bar, "destroy",
                   G_CALLBACK(+[](GtkWidget* widget, GtkCssProvider* provider) {
                     gtk_style_context_remove_provider_for_screen(
                         gtk_widget_get_screen(widget),
                         GTK_STYLE_PROVIDER(provider));
                   }),
                   css);
  gtk_window_set_titlebar(window, bar);
  set_window_title_bar_ground(window, 0x1A1A1B, TRUE);
  gtk_widget_show_all(bar);
}

void set_window_title_bar_ground(GtkWindow* window, guint rgb,
                                 gboolean light_controls) {
  GtkWidget* bar = gtk_window_get_titlebar(window);
  auto* css =
      GTK_CSS_PROVIDER(g_object_get_data(G_OBJECT(bar), "caldo-titlebar-css"));
  const char* foreground = light_controls ? "#ffffff" : "#000000";
  const char* close = light_controls ? "#ff5555" : "#c62828";
  g_autofree gchar* styles = g_strdup_printf(R"css(
    @define-color caldo_titlebar_foreground %s;

    headerbar.caldo-titlebar {
      margin: 0;
      min-height: 24px;
      padding: 0;
      border: 0;
      border-radius: 0;
      box-shadow: none;
      background: #%06x;
    }

    headerbar.caldo-titlebar button.titlebutton {
      min-width: 36px;
      min-height: 24px;
      padding: 0;
      margin: 0;
      border: 0;
      border-radius: 0;
      box-shadow: none;
      background: transparent;
      color: alpha(@caldo_titlebar_foreground, 0.26);
      transition: none;
    }

    headerbar.caldo-titlebar button.titlebutton:hover {
      color: alpha(@caldo_titlebar_foreground, 0.72);
    }

    headerbar.caldo-titlebar button.titlebutton:active {
      color: @caldo_titlebar_foreground;
    }

    headerbar.caldo-titlebar button.titlebutton.close:hover,
    headerbar.caldo-titlebar button.titlebutton.close:active {
      color: %s;
    }
  )css",
                                             foreground, rgb, close);
  gtk_css_provider_load_from_data(css, styles, -1, nullptr);
}
