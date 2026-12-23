#include "clipboard_images.h"

#include <gtk/gtk.h>

static void image_received(GtkClipboard*, GtkSelectionData* selection,
                           gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  gint length = 0;
  const guchar* bytes =
      gtk_selection_data_get_data_with_length(selection, &length);
  if (bytes == nullptr || length <= 0 ||
      gtk_selection_data_get_format(selection) != 8) {
    fl_method_call_respond_success(call, nullptr, nullptr);
    return;
  }

  const int64_t limit = fl_value_get_int(fl_method_call_get_args(call));
  g_autofree gchar* mime =
      gdk_atom_name(gtk_selection_data_get_target(selection));
  g_autoptr(FlValue) result = fl_value_new_map();
  fl_value_set_string_take(result, "mime", fl_value_new_string(mime));
  if (length > limit) {
    fl_value_set_string_take(result, "tooBig", fl_value_new_bool(TRUE));
  } else {
    fl_value_set_string_take(result, "bytes",
                             fl_value_new_uint8_list(bytes, length));
  }
  fl_method_call_respond_success(call, result, nullptr);
}

static void targets_received(GtkClipboard* clipboard, GdkAtom* targets,
                             gint count, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  // Keep the clipboard's encoded bytes. GTK's decoded-image API would
  // expand large images before we could check the attachment size.
  const char* const image_types[] = {"image/png", "image/jpeg", "image/webp",
                                     "image/gif", "image/bmp"};
  for (const char* type : image_types) {
    const GdkAtom target = gdk_atom_intern_static_string(type);
    for (gint i = 0; targets != nullptr && i < count; ++i) {
      if (targets[i] != target) continue;
      gtk_clipboard_request_contents(clipboard, target, image_received,
                                     g_object_ref(call));
      return;
    }
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

static void clipboard_call(FlMethodChannel*, FlMethodCall* call,
                           gpointer data) {
  if (g_strcmp0(fl_method_call_get_name(call), "readClipboardImage") != 0) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  FlValue* args = fl_method_call_get_args(call);
  if (fl_value_get_type(args) != FL_VALUE_TYPE_INT ||
      fl_value_get_int(args) <= 0) {
    fl_method_call_respond_error(call, "invalid-limit",
                                 "Expected a positive image size limit",
                                 nullptr, nullptr);
    return;
  }
  gtk_clipboard_request_targets(GTK_CLIPBOARD(data), targets_received,
                                g_object_ref(call));
}

void clipboard_images_register(FlView* view) {
  GtkClipboard* clipboard = gtk_clipboard_get_for_display(
      gtk_widget_get_display(GTK_WIDGET(view)), GDK_SELECTION_CLIPBOARD);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "caldo/attachments", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, clipboard_call, clipboard,
                                            nullptr);
}
