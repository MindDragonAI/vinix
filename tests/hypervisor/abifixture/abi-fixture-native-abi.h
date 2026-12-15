#ifndef VINIX_HYPERVISOR_ABI_FIXTURE_NATIVE_H
#define VINIX_HYPERVISOR_ABI_FIXTURE_NATIVE_H
#include <stddef.h>
#include <vinix/hypervisor.h>
_Static_assert(VINIX_HV_API_VERSION == 1, "unexpected API version");
_Static_assert(sizeof(struct vinix_hv_create) == 8, "create ABI changed");
_Static_assert(sizeof(struct vinix_hv_create_vcpus) == 16, "multi-vCPU create ABI changed");
_Static_assert(offsetof(struct vinix_hv_create_vcpus, vcpu_count) == 8, "vCPU count is misaligned");
_Static_assert(sizeof(struct vinix_hv_vcpu) == 24, "indexed vCPU ABI changed");
_Static_assert(offsetof(struct vinix_hv_vcpu, request) == 8, "vCPU request is misaligned");
_Static_assert(offsetof(struct vinix_hv_vcpu, argument) == 16, "vCPU argument is misaligned");
_Static_assert(sizeof(struct vinix_hv_registers) == 15 * 8, "register ABI changed");
_Static_assert(sizeof(struct vinix_hv_entry) == 24, "entry ABI changed");
_Static_assert(sizeof(struct vinix_hv_exit) == 24, "exit ABI changed");
_Static_assert(offsetof(struct vinix_hv_exit, qualification) == 8,
               "exit qualification is misaligned");
_Static_assert(sizeof(struct vinix_hv_exit_details) == 48, "detailed exit ABI changed");
_Static_assert(offsetof(struct vinix_hv_exit_details, exit) == 0, "exit prefix moved");
_Static_assert(offsetof(struct vinix_hv_exit_details, raw_reason) == 24, "raw reason is misaligned");
_Static_assert(offsetof(struct vinix_hv_exit_details, address_flags) == 28, "address flags are misaligned");
_Static_assert(offsetof(struct vinix_hv_exit_details, guest_physical_address) == 32,
               "physical address is misaligned");
_Static_assert(offsetof(struct vinix_hv_exit_details, guest_linear_address) == 40,
               "linear address is misaligned");
#endif
