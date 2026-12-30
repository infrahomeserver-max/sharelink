#include <dlfcn.h>

#include "my_application.h"

// Does what an update asks for, instead of opening a window. See
// crates/sharelink-bridge/src/tool.rs. Returns -1 to start as usual.
static int update_tool(int argc, char** argv) {
  if (argc < 2 || !g_str_has_prefix(argv[1], "--sharelink-")) return -1;
  // Found in the lib folder next to this program, through its run path.
  void* library = dlopen("libsharelink_bridge.so", RTLD_NOW);
  if (library == nullptr) return 1;
  using Tool = int32_t (*)();
  auto tool =
      reinterpret_cast<Tool>(dlsym(library, "sharelink_update_tool"));
  return tool == nullptr ? 1 : tool();
}

int main(int argc, char** argv) {
  int code = update_tool(argc, argv);
  if (code >= 0) return code;
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
