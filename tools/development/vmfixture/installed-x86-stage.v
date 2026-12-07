// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import json2
import os
import sourcecommand
import tools.development.devcore
import tools.development.vmcore

const usage = 'Usage: installed-x86-stage VERIFIED_APKS APK_TREE_SHA256 ALPINE_VIRT_ISO ISO_SHA256 OVMF_CODE CODE_SHA256 OVMF_VARS VARS_SHA256 NEW_STATE [--direct-probe | --direct-agent VERIFIED_AGENT_REPO REPO_SHA256 | [--early-console [--debug-init]] [--sata-optical]]'
const probe_cmdline = 'console=ttyS0,115200 earlycon=uart8250,io,0x3f8,115200n8 nokaslr rdinit=/init panic=1'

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

fn stage_agent(repository devcore.Pin, guest string, state string, repo string) ![]devcore.Pin {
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
	resolved := sourcecommand.capture([...command, 'qemu-guest-agent'], os.environ(), 120,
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
	for path in ['/proc', '/run'] { os.mkdir(guest + path)! }
	return pins
}

fn stage_direct_probe(alpine string, root string, state string, agent_repo devcore.Pin) ![]devcore.Pin {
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
		pins << stage_agent(agent_repo, guest, state, repo)!
		entries << ['lib', 'proc', 'run', 'usr']
		pins << [repo + '/tools/development/vmfixture/guestsetup/setup.v', guest + '/usr/bin/qemu-ga']
			.map(devcore.Pin{it, devcore.file_hash(it)!})
	}
	checked(['bsdtar', '--format=newc', '--uid=0', '--gid=0', '-cf', initrd, '-C', guest,
		...entries], state + '/linux-initrd-build.log')!
	pins << [source, v, cc, original, guest + '/virtio_blk.ko', guest + '/init', kernel,
		initrd].map(devcore.Pin{it, devcore.file_hash(it)!})
	return pins
}

fn stage(args []string) ! {
	if args.len < 9 { return error(usage) }
	sata_optical := args.len > 9 && args.last() == '--sata-optical'
	end := args.len - int(sata_optical)
	options := args[9..end]
	agent := !sata_optical && options.len == 3 && options[0] == '--direct-agent'
	agent_repo := if agent { devcore.Pin{os.real_path(options[1]), options[2]} } else { devcore.Pin{} }
	direct := agent || options == ['--direct-probe'] && !sata_optical
	if !direct && options !in [[]string{}, ['--early-console'], ['--early-console', '--debug-init']] {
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
		inputs << stage_direct_probe(alpine.path, root, state, agent_repo)!
	} else {
		// Native x86 installer media needs an explicit serial console under UEFI.
		grub := state + '/grub.cfg'
		kernel_log := if options.len > 0 { 'earlycon=uart8250,io,0x3f8,115200n8' } else { 'quiet' }
		discovery := if options.len == 2 { ' debug_init' } else { '' }
		optical_driver := if sata_optical { 'ahci' } else { 'virtio_scsi' }
		os.write_file(grub, 'serial --unit=0 --speed=115200\nterminal_input serial\nterminal_output serial\nset timeout=0\nmenuentry "Alpine virt" {\n linux /boot/vmlinuz-virt modules=loop,squashfs,sd-mod,sr_mod,virtio_blk,${optical_driver} console=ttyS0,115200 ${kernel_log}${discovery}\n initrd /boot/initramfs-virt\n}\n')!
		checked(['xorriso', '-return_with', 'FAILURE', '32', '-indev', alpine.path, '-outdev',
			root + iso, '-map', grub, '/boot/grub/grub.cfg', '-boot_image', 'any', 'replay'],
			state + '/media.log')!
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
		guest_agent:    agent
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
