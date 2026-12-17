/* raylib 6.x for mingw refers to a C runtime function the zig toolchain names differently: this answers it.
   Only needed on Windows with the scoop `raylib-mingw` package. */
#include <sys/stat.h>
int stat64i32(const char *path, struct _stat64i32 *buffer) { return _stat64i32(path, buffer); }
