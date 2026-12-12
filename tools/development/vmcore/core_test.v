// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module vmcore

import devcore
import json2
import os
import sourcecommand
import time

fn test_vm_arguments_keep_acceleration_and_permissions_explicit() {
	config := Config{
		architecture:     'aarch64'
		accelerator:      'kvm'
		memory_mib:       8192
		cpus:             8
		network:          true
		ssh_port:         2222
		shared_directory: '/home/developer/shared files'
		guest_agent:      true
	}
	args := arguments(config, '/home/developer/vm')!
	assert args[args.index('-accel') + 1] == 'kvm'
	assert args[args.index('-smp') + 1] == '8'
	assert args[args.index('-m') + 1] == '8192'
	assert args.contains('user,id=net,hostfwd=tcp:127.0.0.1:2222-:22')
	assert args.contains('local,id=share,path=/home/developer/shared files,security_model=none,readonly=on')
	assert !args.contains('-enable-kvm') && !args.contains('-daemonize')
	option_path('/tmp/has,comma') or { return }
	assert false
}

fn test_vm_disk_bus_defaults_to_virtio_and_supports_x86_sata() ! {
	legacy := json2.decode[Config]('{"architecture":"x86_64"}', strict: true)!
	assert legacy.disk_bus == 'virtio'
	assert arguments(legacy, '/tmp/vinix-vm')!.contains('virtio-blk-pci,drive=disk')
	sata := Config{...legacy, disk_bus: 'sata'}
	validate_settings(sata)!
	assert arguments(sata, '/tmp/vinix-vm')!.contains('ide-hd,bus=ide.0,drive=disk')
	validate_settings(Config{...sata, architecture: 'aarch64'}) or {
		assert err.msg().contains('disk bus')
		return
	}
	assert false, 'AArch64 VM accepted a Q35 SATA device'
}

fn test_x86_serial_console_can_omit_the_default_vga_device() ! {
	legacy := json2.decode[Config]('{"architecture":"x86_64","serial_console":true,'
		+ '"execution_snapshots":true}', strict: true)!
	serial_only := Config{...legacy, disable_vga: true}
	validate_settings(serial_only)!
	assert !json2.encode(legacy).contains('disable_vga')
	assert json2.decode[Config](json2.encode(serial_only), strict: true)!.disable_vga
	assert vm_layout(serial_only) != vm_layout(legacy)
	for install in [false, true] {
		default_args := boot_arguments(legacy, '/tmp/vinix-vm', install)!
		args := boot_arguments(serial_only, '/tmp/vinix-vm', install)!
		index := args.index('-vga')
		assert index >= 0 && args[index + 1] == 'none'
		assert args[..index] == default_args[..index]
		assert args[index + 2..] == default_args[index..]
	}
	for invalid in [Config{...serial_only, architecture: 'aarch64'},
		Config{...serial_only, serial_console: false}] {
		validate_settings(invalid) or {
			assert err.msg().contains('disable_vga')
			continue
		}
		return error('accepted disable_vga without an x86 serial console')
	}
}

fn test_execution_snapshot_deadlines_validate_and_keep_existing_layouts() ! {
	legacy := json2.decode[Config]('{"architecture":"aarch64","execution_snapshots":true}', strict: true)!
	assert legacy.execution_snapshot_timeout() == 120
	assert legacy.execution_resume_timeout() == 5
	assert vm_layout(legacy) == 'e455018cccc2dd338c8b70126841b4db3d7a32773ad2a0134f6e85efaa397c82'
	long := json2.decode[Config]('{"architecture":"aarch64","execution_snapshots":true,'
		+ '"execution_snapshot_timeout_seconds":300,"execution_resume_timeout_seconds":30}', strict: true)!
	validate_settings(long)!
	assert long.execution_snapshot_timeout() == 300
	assert long.execution_resume_timeout() == 30
	assert vm_layout(long) == vm_layout(legacy)
	assert arguments(long, '/tmp/vinix-vm')! == arguments(legacy, '/tmp/vinix-vm')!
	assert vm_layout(Config{...long, memory_mib: 128}) != vm_layout(long)
	for config in [Config{...long, execution_snapshots: false},
		Config{...long, execution_snapshot_timeout_seconds: 0},
		Config{...long, execution_snapshot_timeout_seconds: max_execution_snapshot_timeout_seconds + 1},
		Config{...long, execution_resume_timeout_seconds: -1},
		Config{...long, execution_resume_timeout_seconds: max_execution_resume_timeout_seconds + 1}] {
		validate_settings(config) or {
			assert err.msg().contains('timeout')
			continue
		}
		return error('accepted an invalid execution snapshot timeout')
	}
}

fn test_shutdown_deadline_is_optional_and_preserves_existing_snapshot_layouts() ! {
	legacy := json2.decode[Config]('{"architecture":"aarch64","execution_snapshots":true}', strict: true)!
	assert legacy.shutdown_timeout() == 30
	assert !json2.encode(legacy).contains('shutdown_timeout_seconds')
	configured := json2.decode[Config]('{"architecture":"aarch64","execution_snapshots":true,'
		+ '"shutdown_timeout_seconds":360}', strict: true)!
	assert configured.shutdown_timeout() == 360
	assert json2.decode[Config](json2.encode(configured), strict: true)!.shutdown_timeout() == 360
	assert vm_layout(configured) == vm_layout(legacy)
	assert arguments(configured, '/tmp/vinix-vm')! == arguments(legacy, '/tmp/vinix-vm')!
	for seconds in [1, 3600] {
		validate_settings(Config{...configured, shutdown_timeout_seconds: seconds})!
	}
	for seconds in [-1, 0, 3601] {
		validate_settings(Config{...configured, shutdown_timeout_seconds: seconds}) or {
			assert err.msg().contains('shutdown_timeout_seconds')
			continue
		}
		return error('accepted a shutdown timeout outside the supported range')
	}
}

fn test_direct_linux_boot_keeps_pinned_private_inputs() ! {
	root := '/tmp/vinix-vm-linux-pin-${os.getpid()}'
	devcore.fresh_directory(root)!
	defer { os.rmdir_all(root) or {} }
	for name in ['kernel', 'initrd', 'code', 'vars'] {
		os.write_file(root + '/' + name, name)!
	}
	tool := root + '/qemu'
	os.write_file(tool, '#!/bin/sh\nexit 0\n')!
	os.chmod(tool, 0o700)!
	config := Config{
		architecture: 'x86_64'
		qemu: pin(tool)!
		qemu_img: pin(tool)!
		disk_size_mib: 64
		firmware_code: pin(root + '/code')!
		firmware_vars: pin(root + '/vars')!
		linux_kernel: pin(root + '/kernel')!
		linux_initrd: pin(root + '/initrd')!
		linux_cmdline: 'console=ttyS0 test=with spaces'
	}
	state := root + '/vm'
	initialise(json2.encode(config), state)!
	assert os.read_file(state + '/linux-kernel')! == 'kernel'
	assert os.read_file(state + '/linux-initrd')! == 'initrd'
	assert os.stat(state + '/linux-kernel')!.mode & 0o777 == 0o400
	assert os.stat(state + '/linux-initrd')!.mode & 0o777 == 0o400
	args := arguments(config, state)!
	assert args[args.index('-kernel') + 1] == state + '/linux-kernel'
	assert args[args.index('-initrd') + 1] == state + '/linux-initrd'
	assert args[args.index('-append') + 1] == config.linux_cmdline
	verify_vm_boot_pins(config, state)!
	os.chmod(state + '/linux-kernel', 0o600)!
	os.write_file(state + '/linux-kernel', 'changed kernel')!
	if _ := verify_vm_boot_pins(config, state) {
		return error('accepted changed installed kernel bytes')
	}
	os.write_file(state + '/linux-kernel', 'kernel')!
	os.rm(state + '/linux-initrd')!
	os.symlink(root + '/initrd', state + '/linux-initrd')!
	if _ := verify_vm_boot_pins(config, state) {
		return error('accepted a substituted symlink to the same initramfs bytes')
	}
}

fn test_direct_linux_boot_refuses_incomplete_and_ambiguous_configurations() ! {
	legacy := json2.decode[Config]('{"architecture":"x86_64"}', strict: true)!
	assert !arguments(legacy, '/tmp/vinix-vm')!.contains('-kernel')
	kernel := devcore.Pin{'/tmp/linux', 'a'.repeat(64)}
	for config in [Config{...legacy, linux_kernel: devcore.Pin{path: '/tmp/linux'}},
		Config{...legacy, linux_initrd: kernel}, Config{...legacy, linux_cmdline: 'console=ttyS0'},
		Config{...legacy, linux_kernel: kernel, linux_cmdline: 'console=ttyS0\n'},
		Config{...legacy, linux_kernel: kernel, installer_iso: devcore.Pin{'/tmp/install.iso', kernel.sha256}}] {
		if _ := validate_settings(config) {
			return error('accepted an invalid Linux boot configuration')
		}
	}
}

fn test_trial_directory_pin_rejects_a_replacement() ! {
	root := '/tmp/vinix-vm-trial-pin-${os.getpid()}'
	devcore.fresh_directory(root)!
	defer { os.rmdir_all(root) or {} }
	state := root + '/vm'
	os.mkdir(state, mode: 0o700)!
	pinned := os.lstat(state)!
	check_trial_directory(state, pinned)!
	os.rename(state, root + '/displaced')!
	os.mkdir(state, mode: 0o700)!
	check_trial_directory(state, pinned) or {
		assert err.msg().contains('state directory changed')
		return
	}
	assert false, 'managed trial accepted a replacement VM state directory'
}

fn pin(path string) !devcore.Pin {
	return devcore.Pin{os.real_path(path), devcore.file_hash(path)!}
}

fn wait_for_lifecycle_vm(state string, mut manager os.Process) ! {
	deadline := time.sys_mono_now() + u64(30 * time.second)
	for manager.is_alive() && time.sys_mono_now() < deadline {
		if os.exists(state + '/qmp.sock') {
			// QEMU can already answer status while the manager is still
			// validating its channels. Wait for the manager's startup lease.
			mut channels := guest_lease(state) or {
				time.sleep(20 * time.millisecond)
				continue
			}
			channels.release()
			control('status', state) or {
				time.sleep(20 * time.millisecond)
				continue
			}
			return
		}
		time.sleep(20 * time.millisecond)
	}
	log := os.read_file(state + '/qemu.log') or { '' }
	return error('VM manager did not finish starting: ${manager.stdout_read()}${manager.stderr_read()}${log}')
}

fn check_orphaned_vm(cli string, state string, image_tool string) ! {
	mut manager := os.new_process(cli)
	manager.set_args(['start', state])
	manager.set_redirect_stdio()
	manager.run()
	defer {
		control('stop', state) or {}
		manager.signal_kill()
		manager.wait()
		manager.close()
	}
	wait_for_lifecycle_vm(state, mut manager)!
	// Kill only the process we own. The surviving VM must remain controllable
	// through its existing monitor after the manager's record lock disappears.
	manager.signal_kill()
	manager.wait()
	assert manager.code != 0
	mut guard := lease(state)!
	guard.release()
	inode := os.lstat(state + '/qmp.sock')!.inode
	disk := devcore.file_hash(state + '/disk.qcow2')!
	vars := devcore.file_hash(state + '/vars.fd')!
	for args in [['start', state], ['snapshot-create', state, 'orphan'],
		['snapshot-restore', state, 'orphan'], ['snapshot-delete', state, 'orphan'],
		['snapshot-recover', state]] {
		refused := sourcecommand.capture([cli, ...args], os.environ(), 10, 4096, unsafe { nil })!
		assert refused.status != 0 && refused.stderr.contains('still running'), refused.stderr
		assert os.lstat(state + '/qmp.sock')!.inode == inode
		status := control('status', state) or {
			return error('cannot query orphaned VM after ${args[0]}: ${err.msg()}')
		}
		assert !status.as_map()['running']!.bool()
	}
	assert devcore.file_hash(state + '/disk.qcow2')! == disk
	assert devcore.file_hash(state + '/vars.fd')! == vars
	assert !os.exists(state + '/snapshot.pending.json') && !os.exists(state + '/vars.restore')
	control('stop', state)!
	// The manager cannot reap this orphan. Wait for QEMU to release its image
	// before the next offline test, without signaling a remembered QEMU PID.
	stopped := time.sys_mono_now() + u64(30 * time.second)
	for {
		check := sourcecommand.capture([image_tool, 'check', '-f', 'qcow2', state + '/disk.qcow2'],
			os.environ(), 10, 4096, unsafe { nil })!
		if check.status == 0 { break }
		assert time.sys_mono_now() < stopped, check.stderr
		time.sleep(20 * time.millisecond)
	}
}

fn test_real_qemu_lifecycle_isolated_state_offline_snapshots_and_locking() {
	qemu := os.find_abs_path_of_executable('qemu-system-aarch64') or {
		println('SKIP: real QEMU lifecycle requires qemu-system-aarch64')
		return
	}
	image_tool := os.find_abs_path_of_executable('qemu-img')!
	io_tool := os.find_abs_path_of_executable('qemu-io')!
	firmware_dir := os.getenv_opt('VINIX_VM_TEST_FIRMWARE') or {
		if os.is_dir('/opt/homebrew/share/qemu') {
			'/opt/homebrew/share/qemu'
		} else {
			'/usr/share/qemu'
		}
	}
	temp_root := os.getenv_opt('VINIX_VM_TEST_TMPDIR') or { '/tmp' }
	root := os.join_path(temp_root, 'vinix-vm-test-${os.getpid()}')
	devcore.fresh_directory(root)!
	defer { os.rmdir_all(root) or {} }
	os.write_file(root + '/raw.img', '\x00'.repeat(1024 * 1024))!
	config := Config{
		architecture:  'aarch64'
		memory_mib:    128
		cpus:          2
		start_paused:  true
		guest_agent:   true
		qemu:          pin(qemu)!
		qemu_img:      pin(image_tool)!
		disk:          pin(root + '/raw.img')!
		firmware_code: pin(firmware_dir + '/edk2-aarch64-code.fd')!
		firmware_vars: pin(firmware_dir + '/edk2-arm-vars.fd')!
	}
	state := root + '/vm'
	initialise(json2.encode(config), state)!
	initialise(json2.encode(config), root + '/other')!
	assert (os.stat(state)!.mode & 0o077) == 0
	// Compile the real entry point so the run lock is held by another process.
	build_result := sourcecommand.capture([@VEXE, '-enable-globals', '-gc', 'none', '-cc', 'cc',
		'-o', root + '/vinix-vm', os.dir(os.dir(@FILE)) + '/vm.v'], os.environ(), 120, 65536, unsafe { nil })!
	assert build_result.status == 0, build_result.stderr
	mut owner := os.new_process(root + '/vinix-vm')
	owner.set_args(['start', state])
	owner.set_redirect_stdio()
	owner.run()
	defer {
		control('stop', state) or {}
		owner.wait()
		owner.close()
	}
	wait_for_lifecycle_vm(state, mut owner)!
	assert !control('status', state)!.as_map()['running']!.bool()
	assert os.lstat(state + '/agent.sock')!.get_filetype() == .socket
	control('resume', state)!
	assert control('status', state)!.as_map()['running']!.bool()
	control('pause', state)!
	assert !control('status', state)!.as_map()['running']!.bool()
	for command in [['start', state], ['snapshot-create', state, 'live'], ['snapshot-recover',
		state]] {
		refused := sourcecommand.capture([root + '/vinix-vm', ...command], os.environ(), 10, 4096, unsafe { nil })!
		assert refused.status != 0 && refused.stderr.contains('running'), refused.stderr
	}
	control('stop', state)!
	owner.wait()
	assert owner.code == 0, owner.stdout_read() + owner.stderr_read()
	check_orphaned_vm(root + '/vinix-vm', state, image_tool)!
	snapshot('snapshot-create', state, 'baseline')!
	baseline_vars := devcore.file_hash(state + '/vars.fd')!
	write := sourcecommand.capture([io_tool, '-f', 'qcow2', '-c', 'write -P 0x56 0 4096',
		state + '/disk.qcow2'], os.environ(), 10, 4096, unsafe { nil })!
	assert write.status == 0, write.stderr
	os.write_file(state + '/vars.fd', 'changed-vars')!
	snapshot('snapshot-restore', state, 'baseline')!
	assert devcore.file_hash(state + '/vars.fd')! == baseline_vars
	assert devcore.file_hash(root + '/other/vars.fd')! == config.firmware_vars.sha256
	converted := sourcecommand.capture([image_tool, 'convert', '-f', 'qcow2', '-O', 'raw',
		state + '/disk.qcow2', root + '/restored.raw'], os.environ(), 10, 4096, unsafe { nil })!
	assert converted.status == 0, converted.stderr
	assert os.read_bytes(root + '/restored.raw')![..4096].all(it == 0)
	snapshot('snapshot-delete', state, 'baseline')!
	assert !os.exists(state + '/snapshots/baseline.json')
	os.write_file(state + '/snapshot.pending.json', '{}')!
	start(state) or {
		assert err.msg().contains('incomplete')
		return
	}
	assert false
}
