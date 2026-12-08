// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os
import tools.development.devcore
import tools.development.vmcore
import tools.development.vmfixture.guestsetup

const usage = 'Usage: installed-host BASE_INSTALLER_ISO BASE_SHA256 NESTED_FIXTURE_ISO NESTED_SHA256 NATIVE_MANAGER MANAGER_SHA256 QMP_CLIENT NEW_STATE [--guest-integration APK_REPO REPO_SHA256 SSH_ROOT SSH_ROOT_SHA256]\n       installed-host --readback STOPPED_STATE [--guest-integration]'
const x86_usage = '       installed-host [--x86-media [--extended-login | --slow-login] | --x86-direct | --x86-direct-agent | --x86-direct-network] BASE_INSTALLER_ISO BASE_SHA256 X86_ROOT ROOT_SHA256 NATIVE_MANAGER MANAGER_SHA256 QMP_CLIENT NEW_STATE\n       installed-host --readback STOPPED_STATE [--x86-media | --x86-direct | --x86-direct-agent | --x86-direct-network]'
const trace_usage = '       installed-host --ssh-traces STOPPED_STATE\n       installed-host --optical-traces STOPPED_STATE'
const modules = ['initramfs.tar.gz', 'nested-install-overlay.tar.gz', 'nested-install-openssl.tar.gz']
const nested_logs = ['VM_DISK_INSTALLED', 'VM_DISK_BOOTED', 'VM_DISK_PERSISTED']
const x86_logs = ['VM_X86_MEDIA_BOOTED', 'VM_X86_MEDIA_PERSISTED']
const direct_logs = ['VM_X86_DIRECT_BOOTED', 'VM_X86_DIRECT_PERSISTED']

enum GuestBoot {
	arm64
	x86_media
	x86_direct
	x86_direct_agent
	x86_direct_network
}

enum OpticalLogin {
	standard
	extended
	slow
}

fn (boot GuestBoot) direct() bool {
	return boot in [.x86_direct, .x86_direct_agent, .x86_direct_network]
}

fn (boot GuestBoot) agent() bool {
	return boot in [.x86_direct_agent, .x86_direct_network]
}

fn parse_guest_boot(flag string) GuestBoot {
	return match flag {
		'--x86-direct' { .x86_direct }
		'--x86-direct-agent' { .x86_direct_agent }
		'--x86-direct-network' { .x86_direct_network }
		'--x86-media' { .x86_media }
		else { .arm64 }
	}
}

fn run(args []string, log string) ! {
	result := os.exec(args)
	os.write_file(log, result.output)!
	if result.exit_code != 0 { return error('${args[0]} returned ${result.exit_code}. See ${log}') }
}

fn executable(name string, variable string) !string {
	return os.find_abs_path_of_executable(os.getenv_opt(variable) or { name })
}

fn prepare_integration(root string, state string, apk_repo devcore.Pin, ssh_root devcore.Pin) ! {
	share := root + guestsetup.installed_share
	os.mkdir(share)!
	devcore.copy_tree(apk_repo.path, share + '/repo')!
	devcore.verify(devcore.Pin{share + '/repo', apk_repo.sha256})!
	for dir in ['main', 'community'] {
		if !os.is_file(share + '/repo/${dir}/aarch64/APKINDEX.tar.gz') {
			return error('expected the signed Alpine AArch64 ${dir} package index')
		}
	}
	for path in ['/usr/bin/ssh', '/usr/lib/libcrypto.so.3'] {
		os.cp(ssh_root.path + path, root + path)!
		os.chmod(root + path, 0o755)!
	}
	// The minimal nested boot root has no user database. OpenSSH resolves the
	// effective UID through passwd before it opens a connection.
	os.write_file(root + '/etc/passwd', 'root:x:0:0:root:/root:/bin/sh\ndeveloper:x:1000:1000:Developer:/home/developer:/bin/sh\n')!
	os.write_file(root + '/etc/group', 'root:x:0:\ndeveloper:x:1000:\n')!
	os.write_file(share + '/share-proof', guestsetup.share_proof)!
	os.write_file(share + '/setup', guestsetup.script)!
	os.write_file(share + '/sshd_config', guestsetup.sshd_config)!
	client_key := root + '/opt/vm-client'
	for key in [client_key, share + '/host'] {
		run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key], state + '/key-${os.base(key)}.log')!
		os.chmod(key, 0o600)!
	}
	os.cp(client_key + '.pub', share + '/client.pub')!
	public_key := os.read_file(share + '/host.pub')!.trim_space()
	os.write_file(root + '/opt/vm-known-hosts', '[127.0.0.1]:${guestsetup.installed_port} ${public_key}\n')!
}

fn prepare(repo string, state string, base devcore.Pin, nested devcore.Pin, manager devcore.Pin, qmp string, integration []devcore.Pin, boot GuestBoot, login OpticalLogin) ! {
	for pin in [base, nested, manager, ...integration] { devcore.verify(pin)! }
	x86 := boot != .arm64
	v := executable('v', 'VEXE')!
	arch := if x86 { 'amd64' } else { 'arm64' }
	cc := if x86 { executable('x86_64-linux-musl-gcc', 'CC_X86_64')! }
		else { executable('aarch64-linux-musl-gcc', 'CC_AARCH64')! }
	root := state + '/rootfs'
	mut extras := []string{}
	if x86 {
		devcore.copy_tree(nested.path, root)!
		devcore.verify(devcore.Pin{root, nested.sha256})!
	} else {
		os.mkdir(root)!
		mut extraction := ['xorriso', '-osirrox', 'on', '-indev', nested.path]
		for module in modules { extraction << ['-extract', '/boot/' + module, state + '/' + module] }
		run(extraction, state + '/nested-extract.log')!
		for index, module in modules {
			path := state + '/' + module
			run(['bsdtar', '-xpf', path, '-C', root], state + '/module-${index}.log')!
			extras << path
		}
	}
	inputs := if x86 { ['/opt/qemu/qemu-system-x86_64', '/opt/code.fd', '/opt/vars.fd'] }
		else { ['/opt/qemu/qemu-system-aarch64', '/opt/packages/aarch64/APKINDEX.tar.gz', '/usr/bin/vinix-vm'] }
	boot_inputs := if boot.direct() { ['/opt/linux-kernel', '/opt/linux-initrd'] } else { ['/opt/installer.iso'] }
	for path in ['/opt/vm.json', '/usr/bin/qemu-img', ...boot_inputs, ...inputs] {
		if !os.is_file(root + path) { return error('nested fixture inputs are missing ${path}') }
	}
	if boot.direct() {
		configuration := json2.decode[vmcore.Config](os.read_file(root + '/opt/vm.json')!, strict: true)!
		network := boot == .x86_direct_network
		if configuration.guest_agent != boot.agent() || boot.agent() && !configuration.serial_console
			|| configuration.network != network || configuration.shared_directory != ''
			|| configuration.ssh_port != if network { guestsetup.installed_port } else { 0 } {
			return error('direct-boot configuration does not match the requested agent and network profile')
		}
	}
	staged_manager := root + '/usr/bin/vinix-vm'
	os.cp(manager.path, staged_manager)!
	os.chmod(staged_manager, 0o755)!
	devcore.verify(devcore.Pin{staged_manager, manager.sha256})!
	if integration.len != 0 { prepare_integration(root, state, integration[0], integration[1])! }
	init_source := repo + '/tools/development/vmfixture/native-install.v'
	generated := state + '/init.c'
	init := root + '/sbin/init'
	mut generate := [v, '-os', 'linux', '-arch', arch, '-nocache', '-gc', 'none',
		'-path', '@vlib|@vmodules|${repo}|${repo}/tests/kernel-gaps', '-d', 'no_backtrace', '-d', 'no_segfault_handler',
		'-d', 'installed_host']
	if integration.len != 0 { generate << ['-d', 'vm_guest_integration'] }
	match login {
		.standard {}
		.extended { generate << ['-d', 'vm_x86_extended_login'] }
		.slow { generate << ['-d', 'vm_x86_slow_login'] }
	}
	if boot.direct() { generate << ['-d', 'vm_x86_direct'] }
	if boot.agent() { generate << ['-d', 'vm_x86_direct_agent'] }
	if boot == .x86_direct_network { generate << ['-d', 'vm_x86_direct_network'] }
	run([...generate, '-o', generated, init_source], state + '/generate-init.log')!
	runtime := os.dir(os.real_path(v)) + '/vlib/os/execute_capture_nix.c'
	if !os.is_file(runtime) { return error('could not find the V process runtime source') }
	run([cc, '-static', '-O2', '-std=gnu11', '-D_GNU_SOURCE', generated, runtime, '-o', init,
		'-lm', '-lpthread'], state + '/link-init.log')!
	os.chmod(init, 0o755)!
	archive := state + '/installed-root.tar.gz'
	os.setenv('COPYFILE_DISABLE', '1', true)
	run(['bsdtar', '--format=ustar', '--uid=0', '--gid=0', '--uname=root', '--gname=root',
		'-czf', archive, '-C', root, '.'], state + '/build-root.log')!
	fixture := state + '/fixture.iso'
	run(['xorriso', '-return_with', 'FAILURE', '32', '-indev', base.path, '-outdev', fixture,
		'-map', archive, '/boot/initramfs.tar.gz', '-boot_image', 'any', 'replay'],
		state + '/build-iso.log')!
	runner_source := repo + '/tests/iso-partition-install/main.v'
	runner := state + '/partition-runner'
	run([v, '-cc', 'cc', '-o', runner, runner_source], state + '/build-runner.log')!
	mut pins := [base, nested, manager, ...integration]
	serial_source := repo + '/tools/development/vmfixture/serialtransport/connection.v'
	for path in [@FILE, init_source, runner_source, serial_source, v, cc, runtime, qmp, init, staged_manager, archive, fixture,
		...extras] {
		pins << devcore.Pin{path, devcore.file_hash(path)!}
	}
	if integration.len != 0 || boot.agent() {
		setup := repo + '/tools/development/vmfixture/guestsetup/setup.v'
		pins << devcore.Pin{setup, devcore.file_hash(setup)!}
	}
	if integration.len != 0 {
		for path in [root + '/usr/bin/ssh',
			root + '/usr/lib/libcrypto.so.3', root + '/opt/vm-known-hosts',
			root + guestsetup.installed_share + '/host.pub'] {
			pins << devcore.Pin{path, devcore.file_hash(path)!}
		}
	}
	os.write_file(state + '/inputs.json', json2.encode(pins, prettify: true) + '\n')!
	os.setenv('VINIX_PARTITION_DEVELOPMENT_TIMEOUT', if login == .slow { '3000' } else { '2400' }, true)
	println('Installing the nested QEMU fixture and booting the Vinix disk twice')
	run([runner, arch, fixture, qmp, state + '/vm', '--development'], state + '/run.log')!
}

fn view_installed_partition(state string, scratch string) !string {
	disk := state + '/vm/target.img'
	info := scratch + '/partition.txt'
	run(['sgdisk', '-i', '8', disk], info)!
	geometry := os.read_file(info)!.split_into_lines().filter(it.starts_with('First sector: '))
	if geometry.len != 1 { return error('cannot read the installed system partition offset') }
	sector := geometry[0].all_after('First sector: ').all_before(' ').u64()
	if sector == 0 || sector % 2048 != 0 { return error('expected a MiB-aligned system partition') }
	partition := scratch + '/system.raw'
	if os.exists(partition) || os.is_link(partition) { return error('scratch partition already exists') }
	mut prepared := false
	defer { if !prepared { os.rm(partition) or {} } }
	run(['dd', 'if=' + disk, 'of=' + partition, 'bs=1048576', 'skip=${sector / 2048}',
		'conv=sparse'], scratch + '/partition-copy.log')!
	// debugfs reads the VJFS inode layout in a scratch copy with the ext2 signature.
	mut file := os.open_file(partition, 'r+')!
	defer { file.close() }
	magic_offset := u64(1024 + 56)
	if file.read_bytes_at(2, magic_offset) != [u8(0x56), 0x4a] {
		return error('missing VJFS signature on the installed system partition')
	}
	file.seek(i64(magic_offset), .start)!
	file.write([u8(0x53), 0xef])!
	prepared = true
	return partition
}

fn new_export_directory(paths string) ! {
	for character in ['"', '\\', '\n', '\r'] {
		if paths.contains(character) { return error('unsupported path for debugfs: ${paths}') }
	}
	devcore.fresh_directory(paths)!
}

fn dump_vm_file(debugfs string, partition string, name string, target string) ! {
	from := '/home/developer/vm/' + name
	run([debugfs, '-R', 'dump "${from}" "${target}"', partition], target + '.readback.log')!
}

fn export_partial(state string, directory string, files []string) ! {
	paths := state + '/' + directory
	new_export_directory(paths)!
	partition := view_installed_partition(state, paths)!
	defer { os.rm(partition) or {} }
	debugfs := executable('debugfs', 'VINIX_DEBUGFS')!
	mut digests := map[string]string{}
	mut missing := []string{}
	for name in files {
		target := paths + '/' + name
		dump_vm_file(debugfs, partition, name, target)!
		if os.is_file(target) {
			digests[name] = devcore.file_hash(target)!
		} else if os.read_file(target + '.readback.log')!.contains('File not found by ext2_lookup') {
			missing << name
		} else {
			return error('could not extract ${name}. See ${target}.readback.log')
		}
	}
	os.write_file(paths + '/sha256.json', json2.encode(digests, prettify: true) + '\n')!
	os.write_file(paths + '/missing.json', json2.encode(missing, prettify: true) + '\n')!
	println('Exported ${digests.len} trace files and recorded ${missing.len} absent files in ${paths}.')
}

fn export_network_traces(state string) ! {
	mut files := ['serial.log', 'qemu.log']
	for marker in direct_logs {
		files << marker + '.log'
		files << ['ssh-no-key.trace', 'ssh-signed.trace', 'ssh-wrong-host.trace',
			'ssh-signed-error.log', 'ssh-readback.txt'].map('${marker}-${it}')
	}
	export_partial(state, 'ssh-traces', files)!
}

fn export_optical_traces(state string) ! {
	files := ['serial.log', 'qemu.log', 'exit.json', 'config.json', 'installer.iso', 'disk.qcow2',
		...x86_logs.map(it + '.log')]
	export_partial(state, 'optical-traces', files)!
}

fn export(state string, integration bool, boot GuestBoot) ! {
	paths := state + '/evidence'
	new_export_directory(paths)!
	partition := view_installed_partition(state, state)!
	defer { os.rm(partition) or {} }
	debugfs := executable('debugfs', 'VINIX_DEBUGFS')!
	mut digests := map[string]string{}
	logs := match boot {
		.arm64 { nested_logs }
		.x86_media { x86_logs }
		.x86_direct, .x86_direct_agent, .x86_direct_network { direct_logs }
	}
	mut files := [...logs.map(it + '.log'), 'disk.qcow2']
	if integration {
		files << ['VM_GUEST_INTEGRATION.log', 'ssh-readback.txt', 'ssh-no-key.log', 'loopback-listener.txt']
		files << guestsetup.queries.map(it + '.json')
	}
	if boot.agent() {
		for marker in logs {
			files << guestsetup.direct_queries.map('${marker}-${it}.json')
			if boot == .x86_direct_network {
				for name in ['ssh-readback.txt', 'ssh-no-key.log', 'ssh-wrong-host.log', 'loopback-listener.txt'] {
					files << '${marker}-${name}'
				}
			}
		}
	}
	for name in files {
		target := paths + '/' + name
		dump_vm_file(debugfs, partition, name, target)!
		digests[name] = devcore.file_hash(target)!
	}
	for index, marker in logs {
		log := os.read_file(paths + '/' + marker + '.log')!
		if !log.split_into_lines().any(it.trim_space() == 'VINIX_NATIVE_' + marker) {
			return error('missing persisted serial marker ${marker}')
		}
		if boot == .x86_media && !log.split_into_lines().any(it.starts_with('/dev/sr0 ') && it.contains(' iso9660 ro')) {
			return error('inner guest did not report its read-only media in ${marker}')
		}
		if boot == .arm64 && index != 0 && !log.contains('/dev/vda2 / ext4 rw') {
			return error('inner guest did not report its installed root in ${marker}')
		}
		if boot.direct() && !log.split_into_lines().any(it.starts_with('NATIVE VM LINUX DIRECT: ')
			&& it.trim_right('\r').ends_with(', 64 MiB VirtIO disk')) {
			return error('inner guest did not report its Alpine kernel and VirtIO disk in ${marker}')
		}
		if boot.agent() {
			if !log.split_into_lines().any(it.trim_space() == guestsetup.direct_agent_ready) {
				return error('inner guest did not report its Alpine agent in ${marker}')
			}
			mut replies := map[string]string{}
			for action in guestsetup.direct_queries {
				replies[action] = os.read_file(paths + '/${marker}-${action}.json')!
			}
			guestsetup.check_direct_network(replies, boot == .x86_direct_network)!
		}
		if boot == .x86_direct_network {
			prefix := paths + '/${marker}-'
			listener := os.read_file(prefix + 'loopback-listener.txt')!.fields()
			wrong := os.read_file(prefix + 'ssh-wrong-host.log')!
			if os.read_file(prefix + 'ssh-readback.txt')! != guestsetup.direct_network_proof
				|| !os.read_file(prefix + 'ssh-no-key.log')!.contains('Permission denied (publickey)')
				|| !wrong.contains('REMOTE HOST IDENTIFICATION HAS CHANGED') || !wrong.contains('Host key verification failed')
				|| listener.len < 4 || listener[1] != '0100007F:${guestsetup.installed_port:04X}' || listener[3] != '0A' {
				return error('invalid persisted SSH and listener evidence in ${marker}')
			}
		}
	}
	if integration {
		mut replies := map[string]string{}
		for action in guestsetup.queries { replies[action] = os.read_file(paths + '/${action}.json')! }
		guestsetup.check(replies)!
		guest_log := os.read_file(paths + '/VM_GUEST_INTEGRATION.log')!
		if os.read_file(paths + '/ssh-readback.txt')! != guestsetup.share_proof
			|| !os.read_file(paths + '/ssh-no-key.log')!.contains('Permission denied (publickey)')
			|| !os.read_file(paths + '/loopback-listener.txt')!.contains('0100007F:08AE')
			|| !guest_log.split_into_lines().any(it.trim_space() == 'VINIX_NATIVE_VM_GUEST_INTEGRATION') {
			return error('missing persisted Alpine guest integration evidence')
		}
	}
	for phase in ['disk-build', 'disk-verify'] {
		log := os.read_file(state + '/vm/' + phase + '.log')!
		if !log.contains('NATIVE VM INSTALLED HOST: UID/GID 1000, device ')
			|| !log.contains('NATIVE VM POLICY: unapproved JIT exec refused for UID/GID 1000') {
			return error('missing ordinary account or JIT policy evidence in ${phase}')
		}
	}
	image_tool := executable('qemu-img', 'VINIX_QEMU_IMG')!
	run([image_tool, 'check', '-f', 'qcow2', paths + '/disk.qcow2'], paths + '/qcow2-check.log')!
	if boot != .arm64 {
		sector := paths + '/marker-sector.bin'
		// qemu-img counts input blocks before applying the skip.
		run([image_tool, 'dd', '-f', 'qcow2', 'if=' + paths + '/disk.qcow2', 'of=' + sector,
			'bs=512', 'skip=1', 'count=2'], paths + '/qcow2-read-sector.log')!
		bytes := os.read_bytes(sector)!
		marker := if boot.direct() { 'vinix-x86-direct'.bytes() } else { 'vinix-x86-media'.bytes() }
		if bytes.len != 512 || bytes[..marker.len] != marker || !bytes[marker.len..].all(it == 0) {
			return error('read back an incorrect persisted x86 disk marker')
		}
		digests['marker-sector.bin'] = devcore.file_hash(sector)!
	}
	os.write_file(paths + '/sha256.json', json2.encode(digests, prettify: true) + '\n')!
}

fn qualify(arguments []string) ! {
	if arguments.len == 2 && arguments[0] in ['--ssh-traces', '--optical-traces'] {
		state := os.abs_path(arguments[1])
		devcore.private_directory(state)!
		if arguments[0] == '--ssh-traces' {
			export_network_traces(state)!
		} else {
			export_optical_traces(state)!
		}
		return
	}
	mut args := arguments.clone()
	boot := parse_guest_boot(args[0] or { '' })
	x86 := boot != .arm64
	if x86 { args = args[1..] }
	login := if boot == .x86_media {
		match args[0] or { '' } {
			'--extended-login' { OpticalLogin.extended }
			'--slow-login' { OpticalLogin.slow }
			else { OpticalLogin.standard }
		}
	} else {
		OpticalLogin.standard
	}
	if login != .standard { args = args[1..] }
	if args.len in [2, 3] && args[0] == '--readback' {
		if x86 || args.len == 3 && args[2] != '--guest-integration' && parse_guest_boot(args[2]) == .arm64 {
			return error(usage + '\n' + x86_usage + '\n' + trace_usage)
		}
		state := os.abs_path(args[1])
		devcore.private_directory(state)!
		readback := parse_guest_boot(args[2] or { '' })
		export(state, args.len == 3 && args[2] == '--guest-integration', readback)!
		println('Read back the stopped installed Vinix disk and verified persisted nested VM evidence.')
		return
	}
	if args.len != 8 && (x86 || args.len != 13 || args[8] != '--guest-integration') {
		return error(usage + '\n' + x86_usage + '\n' + trace_usage)
	}
	integration := if args.len == 13 {
		[devcore.Pin{os.real_path(args[9]), args[10]}, devcore.Pin{os.real_path(args[11]), args[12]}]
	} else {
		[]devcore.Pin{}
	}
	state := os.abs_path(args[7])
	devcore.fresh_directory(state)!
	repo := os.dir(os.dir(os.dir(os.dir(@FILE))))
	prepare(repo, state, devcore.Pin{os.real_path(args[0]), args[1]},
		devcore.Pin{os.real_path(args[2]), args[3]}, devcore.Pin{os.real_path(args[4]), args[5]},
		os.real_path(args[6]), integration, boot, login)!
	export(state, integration.len != 0, boot)!
	if boot == .x86_direct_network {
		println('Installed x86-64 Vinix verified the Alpine agent, pinned-key loopback SSH and managed disk persistence on both cold boots.')
		return
	}
	if boot == .x86_direct_agent {
		println('Installed x86-64 Vinix verified Alpine agent queries and managed disk persistence on both cold boots.')
		return
	}
	if boot.direct() {
		println('Installed x86-64 Vinix booted the Alpine kernel as UID/GID 1000 and preserved the managed disk data across a cold boot.')
		return
	}
	if x86 {
		println('Installed x86-64 Vinix hosted Alpine media as UID/GID 1000 and preserved the managed disk data across a cold boot.')
		return
	}
	println('Installed Vinix hosted Alpine as UID/GID 1000. The managed disk survived a cold boot of both guests.')
}

fn main() {
	qualify(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
