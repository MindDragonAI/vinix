// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import hwhost
import os

fn checked(argv []string, log string) ! {
	result := os.exec(argv)
	os.write_file(log, result.output)!
	if result.exit_code != 0 { return error('${argv[0]} failed. See ${log}') }
}

fn enabled(name string) !bool {
	option := os.getenv(name)
	if option !in ['', '0', '1'] { return error('${name} must be 0 or 1') }
	return option == '1'
}

fn run() ! {
	if os.args.len != 4 { return error('usage: run.v KERNEL OCI_RUNTIME_OVERLAY FRESH_STATE') }
	runtime_name := os.getenv_opt('VINIX_OCI_RUNTIME') or { 'crun' }
	if runtime_name !in ['crun', 'runc'] { return error('VINIX_OCI_RUNTIME must be crun or runc') }
	arch := os.getenv_opt('VINIX_OCI_ARCH') or { 'aarch64' }
	if arch !in ['aarch64', 'x86_64'] { return error('VINIX_OCI_ARCH must be aarch64 or x86_64') }
	delegated_pids := enabled('VINIX_OCI_DELEGATED_PIDS')!
	delegated_limits := enabled('VINIX_OCI_DELEGATED_LIMITS')!
	rootless := enabled('VINIX_OCI_ROOTLESS')! || delegated_pids || delegated_limits
	pids := enabled('VINIX_OCI_PIDS')!
	memory := enabled('VINIX_OCI_MEMORY')!
	cpu := enabled('VINIX_OCI_CPU')!
	namespaces := enabled('VINIX_OCI_NAMESPACES')!
	storage := enabled('VINIX_OCI_STORAGE')!
	seccomp := enabled('VINIX_OCI_SECCOMP')!
	devices := enabled('VINIX_OCI_DEVICES')!
	if delegated_pids && (pids || memory || cpu || namespaces || storage || seccomp || devices) {
		return error('VINIX_OCI_DELEGATED_PIDS cannot be combined with another feature profile')
	}
	if delegated_limits && (delegated_pids || pids || memory || cpu || namespaces || storage || seccomp || devices) {
		return error('VINIX_OCI_DELEGATED_LIMITS cannot be combined with another feature profile')
	}
	if delegated_limits && runtime_name != 'crun' {
		return error('VINIX_OCI_DELEGATED_LIMITS requires crun')
	}
	if runtime_name == 'runc' && (pids || memory || cpu || namespaces || (storage && !rootless)) {
		return error('VINIX_OCI_RUNTIME=runc supports the baseline, rootful device and rootless feature profiles')
	}
	if seccomp && (!rootless || storage) {
		return error('VINIX_OCI_SECCOMP requires the rootless fixture without storage')
	}
	if devices && (rootless || pids || memory || cpu || namespaces || storage || seccomp) {
		return error('VINIX_OCI_DEVICES requires the rootful fixture without other profiles')
	}
	if rootless && pids { return error('VINIX_OCI_PIDS requires the rootful fixture') }
	if memory && (rootless || pids) { return error('VINIX_OCI_MEMORY cannot be combined with VINIX_OCI_ROOTLESS or VINIX_OCI_PIDS') }
	if cpu && (rootless || pids || memory) { return error('VINIX_OCI_CPU cannot be combined with another OCI profile') }
	if namespaces && (rootless || pids || memory || cpu) { return error('VINIX_OCI_NAMESPACES cannot be combined with another OCI profile') }
	if storage && (pids || memory || cpu || namespaces) {
		return error('VINIX_OCI_STORAGE cannot be combined with a limit or namespace profile')
	}
	kernel := os.real_path(os.args[1])
	overlay := os.real_path(os.args[2])
	if !os.is_file(kernel) || !os.is_file(overlay + '/usr/bin/' + runtime_name)
		|| !os.is_file(overlay + '/lib/ld-musl-${arch}.so.1') || os.exists(overlay + '/oci')
		|| os.is_link(overlay + '/oci') {
		return error('expected a ${arch} kernel and a prepared ${runtime_name} runtime overlay')
	}
	root := hwhost.find_root(@FILE)!
	host := hwhost.find_host(root, arch, '')!
	state := os.abs_path(os.args[3])
	os.mkdir(state, mode: 0o700)!
	source := os.join_path(root, 'tests/development/oci')
	generated := state + '/init.c'
	init := state + '/init'
	v_arch := if arch == 'aarch64' { 'arm64' } else { 'amd64' }
	mut compile := [host.v, '-os', 'linux', '-arch', v_arch, '-gc', 'none', '-d', 'no_backtrace',
		'-d', 'no_segfault_handler', '-path', '@vlib|@vmodules|' + source]
	if rootless { compile << ['-d', 'oci_rootless'] }
	if pids { compile << ['-d', 'oci_pids'] }
	if delegated_pids { compile << ['-d', 'oci_delegated_pids'] }
	if delegated_limits { compile << ['-d', 'oci_delegated_limits'] }
	if memory || delegated_limits { compile << ['-d', 'oci_memory'] }
	if cpu || delegated_limits { compile << ['-d', 'oci_cpu'] }
	if namespaces { compile << ['-d', 'oci_namespaces'] }
	if storage { compile << ['-d', 'oci_storage'] }
	if seccomp { compile << ['-d', 'oci_seccomp'] }
	if devices { compile << ['-d', 'oci_devices'] }
	if runtime_name == 'runc' { compile << ['-d', 'oci_runc'] }
	compile << ['-o', generated, source + '/guest.v']
	checked(compile, state + '/generate.log')!
	compiler := os.getenv_opt('OCI_${arch.to_upper()}_CC') or { '${arch}-linux-musl-gcc' }
	mut link := [compiler, '-static', '-O1', '-fpermissive', '-D_GNU_SOURCE', '-w', '-o', init, generated]
	runtime := os.dir(os.real_path(host.v)) + '/vlib/os/execute_capture_nix.c'
	if os.is_file(runtime) { link << runtime }
	link << ['-lm', '-lpthread']
	checked(link, state + '/link.log')!
	stage := state + '/stage'
	os.mkdir(stage)!
	checked(['cp', '-Rp', overlay + '/.', stage], state + '/prepare.log')!
	bundle := stage + '/oci/bundle'
	for directory in [bundle + '/rootfs/proc', bundle + '/rootfs/dev', stage + '/oci/state'] {
		os.mkdir_all(directory)!
	}
	if memory || cpu { os.mkdir_all(bundle + '/rootfs/sys/fs/cgroup')! }
	if delegated_limits { os.mkdir_all(bundle + '/rootfs/sys/fs/cgroup/vinix-oci-delegated')! }
	if storage {
		os.mkdir_all(bundle + '/rootfs/data')!
		for directory in ['lower', 'upper', 'work', 'check'] {
			os.mkdir_all(stage + '/oci/layers/' + directory)!
		}
		os.write_file(stage + '/oci/layers/lower/base', 'original')!
		os.write_file(stage + '/oci/layers/lower/removed', 'lower-only')!
	}
	config := if devices && runtime_name == 'runc' {
		'devices-config.json'
	} else if seccomp {
		'rootless-seccomp-config.json'
	} else if delegated_pids {
		'rootless-delegated-pids-config.json'
	} else if delegated_limits {
		'rootless-delegated-limits-config.json'
	} else if rootless && storage {
		'rootless-storage-config.json'
	} else if rootless {
		'rootless-config.json'
	} else if pids {
		'pids-config.json'
	} else if memory {
		'memory-config.json'
	} else if cpu {
		'cpu-config.json'
	} else if storage {
		'storage-config.json'
	} else {
		'config.json'
	}
	os.cp(source + '/' + config, bundle + '/config.json')!
	os.cp(init, bundle + '/rootfs/probe')!
	os.chmod(bundle + '/rootfs/probe', 0o755)!
	probe_marker := if devices && runtime_name == 'runc' { 'OCI RUNC DEVICE POLICY VERIFIED' }
		else { 'OCI CONTAINER PROBE VERIFIED' }
	mut required := ['HWTEST START oci-${runtime_name}', probe_marker, 'OCI LIFECYCLE PASS',
		'HWTEST END oci-${runtime_name}']
	if pids { required << ['OCI PIDS CREATED PASS', 'OCI PIDS CLEANUP PASS'] }
	if delegated_pids {
		required << ['OCI DELEGATED CREATED PASS', 'OCI PIDS CLEANUP PASS', 'OCI DELEGATED OUTER CLEANUP PASS']
	}
	if delegated_limits { required << ['OCI DELEGATED LIMITS CREATED PASS', 'OCI DELEGATED OUTER CLEANUP PASS'] }
	if memory || delegated_limits { required << ['OCI MEMORY CREATED PASS', 'OCI MEMORY CLEANUP PASS'] }
	if cpu || delegated_limits { required << ['OCI CPU CREATED PASS', 'OCI CPU CLEANUP PASS'] }
	if namespaces { required << 'OCI NAMESPACES OUTER PASS' }
	if storage {
		required << 'OCI STORAGE READBACK PASS'
		if rootless { required << 'OCI ROOTLESS STORAGE OUTER PASS' }
	}
	if seccomp { required << 'OCI ROOTLESS SECCOMP OUTER PASS' }
	if devices {
		required << ['OCI DEVICES ACCESS PASS', 'OCI DEVICES AUTHORITY PASS',
			'OCI DEVICES INHERITANCE PASS', 'OCI DEVICES LIFETIME PASS', 'OCI DEVICES VERIFIER PASS']
	}
	if rootless {
		etc := stage + '/etc'
		os.mkdir_all(etc)!
		if os.is_link(etc) || os.is_link(etc + '/passwd') || os.is_link(etc + '/group') {
			return error('rootless fixture account paths must be direct')
		}
		os.write_file(etc + '/passwd', 'root:x:0:0:root:/root:/bin/false\ndeveloper:x:1000:1000:Developer:/oci:/bin/false\n')!
		os.write_file(etc + '/group', 'root:x:0:\ndeveloper:x:1000:\n')!
		required << ['OCI MEMORY DEVICES PASS', 'OCI ROOTLESS HOST uid=1000 euid=1000 gid=1000 egid=1000',
			'OCI ROOTLESS VERSION PASS']
	}
	outcome := hwhost.run_scenario(host, hwhost.Scenario{
		name: 'oci-${runtime_name}'
		about: 'offline ${runtime_name} lifecycle and container isolation'
		arches: [arch]
		qemu: ['-nic', 'none']
		required: required
		forbidden: ['OCI LIFECYCLE FAIL', 'OCI PROBE FAIL', 'KERNEL PANIC', 'FATAL EXCEPTION']
		ending: .running
	}, hwhost.Run{
		kernel: kernel
		guest: init
		extras: stage
		state: state + '/vinix'
		timeout: 90
		memory_mib: if arch == 'x86_64' { 2048 } else { 1024 }
		keep: true
	})
	println(outcome.tail.join('\n'))
	if !outcome.passed { return error(outcome.reason) }
}

fn main() {
	run() or { eprintln(err); exit(1) }
}
