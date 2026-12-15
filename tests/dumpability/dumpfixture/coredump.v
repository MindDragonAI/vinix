// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
@[translated]
module dumpfixture

@[typedef]
struct C.vdu_rlimit {
mut:
	rlim_cur u64
	rlim_max u64
}

@[typedef]
struct C.vdu_stat {
	st_mode u32
	st_uid  u32
	st_gid  u32
	st_size i64
}

@[typedef]
struct C.vdu_siginfo {
	si_pid    i32
	si_code   i32
	si_status i32
}

fn C.getrlimit(i32, &C.vdu_rlimit) i32
fn C.vdu_setrlimit(i32, &C.vdu_rlimit) i32
fn C.fstat(i32, &C.vdu_stat) i32
fn C.mkdir(&char, u32) i32
fn C.chmod(&char, u32) i32
fn C.chown(&char, u32, u32) i32
fn C.chdir(&char) i32
fn C.symlink(&char, &char) i32
fn C.readlink(&char, &char, usize) isize
fn C.mmap(voidptr, usize, i32, i32, i32, i64) voidptr
fn C.munmap(voidptr, usize) i32
fn C.kill(i32, i32) i32
fn C.vdu_waitid(i32, u32, &C.vdu_siginfo, i32) i32
fn C.WIFSIGNALED(i32) bool
fn C.WTERMSIG(i32) i32

const core_register_size = $if arm64 { u64(532) } $else { u64(476) }
const core_expected_size = core_register_size + 148
const core_expected_machine = $if arm64 { u64(183) } $else { u64(62) }
const core_signal = $if arm64 { i32(5) } $else { i32(4) }
const core_signal_code = $if arm64 { i32(1) } $else { i32(2) }

fn prepare_core_directory() bool {
	return C.mkdir(c'/root/core-check', 0o700) == 0 && C.chown(c'/root/core-check', 1000, 1000) == 0
}

@[noinline]
fn fixture_fault_site() {
	$if arm64 {
		asm volatile arm64 {
			mov x19, 0x5a71
			brk 0
			; ; ; x19
		}
	} $else {
		asm volatile amd64 {
			mov r12, 0x5a71
			ud2
			; ; ; r12
		}
	}
}

@[noinline]
fn fixture_data_fault_site(address u64) {
	$if arm64 {
		asm volatile arm64 {
			mov x19, 0x5a71
			ldr x0, [address]
			; ; r (address)
			; x0 x19 memory
		}
	} $else {
		asm volatile amd64 {
			mov r12, 0x5a71
			mov rax, [address]
			; ; r (address)
			; rax r12 memory
		}
	}
}

fn lower_limit(resource i32, amount u64) bool {
	mut limit := C.vdu_rlimit{}
	if C.getrlimit(resource, unsafe { &limit }) != 0 { return false }
	limit.rlim_cur = amount
	return C.vdu_setrlimit(resource, unsafe { &limit }) == 0
}

struct CrashCase {
	core_limit   u64 = u64(-1)
	file_limit   u64 = u64(-1)
	undumpable   bool
	asynchronous bool
	mapping      voidptr
	page_size    usize
	data_address u64
}

fn crash_wait(profile CrashCase, dumped bool) i32 {
	expected_signal := if profile.data_address != 0 { i32(C.SIGSEGV) } else { core_signal }
	pid := C.fork()
	if pid == 0 {
		if (profile.core_limit != u64(-1) && !lower_limit(C.RLIMIT_CORE, profile.core_limit))
			|| (profile.file_limit != u64(-1) && !lower_limit(C.RLIMIT_FSIZE, profile.file_limit))
			|| C.prctl(C.PR_SET_DUMPABLE, native_long(i64(!profile.undumpable))) != 0 {
			C._exit(80)
		}
		if profile.asynchronous {
			C.kill(C.getpid(), expected_signal)
		} else if profile.data_address != 0 {
			if C.munmap(profile.mapping, profile.page_size) != 0 { C._exit(82) }
			fixture_data_fault_site(profile.data_address)
		} else {
			fixture_fault_site()
		}
		C._exit(81)
	}
	if pid < 1 { return -1 }
	mut info := C.vdu_siginfo{}
	mut status := i32(0)
	waited := C.vdu_waitid(C.P_PID, u32(pid), unsafe { &info }, C.WEXITED | C.WNOWAIT)
	if C.waitpid(pid, unsafe { &status }, 0) != pid { return -1 }
	is_dumped := status & 0x80 != 0
	if waited != 0 || info.si_pid != pid || info.si_status != expected_signal
		|| info.si_code != (if dumped { C.CLD_DUMPED } else { C.CLD_KILLED })
		|| !C.WIFSIGNALED(status) || C.WTERMSIG(status) != expected_signal || is_dumped != dumped {
		return -1
	}
	return pid
}

fn no_core() bool {
	fd := C.open(c'core', C.O_RDONLY | C.O_NOFOLLOW)
	if fd >= 0 {
		C.close(fd)
		return false
	}
	return unsafe { C.errno == C.ENOENT }
}

fn elf_word(bytes &u8, offset int, size int) u64 {
	mut result := u64(0)
	for i in 0 .. size { result |= u64(unsafe { bytes[offset + i] }) << (i * 8) }
	return result
}

fn check_core_file(pid i32, data_address u64, extended bool) bool {
	fd := C.open(c'core', C.O_RDONLY | C.O_NOFOLLOW)
	if fd < 0 { return false }
	defer { C.close(fd) }
	mut info := C.vdu_stat{}
	mut contents := [681]u8{}
	expected_size := if extended { core_expected_size } else { core_register_size }
	length := C.read(fd, unsafe { &contents[0] }, sizeof(contents))
	if length != isize(expected_size) || C.fstat(fd, unsafe { &info }) != 0
		|| info.st_uid != 1000 || info.st_gid != 1000 || info.st_mode != 0o100600
		|| info.st_size != i64(expected_size) {
		return false
	}
	data := unsafe { &contents[0] }
	regs := 252 // ELF header + program header + note header + elf_prstatus_common
	register_marker := $if arm64 { 19 } $else { 3 }
	register_pc := $if arm64 { 32 } $else { 16 }
	register_sp := $if arm64 { 31 } $else { 19 }
	pc := elf_word(data, regs + register_pc * 8, 8)
	sp := elf_word(data, regs + register_sp * 8, 8)
	signal := if data_address != 0 { u64(C.SIGSEGV) } else { u64(core_signal) }
	signal_code := if data_address != 0 { u64(C.SEGV_MAPERR) } else { u64(core_signal_code) }
	site := if data_address != 0 { u64(voidptr(fixture_data_fault_site)) } else { u64(voidptr(fixture_fault_site)) }
	if elf_word(data, 0, 4) != 0x464c457f || elf_word(data, 4, 3) != 0x010102
		|| elf_word(data, 16, 2) != 4 || elf_word(data, 18, 2) != core_expected_machine
		|| elf_word(data, 32, 8) != 64 || elf_word(data, 56, 2) != 1
		|| elf_word(data, 64, 4) != 4 || elf_word(data, 72, 8) != 120
		|| elf_word(data, 96, 8) != expected_size - 120
		|| elf_word(data, 120, 4) != 5 || elf_word(data, 124, 4) != core_register_size - 140
		|| elf_word(data, 128, 4) != 1 || elf_word(data, 132, 4) != 0x45524f43
		|| elf_word(data, 140, 4) != signal || elf_word(data, 144, 4) != signal_code
		|| elf_word(data, 152, 2) != signal
		|| elf_word(data, 172, 4) != u64(pid) || elf_word(data, 176, 4) != u64(C.getpid())
		|| elf_word(data, regs + register_marker * 8, 8) != 0x5a71 || sp == 0
		|| pc < site || pc - site >= 32 {
		return false
	}
	if !extended { return true }
	note := int(core_register_size)
	desc := note + 20
	address := if data_address != 0 { data_address } else { pc }
	if elf_word(data, note, 4) != 5 || elf_word(data, note + 4, 4) != 128
		|| elf_word(data, note + 8, 4) != 0x53494749 || elf_word(data, note + 12, 4) != 0x45524f43
		|| elf_word(data, note + 16, 4) != 0 || elf_word(data, desc, 4) != signal
		|| elf_word(data, desc + 4, 4) != 0 || elf_word(data, desc + 8, 4) != signal_code
		|| elf_word(data, desc + 12, 4) != 0 || elf_word(data, desc + 16, 8) != address {
		return false
	}
	for i in desc + 24 .. desc + 128 {
		if unsafe { contents[i] != 0 } { return false }
	}
	C.printf(c'%s', if data_address != 0 { c'DUMPABILITY DATA CORE ELF ' } else { c'DUMPABILITY CORE ELF ' })
	for i in 0 .. length {
		unsafe { C.printf(c'%02x', u32(contents[i])) }
	}
	C.printf(c'\n')
	return true
}

fn check_core_directory(directory &char, profile CrashCase, extended bool) bool {
	if C.mkdir(directory, 0o700) != 0 || C.chdir(directory) != 0 { return false }
	pid := crash_wait(profile, true)
	valid := pid > 0 && check_core_file(pid, profile.data_address, extended)
	return C.chdir(c'..') == 0 && valid
}

fn check_core_output() {
	if C.chdir(c'/root/core-check') != 0 {
		check(false, c'enter private ordinary-account crash directory')
		return
	}
	mut initial := C.vdu_rlimit{}
	check(C.getrlimit(C.RLIMIT_CORE, unsafe { &initial }) == 0 && initial.rlim_cur == 0
		&& crash_wait(CrashCase{}, false) > 0 && no_core(), c'core files are disabled by default')
	enabled := CrashCase{ core_limit: core_expected_size }
	check(crash_wait(CrashCase{ core_limit: core_expected_size, undumpable: true }, false) > 0 && no_core()
		&& crash_wait(CrashCase{ core_limit: core_expected_size, asynchronous: true }, false) > 0 && no_core()
		&& crash_wait(CrashCase{ core_limit: core_register_size - 1 }, false) > 0 && no_core()
		&& crash_wait(CrashCase{ core_limit: core_expected_size, file_limit: core_register_size - 1 }, false) > 0
		&& no_core(), c'non-dumpable, asynchronous and over-limit exits leave no ELF')
	mut link := [11]char{}
	check(C.chmod(c'.', 0o500) == 0 && crash_wait(enabled, false) > 0 && no_core()
		&& C.chmod(c'.', 0o700) == 0 && C.mkdir(c'collision', 0o700) == 0
		&& C.chdir(c'collision') == 0 && C.symlink(c'other-file', c'core') == 0
		&& crash_wait(enabled, false) > 0 && C.readlink(c'core', unsafe { &link[0] }, 10) == 10
		&& C.strcmp(unsafe { &link[0] }, c'other-file') == 0 && C.chdir(c'..') == 0,
		c'unavailable destination and existing link leave no ELF')
	pid := crash_wait(enabled, true)
	check(pid > 0 && check_core_file(pid, 0, true), c'native private ELF with fault registers and core wait status')
	check(check_core_directory(c'core-limit', CrashCase{ core_limit: core_register_size }, false)
		&& check_core_directory(c'file-limit', CrashCase{
			core_limit: core_expected_size
			file_limit: core_register_size
		}, false), c'both exact register-only limits preserve valid core files')

	page_size := usize(C.getauxval(C.AT_PAGESZ))
	mapping := C.mmap(unsafe { nil }, page_size, C.PROT_NONE, C.MAP_PRIVATE | C.MAP_ANONYMOUS, -1, 0)
	if u64(mapping) == u64(-1) {
		check(false, c'native SIGSEGV ELF records the data address separately from the PC')
		return
	}
	valid := check_core_directory(c'data-fault', CrashCase{
		core_limit: core_expected_size
		mapping: mapping
		page_size: page_size
		data_address: u64(mapping) + 0x39
	}, true)
	check(C.munmap(mapping, page_size) == 0 && valid, c'native SIGSEGV ELF records the data address separately from the PC')
}
