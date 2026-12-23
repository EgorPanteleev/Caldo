#ifndef RUNNER_WINDOW_TITLE_BAR_H_
#define RUNNER_WINDOW_TITLE_BAR_H_

#include <gtk/gtk.h>

void set_window_title_bar(GtkWindow* window);
void set_window_title_bar_ground(GtkWindow* window, guint rgb,
                                 gboolean light_controls);

#endif  // RUNNER_WINDOW_TITLE_BAR_H_
