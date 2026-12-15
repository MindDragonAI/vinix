// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import crypto.sha256
import os
import time

#include <fcntl.h>
#include <unistd.h>

fn C.dup2(int, int) int

const home = '/home/remote-ci'
const account = '/usr/sbin/vinix-account'

fn start(argv []string, input string, redirect bool) &os.Process {
	mut child := os.new_process(argv[0])
	child.set_args(argv[1..])
	child.set_stdin_path(input)
	if redirect { child.set_redirect_stdio_merged() }
	child.run()
	return child
}

fn checked(argv []string, input string) !string {
	mut child := start(argv, input, true)
	defer { child.close() }
	output := child.stdout_slurp()
	child.wait()
	if child.code != 0 { return error('${argv[0]} failed: ${output}') }
	return output
}

fn stop(mut child os.Process) {
	if child.is_alive() { child.signal_term() }
	child.wait()
	child.close()
}

fn serve() ! {
	if os.getpid() != 1 || os.uname().sysname != 'Vinix' {
		return error('expected init in a disposable Vinix guest')
	}
	os.setenv('PATH', '/usr/bin:/usr/sbin:/bin:/sbin', true)
	os.chmod('/root', 0o700)!
	os.chmod('/etc/shadow', 0o600)!
	checked([account, 'init'], '/dev/null')!
	checked([account, 'add', 'remote-ci', 'Remote CI fixture', 'standard'], '/root/fixture-password')!
	os.rm('/root/fixture-password')!
	ids := checked(['/bin/busybox', 'id', 'remote-ci'], '/dev/null')!
	if !ids.starts_with('uid=1000(remote-ci) gid=1000(remote-ci)') {
		return error('expected the ordinary UID/GID 1000 account')
	}
	os.mkdir(home + '/.ssh', mode: 0o700)!
	os.chown(home + '/.ssh', 1000, 1000)!
	keys := home + '/.ssh/authorized_keys'
	os.cp('/root/fixture-client.pub', keys)!
	os.chmod(keys, 0o600)!
	os.chown(keys, 1000, 1000)!
	mut authd := start(['/usr/sbin/vinix-authd'], '/dev/null', false)
	defer { stop(mut authd) }
	deadline := time.sys_mono_now() + 10 * time.second
	for !os.exists('/run/vinix/auth.sock') && authd.is_alive() && time.sys_mono_now() < deadline {
		time.sleep(100 * time.millisecond)
	}
	if !os.exists('/run/vinix/auth.sock') { return error('authentication daemon did not start') }
	mut sshd := start(['/usr/sbin/sshd', '-D', '-e', '-f', '/etc/ssh/remote-ci.conf'], '/dev/null', false)
	defer { stop(mut sshd) }
	println('REMOTE CI SSH STARTED')
	flush_stdout()
	for sshd.is_alive() && authd.is_alive() {
		time.sleep(250 * time.millisecond)
	}
	return error('SSH or authentication daemon exited')
}

fn build_step(args []string) ! {
	if os.getuid() != 1000 || os.getgid() != 1000 || os.geteuid() != 1000 || os.getegid() != 1000 {
		return error('expected the ordinary build account')
	}
	token := os.getenv('CI_TOKEN')
	if args.len == 3 && args[0] == 'run-build' {
		if token == '' || sha256.sum(token.bytes()).hex() != os.getenv('CI_TOKEN_SHA256')
			|| os.getenv('UNSELECTED_PARENT_SECRET') != '' {
			return error('the scheduler did not restrict credentials to the selected job')
		}
		// The scheduler must discard both streams of its selected child.
		println(token)
		eprintln(token)
		flush_stdout()
		os.execvp('/usr/bin/vinix-build', ['build', ...args[1..]])!
		return error('vinix-build did not replace the fixture process')
	}
	if args != ['check-environment'] || token != '' || os.getenv('CI_TOKEN_SHA256') != ''
		|| os.getenv('UNSELECTED_PARENT_SECRET') != '' {
		return error('the build child inherited a credential')
	}
	os.write_file('account.txt', 'uid=1000 gid=1000 credentials=absent\n')!
}

fn main() {
	if os.args.len > 1 {
		build_step(os.args[1..]) or { eprintln(err); exit(1) }
		return
	}
	$if amd64 {
		fd := C.open(c'/dev/com1', C.O_WRONLY)
		if fd >= 0 {
			C.dup2(fd, 1)
			C.dup2(fd, 2)
			if fd > 2 { C.close(fd) }
		}
	}
	serve() or { eprintln('REMOTE CI GUEST FAIL: ${err}') }
	for { time.sleep(time.second) }
}
