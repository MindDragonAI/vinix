// SPDX-License-Identifier: GPL-2.0-only
// Copyright (c) 2026 Alexander Medvednikov
// Uses the public ABI against a kernel built with hv_memory_fixture. Guest
// entry is deliberately disabled; allocation, file I/O and mappings are real.
@[has_globals]
module memoryguest

#include <native-abi.h>
@[typedef]
struct C.FILE {}

@[typedef]
struct C.pthread_t {}

@[typedef]
struct C.pthread_barrier_t {}

@[c_extern]
__global C.stdout &C.FILE
struct C.vinix_hv_create {
	memory_size u64
}

struct C.vinix_hv_create_vcpus {
	memory_size u64
	vcpu_count  u32
	reserved    u32
}

struct C.vinix_hv_vcpu {
	vcpu     u32
	reserved u32
	request  u64
	argument u64
}

struct C.vinix_hv_registers {
	rax u64
	r15 u64
}

struct C.vinix_hv_exit {
	reason u32
}

struct C.vinix_hv_exit_details {
	exit                   C.vinix_hv_exit
	raw_reason             u32
	address_flags          u32
	guest_physical_address u64
	guest_linear_address   u64
}

fn C.open(&char, i32, ...) i32
fn C.ioctl(i32, usize, ...) i32
fn C.pwrite(i32, voidptr, usize, isize) isize
fn C.pread(i32, voidptr, usize, isize) isize
fn C.read(i32, voidptr, usize) isize
fn C.sscanf(&char, &char, ...) i32
fn C.usleep(u32) i32
fn C.close(i32) i32
fn C.dup(i32) i32
fn C.memcmp(voidptr, voidptr, usize) i32
fn C.mmap(voidptr, usize, i32, i32, i32, isize) voidptr
fn C.munmap(voidptr, usize) i32
fn C.setvbuf(&C.FILE, &char, i32, usize) i32
fn C.printf(&char, ...) i32
fn C.puts(&char) i32
fn C.__errno_location() &i32
fn C._exit(i32)
fn C.pause() i32
fn C.fork() i32
fn C.waitpid(i32, &i32, i32) i32
fn C.setgroups(usize, voidptr) i32
fn C.setgid(u32) i32
fn C.setuid(u32) i32
fn C.pthread_create(&C.pthread_t, voidptr, fn (voidptr) voidptr, voidptr) i32
fn C.pthread_join(C.pthread_t, voidptr) i32
fn C.pthread_barrier_init(&C.pthread_barrier_t, voidptr, u32) i32
fn C.pthread_barrier_wait(&C.pthread_barrier_t) i32
fn C.pthread_barrier_destroy(&C.pthread_barrier_t) i32

struct Race {
mut:
	fd      i32
	barrier &C.pthread_barrier_t = unsafe { nil }
	result  i32
	error   i32
}

fn check(ok bool, line int) {
	if !ok {
		unsafe { C.printf(c'HYPERVISOR MEMORY GUEST FAIL line=%d errno=%d\n', line, *C.__errno_location()) }
		C._exit(1)
	}
}

fn slab_snapshot() [32]u64 {
	unsafe {
		mut buffer := [4096]char{}
		fd := C.open(c'/proc/slabinfo', C.O_RDONLY)
		check(fd >= 0, 61)
		count := C.read(fd, &buffer[0], 4095)
		check(count > 0 && C.close(fd) == 0, 63)
		mut live := [32]u64{}
		mut row := 0
		for i := 0; i < count; i++ {
			if i > 0 && buffer[i - 1] != char(10) { continue }
			mut size := u64(0)
			mut repeated_size := u64(0)
			mut objects := u64(0)
			if C.sscanf(&buffer[i], &char(C.VINIX_HV_SLAB_INPUT), &size, &repeated_size, &objects) == 3 {
				check(row < 32 && size == repeated_size, 73)
				live[row] = objects
				row++
			}
		}
		check(row > 0, 79)
		return live
	}
}

fn create_worker(argument voidptr) voidptr {
	unsafe {
		mut race := &Race(argument)
		C.pthread_barrier_wait(race.barrier)
		mut request := C.vinix_hv_create{ memory_size: 16 * 1024 * 1024 }
		race.result = C.ioctl(race.fd, usize(C.VINIX_HV_CREATE_VM), &request)
		race.error = *C.__errno_location()
		return nil
	}
}

fn exercise_interrupt_queue() {
	unsafe {
		fd := C.open(c'/dev/hypervisor', C.O_RDWR)
		check(fd >= 0, 215)
		caps := C.ioctl(fd, usize(C.VINIX_HV_GET_CAPABILITIES), nil)
		check(caps >= 0 && caps & C.VINIX_HV_CAP_EXTERNAL_INTERRUPT != 0, 216)
		mut vector := u32(0xff)
		check(C.ioctl(fd, usize(C.VINIX_HV_QUEUE_INTERRUPT), &vector) == -1 && *C.__errno_location() == C.ENODEV, 218)
		mut request := C.vinix_hv_create{memory_size: 4096}
		check(C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM), &request) == 0, 220)
		check(C.ioctl(fd, usize(C.VINIX_HV_QUEUE_INTERRUPT), nil) == -1 && *C.__errno_location() == C.EFAULT, 221)
		vector = 256
		check(C.ioctl(fd, usize(C.VINIX_HV_QUEUE_INTERRUPT), &vector) == -1 && *C.__errno_location() == C.EINVAL, 223)
		vector = 0xff
		check(C.ioctl(fd, usize(C.VINIX_HV_QUEUE_INTERRUPT), &vector) == 0, 225)
		vector = 0
		check(C.ioctl(fd, usize(C.VINIX_HV_QUEUE_INTERRUPT), &vector) == -1 && *C.__errno_location() == C.EBUSY, 227)
		mut exit := C.vinix_hv_exit{}
		check(C.ioctl(fd, usize(C.VINIX_HV_RUN), &exit) == -1 && *C.__errno_location() == C.EIO, 229)
		check(C.ioctl(fd, usize(C.VINIX_HV_QUEUE_INTERRUPT), &vector) == -1 && *C.__errno_location() == C.EBUSY, 230)
		check(C.close(fd) == 0, 231)
		C.puts(c'HYPERVISOR INTERRUPT QUEUE PASS: discovery, validation, full slot, failed entry')
	}
}

fn indexed(fd i32, vcpu u32, request u64, arg voidptr) i32 {
	mut call := C.vinix_hv_vcpu{vcpu: vcpu, request: request, argument: u64(arg)}
	return C.ioctl(fd, usize(C.VINIX_HV_VCPU), &call)
}

fn exercise_vcpu_isolation() {
	unsafe {
		fd := C.open(c'/dev/hypervisor', C.O_RDWR)
		check(fd >= 0, 240)
		caps := C.ioctl(fd, usize(C.VINIX_HV_GET_CAPABILITIES), nil)
		check(caps >= 0 && caps & C.VINIX_HV_CAP_MULTI_VCPU != 0, 242)
		mut registers := C.vinix_hv_registers{}
		check(indexed(fd, 0, C.VINIX_HV_GET_REGISTERS, &registers) == -1 && *C.__errno_location() == C.ENODEV, 244)
		check(C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM_VCPUS), nil) == -1 && *C.__errno_location() == C.EFAULT, 245)
		mut create := C.vinix_hv_create_vcpus{memory_size: 8192}
		check(C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM_VCPUS), &create) == -1 && *C.__errno_location() == C.EINVAL, 248)
		create.vcpu_count = C.VINIX_HV_MAX_VCPUS + 1
		check(C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM_VCPUS), &create) == -1 && *C.__errno_location() == C.EINVAL, 250)
		create.vcpu_count = C.VINIX_HV_MAX_VCPUS
		create.reserved = 1
		check(C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM_VCPUS), &create) == -1 && *C.__errno_location() == C.EINVAL, 253)
		create.reserved = 0
		check(C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM_VCPUS), &create) == 0, 255)
		check(C.ioctl(fd, usize(C.VINIX_HV_VCPU), nil) == -1 && *C.__errno_location() == C.EFAULT, 256)
		check(indexed(fd, C.VINIX_HV_MAX_VCPUS, C.VINIX_HV_GET_REGISTERS, &registers) == -1 && *C.__errno_location() == C.EINVAL, 257)
		mut invalid := C.vinix_hv_vcpu{reserved: 1, request: C.VINIX_HV_GET_REGISTERS, argument: u64(&registers)}
		check(C.ioctl(fd, usize(C.VINIX_HV_VCPU), &invalid) == -1 && *C.__errno_location() == C.EINVAL, 259)
		check(indexed(fd, 0, C.VINIX_HV_GET_REGISTERS, nil) == -1 && *C.__errno_location() == C.EFAULT, 260)
		check(indexed(fd, 0, C.VINIX_HV_CREATE_VM_VCPUS, &create) == -1 && *C.__errno_location() == C.ENOTTY, 261)
		mut vector := u32(16)
		for vcpu in u32(0) .. create.vcpu_count {
			registers = C.vinix_hv_registers{rax: 0x100 + u64(vcpu), r15: 0x800 + u64(vcpu)}
			check(indexed(fd, vcpu, C.VINIX_HV_SET_REGISTERS, &registers) == 0, 265)
			check(indexed(fd, vcpu, C.VINIX_HV_QUEUE_INTERRUPT, &vector) == 0, 266)
		}
		for vcpu in u32(0) .. create.vcpu_count {
			check(indexed(fd, vcpu, C.VINIX_HV_GET_REGISTERS, &registers) == 0, 269)
			check(registers.rax == 0x100 + vcpu && registers.r15 == 0x800 + vcpu, 270)
			mut exit := C.vinix_hv_exit{}
			check(indexed(fd, vcpu, C.VINIX_HV_RUN, &exit) == -1 && *C.__errno_location() == C.EIO, 272)
			check(indexed(fd, vcpu, C.VINIX_HV_QUEUE_INTERRUPT, &vector) == -1 && *C.__errno_location() == C.EBUSY, 273)
		}
		check(C.ioctl(fd, usize(C.VINIX_HV_GET_REGISTERS), &registers) == 0 && registers.rax == 0x100, 276)
		check(C.ioctl(fd, usize(C.VINIX_HV_QUEUE_INTERRUPT), &vector) == -1 && *C.__errno_location() == C.EBUSY, 277)
		check(C.close(fd) == 0, 278)
		C.puts(c'HYPERVISOR MULTI-VCPU API PASS: eight isolated register banks and interrupt slots, vCPU 0 legacy ABI')
	}
}

fn exercise_exit_details_abi() {
	unsafe {
		fd := C.open(c'/dev/hypervisor', C.O_RDWR)
		check(fd >= 0, 300)
		caps := C.ioctl(fd, usize(C.VINIX_HV_GET_CAPABILITIES), nil)
		check(caps >= 0 && caps & C.VINIX_HV_CAP_EXIT_DETAILS != 0, 302)
		expected := C.vinix_hv_exit_details{
			exit:                   C.vinix_hv_exit{reason: 0x10203040}
			raw_reason:             0x12345678
			address_flags:          0x87654321
			guest_physical_address: 0x1122334455667788
			guest_linear_address:   0x8877665544332211
		}
		mut details := expected
		check(C.ioctl(fd, usize(C.VINIX_HV_RUN_DETAILS), &details) == -1 && *C.__errno_location() == C.ENODEV, 310)
		check(indexed(fd, 0, C.VINIX_HV_RUN_DETAILS, &details) == -1 && *C.__errno_location() == C.ENODEV, 311)
		mut create := C.vinix_hv_create_vcpus{memory_size: 8192, vcpu_count: 2}
		check(C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM_VCPUS), &create) == 0, 313)
		check(C.ioctl(fd, usize(C.VINIX_HV_RUN_DETAILS), nil) == -1 && *C.__errno_location() == C.EFAULT, 314)
		check(indexed(fd, 1, C.VINIX_HV_RUN_DETAILS, nil) == -1 && *C.__errno_location() == C.EFAULT, 315)
		check(indexed(fd, 2, C.VINIX_HV_RUN_DETAILS, &details) == -1 && *C.__errno_location() == C.EINVAL, 316)
		check(C.ioctl(fd, usize(C.VINIX_HV_RUN_DETAILS), &details) == -1 && *C.__errno_location() == C.EIO, 317)
		check(indexed(fd, 1, C.VINIX_HV_RUN_DETAILS, &details) == -1 && *C.__errno_location() == C.EIO, 318)
		check(C.memcmp(&details, &expected, sizeof(C.vinix_hv_exit_details)) == 0, 319)
		check(C.close(fd) == 0, 320)
		C.puts(c'HYPERVISOR EXIT DETAILS API PASS: direct and indexed validation, refused entry leaves output intact')
	}
}

fn exercise(iteration int) {
	unsafe {
		fd := C.open(c'/dev/hypervisor', C.O_RDWR)
		check(fd >= 0, 72)
		mut request := C.vinix_hv_create{}
		check(C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM), &request) == -1 && *C.__errno_location() == C.EINVAL, 74)
		request.memory_size = u64(C.VINIX_HV_MAX_GUEST_MEMORY) + 1
		check(C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM), &request) == -1 && *C.__errno_location() == C.EINVAL, 76)
		request.memory_size = 8 * 1024 * 1024 + 1
		mut create := C.vinix_hv_create_vcpus{memory_size: request.memory_size, vcpu_count: C.VINIX_HV_MAX_VCPUS}
		check(C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM_VCPUS), &create) == 0, 78)
		check(C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM), &request) == -1 && *C.__errno_location() == C.EBUSY, 79)
		mut input := [8192]u8{}
		mut output := [8192]u8{}
		for i in 0 .. input.len { input[i] = u8(i * 31 + iteration + 1) }
		for offset in [isize(4093), isize(2 * 1024 * 1024 - 3), isize(8 * 1024 * 1024 - 4096)]! {
			check(C.pwrite(fd, &input[0], 8192, offset) == 8192, 84)
			check(C.pread(fd, &output[0], 8192, offset) == 8192, 85)
			for i in 0 .. input.len { check(input[i] == output[i], 86) }
		}
		check(C.pwrite(fd, &input[0], 1, 8 * 1024 * 1024 + 4096) == -1 && *C.__errno_location() == C.EFBIG, 88)
		check(C.pread(fd, &output[0], 1, 8 * 1024 * 1024 + 4096) == 0, 89)
		mut exit := C.vinix_hv_exit{}
		check(C.ioctl(fd, usize(C.VINIX_HV_RUN), &exit) == -1 && *C.__errno_location() == C.EIO, 91)
		check(C.mmap(nil, 4096, C.PROT_READ | C.PROT_WRITE, C.MAP_PRIVATE, fd, 0) == voidptr(C.MAP_FAILED)
			&& *C.__errno_location() == C.EINVAL, 92)
		check(C.mmap(nil, 4096, C.PROT_READ, C.MAP_SHARED, fd, 8 * 1024 * 1024 + 4096) == voidptr(C.MAP_FAILED)
			&& *C.__errno_location() == C.EINVAL, 93)
		mapping := C.mmap(nil, 8192, C.PROT_READ | C.PROT_WRITE, C.MAP_SHARED, fd, 2 * 1024 * 1024 - 4096)
		check(mapping != voidptr(C.MAP_FAILED), 93)
		mut bytes := &u8(mapping)
		bytes[4095] = 0x51
		bytes[4096] = 0xa3
		check(C.pread(fd, &output[0], 2, 2 * 1024 * 1024 - 1) == 2 && output[0] == 0x51 && output[1] == 0xa3, 97)
		copy := C.dup(fd)
		check(copy >= 0 && C.close(fd) == 0 && C.close(copy) == 0, 99)
		// The shared mapping retains the session after its last fd is closed.
		check(bytes[4095] == 0x51 && bytes[4096] == 0xa3, 101)
		if iteration == 0 {
			pid := C.fork()
			check(pid >= 0, 104)
			if pid == 0 {
				bytes[4096] = 0xe7
				C._exit(0)
			}
			mut status := i32(0)
			check(C.waitpid(pid, &status, 0) == pid && status == 0 && bytes[4096] == 0xe7, 107)
		}
		check(C.munmap(mapping, 8192) == 0, 109)
	}
}

fn exercise_large_memory() {
	unsafe {
		fd := C.open(c'/dev/hypervisor', C.O_RDWR)
		maximum := u64(C.VINIX_HV_MAX_GUEST_MEMORY)
		mut request := C.vinix_hv_create{ memory_size: maximum }
		check(fd >= 0 && C.ioctl(fd, usize(C.VINIX_HV_CREATE_VM), &request) == 0, 170)
		boundary := isize(maximum / 4)
		mapping := C.mmap(nil, 8192, C.PROT_READ | C.PROT_WRITE, C.MAP_SHARED, fd, boundary - 4096)
		check(mapping != voidptr(C.MAP_FAILED), 172)
		mut bytes := &u8(mapping)
		mut pair := [2]u8{}
		bytes[4095] = 0x53
		bytes[4096] = 0xa5
		check(C.pread(fd, &pair[0], 2, boundary - 1) == 2 && pair[0] == 0x53 && pair[1] == 0xa5, 178)
		check(C.pwrite(fd, &pair[0], 2, boundary * 3 - 1) == 2, 179)
		mut edge := u8(0x8d)
		check(C.pwrite(fd, &edge, 1, isize(maximum - 1)) == 1, 181)
		edge = 0
		check(C.pread(fd, &edge, 1, isize(maximum - 1)) == 1 && edge == 0x8d, 183)
		pair[0] = 0
		pair[1] = 0
		check(C.pread(fd, &pair[0], 2, boundary * 3 - 1) == 2 && pair[0] == 0x53 && pair[1] == 0xa5, 186)
		check(C.munmap(mapping, 8192) == 0, 187)
		C.puts(c'HYPERVISOR MEMORY API MAXIMUM PASS: 4 GiB, high-offset IO, directory-spanning shared mmap')

		retry := C.open(c'/dev/hypervisor', C.O_RDWR)
		request.memory_size = maximum / 2
		check(retry >= 0 && C.ioctl(retry, usize(C.VINIX_HV_CREATE_VM), &request) == -1
			&& *C.__errno_location() == C.ENOMEM, 192)
		request.memory_size = 4096
		check(C.ioctl(retry, usize(C.VINIX_HV_CREATE_VM), &request) == 0, 194)
		edge = 0
		check(C.pread(fd, &edge, 1, isize(maximum - 1)) == 1 && edge == 0x8d, 196)
		check(C.close(retry) == 0 && C.close(fd) == 0, 197)
		C.puts(c'HYPERVISOR MEMORY PRESSURE PASS: ENOMEM, retry on same fd, first VM intact')
	}
}

@[export: 'main']
pub fn run() i32 {
	unsafe {
		C.setvbuf(C.stdout, nil, C._IONBF, 0)
		exercise_interrupt_queue()
		exercise_vcpu_isolation()
		exercise_exit_details_abi()
		exercise_large_memory()
		// Warm nodes, mappings and deferred queues, then wait beyond the five
		// second resource retirement grace before each live-allocation sample.
		exercise(0)
		_ = slab_snapshot()
		C.usleep(8_000_000)
		before := slab_snapshot()
		for iteration in 0 .. 100 { exercise(iteration) }
		fd := C.open(c'/dev/hypervisor', C.O_RDWR)
		check(fd >= 0, 119)
		mut barrier := C.pthread_barrier_t{}
		check(C.pthread_barrier_init(&barrier, nil, 2) == 0, 121)
		mut races := [Race{ fd: fd, barrier: &barrier }, Race{ fd: fd, barrier: &barrier }]!
		mut threads := [2]C.pthread_t{}
		for i in 0 .. 2 {
			check(C.pthread_create(&threads[i], nil, create_worker, &races[i]) == 0, 124)
		}
		for i in 0 .. 2 { check(C.pthread_join(threads[i], nil) == 0, 125) }
		winner := if races[0].result == 0 { 0 } else { 1 }
		check(races[winner].result == 0 && races[1 - winner].result == -1 && races[1 - winner].error == C.EBUSY, 127)
		check(C.pthread_barrier_destroy(&barrier) == 0 && C.close(fd) == 0, 128)
		pid := C.fork()
		check(pid >= 0, 130)
		if pid == 0 {
			check(C.setgroups(0, nil) == 0 && C.setgid(1000) == 0 && C.setuid(1000) == 0, 132)
			denied := C.open(c'/dev/hypervisor', C.O_RDWR)
			check(denied == -1 && *C.__errno_location() == C.EACCES, 134)
			C._exit(0)
		}
		mut status := i32(0)
		check(C.waitpid(pid, &status, 0) == pid && status == 0, 138)
		C.usleep(8_000_000)
		after := slab_snapshot()
		for i in 0 .. before.len {
			C.printf(&char(C.VINIX_HV_SLAB_OUTPUT), i, before[i], after[i])
			// Timer/reaper and the one pthread race introduce bounded noise.
			// One retained VM/session/box per iteration would grow by 100.
			check(after[i] <= before[i] + 4, 151)
		}
		C.puts(c'HYPERVISOR MEMORY GUEST PASS: 100 sessions, unaligned IO, shared mmap, fork, concurrent create, permissions')
		for { C.pause() }
		return 0
	}
}
