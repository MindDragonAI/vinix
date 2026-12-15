#ifndef VINIX_HYPERVISOR_H
#define VINIX_HYPERVISOR_H

#include <stdint.h>

#define VINIX_HV_API_VERSION 1

#define VINIX_HV_GET_API_VERSION 0x48560000UL
#define VINIX_HV_CREATE_VM       0x48560001UL
#define VINIX_HV_SET_REGISTERS   0x48560002UL
#define VINIX_HV_GET_REGISTERS   0x48560003UL
#define VINIX_HV_SET_ENTRY       0x48560004UL
#define VINIX_HV_GET_ENTRY       0x48560005UL
#define VINIX_HV_RUN             0x48560006UL
#define VINIX_HV_ADVANCE_RIP     0x48560007UL
#define VINIX_HV_GET_CAPABILITIES 0x48560008UL
/* Queue one maskable external interrupt. Argument is a pointer to uint32_t. */
#define VINIX_HV_QUEUE_INTERRUPT  0x48560009UL
#define VINIX_HV_CREATE_VM_VCPUS  0x4856000aUL
#define VINIX_HV_VCPU             0x4856000bUL
#define VINIX_HV_RUN_DETAILS      0x4856000cUL

/* Bits returned directly by VINIX_HV_GET_CAPABILITIES. */
#define VINIX_HV_CAP_EXTERNAL_INTERRUPT (1U << 0)
#define VINIX_HV_CAP_MULTI_VCPU          (1U << 1)
#define VINIX_HV_CAP_EXIT_DETAILS       (1U << 2)

#define VINIX_HV_EXIT_EXTERNAL_INTERRUPT 1
#define VINIX_HV_EXIT_INTERRUPT_WINDOW    7
#define VINIX_HV_EXIT_HLT               12
#define VINIX_HV_EXIT_CPUID             10
#define VINIX_HV_EXIT_IO                30
#define VINIX_HV_EXIT_EPT_VIOLATION     48
#define VINIX_HV_EXIT_EPT_MISCONFIGURATION 49
#define VINIX_HV_EXIT_ENTRY_FAILURE     (1U << 31)
#define VINIX_HV_EXIT_ADDRESS_PHYSICAL  (1U << 0)
#define VINIX_HV_EXIT_ADDRESS_LINEAR    (1U << 1)
#define VINIX_HV_MAX_GUEST_MEMORY (4ULL * 1024 * 1024 * 1024)
#define VINIX_HV_MAX_VCPUS          8U

struct vinix_hv_create {
    uint64_t memory_size;
};

struct vinix_hv_create_vcpus {
    uint64_t memory_size;
    uint32_t vcpu_count;
    uint32_t reserved; /* must be zero */
};

/* Indexed form of the register, entry, run, advance and interrupt ioctls. */
struct vinix_hv_vcpu {
    uint32_t vcpu;
    uint32_t reserved; /* must be zero */
    uint64_t request;
    uint64_t argument; /* userspace pointer to the existing request payload */
};

struct vinix_hv_registers {
    uint64_t rax;
    uint64_t rbx;
    uint64_t rcx;
    uint64_t rdx;
    uint64_t rsi;
    uint64_t rdi;
    uint64_t rbp;
    uint64_t r8;
    uint64_t r9;
    uint64_t r10;
    uint64_t r11;
    uint64_t r12;
    uint64_t r13;
    uint64_t r14;
    uint64_t r15;
};

struct vinix_hv_entry {
    uint64_t rip;
    uint64_t rsp;
    uint64_t rflags;
};

struct vinix_hv_exit {
    uint32_t reason;
    uint32_t instruction_length;
    uint64_t qualification;
    uint32_t interruption_info;
    uint32_t reserved;
};

struct vinix_hv_exit_details {
    struct vinix_hv_exit exit;
    uint32_t raw_reason; /* Full Intel VM-exit reason including flag bits. */
    uint32_t address_flags; /* VINIX_HV_EXIT_ADDRESS_*; absent fields are zero. */
    uint64_t guest_physical_address;
    uint64_t guest_linear_address;
};

#endif
