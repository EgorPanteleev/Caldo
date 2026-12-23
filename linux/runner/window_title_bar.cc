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
  g_autoptr(GtkCssProvider) css = gtk_css_provider_new();
  gtk_css_provider_load_from_data(css, R"css(
    headerbar.caldo-titlebar {
      min-height: 26px;
      padding: 0;
      border: 0;
      border-radius: 0;
      box-shadow: none;
      background: @theme_bg_color;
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
      color: alpha(@theme_fg_color, 0.72);
    }

    headerbar.caldo-titlebar button.titlebutton:hover {
      background: alpha(@theme_fg_color, 0.10);
    }

    headerbar.caldo-titlebar button.titlebutton:active {
      background: alpha(@theme_fg_color, 0.18);
    }
  )css",
                                  -1, nullptr);
  gtk_style_context_add_provider_for_screen(
      gtk_window_get_screen(window), GTK_STYLE_PROVIDER(css),
      GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  gtk_window_set_titlebar(window, bar);
  gtk_widget_show_all(bar);
}
