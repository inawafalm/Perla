#include "cpty.h"

#include <signal.h>
#include <sys/ioctl.h>
#include <unistd.h>
#include <util.h>

int pd_spawn(const char *path, char *const argv[], char *const envp[],
             const char *cwd, int cols, int rows, pid_t *out_pid) {
    struct winsize ws = {(unsigned short)rows, (unsigned short)cols, 0, 0};
    int master = -1;
    pid_t pid = forkpty(&master, NULL, NULL, &ws);
    if (pid < 0) return -1;
    if (pid == 0) {
        // Child: only async-signal-safe calls until exec.
        if (cwd != NULL) (void)chdir(cwd);
        for (int fd = 3; fd < 1024; fd++) close(fd);
        signal(SIGPIPE, SIG_DFL);
        execve(path, argv, envp);
        _exit(127);
    }
    *out_pid = pid;
    return master;
}

int pd_resize(int fd, int cols, int rows) {
    struct winsize ws = {(unsigned short)rows, (unsigned short)cols, 0, 0};
    return ioctl(fd, TIOCSWINSZ, &ws);
}
