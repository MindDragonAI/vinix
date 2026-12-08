// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os
import sourcecommand
import tools.development.devcore
import tools.development.vmcore
import tools.development.vmfixture.guestsetup

const usage = 'Usage: installed-x86-stage VERIFIED_APKS APK_TREE_SHA256 ALPINE_VIRT_ISO ISO_SHA256 OVMF_CODE CODE_SHA256 OVMF_VARS VARS_SHA256 NEW_STATE'
	+ '\n  [--direct-probe | --direct-agent VERIFIED_AGENT_REPO REPO_SHA256'
	+ '\n   | --direct-network VERIFIED_GUEST_REPO REPO_SHA256 VERIFIED_SSH_CLIENT CLIENT_SHA256'
	+ '\n   | [--early-console [--debug-init]] [--explicit-modloop] [--sata-optical] [--no-vga] [--no-autodetect]'
	+ '\n   | --early-console --explicit-modloop --trace-coldplug --sata-optical [--no-vga] [--no-autodetect]]'
const probe_cmdline = 'console=ttyS0,115200 earlycon=uart8250,io,0x3f8,115200n8 nokaslr rdinit=/init panic=1'
const coldplug_overlay_name = 'vinix-coldplug.apkovl.tar.gz'

fn checked(args []string, log string) ! {
	result := os.exec(args)
	os.write_file(log, result.output)!
	if result.exit_code != 0 { return error('${args[0]} returned ${result.exit_code}. See ${log}') }
}

fn copy_runtime(packages string, source string, target string) ! {
	if os.is_dir(source) && !os.is_link(source) {
		os.mkdir(target, mode: 0o755)!
		for name in os.ls(source)! {
			copy_runtime(packages, source + '/' + name, target + '/' + name)!
		}
		return
	}
	// Materialize library aliases for Vinix's loader.
	file := if os.is_link(source) {
		link := os.readlink(source)!
		os.real_path(if link.starts_with('/') {
			packages + link
		} else {
			os.dir(source) + '/' + link
		})
	} else {
		source
	}
	if !file.starts_with(packages + '/') || !os.is_file(file) {
		return error('unsupported runtime entry ${source}')
	}
	os.cp(file, target)!
	os.chmod(target, int(os.stat(file)!.mode & 0o755))!
}

fn stage_agent(repository devcore.Pin, guest string, state string, repo string, network bool) ![]devcore.Pin {
	devcore.verify(repository)!
	mut pins := [repository]
	mut command := [repo + '/build-support/alpine-resolve']
	for channel in ['main', 'community'] {
		index := state + '/agent-index-${channel}'
		archive := repository.path + '/${channel}/x86_64/APKINDEX.tar.gz'
		checked(['bsdtar', '-xOf', archive, 'APKINDEX'], index)!
		command << ['--index', channel, index]
	}
	manifest := state + '/agent-packages.log'
	command << 'qemu-guest-agent'
	if network { command << 'openssh-server' }
	resolved := sourcecommand.capture(command, os.environ(), 120,
		1024 * 1024, unsafe { nil })!
	os.write_file(manifest, resolved.stdout)!
	resolver_log := state + '/agent-resolver.log'
	os.write_file(resolver_log, resolved.stderr)!
	if resolved.status != 0 { return error('guest agent package resolver failed. See ${resolver_log}') }
	packages := state + '/agent-packages'
	os.mkdir(packages)!
	for line in os.read_lines(manifest)! {
		channel := line.all_before('\t')
		name := line.all_after('\t')
		if channel !in ['main', 'community'] || os.base(name) != name || !name.ends_with('.apk') {
			return error('invalid guest agent package in resolver output: ${line}')
		}
		path := repository.path + '/${channel}/x86_64/${name}'
		pins << devcore.Pin{path, devcore.file_hash(path)!}
		checked(['bsdtar', '--no-same-owner', '-xpf', path, '-C', packages],
			state + '/agent-${name}.log')!
	}
	os.mkdir_all(guest + '/usr/bin')!
	for path in ['/lib', '/usr/lib', '/usr/bin/qemu-ga'] {
		copy_runtime(packages, packages + path, guest + path)!
	}
	if network {
		os.mkdir(guest + '/usr/sbin')!
		copy_runtime(packages, packages + '/usr/sbin/sshd', guest + '/usr/sbin/sshd')!
	}
	for path in ['/proc', '/run'] { os.mkdir(guest + path)! }
	return pins
}

fn stage_network(alpine string, original string, root string, guest string, state string, client devcore.Pin) ![]devcore.Pin {
	devcore.verify(client)!
	os.cp(client.path, root + '/usr/bin/ssh')!
	os.chmod(root + '/usr/bin/ssh', 0o755)!
	os.cp(guest + '/usr/lib/libcrypto.so.3', root + '/usr/lib/libcrypto.so.3')!
	os.write_file(root + '/etc/passwd', 'root:x:0:0:root:/root:/bin/sh\ndeveloper:x:1000:1000:Developer:/home/developer:/bin/sh\n')!
	os.write_file(root + '/etc/group', 'root:x:0:\ndeveloper:x:1000:\n')!
	modloop := state + '/alpine-modloop'
	checked(['xorriso', '-osirrox', 'on', '-indev', alpine, '-extract', '/boot/modloop-virt', modloop],
		state + '/network-modloop.log')!
	listing := state + '/network-modules.log'
	checked(['unsquashfs', '-ls', modloop], listing)!
	modules := os.read_lines(listing)!.filter(it.starts_with('squashfs-root/modules/')
		&& it.ends_with('/kernel/drivers/net/ethernet/intel/e1000/e1000.ko') && '..' !in it.split('/'))
	if modules.len != 1 { return error('expected one Alpine E1000 module') }
	extract := state + '/network-module'
	module_path := modules[0].all_after('squashfs-root/')
	checked(['unsquashfs', '-no-progress', '-d', extract, modloop, module_path],
		state + '/network-module-extract.log')!
	os.rename(extract + '/' + module_path, guest + '/e1000.ko')!
	checked(['bsdtar', '--no-same-owner', '-xpf', original, '-C', guest, 'bin/busybox'],
		state + '/network-busybox.log')!
	for command in ['cat', 'id', 'sh'] {
		os.symlink('busybox', guest + '/bin/' + command)!
	}
	for path in ['/etc/ssh', '/run/sshd', '/var/empty', '/home/vmcheck/.ssh'] {
		os.mkdir_all(guest + path)!
	}
	os.chmod(guest + '/home/vmcheck/.ssh', 0o700)!
	os.write_file(guest + '/etc/passwd', 'root:x:0:0:root:/root:/bin/sh\nsshd:x:22:22:sshd:/var/empty:/sbin/nologin\nvmcheck:x:1000:1000:VM Check:/home/vmcheck:/bin/sh\n')!
	os.write_file(guest + '/etc/group', 'root:x:0:\nsshd:x:22:\nvmcheck:x:1000:\n')!
	os.write_file(guest + '/etc/shadow', 'root:!:0:0:99999:7:::\nsshd:!:0:0:99999:7:::\nvmcheck:NP:0:0:99999:7:::\n')!
	os.chmod(guest + '/etc/shadow', 0o600)!
	os.write_file(guest + '/etc/ssh/sshd_config', guestsetup.sshd_config +
		'ListenAddress ${guestsetup.direct_network_address}\nLogLevel VERBOSE\n')!
	os.write_file(guest + '/etc/vinix-network-proof', guestsetup.direct_network_proof)!
	for key in [root + '/opt/vm-client', guest + '/run/sshd/host', state + '/wrong-host'] {
		checked(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key],
			state + '/key-${os.base(key)}.log')!
		os.chmod(key, 0o600)!
	}
	os.cp(root + '/opt/vm-client.pub', guest + '/home/vmcheck/.ssh/authorized_keys')!
	os.chmod(guest + '/home/vmcheck/.ssh/authorized_keys', 0o600)!
	for index, key in [guest + '/run/sshd/host.pub', state + '/wrong-host.pub'] {
		name := if index == 0 { 'vm-known-hosts' } else { 'vm-wrong-hosts' }
		public_key := os.read_file(key)!.trim_space()
		os.write_file(root + '/opt/' + name, '[127.0.0.1]:${guestsetup.installed_port} ${public_key}\n')!
	}
	return [client, ...[modloop, guest + '/e1000.ko', guest + '/bin/busybox', root + '/opt/vm-known-hosts',
		root + '/opt/vm-wrong-hosts'].map(devcore.Pin{it, devcore.file_hash(it)!})]
}

fn stage_direct_probe(alpine string, root string, state string, agent_repo devcore.Pin, client devcore.Pin) ![]devcore.Pin {
	kernel := root + '/opt/linux-kernel'
	initrd := root + '/opt/linux-initrd'
	original := state + '/alpine-initrd'
	checked(['xorriso', '-osirrox', 'on', '-indev', alpine, '-extract', '/boot/vmlinuz-virt', kernel,
		'-extract', '/boot/initramfs-virt', original], state + '/linux-extract.log')!
	index := state + '/linux-initrd-index.log'
	checked(['bsdtar', '-tf', original], index)!
	modules := os.read_lines(index)!.filter(it.starts_with('lib/modules/')
		&& it.ends_with('/kernel/drivers/block/virtio_blk.ko') && '..' !in it.split('/'))
	if modules.len != 1 { return error('expected one Alpine VirtIO block module') }
	guest := state + '/linux-probe'
	os.mkdir(guest)!
	checked(['bsdtar', '--no-same-owner', '-xpf', original, '-C', state, modules[0]],
		state + '/linux-module-extract.log')!
	os.rename(state + '/' + modules[0], guest + '/virtio_blk.ko')!
	for path in ['dev', 'sys'] { os.mkdir(guest + '/' + path)! }
	v := os.find_abs_path_of_executable(os.getenv_opt('VEXE') or { 'v' })!
	cc := os.find_abs_path_of_executable(os.getenv_opt('CC_X86_64') or { 'x86_64-linux-musl-gcc' })!
	repo := os.dir(os.dir(os.dir(os.dir(@FILE))))
	source := os.dir(@FILE) + '/linux-disk-probe.v'
	generated := state + '/linux-init.c'
	checked([v, '-os', 'linux', '-arch', 'amd64', '-nocache', '-gc', 'none', '-d',
		'no_segfault_handler', '-path', '@vlib|@vmodules|${repo}', '-o', generated, source],
		state + '/linux-init-generate.log')!
	runtime := os.dir(os.real_path(v)) + '/vlib/os/execute_capture_nix.c'
	objects := if os.is_file(runtime) { [generated, runtime] } else { [generated] }
	checked([cc, '-static', '-O2', '-D_GNU_SOURCE', ...objects, '-o', guest + '/init', '-lm',
		'-lpthread'], state + '/linux-init-link.log')!
	mut entries := ['dev', 'sys', 'init', 'virtio_blk.ko']
	mut pins := []devcore.Pin{}
	if os.is_file(runtime) { pins << devcore.Pin{runtime, devcore.file_hash(runtime)!} }
	if agent_repo.path != '' {
		pins << stage_agent(agent_repo, guest, state, repo, client.path != '')!
		entries << ['lib', 'proc', 'run', 'usr']
		pins << [repo + '/tools/development/vmfixture/guestsetup/setup.v', guest + '/usr/bin/qemu-ga']
			.map(devcore.Pin{it, devcore.file_hash(it)!})
	}
	if client.path != '' {
		pins << stage_network(alpine, original, root, guest, state, client)!
		entries << ['bin', 'e1000.ko', 'etc', 'home', 'var']
	}
	create := if client.path == '' { '-cf' } else { '-czf' }
	checked(['bsdtar', '--format=newc', '--uid=0', '--gid=0', create, initrd, '-C', guest,
		...entries], state + '/linux-initrd-build.log')!
	pins << [source, v, cc, original, guest + '/virtio_blk.ko', guest + '/init', kernel,
		initrd].map(devcore.Pin{it, devcore.file_hash(it)!})
	return pins
}

fn stage(args []string) ! {
	if args.len < 9 { return error(usage) }
	no_autodetect := args.len > 9 && args.last() == '--no-autodetect'
	autodetect_end := args.len - int(no_autodetect)
	disable_vga := autodetect_end > 9 && args[autodetect_end - 1] == '--no-vga'
	vga_end := autodetect_end - int(disable_vga)
	sata_optical := vga_end > 9 && args[vga_end - 1] == '--sata-optical'
	sata_end := vga_end - int(sata_optical)
	trace_coldplug := sata_end > 9 && args[sata_end - 1] == '--trace-coldplug'
	optical_end := sata_end - int(trace_coldplug)
	explicit_modloop := optical_end > 9 && args[optical_end - 1] == '--explicit-modloop'
	end := optical_end - int(explicit_modloop)
	options := args[9..end]
	if trace_coldplug && (!sata_optical || !explicit_modloop || options != ['--early-console']) {
		return error(usage)
	}
	optical := sata_optical || explicit_modloop
	network := !optical && options.len == 5 && options[0] == '--direct-network'
	agent := network || !optical && options.len == 3 && options[0] == '--direct-agent'
	agent_repo := if agent { devcore.Pin{os.real_path(options[1]), options[2]} } else { devcore.Pin{} }
	client := if network { devcore.Pin{os.real_path(options[3]), options[4]} } else { devcore.Pin{} }
	direct := agent || options == ['--direct-probe'] && !optical
	if (direct && (disable_vga || no_autodetect)) || (!direct && options !in [[]string{}, ['--early-console'],
		['--early-console', '--debug-init']]) {
		return error(usage)
	}
	apks := devcore.Pin{os.real_path(args[0]), args[1]}
	alpine := devcore.Pin{os.real_path(args[2]), args[3]}
	code := devcore.Pin{os.real_path(args[4]), args[5]}
	vars := devcore.Pin{os.real_path(args[6]), args[7]}
	for pin in [apks, alpine, code, vars] { devcore.verify(pin)! }
	state := os.abs_path(args[8])
	devcore.fresh_directory(state)!
	root := state + '/rootfs'
	for path in ['/dev', '/etc', '/home/developer', '/opt/qemu', '/proc', '/run', '/sbin', '/sys',
		'/tmp', '/usr/bin', '/usr/share'] {
		os.mkdir_all(root + path)!
	}
	packages := state + '/packages'
	os.mkdir(packages)!
	mut names := os.ls(apks.path)!
	names.sort()
	for name in names {
		if !name.ends_with('.apk') || !os.is_file(apks.path + '/' + name) {
			return error('expected only verified Alpine APKs in ${apks.path}')
		}
		checked(['bsdtar', '--no-same-owner', '-xpf', apks.path + '/' + name, '-C', packages],
			state + '/extract-${name}.log')!
	}
	package_root := os.real_path(packages)
	for path in ['/lib', '/usr/lib', '/usr/bin/qemu-img'] {
		copy_runtime(package_root, package_root + path, root + path)!
	}
	// QEMU resolves its configured module and data paths into this bundle
	// when its executable has been moved to the privately approved directory.
	bundle := root + '/opt/qemu/qemu-bundle/usr'
	os.mkdir_all(bundle + '/lib')!
	os.mkdir_all(bundle + '/share')!
	copy_runtime(package_root, package_root + '/usr/lib/qemu', bundle + '/lib/qemu')!
	copy_runtime(package_root, package_root + '/usr/share/qemu', bundle + '/share/qemu')!
	qemu_path := '/opt/qemu/qemu-system-x86_64'
	image_path := '/usr/bin/qemu-img'
	copy_runtime(package_root, package_root + '/usr/bin/qemu-system-x86_64', root + qemu_path)!
	for index, pin in [code, vars] {
		name := if index == 0 { '/opt/code.fd' } else { '/opt/vars.fd' }
		os.cp(pin.path, root + name)!
		os.chmod(root + name, 0o644)!
	}
	iso := '/opt/installer.iso'
	mut inputs := [apks, alpine, code, vars]
	if direct {
		inputs << stage_direct_probe(alpine.path, root, state, agent_repo, client)!
	} else {
		// Native x86 installer media needs an explicit serial console under UEFI.
		grub := state + '/grub.cfg'
		kernel_log := if options.len > 0 { 'earlycon=uart8250,io,0x3f8,115200n8' } else { 'quiet' }
		discovery := if options.len == 2 { ' debug_init' } else { '' }
		modloop := if explicit_modloop { ' modloop=/boot/modloop-virt' } else { '' }
		optical_driver := if sata_optical { 'ahci' } else { 'virtio_scsi' }
		// Alpine's OpenRC hwdrivers service accepts this boot argument. The
		// required storage drivers remain explicit in the initramfs command line.
		autodetect := if no_autodetect { ' noautodetect' } else { '' }
		if explicit_modloop {
			// OpenRC accepts a literal path relative to the mounted boot medium.
			// Require the exact object on the pinned ISO before generating GRUB.
			file := state + '/optical-modloop-virt'
			checked(['xorriso', '-osirrox', 'on', '-indev', alpine.path, '-extract',
				'/boot/modloop-virt', file], state + '/optical-modloop.log')!
			if !os.is_file(file) || os.file_size(file) == 0 { return error('missing Alpine modloop image') }
			inputs << devcore.Pin{file, devcore.file_hash(file)!}
		}
		mut media := ['xorriso', '-return_with', 'FAILURE', '32', '-indev', alpine.path, '-outdev',
			root + iso, '-map', grub, '/boot/grub/grub.cfg']
		if trace_coldplug {
			// Alpine restores its default OpenRC services when the overlay carries this marker.
			overlay_root := state + '/coldplug-overlay'
			os.mkdir_all(overlay_root + '/etc/conf.d')!
			os.write_file(overlay_root + '/etc/.default_boot_services', '')!
			os.write_file(overlay_root + '/etc/conf.d/mdev', 'set -x\n')!
			archive := state + '/' + coldplug_overlay_name
			checked(['bsdtar', '--format=ustar', '--uid=0', '--gid=0', '--uname=root', '--gname=root',
				'-czf', archive, '-C', overlay_root, 'etc/.default_boot_services', 'etc/conf.d/mdev'],
				state + '/coldplug-overlay.log')!
			inputs << devcore.Pin{archive, devcore.file_hash(archive)!}
			// Alpine's initramfs discovers the local overlay alongside its boot repository.
			media << ['-map', archive, '/' + coldplug_overlay_name]
		}
		os.write_file(grub, 'serial --unit=0 --speed=115200\nterminal_input serial\nterminal_output serial\nset timeout=0\nmenuentry "Alpine virt" {\n linux /boot/vmlinuz-virt modules=loop,squashfs,sd-mod,sr_mod,virtio_blk,${optical_driver} console=ttyS0,115200 ${kernel_log}${discovery}${modloop}${autodetect}\n initrd /boot/initramfs-virt\n}\n')!
		checked([...media, '-boot_image', 'any', 'replay'], state + '/media.log')!
		os.chmod(root + iso, 0o644)!
	}
	config := vmcore.Config{
		architecture:   'x86_64'
		memory_mib:     384
		cpus:           1
		qemu:           devcore.Pin{qemu_path, devcore.file_hash(root + qemu_path)!}
		qemu_img:       devcore.Pin{image_path, devcore.file_hash(root + image_path)!}
		disk_size_mib:  64
		installer_iso:  if direct { devcore.Pin{} } else { devcore.Pin{iso, devcore.file_hash(root + iso)!} }
		installer_bus:  if sata_optical { 'sata' } else { 'virtio-scsi' }
		linux_kernel:   if direct { devcore.Pin{'/opt/linux-kernel', devcore.file_hash(root + '/opt/linux-kernel')!} } else { devcore.Pin{} }
		linux_initrd:   if direct { devcore.Pin{'/opt/linux-initrd', devcore.file_hash(root + '/opt/linux-initrd')!} } else { devcore.Pin{} }
		linux_cmdline:  if direct { probe_cmdline } else { '' }
		firmware_code:  devcore.Pin{'/opt/code.fd', code.sha256}
		firmware_vars:  devcore.Pin{'/opt/vars.fd', vars.sha256}
		jit:            true
		serial_console: !direct || agent
		disable_vga:    disable_vga
		guest_agent:    agent
		network:        network
		ssh_port:       if network { guestsetup.installed_port } else { 0 }
		guest_agent_timeout_seconds: if agent { 45 } else { 5 }
	}
	os.write_file(root + '/opt/vm.json', json2.encode(config, prettify: true) + '\n')!
	os.write_file(state + '/inputs.json', json2.encode(inputs, prettify: true) + '\n')!
	println(devcore.tree_hash(root)!)
}

fn main() {
	stage(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
