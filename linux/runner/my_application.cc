#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// On Wayland, Flutter 3.50 shows its frames on a subsurface over the window,
// and that subsurface only updates when the window's own surface commits. To
// make it commit, the view has GTK repaint everything under it, in software,
// on every frame and resize step: work that grows with the window's size and
// that nobody sees. Leave the view's area out of each repaint, except one
// pixel that keeps the surface committing.
// Remove this once the embedder stops repainting under its subsurface.
static void skip_hidden_repaint(GdkWindow* window, cairo_region_t* region) {
  // The toplevel carries the view, whose area is hidden; the view's own
  // window is hidden entirely.
  GtkWidget* view =
      GTK_WIDGET(g_object_get_data(G_OBJECT(window), "flutter-view"));
  cairo_rectangle_int_t hidden = {0, 0, gdk_window_get_width(window),
                                  gdk_window_get_height(window)};
  if (view != nullptr) {
    gtk_widget_get_allocation(view, &hidden);
  }
  cairo_rectangle_int_t pixel = {hidden.x, hidden.y, 1, 1};
  cairo_region_subtract_rectangle(region, &hidden);
  cairo_region_union_rectangle(region, &pixel);
}

// Called when the box holding the view's window is realized.
static void view_window_realized_cb(GtkWidget* event_box, GtkWidget* view) {
  // Any other renderer draws the frame through GTK and needs its repaints.
  GtkWidget* renderer = gtk_bin_get_child(GTK_BIN(event_box));
  if (renderer == nullptr ||
      g_strcmp0(G_OBJECT_TYPE_NAME(renderer), "FlViewRendererSubsurface") !=
          0) {
    return;
  }
  GdkWindow* toplevel =
      gtk_widget_get_window(gtk_widget_get_toplevel(event_box));
  g_object_set_data(G_OBJECT(toplevel), "flutter-view", view);
  gdk_window_set_invalidate_handler(toplevel, skip_hidden_repaint);
  gdk_window_set_invalidate_handler(gtk_widget_get_window(event_box),
                                    skip_hidden_repaint);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "unikm");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "unikm");
  }

  gtk_window_set_default_size(window, 1280, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);
  // Render with Skia until Impeller's fix for flutter/flutter#195159 ships:
  // on Mesa drivers that run mediump as 16-bit floats (AMD, llvmpipe), its
  // desktop shape shader turns any gradient longer than 256 px into hard
  // bands.
  fl_dart_project_set_enable_impeller(project, FALSE);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  g_autoptr(GList) view_children =
      gtk_container_get_children(GTK_CONTAINER(view));
  if (view_children != nullptr && GTK_IS_BIN(view_children->data)) {
    g_signal_connect_after(view_children->data, "realize",
                           G_CALLBACK(view_window_realized_cb), view);
  }
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  // Prefer a file URI for ordinary desktop drops. A portal transfer key can
  // otherwise be selected even when the source also offers a readable URI.
  // Keep portal/text targets available for sources that only provide those.
  GtkTargetList* drop_targets = gtk_target_list_new(nullptr, 0);
  gtk_target_list_add_uri_targets(drop_targets, 0);
  gtk_target_list_add(
      drop_targets,
      gdk_atom_intern_static_string("application/vnd.portal.filetransfer"),
      GTK_TARGET_OTHER_APP, 0);
  gtk_target_list_add(drop_targets, gdk_atom_intern_static_string("STRING"),
                      GTK_TARGET_OTHER_APP, 0);
  gtk_drag_dest_set_target_list(GTK_WIDGET(view), drop_targets);
  gtk_target_list_unref(drop_targets);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
