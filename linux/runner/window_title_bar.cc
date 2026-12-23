#include "window_title_bar.h"

void set_window_title_bar(GtkWindow* window) {
  GtkWidget* bar = gtk_header_bar_new();
  gtk_widget_set_direction(bar, GTK_TEXT_DIR_LTR);
  gtk_header_bar_set_has_subtitle(GTK_HEADER_BAR(bar), FALSE);
  gtk_header_bar_set_decoration_layout(GTK_HEADER_BAR(bar),
                                       ":minimize,maximize,close");
  gtk_header_bar_set_show_close_button(GTK_HEADER_BAR(bar), TRUE);
  g_object_set(bar, "spacing", 0, nullptr);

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
  set_window_title_bar_ground(window, 0x111112, TRUE);
  gtk_widget_show_all(bar);
}

void set_window_title_bar_ground(GtkWindow* window, guint rgb,
                                 gboolean light_controls) {
  GtkWidget* bar = gtk_window_get_titlebar(window);
  auto* css =
      GTK_CSS_PROVIDER(g_object_get_data(G_OBJECT(bar), "caldo-titlebar-css"));
  const char* foreground = light_controls ? "#ffffff" : "#000000";
  g_autofree gchar* styles = g_strdup_printf(R"css(
    @define-color caldo_titlebar_foreground %s;

    headerbar.caldo-titlebar {
      min-height: 26px;
      padding: 0;
      border: 0;
      border-radius: 0;
      box-shadow: none;
      background: #%06x;
    }

    headerbar.caldo-titlebar button.titlebutton {
      min-width: 36px;
      min-height: 26px;
      padding: 0;
      margin: 0;
      border: 0;
      border-radius: 0;
      box-shadow: none;
      background: transparent;
      color: alpha(@caldo_titlebar_foreground, 0.72);
    }

    headerbar.caldo-titlebar button.titlebutton:hover {
      background: alpha(@caldo_titlebar_foreground, 0.10);
    }

    headerbar.caldo-titlebar button.titlebutton:active {
      background: alpha(@caldo_titlebar_foreground, 0.18);
    }
  )css",
                                             foreground, rgb);
  gtk_css_provider_load_from_data(css, styles, -1, nullptr);
}
