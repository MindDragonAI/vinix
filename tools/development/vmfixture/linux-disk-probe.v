// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import os
import time
import tools.development.vmfixture.guestsetup

#include <errno.h>
#include <fcntl.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
#include <unistd.h>

fn C.mount(&char, &char, &char, u64, voidptr) int
fn C.syscall(int, ...voidptr) i64
fn C.fsync(int) int
fn C.pread(int, voidptr, usize, i64) i64
fn C.pwrite(int, voidptr, usize, i64) i64
fn C.reboot(int) int
fn C.sync()
fn C.pause() int

const disk_path = '/dev/vda'
const payload = 'vinix-x86-direct'
const sector_size = 512

fn console() ! {
	if C.mount(c'devtmpfs', c'/dev', c'devtmpfs', 0, unsafe { nil }) != 0 {
		return error('mount devtmpfs: ${os.last_error()}')
	}
	fd := C.open(c'/dev/console', C.O_WRONLY | C.O_CLOEXEC, 0)
	if fd < 0 { return error('open Linux console: ${os.last_error()}') }
	defer { if fd > 2 { C.close(fd) } }
	if C.dup2(fd, 1) < 0 || C.dup2(fd, 2) < 0 {
		return error('redirect Linux console: ${os.last_error()}')
	}
}

fn load_driver(path string) ! {
	mut module_file := os.open(path)!
	defer { module_file.close() }
	if unsafe { C.syscall(C.SYS_finit_module, module_file.fd, c'', 0) } != 0 {
		return error('load Alpine module ${path}: ${os.last_error()}')
	}
}

fn exercise_disk() !string {
	for _ in 0 .. 100 {
		if os.exists(disk_path) { break }
		time.sleep(100 * time.millisecond)
	}
	if (os.stat(disk_path)!).get_filetype() != .block_device
		|| os.read_file('/sys/block/vda/size')!.trim_space() != '131072' {
		return error('expected the private 64 MiB VirtIO block device')
	}
	disk := C.open(&char(disk_path.str), C.O_RDWR | C.O_CLOEXEC, 0)
	if disk < 0 { return error('open managed disk: ${os.last_error()}') }
	defer { C.close(disk) }
	mut found := []u8{len: sector_size}
	if C.pread(disk, found.data, sector_size, sector_size) != sector_size {
		return error('read managed disk: ${os.last_error()}')
	}
	mut expected := []u8{len: sector_size}
	copy(mut expected, payload.bytes())
	if found == expected { return 'VM_X86_DIRECT_PERSISTED' }
	if !found.all(it == 0) {
		return error('unexpected data in the managed disk sector')
	}
	if C.pwrite(disk, expected.data, sector_size, sector_size) != sector_size || C.fsync(disk) != 0
		|| C.pread(disk, found.data, sector_size, sector_size) != sector_size || found != expected {
		return error('managed disk write or readback failed')
	}
	return 'VM_X86_DIRECT_BOOTED'
}

fn agent_device() !string {
	for _ in 0 .. 100 {
		for entry in os.ls('/sys/class/virtio-ports') or { []string{} } {
			name := os.read_file('/sys/class/virtio-ports/${entry}/name') or { continue }
			path := '/dev/${entry}'
			if name.trim_space() == 'org.qemu.guest_agent.0' {
				info := os.stat(path) or { continue }
				if info.get_filetype() == .character_device { return path }
			}
		}
		time.sleep(100 * time.millisecond)
	}
	return error('Alpine guest agent port was not discovered')
}

fn start_ssh() ! {
	load_driver('/e1000.ko')!
	adapters := os.ls('/sys/class/net')!.filter(it != 'lo')
	if adapters.len != 1 { return error('expected one Alpine network adapter, found ${adapters}') }
	adapter := adapters[0]
	for arguments in [['link', 'set', 'lo', 'up'], ['link', 'set', adapter, 'up'],
		['addr', 'add', '${guestsetup.direct_network_address}/24', 'dev', adapter]] {
		result := os.exec(['/bin/busybox', 'ip', ...arguments])
		if result.exit_code != 0 { return error('configure Alpine network ${arguments}: ${result.output}') }
	}
	for file in ['/home/vmcheck', '/home/vmcheck/.ssh', '/home/vmcheck/.ssh/authorized_keys'] {
		os.chown(file, 1000, 1000)!
	}
	os.setenv('PATH', '/bin:/usr/bin:/usr/sbin', true)
	// Keep the server side of the handshake on the recorded console even
	// when the disposable guest has to be stopped before clean shutdown.
	result := os.exec(['/usr/sbin/sshd', '-E', '/dev/console', '-f', '/etc/ssh/sshd_config'])
	if result.exit_code != 0 {
		return error('configure Alpine guest SSH: ${result.output}')
	}
}

fn wait_for_agent_queries() ! {
	if C.mount(c'proc', c'/proc', c'proc', 0, unsafe { nil }) != 0 {
		return error('mount proc for the agent: ${os.last_error()}')
	}
	if os.exists('/etc/ssh/sshd_config') { start_ssh()! }
	device := agent_device()!
	serial := C.open(c'/dev/ttyS0', C.O_RDONLY | C.O_NOCTTY | C.O_NONBLOCK | C.O_CLOEXEC, 0)
	if serial < 0 { return error('open serial acknowledgment channel: ${os.last_error()}') }
	defer { C.close(serial) }
	mut agent := os.new_process('/usr/bin/qemu-ga')
	agent.set_args(['--method=virtio-serial', '--path=${device}', '--statedir=/run',
		'--allow-rpcs=' + guestsetup.direct_agent_commands.join(',')])
	agent.run()
	defer {
		// PID 1 powers off this disposable guest after the disk sync. Do not
		// let shutdown depend on the agent closing its VirtIO port promptly.
		if agent.is_alive() { agent.signal_term() }
		agent.close()
	}
	println(guestsetup.direct_agent_ready)
	flush_stdout()
	deadline := time.sys_mono_now() + u64(600 * time.second)
	mut received := 0
	for agent.is_alive() && time.sys_mono_now() < deadline {
		mut byte := u8(0)
		read := C.read(serial, unsafe { &byte }, 1)
		if read == 1 {
			if byte != guestsetup.direct_poweroff[received] {
				return error('unexpected serial acknowledgment')
			}
			received++
			if received == guestsetup.direct_poweroff.len { return }
		} else if read < 0 && C.errno !in [C.EAGAIN, C.EINTR] {
			return error('read serial acknowledgment: ${os.last_error()}')
		} else {
			time.sleep(20 * time.millisecond)
		}
	}
	return error('Alpine agent exited or serial acknowledgment expired')
}

fn probe() !string {
	if os.getpid() != 1 || os.uname().sysname != 'Linux' || os.uname().machine != 'x86_64' {
		return error('probe requires Linux x86-64 init')
	}
	console()!
	if C.mount(c'sysfs', c'/sys', c'sysfs', 0, unsafe { nil }) != 0 {
		return error('mount sysfs: ${os.last_error()}')
	}
	load_driver('/virtio_blk.ko')!
	println('NATIVE VM LINUX DIRECT: ${os.uname().release}, 64 MiB VirtIO disk')
	marker := exercise_disk()!
	if os.exists('/usr/bin/qemu-ga') { wait_for_agent_queries()! }
	return marker
}

fn main() {
	marker := probe() or {
		eprintln(err)
		'FAILED'
	}
	println('VINIX_NATIVE_${marker}')
	flush_stdout()
	C.sync()
	C.reboot(C.RB_POWER_OFF)
	for { C.pause() }
}
