#ifndef RUNNER_IMPELLER_H_
#define RUNNER_IMPELLER_H_

#include <flutter_linux/flutter_linux.h>

// Has [engine] start on Impeller rather than Skia, so the effects' shaders
// (shaders/fx_*.frag) can be run over the screen as they are on a phone.
// Call it before the engine starts, which is when its view is realized.
// Returns whether it could; if not, the engine starts on Skia as before.
gboolean impeller_enable(FlEngine* engine);

#endif  // RUNNER_IMPELLER_H_
