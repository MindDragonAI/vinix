/* Native libc declarations for the independent process dumpability fixture. */
#ifndef VINIX_DUMP_NATIVE_ABI_H
#define VINIX_DUMP_NATIVE_ABI_H
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/auxv.h>
#include <sys/mman.h>
#include <sys/reboot.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
typedef long vdu_native_long;
typedef struct rlimit vdu_rlimit;
typedef struct stat vdu_stat;
typedef siginfo_t vdu_siginfo;
static inline int vdu_setrlimit(int resource, vdu_rlimit *limit) {
    return setrlimit(resource, limit);
}
static inline int vdu_waitid(int type, id_t id, vdu_siginfo *info, int options) {
    return waitid((idtype_t)type, id, info, options);
}
_Static_assert(sizeof(vdu_native_long) == 8 && sizeof(unsigned long) == 8,
               "native prctl and auxiliary-vector words");
_Static_assert(sizeof(pid_t) == 4 && sizeof(uid_t) == 4 && sizeof(gid_t) == 4,
               "native process and credential widths");
#endif
