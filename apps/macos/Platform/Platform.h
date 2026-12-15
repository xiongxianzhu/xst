#pragma once
#include <libproc.h>
#include "Dissolve.h"
enum { XSTPathCapacity = PROC_PIDPATHINFO_MAXSIZE };
#include <readpassphrase.h>
#include <util.h>
#include <sys/ioctl.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <signal.h>
#include <unistd.h>
#include "../../common/pane_drop.h"
#include "../../../crates/xst-core/include/xst_core.h"

// Do not enter the Swift runtime between forkpty and execve.
static inline pid_t xst_spawn_pty(int *master, struct winsize *size, const char *program,
                                   char **args, char **env, const char *directory, const char *home) {
    pid_t child = forkpty(master, NULL, NULL, size);
    if (child != 0) return child;
    signal(SIGPIPE, SIG_DFL);
    signal(SIGHUP, SIG_DFL);
    if ((directory && chdir(directory) == 0) || chdir(home) == 0) execve(program, args, env);
    const char message[] = "xst: could not start the shell\r\n";
    write(STDERR_FILENO, message, sizeof(message) - 1);
    _exit(127);
}
static inline int xst_resize_pty(int fd, struct winsize *size) { return ioctl(fd, TIOCSWINSZ, size); }
