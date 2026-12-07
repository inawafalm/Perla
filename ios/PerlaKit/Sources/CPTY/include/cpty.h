#ifndef CPTY_H
#define CPTY_H

#include <sys/types.h>

/// Spawns `path` with `argv`/`envp` on a new pseudo-terminal of the given size.
/// Returns the master fd (and the child pid via `out_pid`), or -1 on failure.
int pd_spawn(const char *path, char *const argv[], char *const envp[],
             const char *cwd, int cols, int rows, pid_t *out_pid);

/// Applies a new window size to the pty; the kernel delivers SIGWINCH.
int pd_resize(int fd, int cols, int rows);

#endif
