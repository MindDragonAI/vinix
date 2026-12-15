// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import devcore
import json2
import os
import qmpclient
import sourcecommand
import time
import tools.development.vmfixture.serialtransport
import vmcore

struct Fixture {
	work string
	state string
	cli string
	image string
	snapshot_timeout_seconds int = vmcore.default_execution_snapshot_timeout_seconds
	setup_timeout_seconds int = 60
	start_timeout_seconds int = 30
	boot_timeout_seconds int = 45
}

const default_memory_mib = 256
const default_vcpus = 2

fn executable(name string) !string {
	return os.real_path(os.find_abs_path_of_executable(name)!)
}

fn pin(path string) !devcore.Pin {
	return devcore.Pin{path, devcore.file_hash(path)!}
}

fn (f Fixture) capture(argv []string) !sourcecommand.Output {
	timeout := if argv[0] == f.cli && argv[1].starts_with('live-snapshot-') {
		f64(f.snapshot_timeout_seconds + 30)
	} else if argv[0] == f.image || (argv[0] == f.cli && argv[1] == 'init') {
		f64(f.setup_timeout_seconds)
	} else {
		60.0
	}
	return sourcecommand.capture(argv, os.environ(), timeout, 1024 * 1024, unsafe { nil })
}

fn (f Fixture) checked(argv []string, name string) !string {
	result := f.capture(argv) or { return error('${name}: ${err}') }
	os.write_file(f.work + '/' + name + '.log', result.stdout + result.stderr)!
	if result.status != 0 { return error('${name} failed: ${result.stderr}${result.stdout}') }
	return result.stdout
}

fn (f Fixture) guest_inputs(architecture string, alpine devcore.Pin) !(devcore.Pin, devcore.Pin) {
	family := if architecture == 'aarch64' { 'lts' } else { 'virt' }
	kernel := f.work + '/linux-kernel'
	input_initrd := f.work + '/input-initrd'
	f.checked(['xorriso', '-osirrox', 'on', '-indev', alpine.path, '-extract',
		'/boot/vmlinuz-${family}', kernel, '-extract', '/boot/initramfs-${family}', input_initrd],
		'extract-alpine')!
	devcore.verify(alpine)!
	source := os.dir(@FILE) + '/guest.v'
	c_source := f.work + '/guest.c'
	root := f.work + '/guest'
	os.mkdir_all(root + '/modules')!
	os.mkdir_all(root + '/dev')!
	cpu := if architecture == 'aarch64' { 'arm64' } else { 'amd64' }
	f.checked([@VEXE, '-os', 'linux', '-arch', cpu, '-gc', 'none', '-d', 'no_backtrace',
		'-d', 'no_segfault_handler', '-o', c_source, source], 'generate-guest')!
	f.checked(['${architecture}-linux-musl-gcc', '-D_GNU_SOURCE', '-w', '-O1', '-static',
		'-o', root + '/init', c_source, '-lm', '-lpthread'], 'link-guest')!
	listing := f.checked(['bsdtar', '-tf', input_initrd], 'list-alpine-modules')!.split_into_lines()
	module_names := if architecture == 'aarch64' {
		['virtio', 'virtio_ring', 'virtio_mmio', 'virtio_blk']
	} else {
		['virtio_blk']
	}
	mut entries := []string{}
	for name in module_names {
		matches := listing.filter(it.ends_with('/${name}.ko'))
		if matches.len != 1 { return error('expected one ${name} module in the Alpine initramfs') }
		entries << matches[0]
	}
	f.checked(['bsdtar', '-xf', input_initrd, '-C', root + '/modules', '--strip-components', '6',
		...entries], 'extract-drivers')!
	for name in module_names {
		if !os.is_file(root + '/modules/${name}.ko') { return error('missing extracted driver ${name}') }
	}
	initrd := f.work + '/linux-initrd'
	f.checked(['bsdtar', '--format=newc', '--uid=0', '--gid=0', '-czf', initrd, '-C', root,
		'init', 'modules', 'dev'], 'pack-initrd')!
	return pin(kernel)!, pin(initrd)!
}

fn (f Fixture) start() !&os.Process {
	layout := f.state + '/live-launch.json'
	previous := os.read_file(layout) or { '' }
	mut child := os.new_process(f.cli)
	child.set_args(['start', f.state])
	child.set_redirect_stdio()
	child.run()
	deadline := time.sys_mono_now() + u64(f.start_timeout_seconds) * u64(time.second)
	for child.is_alive() && time.sys_mono_now() < deadline {
		current := os.read_file(layout) or { '' }
		if current != '' && current != previous { return child }
		time.sleep(25 * time.millisecond)
	}
	f.cleanup(mut child)
	return error('managed execution VM did not start; see ${f.state}/qemu.log')
}

fn (f Fixture) cleanup(mut child os.Process) {
	if child.is_alive() {
		vmcore.control('stop', f.state) or {}
		deadline := time.sys_mono_now() + u64(5 * time.second)
		for child.is_alive() && time.sys_mono_now() < deadline { time.sleep(25 * time.millisecond) }
		if child.is_alive() { child.signal_kill() }
	}
	child.wait()
	child.close()
}

fn (f Fixture) await_console(message string, offset int, timeout_seconds int) ! {
	deadline := time.sys_mono_now() + u64(timeout_seconds) * u64(time.second)
	for time.sys_mono_now() < deadline {
		log := os.read_file(f.state + '/serial.log') or { '' }
		latest := if log.len >= offset { log[offset..] } else { '' }
		if latest.contains(message) { return }
		if latest.contains('EXECUTION-GUEST ERROR') { return error(latest) }
		time.sleep(100 * time.millisecond)
	}
	return error('console did not report ${message}; see ${f.state}/serial.log')
}

fn (f Fixture) command(request string, response string) ! {
	offset := int(os.file_size(f.state + '/serial.log'))
	mut serial := serialtransport.connect(f.state + '/serial.sock')!
	defer { serial.close() or {} }
	serial.write_string(request + '\n')!
	f.await_console(response, offset, 45)!
}

fn (f Fixture) control(action string, phase string) !json2.Any {
	started := time.sys_mono_now()
	result := vmcore.control(action, f.state) or {
		failure := err.msg()
		f.record_operation('${phase}: ${action}', started, failure) or {}
		if action == 'resume' {
			// A failed reply can leave the VM running. Observe the resulting
			// state without sending a second mutation.
			observed := vmcore.control('status', f.state) or {
				return error('${phase}: ${action}: ${failure}; status unavailable: ${err}')
			}
			return error('${phase}: ${action}: ${failure}; QEMU state ${observed}')
		}
		return error('${phase}: ${action}: ${failure}')
	}
	f.record_operation('${phase}: ${action}', started, result.str())!
	return result
}

fn (f Fixture) record_operation(label string, started u64, outcome string) ! {
	mut record := os.open_append(f.work + '/operations.log')!
	defer { record.close() }
	elapsed_ms := (time.sys_mono_now() - started) / u64(time.millisecond)
	record.writeln('${label}: ${elapsed_ms} ms ${outcome}')!
}

fn (f Fixture) checkpoint(action string, name string) ! {
	started := time.sys_mono_now()
	f.checked([f.cli, 'live-snapshot-${action}', f.state, name], 'checkpoint-${action}')!
	f.record_operation('${action} ${name}', started, 'completed')!
	if f.control('status', '${action} ${name}')!.as_map()['running']!.bool() {
		return error('execution snapshot operation resumed the VM')
	}
}

fn (f Fixture) cold_firmware_snapshot() ! {
	vars := f.state + '/vars.qcow2'
	baseline := f.work + '/saved-firmware.raw'
	f.checked([f.image, 'convert', '-f', 'qcow2', '-l', 'snapshot.name=baseline', '-O', 'raw',
		vars, baseline], 'extract-saved-firmware')!
	offset := int(os.file_size(baseline)) - 512
	mut file := os.open(baseline)!
	defer { file.close() }
	file.seek(offset, .start)!
	mut sector := []u8{len: 512}
	if file.read(mut sector)! != 512 { return error('cannot read saved firmware sector') }
	pattern := sector[0] ^ 0xff
	if io := executable('qemu-io') {
		f.checked([io, '-f', 'qcow2', '-c', 'write -P ${pattern} ${offset} 512', vars], 'change-firmware')!
		f.checked([io, '-f', 'qcow2', '-c', 'read -P ${pattern} ${offset} 512', vars], 'verify-changed-firmware')!
	} else {
		// The signed native QEMU tools bundle supplies qemu-img.
		f.checked([f.image, 'bench', '-q', '-w', '-c', '1', '-d', '1', '-f', 'qcow2',
			'-o', offset.str(), '-s', '512', '--pattern=${pattern}', '--flush-interval=1', vars], 'change-firmware')!
		sector_path := f.work + '/changed-sector.raw'
		block := offset / 512
		f.checked([f.image, 'dd', '-f', 'qcow2', 'if=${vars}', 'of=${sector_path}', 'bs=512',
			'skip=${block}', 'count=${block + 1}'], 'verify-changed-firmware')!
		data := os.read_bytes(sector_path)!
		if data.len != 512 || !data.all(it == pattern) { return error('firmware sector did not change') }
	}
}

fn (f Fixture) recover_save() ! {
	launch := json2.decode[map[string]string](os.read_file(f.state + '/live-launch.json')!)!
	pending := f.state + '/live-snapshot.pending.json'
	receipt := f.state + '/snapshots/recovered.live.json'
	// Leave the same journal and QMP job a manager could leave after sending
	// snapshot-save and losing its connection before publication.
	os.write_file(pending, json2.encode({
		'action': json2.Any('live-snapshot-create')
		'socket': json2.Any(launch['socket']!)
		'snapshot': json2.Any({'name': json2.Any('recovered'), 'layout': json2.Any(launch['layout']!)})
	}))!
	started := time.sys_mono_now()
	mut monitor := qmpclient.connect_checked(f.state + '/qmp.sock',
		started + u64(f.snapshot_timeout_seconds) * u64(time.second), unsafe { nil }) or {
		return error('interrupted save monitor handshake: ${err}')
	}
	defer { monitor.close() }
	f.record_operation('interrupted save monitor handshake', started, 'connected')!
	monitor.request('snapshot-save', {
		'job-id': json2.Any('vinix-execution-snapshot')
		'tag': json2.Any('recovered')
		'vmstate': json2.Any('vinix-disk')
		'devices': json2.Any([json2.Any('vinix-disk'), json2.Any('vinix-vars')])
	}) or { return error('interrupted save submit: ${err}') }
	monitor.close()
	f.record_operation('interrupted save submit', started, 'disconnected after acceptance')!
	refused := f.capture([f.cli, 'resume', f.state])!
	if refused.status == 0 || !refused.stderr.contains('incomplete execution snapshot') {
		return error('resume was accepted before execution snapshot recovery: ${refused.stderr}')
	}
	recovery_started := time.sys_mono_now()
	f.checked([f.cli, 'live-snapshot-recover', f.state], 'recover-save')!
	f.record_operation('interrupted save recovery', recovery_started, 'completed')!
	monitor = qmpclient.connect_checked(f.state + '/qmp.sock',
		time.sys_mono_now() + u64(f.snapshot_timeout_seconds) * u64(time.second), unsafe { nil }) or {
		return error('interrupted save result monitor handshake: ${err}')
	}
	if os.exists(pending) || !os.is_file(receipt)
		|| monitor.request('query-jobs', {})!.as_array().len != 0 {
		return error('recovery did not publish the saved pair and retire its job')
	}
	monitor.close()
	f.checkpoint('delete', 'recovered')!
}

fn (f Fixture) replay() ! {
	mut first := f.start()!
	defer { f.cleanup(mut first) }
	f.control('resume', 'first boot')!
	boot_started := time.sys_mono_now()
	f.await_console('EXECUTION-GUEST READY', 0, f.boot_timeout_seconds)!
	f.record_operation('first guest boot', boot_started, 'ready')!
	f.command('first', 'EXECUTION-GUEST SAVED')!
	f.checkpoint('create', 'baseline')!
	mut refused := f.capture([f.cli, 'live-snapshot-create', f.state, 'baseline'])!
	if refused.status == 0 || !refused.stderr.contains('already exists') {
		return error('duplicate checkpoint was accepted: ${refused.stderr}')
	}
	refused = f.capture([f.cli, 'snapshot-create', f.state, 'offline'])!
	if refused.status == 0 || !refused.stderr.contains('live-snapshot') {
		return error('offline snapshot was accepted on execution storage: ${refused.stderr}')
	}
	f.control('resume', 'change checkpoint values')!
	f.command('second', 'EXECUTION-GUEST CHANGED')!
	f.command('report', 'EXECUTION-GUEST REPORT changed-memory 34')!
	f.checkpoint('restore', 'baseline')!
	f.control('resume', 'live rollback')!
	f.command('report', 'EXECUTION-GUEST REPORT saved-memory 17')!
	os.cp(f.state + '/serial.log', f.work + '/live-console.log')!
	f.control('stop', 'live rollback')!
	first.wait()
	if first.code != 0 { return error('first managed QEMU process failed') }
	f.cold_firmware_snapshot()!

	mut second := f.start()!
	defer { f.cleanup(mut second) }
	// A fresh -S process loads the checkpoint without running firmware first.
	f.checkpoint('restore', 'baseline')!
	f.control('resume', 'cold rollback')!
	f.command('report', 'EXECUTION-GUEST REPORT saved-memory 17')!
	f.checkpoint('delete', 'baseline')!
	f.recover_save()!
	os.cp(f.state + '/serial.log', f.work + '/cold-console.log')!
	f.control('stop', 'cold rollback')!
	second.wait()
	if second.code != 0 { return error('second managed QEMU process failed') }
	vars := f.state + '/vars.qcow2'
	current := f.work + '/restored-firmware.raw'
	f.checked([f.image, 'convert', '-f', 'qcow2', '-O', 'raw', vars, current], 'convert-restored-firmware')!
	if devcore.file_hash(current)! != devcore.file_hash(f.work + '/saved-firmware.raw')! {
		return error('restored firmware differs from its checkpoint')
	}
	for name in ['disk', 'vars'] {
		f.checked([f.image, 'check', '-f', 'qcow2', f.state + '/${name}.qcow2'], 'check-${name}')!
		info := f.checked([f.image, 'info', '--output=json', f.state + '/${name}.qcow2'], 'inspect-${name}')!
		if info.contains('"baseline"') { return error('checkpoint remains in ${name}') }
	}
	if os.exists(f.state + '/snapshots/baseline.live.json') || os.exists(f.state + '/live-snapshot.pending.json') {
		return error('execution snapshot state was not retired')
	}
}

fn run() ! {
	if os.args.len > 1 && os.args[1] in ['--stage-arm64', '--stage-x86-64'] {
		if os.args.len !in [4, 6, 8] {
			return error('usage: --stage-arm64|--stage-x86-64 NATIVE_ROOT HOST_RUN [MEMORY_MIB VCPUS [SNAPSHOT_SECONDS RESUME_SECONDS]]')
		}
		architecture := if os.args[1] == '--stage-arm64' { 'aarch64' } else { 'x86_64' }
		memory := if os.args.len >= 6 { stage_integer(os.args[4], 'memory_mib', 64, 65536)! } else { default_memory_mib }
		cpus := if os.args.len >= 6 { stage_integer(os.args[5], 'cpus', 1, 64)! } else { default_vcpus }
		mut snapshot_seconds := ?int(none)
		mut resume_seconds := ?int(none)
		if os.args.len == 8 {
			snapshot_seconds = stage_integer(os.args[6], 'execution_snapshot_timeout_seconds', 1,
				vmcore.max_execution_snapshot_timeout_seconds)!
			resume_seconds = stage_integer(os.args[7], 'execution_resume_timeout_seconds', 1,
				vmcore.max_execution_resume_timeout_seconds)!
		}
		stage_native(architecture, os.real_path(os.args[2]), os.real_path(os.args[3]), memory, cpus,
			snapshot_seconds, resume_seconds)!
		return
	}
	if os.args.len == 4 && os.args[1] == '--prepared' {
		text := os.read_file(os.args[2])!
		config := json2.decode[vmcore.Config](text, strict: true)!
		devcore.fresh_directory(os.args[3])!
		work := os.real_path(os.args[3])
		fixture := Fixture{work: work, state: work + '/vm', cli: '/usr/bin/vinix-vm',
			image: config.qemu_img.path, snapshot_timeout_seconds: config.execution_snapshot_timeout(),
			setup_timeout_seconds: if config.architecture == 'x86_64' { 300 } else { 60 },
			start_timeout_seconds: if config.architecture == 'x86_64' { 300 } else { 30 },
			boot_timeout_seconds: if config.architecture == 'x86_64' { 1800 } else { 45 }}
		fixture.checked([fixture.cli, 'init', os.args[2], fixture.state], 'initialise')!
		fixture.replay()!
		println('EXECUTION SNAPSHOT PASS ${config.architecture}: live and cold RAM restore, guest disk restore, exact firmware rollback and QMP job recovery')
		return
	}
	if os.args.len != 5 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('usage: run.v aarch64|x86_64 ALPINE_ISO SHA256 FRESH_RUN_DIR')
	}
	architecture := os.args[1]
	alpine := devcore.Pin{os.real_path(os.args[2]), os.args[3]}
	devcore.verify(alpine)!
	devcore.fresh_directory(os.args[4])!
	work := os.real_path(os.args[4])
	f := Fixture{work: work, state: work + '/vm', cli: work + '/vinix-vm', image: executable('qemu-img')!}
	kernel, initrd := f.guest_inputs(architecture, alpine)!
	repo := os.real_path(os.dir(@FILE) + '/../../..')
	f.checked([@VEXE, '-enable-globals', '-gc', 'none', '-cc', 'cc', '-o', f.cli,
		repo + '/tools/development/vm.v'], 'build-manager')!
	qemu := executable('qemu-system-${architecture}')!
	firmware := os.getenv_opt('VINIX_VM_TEST_FIRMWARE') or {
		if os.is_dir('/opt/homebrew/share/qemu') { '/opt/homebrew/share/qemu' } else { '/usr/share/qemu' }
	}
	code := if architecture == 'aarch64' { 'aarch64' } else { 'x86_64' }
	vars := if architecture == 'aarch64' { 'arm' } else { 'i386' }
	console := if architecture == 'aarch64' { 'ttyAMA0' } else { 'ttyS0' }
	config := vmcore.Config{
		architecture: architecture
		memory_mib: default_memory_mib
		cpus: default_vcpus
		qemu: pin(qemu)!
		qemu_img: pin(f.image)!
		disk_size_mib: 64
		linux_kernel: kernel
		linux_initrd: initrd
		linux_cmdline: 'rdinit=/init console=${console},115200n8 loglevel=2'
		firmware_code: pin(firmware + '/edk2-${code}-code.fd')!
		firmware_vars: pin(firmware + '/edk2-${vars}-vars.fd')!
		serial_console: true
		start_paused: true
		execution_snapshots: true
	}
	os.write_file(work + '/config.json', json2.encode(config, prettify: true) + '\n')!
	f.checked([f.cli, 'init', work + '/config.json', f.state], 'initialise')!
	f.replay()!
	println('EXECUTION SNAPSHOT PASS ${architecture}: live and cold RAM restore, guest disk restore, exact firmware rollback and QMP job recovery')
}

fn stage_integer(text string, name string, minimum int, maximum int) !int {
	value := text.int()
	if text != value.str() || value < minimum || value > maximum {
		return error('${name} must be an integer from ${minimum} to ${maximum}')
	}
	return value
}

fn stage_native(architecture string, root string, host_run string, memory int, cpus int, snapshot_seconds ?int, resume_seconds ?int) ! {
	pinned := json2.decode[vmcore.Config](os.read_file(root + '/opt/vm.json')!, strict: true)!
	if pinned.architecture != architecture || pinned.qemu.path != '/opt/qemu/qemu-system-${architecture}' {
		return error('stage requires the qualified signed ${architecture} QEMU root')
	}
	for input in [pinned.qemu, pinned.qemu_img, pinned.firmware_code, pinned.firmware_vars] {
		devcore.verify(devcore.Pin{root + input.path, input.sha256})!
	}
	host := json2.decode[vmcore.Config](os.read_file(host_run + '/config.json')!, strict: true)!
	if host.architecture != architecture {
		return error('the completed host run must use ${architecture}')
	}
	mut boot := []devcore.Pin{}
	for index, input in [host.linux_kernel, host.linux_initrd] {
		name := ['linux-kernel', 'linux-initrd'][index]
		target := devcore.Pin{'/opt/execution-${name}', input.sha256}
		source := devcore.Pin{host_run + '/' + name, input.sha256}
		devcore.verify(source)!
		os.cp(source.path, root + target.path)!
		devcore.verify(devcore.Pin{root + target.path, target.sha256})!
		boot << target
	}
	console := if architecture == 'aarch64' {
		'rdinit=/init console=ttyAMA0,115200n8 loglevel=2'
	} else {
		'rdinit=/init console=ttyS0,115200n8 earlycon=uart8250,io,0x3f8,115200n8 nokaslr loglevel=4'
	}
	config := vmcore.Config{
		architecture: architecture
		memory_mib: memory
		cpus: cpus
		qemu: pinned.qemu
		qemu_img: pinned.qemu_img
		disk_size_mib: 64
		firmware_code: pinned.firmware_code
		firmware_vars: pinned.firmware_vars
		jit: true
		linux_kernel: boot[0]
		linux_initrd: boot[1]
		linux_cmdline: console
		serial_console: true
		start_paused: true
		execution_snapshots: true
		execution_snapshot_timeout_seconds: snapshot_seconds
		execution_resume_timeout_seconds: resume_seconds
	}
	os.write_file(root + '/opt/execution.json', json2.encode(config, prettify: true) + '\n')!
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
