#include "impeller.h"

#include <dlfcn.h>

#include <cstdint>
#include <cstring>
#include <vector>

// Flutter's Linux engine has Impeller in it, but takes `--enable-impeller`
// only from FLUTTER_ENGINE_SWITCHES, and reads those only in debug and
// profile builds: a release build has no way to ask for it. Without it the
// engine draws with Skia, which cannot run a shader over what is under a
// glass (`ImageFilter.isShaderFilterSupported`), so the noise, the picture
// and the liquid glass were passed over on the desktop.
//
// So the switch is put in on the way: the engine calls the embedder API
// through a table of functions it keeps in itself (there for its tests to
// stand in for), filled before it starts. Its Initialize is swapped for one
// that adds the switch to the arguments and calls the engine's own. The
// table is found by its shape, not by where it sits in the engine, which is
// private and moves between versions: a size, then that many pointers, all
// into Flutter's library. If nothing has that shape, nothing is touched.

namespace {

// The start of the embedder API's FlutterProjectArgs and FlutterEngineProc
// Table (flutter/shell/platform/embedder/embedder.h). The API is kept
// stable for embedders outside Flutter: its structs only grow at the end,
// so what is here stays where it is.
struct ProjectArgsHead {
  size_t struct_size;
  const char* assets_path;
  const char* main_path;
  const char* packages_path;
  const char* icu_data_path;
  int command_line_argc;
  const char* const* command_line_argv;
};

using InitializeFn = int (*)(size_t version,
                             const void* config,
                             const void* args,
                             void* user_data,
                             void* engine_out);

// Initialize's place in the table, in pointers after its size:
// CreateAOTData, CollectAOTData, Run, Shutdown, Initialize.
constexpr size_t kInitialize = 4;

// The table as Flutter 3.38 has it is 40 functions; a later one has more.
constexpr size_t kFewest = 40;
constexpr size_t kMost = 400;

InitializeFn engine_initialize = nullptr;

int initialize_on_impeller(size_t version,
                           const void* config,
                           const void* args,
                           void* user_data,
                           void* engine_out) {
  const auto* head = static_cast<const ProjectArgsHead*>(args);
  // A copy, as the arguments are the engine's; it keeps nothing of them
  // once Initialize is done.
  std::vector<unsigned char> copy(head->struct_size);
  memcpy(copy.data(), args, head->struct_size);
  auto* ours = reinterpret_cast<ProjectArgsHead*>(copy.data());
  std::vector<const char*> argv(
      head->command_line_argv,
      head->command_line_argv + head->command_line_argc);
  argv.push_back("--enable-impeller");
  ours->command_line_argc = static_cast<int>(argv.size());
  ours->command_line_argv = argv.data();
  return engine_initialize(version, config, copy.data(), user_data,
                           engine_out);
}

}  // namespace

gboolean impeller_enable(FlEngine* engine) {
  // Skia still, when asked (CALDO_RENDERER=skia): a way back on a desk
  // whose OpenGL Impeller cannot use.
  if (g_strcmp0(g_getenv("CALDO_RENDERER"), "skia") == 0) return FALSE;

  Dl_info flutter;
  if (dladdr(reinterpret_cast<void*>(&fl_engine_new), &flutter) == 0) {
    return FALSE;
  }
  auto in_flutter = [&](uintptr_t word) {
    Dl_info info;
    return word != 0 &&
           dladdr(reinterpret_cast<void*>(word), &info) != 0 &&
           info.dli_fbase == flutter.dli_fbase;
  };

  GTypeQuery type;
  g_type_query(G_TYPE_FROM_INSTANCE(engine), &type);
  auto* words = reinterpret_cast<uintptr_t*>(engine);
  const size_t count = type.instance_size / sizeof(uintptr_t);
  for (size_t i = 0; i < count; i++) {
    const uintptr_t size = words[i];
    if (size % sizeof(uintptr_t) != 0) continue;
    const size_t functions = size / sizeof(uintptr_t) - 1;
    if (functions < kFewest || functions > kMost) continue;
    if (i + functions >= count) continue;
    bool all = true;
    for (size_t f = 1; f <= functions && all; f++) {
      all = in_flutter(words[i + f]);
    }
    if (!all) continue;
    uintptr_t* slot = &words[i + 1 + kInitialize];
    engine_initialize = reinterpret_cast<InitializeFn>(*slot);
    *slot = reinterpret_cast<uintptr_t>(&initialize_on_impeller);
    return TRUE;
  }
  g_warning("Impeller could not be switched on; drawing with Skia");
  return FALSE;
}
