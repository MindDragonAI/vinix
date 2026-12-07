// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import crypto.rand
import encoding.hex
import os
import sourcecommand
import time

#include <fcntl.h>
#include <grp.h>
#include <signal.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.fork() int
fn C.setgroups(uint, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.umask(u32) u32
fn C.waitpid(i32, &i32, i32) i32
fn C._exit(int)
fn C.sync()
fn C.reboot(int) int
fn C.mount(&char, &char, &char, u64, voidptr) int
fn C.umount(&char) int

const prefix = '/usr/libexec/postgresql18/'
const data = '/database'
const private = data + '/fixture'
const cluster = private + '/cluster'
const socket_dir = '/run/postgresql-fixture'
const port = '15432'
const expected = '42|durable'
const environment = {
	'PATH':         '${prefix}:/usr/bin:/bin'
	'LC_ALL':       'C'
	'HOME':         private
	'TMPDIR':       private
	'PGSSLMODE':    'disable'
	'PGGSSENCMODE': 'disable'
}

fn require(ok bool, reason string) ! {
	if !ok { return error(reason) }
}

fn command(program string, args []string, env map[string]string) !sourcecommand.Output {
	timeout := if program == 'initdb' { 600 } else { 30 }
	return sourcecommand.capture_full([prefix + program, ...args], env, timeout, 64 * 1024,
		unsafe { nil }) or { return error('${program}: ${err}') }
}

fn client(address string, role string, password_file string, args []string) !sourcecommand.Output {
	mut env := environment.clone()
	if password_file != '' { env['PGPASSFILE'] = password_file }
	return command('psql', ['-XwqAt', '-v', 'ON_ERROR_STOP=1', '-h', address, '-p', port, '-U',
		role, '-d', 'postgres', ...args], env)
}

fn sql(text string) !string {
	response := client(socket_dir, 'developer', '', ['-c', text])!
	require(response.status == 0, 'local SQL failed: ' + response.stderr)!
	return response.stdout.trim_space()
}

fn configure() ! {
	result := command('initdb', ['-D', cluster, '--username=developer', '--no-locale', '--encoding=UTF8',
		'--auth-local=peer', '--auth-host=scram-sha-256', '--no-instructions', '--wal-segsize=1',
		'-c', 'shared_buffers=16MB', '-c', 'max_connections=20'], environment)!
	require(result.status == 0, 'initdb failed: ' + result.stdout + result.stderr)!
	secret := hex.encode(rand.bytes(24)!)
	os.write_file(private + '/pgpass', '127.0.0.1:${port}:postgres:fixture_reader:${secret}\n')!
	os.write_file(private + '/pgpass-wrong', '127.0.0.1:${port}:postgres:fixture_reader:wrong\n')!
	os.write_file(private + '/role.sql', "CREATE ROLE fixture_reader LOGIN PASSWORD '${secret}';\n")!
}

fn authenticate() ! {
	peer := client(socket_dir, 'fixture_reader', '', ['-c', 'SELECT 1'])!
	require(peer.status != 0 && peer.stderr.contains('Peer authentication failed'),
		'peer identity mismatch did not fail: ' + peer.stderr)!
	wrong := client('127.0.0.1', 'fixture_reader', private + '/pgpass-wrong', ['-c', 'SELECT 1'])!
	require(wrong.status != 0 && wrong.stderr.contains('password authentication failed'),
		'incorrect password did not fail: ' + wrong.stderr)!
	right := client('127.0.0.1', 'fixture_reader', private + '/pgpass', ['-c',
		'SELECT current_user, id, label FROM ledger'])!
	require(right.status == 0 && right.stdout.trim_space() == 'fixture_reader|' + expected,
		'loopback SCRAM read failed: ' + right.stderr)!
	denied := client('127.0.0.1', 'fixture_reader', private + '/pgpass',
		['-c', "INSERT INTO ledger VALUES (99, 'denied')"])!
	require(denied.status != 0 && denied.stderr.contains('permission denied for table ledger'),
		'read-only role write did not fail: ' + denied.stderr)!
}

struct Boot {
	first bool
	log   string
}

fn exercise(pid int, context voidptr) ! {
	boot := unsafe { &Boot(context) }
	deadline := time.sys_mono_now() + u64(40 * time.second)
	for {
		log := os.read_file(boot.log)!
		if log.contains('database system is ready to accept connections') { break }
		require(!sourcecommand.child_exited(pid)!, 'PostgreSQL exited before listening: ' + log)!
		require(time.sys_mono_now() < deadline, 'PostgreSQL did not listen: ' + log)!
		time.sleep(25 * time.millisecond)
	}
	if boot.first {
		role := client(socket_dir, 'developer', '', ['-f', private + '/role.sql'])!
		os.rm(private + '/role.sql')!
		require(role.status == 0, 'could not create the bounded fixture role')!
		sql('CREATE TABLE ledger (id INTEGER PRIMARY KEY, label TEXT NOT NULL); GRANT SELECT ON ledger TO fixture_reader')!
		sql("BEGIN; INSERT INTO ledger VALUES (42, 'durable'); COMMIT")!
		sql("BEGIN; INSERT INTO ledger VALUES (17, 'rolled back'); ROLLBACK")!
	}
	require(sql('SELECT id, label FROM ledger ORDER BY id')! == expected, 'committed/rolled back rows differ')!
	require(sql("SELECT setting FROM pg_settings WHERE name IN ('fsync', 'synchronous_commit') ORDER BY name")! == 'on\non',
		'PostgreSQL durability settings changed')!
	authenticate()!
	require(C.kill(pid, C.SIGINT) == 0, 'could not shut down owned PostgreSQL')!
	ending := time.sys_mono_now() + u64(20 * time.second)
	for !sourcecommand.child_exited(pid)! {
		require(time.sys_mono_now() < ending, 'PostgreSQL clean shutdown expired')!
		time.sleep(20 * time.millisecond)
	}
}

fn as_developer(first bool) ! {
	require(C.setgroups(0, unsafe { nil }) == 0 && C.setgid(1000) == 0 && C.setuid(1000) == 0,
		'could not drop privileges')!
	require(os.getuid() == 1000 && os.geteuid() == 1000 && os.getgid() == 1000 && os.getegid() == 1000,
		'expected UID/GID 1000')!
	C.umask(0o077)
	version := command('postgres', ['--version'], environment)!
	require(version.status == 0 && version.stdout.starts_with('postgres (PostgreSQL) 18.'),
		'expected PostgreSQL 18: ' + version.stderr)!
	println('POSTGRESQL UID/GID 1000 ${version.stdout.trim_space()}')
	if first { configure()! }
	for name in ['pgpass', 'pgpass-wrong'] {
		info := os.lstat(private + '/' + name)!
		require(info.get_filetype() == .regular && info.uid == 1000 && info.gid == 1000
			&& info.mode & 0o777 == 0o600, 'client credential is not private')!
	}
	boot := Boot{first, private + if first { '/first.log' } else { '/second.log' }}
	result := sourcecommand.run_logged_owned([prefix + 'postgres', '-D', cluster, '-p', port, '-h',
		'127.0.0.1', '-k', socket_dir, '-c', 'shared_buffers=16MB', '-c', 'max_connections=20'], environment,
		unsafe { nil }, boot.log, false, private, exercise, unsafe { &boot }, 2)!
	require(result.status == 0 && os.read_file(boot.log)!.contains('database system is shut down'),
		'PostgreSQL did not shut down cleanly: ' + os.read_file(boot.log)!)!
	if first {
		os.write_file(private + '/committed', expected + '\n')!
	} else {
		require(os.read_file(private + '/committed')! == expected + '\n', 'unexpected first-boot receipt')!
		os.write_file(private + '/reopened', expected + '\n')!
	}
}

fn qualify() ! {
	os.mkdir_all(data)!
	disk := $if amd64 { c'/dev/sd0' } $else { c'/dev/vda' }
	if C.mount(disk, data.str, c'ext2', u64(C.MS_NOSUID | C.MS_NODEV), unsafe { nil }) != 0 {
		return error('cannot mount dedicated ext2 data disk: ${os.error_posix()}')
	}
	require((os.stat(data)!).dev != (os.stat('/')!).dev, 'expected a separate database disk')!
	if !os.exists(private) {
		os.mkdir(private, mode: 0o700)!
		os.chown(private, 1000, 1000)!
	}
	// The runtime socket belongs on the boot filesystem, outside the database.
	os.mkdir_all('/run')!
	if !os.exists(socket_dir) {
		os.mkdir(socket_dir, mode: 0o700)!
		os.chown(socket_dir, 1000, 1000)!
	}
	socket_info := os.lstat(socket_dir)!
	require(socket_info.get_filetype() == .directory && socket_info.uid == 1000
		&& socket_info.gid == 1000 && socket_info.mode & 0o777 == 0o700, 'expected a private socket directory')!
	os.mkdir_all('/etc')!
	os.write_file('/etc/passwd', 'root:x:0:0:root:/root:/bin/sh\ndeveloper:x:1000:1000:fixture:${private}:/bin/sh\n')!
	os.write_file('/etc/group', 'root:x:0:\ndeveloper:x:1000:\n')!
	if !os.exists('/dev/shm') { os.mkdir('/dev/shm', mode: 0o1777)! }
	os.chmod('/dev/shm', 0o1777)!
	// A bare Linux comparison boot has no network init to enable loopback.
	if os.uname().sysname == 'Linux' {
		loopback := sourcecommand.capture_full(['/bin/busybox', 'ip', 'link', 'set', 'lo', 'up'],
			environment, 10, 4096, unsafe { nil })!
		require(loopback.status == 0, 'could not enable Linux loopback: ' + loopback.stderr)!
	}
	first := !os.exists(private + '/committed')
	pid := C.fork()
	require(pid >= 0, 'could not start developer')!
	if pid == 0 {
		as_developer(first) or {
			eprintln('POSTGRESQL FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := 0
	waited := C.waitpid(pid, &status, 0)
	require(waited == pid && status == 0, 'developer exited with wait status ${status}')!
	C.sync()
	deadline := time.sys_mono_now() + u64(30 * time.second)
	for C.umount(data.str) != 0 {
		failure := os.error_posix()
		if failure.code() != C.EBUSY || time.sys_mono_now() >= deadline {
			return error('cannot unmount database disk after clean shutdown: ${failure}')
		}
		time.sleep(500 * time.millisecond)
	}
	if first {
		println('POSTGRESQL PASS transaction, rollback, peer/SCRAM policy and clean stop')
	} else {
		println('POSTGRESQL PASS cold reopen, exact committed row, role restrictions and clean stop')
	}
}

fn main() {
	$if amd64 {
		fd := C.open(c'/dev/com1', C.O_WRONLY | C.O_CLOEXEC)
		if fd >= 0 {
			C.dup2(fd, 1)
			C.dup2(fd, 2)
			if fd > 2 { C.close(fd) }
		}
	}
	println('HWTEST START native-postgresql')
	qualify() or {
		eprintln('POSTGRESQL FAIL ${err}')
		for { time.sleep(time.second) }
	}
	println('HWTEST END native-postgresql')
	if C.reboot(C.RB_POWER_OFF) != 0 { eprintln('POSTGRESQL FAIL power off') }
}
