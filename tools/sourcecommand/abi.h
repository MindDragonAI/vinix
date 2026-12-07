#ifndef VINIX_SOURCE_COMMAND_ABI_H
#define VINIX_SOURCE_COMMAND_ABI_H
/* SDK types and libc bindings. Spawn, stream and retirement logic is in V. */
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#if defined(__APPLE__)
#include <mach/machine.h>
#endif
typedef siginfo_t vinix_source_child_info;

/* Keep libc's sigset_t pointer type at the C boundary on each SDK. */
static inline int vinix_source_sigemptyset(sigset_t *set) { return sigemptyset(set); }
static inline int vinix_source_sigaddset(sigset_t *set, int signal) { return sigaddset(set, signal); }
#endif
