// The Rust engine's C interface (include/, written by scripts/build-engine.sh --bindings). SwiftPM needs a source
// file in a C target; the code itself is in engine/build/libwren_engine.a, which this target links.
#include "wren_engineFFI.h"
