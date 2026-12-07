// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import crypto.sha256
import math.bits
import os
import serialcore as _
import tests.development.installedproof
import time

#include <grp.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
#include <sys/wait.h>

fn C.fork() int
fn C.setgroups(uint, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.waitpid(int, &int, int) int
fn C._exit(int)
fn C.sync()
fn C.reboot(int) int
fn C.syscall(int, ...voidptr) i64

const prefix = 'VINIX INSTALLED DEVELOPMENT:'
const fixture = installedproof.fixture_root
const home = installedproof.developer_home
const package_recipe = fixture + '/' + installedproof.recipe
const desktop_ready = '/run/user/1000/vinix-desktop-ready'

fn installed_workloads(combined bool) []installedproof.WorkloadKind {
	if combined { return installedproof.combined_workloads }
	for kind in [installedproof.WorkloadKind.kernel, .desktop, .userland] {
		if os.exists(installedproof.workload(kind).plan) { return [kind] }
	}
	return [.lscpu]
}

fn require(condition bool, message string) ! {
	if !condition {
		return error(message)
	}
}

fn own_path(path string, device u64, uid u32, gid u32) ! {
	info := os.lstat(path)!
	require(info.dev == device && info.uid == uid && info.gid == gid, 'wrong device or ownership: ' +
		path)!
}

fn artifact_hash(output string, name string, device u64) !string {
	path := output + '/' + name
	own_path(path, device, 1000, 1000)!
	return sha256.hexhash(os.read_file(path)!)
}

fn package_evidence(output string, device u64, architecture string, digest string) !string {
	mut evidence := ''
	mut hashes := map[string]string{}
	for name in installedproof.package_files(architecture, digest) {
		hashes[name] = artifact_hash(output, name, device)!
		evidence += hashes[name] + '  ' + name + '\n'
	}
	manifest := installedproof.manifest(architecture)
	object := installedproof.object(digest)
	require(hashes['work/' + installedproof.payload] == digest
		&& hashes['work/repository/' + object] == digest, 'package payload differs from the built lscpu')!
	installedproof.verify_archive(['/bin/busybox', 'tar'], output + '/work/' + installedproof.archive,
		{
			manifest: hashes['work/repository/' + manifest]
			object:   digest
		})!
	println('${prefix} PACKAGE ${hashes['work/' + installedproof.archive]}')
	return evidence
}

fn online_cpu_count() !int {
	mut mask := u64(0)
	bytes := unsafe { C.syscall(C.SYS_sched_getaffinity, i64(0), u64(sizeof(mask)), &mask) }
	count := bits.ones_count_64(mask)
	require(bytes == sizeof(mask) && count in [1, 2], 'unexpected CPU affinity for the installed guest')!
	return count
}

fn userland_evidence(output string, device u64, architecture string, verify_combined bool) !string {
	mut evidence := ''
	mut lscpu_digest := ''
	for name in installedproof.userland_files(architecture) {
		hash := artifact_hash(output, name, device)!
		evidence += hash + '  ' + name + '\n'
		if name == 'work/lscpu' { lscpu_digest = hash }
		if name.starts_with('work/') { println('${prefix} USERLAND ${name[5..]} ${hash}') }
	}
	for probe in installedproof.userland_probes(architecture) {
		result := os.exec_opt([output + '/work/' + probe.program, ...probe.args])!
		mut expected := os.read_file(output + '/' + probe.step + '.log')!
		if probe.step == 'inspect-lscpu' {
			baseline := 'CPU Count:        2\n'
			require(expected.contains(baseline), 'unexpected online CPU count in the build log')!
			if verify_combined {
				// The rebuilt kernel can bring up a different number of CPUs.
				count := online_cpu_count()!
				expected = expected.replace(baseline, 'CPU Count:        ${count}\n')
				println('${prefix} USERLAND ONLINE CPUS ${count}')
			}
		}
		require(result.exit_code == 0 && result.output.contains(probe.expected) && result.output == expected,
			'persisted program output differs from ' + probe.step + ': ' + result.output)!
	}
	return evidence + package_evidence(output, device, architecture, lscpu_digest)!
}

fn check_output(kind installedproof.WorkloadKind, device u64, verify_combined bool) !string {
	output := installedproof.workload(kind).output
	architecture := $if amd64 { 'x86_64' } $else { 'aarch64' }
	if kind == .userland { return userland_evidence(output, device, architecture, verify_combined) }
	mut evidence := ''
	if kind == .desktop {
		for name in installedproof.desktop_files {
			hash := artifact_hash(output, name, device)!
			evidence += hash + '  ' + name + '\n'
			if name == 'work/vinix-desktop' { println('${prefix} DESKTOP ${hash}') }
		}
		return evidence
	}
	if kind == .kernel {
		for name in installedproof.kernel_files(architecture) {
			hash := artifact_hash(output, name, device)!
			evidence += hash + '  ' + name + '\n'
			if name == 'work/' + installedproof.kernel_artifact { println('${prefix} KERNEL ${hash}') }
		}
		return evidence
	}
	mut digest := ''
	for name in ['receipt.json', 'work/lscpu', 'test.log', 'compile.log', 'run.log'] {
		hash := artifact_hash(output, name, device)!
		evidence += hash + '  ' + name + '\n'
		if name == 'work/lscpu' { digest = hash }
	}
	tests := os.read_file(output + '/test.log')!
	require(tests.contains('4 passed, 4 total'), 'lscpu parser tests did not report all four passes')!
	probe := os.exec_opt([output + '/work/lscpu'])!
	require(probe.exit_code == 0 && probe.output.contains('Architecture:     ${architecture}\n')
		&& probe.output.contains('CPU Count:        2\n')
		&& probe.output == os.read_file(output + '/run.log')!, 'lscpu output differs from the build run: ' +
		probe.output)!
	println(probe.output.trim_space())
	if os.exists(package_recipe) { evidence += package_evidence(output, device, architecture, digest)! }
	return evidence
}

fn launch_desktop(output string, device u64) ! {
	if os.exists(desktop_ready) { os.rm(desktop_ready)! }
	path := output + '/work/vinix-desktop'
	digest := artifact_hash(output, 'work/vinix-desktop', device)!
	mut child := os.new_process(path)
	child.run()
	defer {
		if child.is_alive() { child.signal_kill() }
		child.wait()
		child.close()
	}
	deadline := time.now().add(90 * time.second)
	for child.is_alive() && time.now() < deadline {
		if os.exists(desktop_ready) {
			own_path(desktop_ready, device, 1000, 1000)!
			require(os.read_file(desktop_ready)! == 'ready\n', 'invalid compositor readiness marker')!
			println('${installedproof.desktop_painted} ${digest}')
			// Keep the exact process available for the host framebuffer readback.
			for _ in 0 .. 10 {
				time.sleep(time.second)
				require(child.is_alive(), 'rebuilt compositor exited after painting')!
			}
			return
		}
		time.sleep(100 * time.millisecond)
	}
	return error('rebuilt compositor did not report its first frame')
}

fn seat_desktop() ! {
	require(os.getuid() == 1000 && os.geteuid() == 1000 && os.getgid() == 1000 && os.getegid() == 1000,
		'desktop seat did not enter UID/GID 1000')!
	login := os.read_file('/proc/self/loginuid')!.trim_space()
	session := os.read_file('/proc/self/sessionid')!.trim_space()
	seat := os.read_file('/proc/sys/kernel/seat_session')!.trim_space()
	require(login == '1000' && session.u32() != 0 && session == seat, 'desktop process does not hold its login seat')!
	println('${prefix} SEAT uid=${login} gid=${os.getgid()} session=${session}')
	launch_desktop(installedproof.desktop_output, (os.stat('/')!).dev)!
}

fn developer(kinds []installedproof.WorkloadKind, device u64, verify bool) ! {
	require(C.setgroups(0, unsafe { nil }) == 0 && C.setgid(1000) == 0 && C.setuid(1000) == 0
		&& os.getuid() == 1000 && os.geteuid() == 1000 && os.getgid() == 1000 && os.getegid() == 1000,
		'cannot enter UID/GID 1000')!
	println('${prefix} uid=${os.getuid()} gid=${os.getgid()} root-device=${device}')
	own_path(home, device, 1000, 1000)!
	os.setenv('PATH', '/usr/bin:/bin', true)
	os.setenv('HOME', home, true)
	os.setenv('TMPDIR', home, true)
	for kind in kinds { developer_workload(kind, device, verify, kinds.len > 1)! }
}

fn developer_workload(kind installedproof.WorkloadKind, device u64, verify bool, combined bool) ! {
	workload := installedproof.workload(kind)
	output := workload.output
	receipt := output + '/persisted.sha256'
	if !verify {
		println('${prefix} BUILD ${kind}')
		status := os.system_args(['/usr/bin/vinix-build', 'build', workload.plan, output])
		if status != 0 {
			mut names := ['kernel', 'test', 'compile', 'run', 'prepare-payload', 'copy-payload', 'pack-package',
				'archive-package']
			if kind == .kernel { names << installedproof.sampler_steps }
			if kind == .userland {
				architecture := $if amd64 { 'x86_64' } $else { 'aarch64' }
				names << installedproof.userland_programs.map('compile-' + it)
				names << installedproof.userland_probes(architecture).map(it.step)
			}
			for name in names {
				log := os.read_file(output + '/' + name + '.log') or { continue }
				println(log[if log.len > 32768 { log.len - 32768 } else { 0 }..].trim_space())
			}
			return error('vinix-build returned ${status}')
		}
		os.write_file(receipt, check_output(kind, device, false)!)!
	} else {
		own_path(receipt, device, 1000, 1000)!
		require(os.read_file(receipt)! == check_output(kind, device, combined)!, 'persisted build evidence changed: ${kind}')!
	}
}

fn run() !string {
	require(os.uname().sysname == 'Vinix', 'expected a Vinix guest')!
	mounts := os.read_file('/proc/mounts')!
	roots := mounts.split_into_lines().filter(it.starts_with('/dev/root / ext2 '))
	if roots.len == 0 {
		return 'REFUSED LIVE ROOT'
	}
	require(roots.len == 1, 'ambiguous installed root mount')!
	println('${prefix} MOUNT ${roots[0]}')
	device := (os.stat('/')!).dev
	combined := os.exists(installedproof.combined_marker)
	kinds := installed_workloads(combined)
	mut inputs := ['/sbin/init', '/usr/lib/vlang/v', '/usr/bin/vinix-build']
	inputs << kinds.map(installedproof.workload(it).plan)
	if combined { inputs << [installedproof.combined_marker, installedproof.combined_desktop_v] }
	seat := .desktop in kinds && os.exists(installedproof.desktop_seat_fixture)
	if .desktop in kinds {
		inputs << ['/usr/bin/tcc', installedproof.desktop_builder, installedproof.desktop_source + '/SOURCE_REVISION']
		if seat { inputs << [installedproof.desktop_launcher, installedproof.desktop_seat_fixture] }
	}
	if kinds.any(it != .desktop) { inputs << '/usr/bin/gcc' }
	if .kernel in kinds { inputs << '/source/SOURCE_REVISION' }
	if .userland in kinds { inputs << installedproof.userland_source + '/SOURCE_REVISION' }
	if .lscpu in kinds { inputs << fixture + '/lscpu/main.v' }
	if os.exists(package_recipe) {
		inputs << package_recipe
		if .userland !in kinds { inputs << installedproof.package_cli }
	}
	for path in inputs {
		own_path(path, device, 0, 0)!
		require((os.lstat(path)!).mode & 0o022 == 0, 'writable installed input: ' + path)!
	}
	if !os.exists(home) {
		os.mkdir_all('/home')!
		os.mkdir(home, mode: 0o700)!
		os.chown(home, 1000, 1000)!
		return 'INSTALLED ROOT'
	}
	existing := kinds.filter(os.exists(installedproof.workload(it).output)).len
	require(existing == 0 || existing == kinds.len, 'installed build has incomplete workloads')!
	verify := existing != 0
	pid := C.fork()
	require(pid >= 0, 'cannot start the ordinary developer')!
	if pid == 0 {
		developer(kinds, device, verify) or {
			eprintln('${prefix} FAIL ${err}')
			C._exit(1)
		}
		C._exit(0)
	}
	mut status := 0
	require(C.waitpid(pid, &status, 0) == pid && status == 0, 'ordinary developer exited with status ${status}')!
	if verify && seat {
		status = os.system_args([installedproof.desktop_launcher, 'run', '--seat', 'developer', '/sbin/init', 'desktop-seat'])
		require(status == 0, 'desktop seat exited with status ${status}')!
	}
	return if verify { 'PASS' } else { 'BUILT' }
}

fn main() {
	if os.args.len == 2 && os.args[1] == 'desktop-seat' {
		seat_desktop() or {
			eprintln('${prefix} FAIL ${err}')
			exit(1)
		}
		return
	}
	message := run() or {
		eprintln('${prefix} FAIL ${err}')
		return
	}
	C.sync()
	println('${prefix} ${message}')
	if C.reboot(C.RB_POWER_OFF) != 0 {
		eprintln('${prefix} FAIL power off')
	}
}
