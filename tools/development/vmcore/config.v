// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module vmcore

import devcore
import json2
import os
import os.filelock

const default_control_timeout_seconds = 5
const default_shutdown_timeout_seconds = 30
const max_shutdown_timeout_seconds = 3600
pub const default_execution_snapshot_timeout_seconds = 120
pub const max_execution_snapshot_timeout_seconds = 3600
pub const max_execution_resume_timeout_seconds = 120

pub struct Config {
pub:
	schema        int = 1
	architecture  string
	accelerator   string = 'tcg'
	memory_mib    int    = 2048
	cpus          int    = 2
	qemu          devcore.Pin
	qemu_img      devcore.Pin
	disk          devcore.Pin
	disk_size_mib int
	disk_bus      string = 'virtio'
	installer_iso devcore.Pin
	installer_bus string = 'virtio-scsi'
	linux_kernel  devcore.Pin
	linux_initrd  devcore.Pin
	linux_cmdline string
	firmware_code devcore.Pin
	firmware_vars devcore.Pin
	// TCG's executable mappings require an explicitly authorized JIT policy
	// in the installed system. The manager never grants or changes that policy.
	jit              bool
	network          bool
	ssh_port         int
	shared_directory string
	guest_agent      bool
	guest_agent_timeout_seconds int = 5
	serial_console   bool
	disable_vga      bool @[omitempty]
	start_paused     bool
	shutdown_timeout_seconds ?int
	execution_snapshots bool
	execution_snapshot_timeout_seconds ?int
	execution_resume_timeout_seconds ?int
}

fn (config Config) shutdown_timeout() int {
	return config.shutdown_timeout_seconds or { default_shutdown_timeout_seconds }
}

pub fn (config Config) execution_snapshot_timeout() int {
	return config.execution_snapshot_timeout_seconds or { default_execution_snapshot_timeout_seconds }
}

pub fn (config Config) execution_resume_timeout() int {
	return config.execution_resume_timeout_seconds or { default_control_timeout_seconds }
}

pub fn validate(config Config) ! {
	validate_settings(config)!
	has_raw_disk := config.disk.path != '' || config.disk.sha256 != ''
	has_blank_disk := config.disk_size_mib != 0
	if has_raw_disk == has_blank_disk
		|| (has_blank_disk && (config.disk_size_mib < 64 || config.disk_size_mib > 4194304)) {
		return error('configure either a raw disk pin or a blank disk of 64 to 4194304 MiB')
	}
	mut pins := [config.qemu, config.qemu_img, config.firmware_code, config.firmware_vars]
	if config.disk_size_mib == 0 { pins << config.disk }
	for pin in pins {
		devcore.verify(pin)!
		option_path(pin.path)!
	}
	for pin in [config.installer_iso, config.linux_kernel, config.linux_initrd] {
		if pin.path != '' { verify_boot_file(pin)! }
	}
	if !os.is_executable(config.qemu.path) || !os.is_executable(config.qemu_img.path) {
		return error('QEMU and qemu-img must be executable')
	}
}

fn verify_boot_file(pin devcore.Pin) ! {
	option_path(pin.path)!
	if os.lstat(pin.path)!.get_filetype() != .regular {
		return error('VM boot input must be a regular file: ${pin.path}')
	}
	devcore.verify(pin)!
}

fn validate_settings(config Config) ! {
	if config.schema != 1 || config.architecture !in ['x86_64', 'aarch64']
		|| config.accelerator !in ['tcg', 'kvm', 'hvf'] || config.memory_mib < 64
		|| config.memory_mib > 65536 || config.cpus < 1 || config.cpus > 64
		|| config.ssh_port < 0 || config.ssh_port > 65535 || config.ssh_port != 0 && !config.network
		|| config.jit && config.accelerator != 'tcg' {
		return error('invalid VM configuration')
	}
	if config.guest_agent_timeout_seconds < 1 || config.guest_agent_timeout_seconds > 120 {
		return error('guest_agent_timeout_seconds must be between 1 and 120')
	}
	if config.shutdown_timeout() < 1 || config.shutdown_timeout() > max_shutdown_timeout_seconds {
		return error('shutdown_timeout_seconds must be between 1 and ${max_shutdown_timeout_seconds}')
	}
	if config.disable_vga && (config.architecture != 'x86_64' || !config.serial_console) {
		return error('disable_vga requires x86_64 with serial_console enabled')
	}
	if config.disk_bus != 'virtio' && (config.disk_bus != 'sata' || config.architecture != 'x86_64') {
		return error('disk bus must be virtio or x86_64 SATA')
	}
	if config.installer_bus != 'virtio-scsi'
		&& (config.installer_bus != 'sata' || config.architecture != 'x86_64') {
		return error('installer bus must be virtio-scsi or x86_64 SATA')
	}
	if (config.installer_iso.path == '') != (config.installer_iso.sha256 == '') {
		return error('configure an installer ISO with both a path and SHA-256')
	}
	for pin in [config.linux_kernel, config.linux_initrd] {
		if (pin.path == '') != (pin.sha256 == '') {
			return error('configure each Linux boot file with both a path and SHA-256')
		}
	}
	if config.linux_kernel.path == '' && (config.linux_initrd.path != '' || config.linux_cmdline != '') {
		return error('Linux initramfs and command line require a kernel')
	}
	if config.linux_kernel.path != '' && config.installer_iso.path != '' {
		return error('configure one boot method using an installer ISO or a Linux kernel')
	}
	if config.linux_cmdline.contains('\x00') || config.linux_cmdline.contains('\n') {
		return error('Linux command line must contain no NUL or newline')
	}
	if config.shared_directory != '' {
		option_path(config.shared_directory)!
		if !os.is_dir(config.shared_directory) { return error('shared directory is missing') }
	}
	if config.execution_snapshots && (config.network || config.shared_directory != '') {
		return error('execution snapshots require a VM without networking or host shares')
	}
	if !config.execution_snapshots && (config.execution_snapshot_timeout_seconds != none
		|| config.execution_resume_timeout_seconds != none) {
		return error('execution snapshot and resume timeout settings require execution_snapshots')
	}
	if config.execution_snapshot_timeout() < 1
		|| config.execution_snapshot_timeout() > max_execution_snapshot_timeout_seconds {
		return error('execution_snapshot_timeout_seconds must be between 1 and ${max_execution_snapshot_timeout_seconds}')
	}
	if config.execution_resume_timeout() < 1
		|| config.execution_resume_timeout() > max_execution_resume_timeout_seconds {
		return error('execution_resume_timeout_seconds must be between 1 and ${max_execution_resume_timeout_seconds}')
	}
}

fn option_path(path string) ! {
	if !path.starts_with('/') || path.contains(',') || path.contains('\x00') || path.contains('\n') {
		return error('QEMU paths must be absolute and contain no comma, newline or NUL')
	}
}

fn state_path(path string) !string {
	devcore.private_directory(path)!
	state := os.real_path(path)
	option_path(state)!
	// Unix-domain sockets have small architecture-dependent path limits.
	if state.len > 80 { return error('VM state path is too long for Unix sockets') }
	return state
}

pub fn load(path string) !(string, Config) {
	state := state_path(path)!
	config := json2.decode[Config](os.read_file(state + '/config.json')!, strict: true)!
	validate_settings(config)!
	return state, config
}

fn lease(state string) !filelock.FileLock {
	mut guard := filelock.new_file(state + '/run.lock', mode: .exclusive)
	if !guard.try_acquire() { return error('VM is running or another operation holds its lock') }
	return guard
}

pub fn initialise(config_text string, destination string) ! {
	config := json2.decode[Config](config_text, strict: true)!
	validate(config)!
	devcore.fresh_directory(destination)!
	state := state_path(destination)!
	os.write_file(state + '/run.lock', '')!
	mut guard := lease(state)!
	defer { guard.release() }
	// Each VM owns its disk and firmware variables. No writable state is
	// shared with another VM or with the user's original image.
	copy_vm_input(config.firmware_code, state + '/code.fd', (os.stat(config.firmware_code.path)!).mode & 0o7777)!
	copy_vm_input(config.firmware_vars, state + '/vars.fd', (os.stat(config.firmware_vars.path)!).mode & 0o7777)!
	if config.execution_snapshots {
		status := devcore.run([config.qemu_img.path, 'convert', '-f', 'raw', '-O', 'qcow2',
			state + '/vars.fd', state + '/vars.qcow2'], state, devcore.environment(0), 60,
			state + '/import-vars.log')!
		if status != 0 { return error('firmware provisioning failed; see import-vars.log') }
		os.rm(state + '/vars.fd')!
	}
	if config.installer_iso.path != '' {
		copy_vm_input(config.installer_iso, state + '/installer.iso', 0o400)!
	}
	if config.linux_kernel.path != '' {
		copy_vm_input(config.linux_kernel, state + '/linux-kernel', 0o400)!
	}
	if config.linux_initrd.path != '' {
		copy_vm_input(config.linux_initrd, state + '/linux-initrd', 0o400)!
	}
	disk := state + '/disk.qcow2'
	command := if config.disk_size_mib == 0 {
		[config.qemu_img.path, 'convert', '-f', 'raw', '-O', 'qcow2', config.disk.path, disk]
	} else {
		[config.qemu_img.path, 'create', '-f', 'qcow2', disk, '${config.disk_size_mib}M']
	}
	status := devcore.run(command, state, devcore.environment(0), 3600, state + '/import.log')!
	if status != 0 { return error('disk provisioning failed; see import.log') }
	if config.disk_size_mib == 0 { devcore.verify(config.disk)! }
	for pin in [config.firmware_code, config.firmware_vars] { devcore.verify(pin)! }
	os.write_file(state + '/config.json', json2.encode(config, prettify: true) + '\n')!
	os.mkdir(state + '/snapshots', mode: 0o700)!
}

pub fn arguments(config Config, state string) ![]string {
	return boot_arguments(config, state, false)!
}

fn boot_arguments(config Config, state string, install bool) ![]string {
	vars := if config.execution_snapshots { 'vars.qcow2' } else { 'vars.fd' }
	return boot_arguments_files(config, state, install, state + '/' + vars, state + '/serial.log')!
}

fn boot_arguments_files(config Config, state string, install bool, vars string, serial_log string) ![]string {
	option_path(state)!
	disk_device := if config.disk_bus == 'sata' {
		'ide-hd,bus=ide.0'
	} else if config.architecture == 'aarch64' {
		'virtio-blk-device'
	} else {
		'virtio-blk-pci'
	}
	vars_options := if config.execution_snapshots {
		'format=qcow2,node-name=vinix-vars'
	} else {
		'format=raw'
	}
	disk_node := if config.execution_snapshots { ',node-name=vinix-disk' } else { '' }
	mut result := [config.qemu.path, '-name', 'vinix-managed', '-accel', config.accelerator, '-machine',
		if config.architecture == 'aarch64' { 'virt,gic-version=3' } else { 'q35,smm=off' }, '-cpu',
		if config.accelerator == 'tcg' { 'max' } else { 'host' }, '-m', config.memory_mib.str(),
		'-smp', config.cpus.str(), '-display', 'none', '-monitor', 'none', '-qmp',
		'unix:${state}/qmp.sock,server=on,wait=off', '-no-reboot',
		'-drive', 'if=pflash,format=raw,unit=0,readonly=on,file=${state}/code.fd', '-drive',
		'if=pflash,${vars_options},unit=1,file=${vars}', '-drive',
		'if=none,id=disk,format=qcow2,file=${state}/disk.qcow2${disk_node}', '-device',
		'${disk_device},drive=disk' + if install { ',bootindex=1' } else { '' }]
	if install {
		result << ['-drive',
			'if=none,id=installer,format=raw,media=cdrom,readonly=on,file=${state}/installer.iso']
		if config.installer_bus == 'sata' {
			result << ['-device', 'ide-cd,drive=installer,bus=ide.2,bootindex=0']
		} else {
			result << ['-device', 'virtio-scsi-pci,id=installer-scsi', '-device',
				'scsi-cd,drive=installer,bus=installer-scsi.0,bootindex=0']
		}
	}
	if config.linux_kernel.path != '' {
		result << ['-kernel', state + '/linux-kernel']
		if config.linux_initrd.path != '' { result << ['-initrd', state + '/linux-initrd'] }
		if config.linux_cmdline != '' { result << ['-append', config.linux_cmdline] }
	}
	if config.serial_console {
		result << ['-chardev',
			'socket,id=serial,path=${state}/serial.sock,server=on,wait=off,logfile=${serial_log}',
			'-serial', 'chardev:serial']
	} else {
		result << ['-serial', 'file:${serial_log}']
	}
	if config.disable_vga { result << ['-vga', 'none'] }
	if config.architecture == 'aarch64' { result << ['-device', 'ramfb'] }
	if config.start_paused { result << '-S' }
	if config.network {
		forward := if config.ssh_port == 0 {
			''
		} else {
			',hostfwd=tcp:127.0.0.1:${config.ssh_port}-:22'
		}
		result << ['-netdev', 'user,id=net' + forward, '-device',
			if config.architecture == 'aarch64' {
				'virtio-net-device,netdev=net'
			} else {
				'e1000,netdev=net'
			}]
	} else {
		result << ['-nic', 'none']
	}
	if config.shared_directory != '' {
		option_path(config.shared_directory)!
		result << ['-fsdev',
			'local,id=share,path=${config.shared_directory},security_model=none,readonly=on', '-device',
			if config.architecture == 'aarch64' {
				'virtio-9p-device,fsdev=share,mount_tag=vinix-share'
			} else {
				'virtio-9p-pci,fsdev=share,mount_tag=vinix-share'
			}]
	}
	if config.guest_agent {
		result << ['-chardev', 'socket,id=agent,path=${state}/agent.sock,server=on,wait=off', '-device',
			if config.architecture == 'aarch64' {
				'virtio-serial-device'
			} else {
				'virtio-serial-pci'
			}, '-device', 'virtserialport,chardev=agent,name=org.qemu.guest_agent.0']
	}
	return result
}
