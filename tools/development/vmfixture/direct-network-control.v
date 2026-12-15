// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import devcore
import json2
import net
import os
import sourcecommand
import time
import tools.development.vmfixture.guestsetup
import tools.development.vmfixture.serialtransport
import vmcore

fn pin(path string) !devcore.Pin {
	return devcore.Pin{path, devcore.file_hash(path)!}
}

fn control_port() !int {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0', net.ListenOptions{})!
	defer { listener.close() or {} }
	return int(listener.addr()!.port()!)
}

fn ssh(port int, hosts string, identity string, trace string) !sourcecommand.Output {
	argv := ['ssh', '-n', '-vv', '-E', trace, '-F', '/dev/null', '-o', 'BatchMode=yes', '-o',
		'IdentitiesOnly=yes', '-o', 'IdentityAgent=none', '-o', 'StrictHostKeyChecking=yes',
		'-o', 'GlobalKnownHostsFile=/dev/null', '-o', 'UserKnownHostsFile=${hosts}', '-o',
		'ConnectTimeout=10', '-p', port.str()]
	key := if identity == '' { ['-o', 'IdentityFile=none'] } else { ['-i', identity] }
	return sourcecommand.capture([...argv, ...key, 'vmcheck@127.0.0.1',
		guestsetup.direct_network_readback], os.environ(), 15, 65536, unsafe { nil })!
}

fn wait_ready(mut owner os.Process, state string) ! {
	deadline := time.sys_mono_now() + u64(180 * time.second)
	for owner.is_alive() && time.sys_mono_now() < deadline {
		log := os.read_file(state + '/serial.log') or { '' }
		if log.contains(guestsetup.direct_agent_ready) { return }
		if log.contains('VINIX_NATIVE_FAILED') { break }
		time.sleep(100 * time.millisecond)
	}
	return error('direct guest did not report readiness in ${state}/serial.log')
}

fn check_boot(cli string, config vmcore.Config, root string, state string, key string, evidence string, marker string) ! {
	os.mkdir(evidence, mode: 0o700)!
	mut owner := os.new_process(cli)
	owner.set_args(['start', state])
	owner.run()
	defer {
		if owner.is_alive() { owner.signal_term() }
		owner.wait()
		owner.close()
	}
	wait_ready(mut owner, state)!
	mut replies := map[string]string{}
	for action in guestsetup.direct_queries {
		reply := vmcore.guest(action, state)!
		replies[action] = reply
		os.write_file(evidence + '/${action}.json', reply)!
	}
	guestsetup.check_direct_network(replies, true)!
	denied := ssh(config.ssh_port, root + '/known-hosts', '', evidence + '/no-key.trace')!
	if denied.status != 255 || !os.read_file(evidence + '/no-key.trace')!.contains('Permission denied (publickey)') {
		return error('no-key SSH verdict differed. See ${evidence}/no-key.trace')
	}
	signed := ssh(config.ssh_port, root + '/known-hosts', key, evidence + '/signed.trace')!
	if signed.status != 0 || signed.stdout != guestsetup.direct_network_proof {
		return error('signed SSH verdict differed. See ${evidence}/signed.trace')
	}
	os.write_file(evidence + '/readback.txt', signed.stdout)!
	wrong := ssh(config.ssh_port, root + '/wrong-hosts', key, evidence + '/wrong-host.trace')!
	wrong_log := os.read_file(evidence + '/wrong-host.trace')!
	if wrong.status != 255 || !wrong_log.contains('REMOTE HOST IDENTIFICATION HAS CHANGED')
		|| !wrong_log.contains('Host key verification failed') {
		return error('wrong-host SSH verdict differed. See ${evidence}/wrong-host.trace')
	}
	mut serial := serialtransport.connect(state + '/serial.sock')!
	serial.write_string(guestsetup.direct_poweroff) or {
		serial.close() or {}
		return err
	}
	serial.close()!
	deadline := time.sys_mono_now() + u64(30 * time.second)
	for owner.is_alive() && time.sys_mono_now() < deadline { time.sleep(100 * time.millisecond) }
	if owner.is_alive() { return error('direct guest did not power off') }
	owner.wait()
	if owner.code != 0 { return error('VM manager stopped with code ${owner.code}') }
	log := os.read_file(state + '/serial.log')!
	// Clear the previous boot's readiness marker before launching QEMU again.
	os.rename(state + '/serial.log', evidence + '/serial.log')!
	if !log.contains('Accepted publickey for vmcheck') || !log.contains('VINIX_NATIVE_${marker}') {
		return error('server trace or disk verdict missing from ${evidence}/serial.log')
	}
	println('Direct network control passed ${marker}')
}

fn qualify(args []string) ! {
	if args.len != 4 {
		return error('usage: direct-network-control STAGED_ROOT ROOT_SHA256 VM_MANAGER FRESH_STATE')
	}
	stage := os.real_path(args[0])
	devcore.verify(devcore.Pin{stage, args[1]})!
	cli := os.real_path(args[2])
	out := os.abs_path(args[3])
	devcore.fresh_directory(out)!
	staged := json2.decode[vmcore.Config](os.read_file(stage + '/opt/vm.json')!, strict: true)!
	if staged.architecture != 'x86_64' || !staged.network || !staged.guest_agent
		|| staged.ssh_port != guestsetup.installed_port || !staged.serial_console {
		return error('expected the staged x86-64 direct network profile')
	}
	config := vmcore.Config{
		...staged
		qemu:          pin(os.real_path(os.find_abs_path_of_executable('qemu-system-x86_64')!))!
		qemu_img:      pin(os.real_path(os.find_abs_path_of_executable('qemu-img')!))!
		firmware_code: devcore.Pin{stage + '/opt/code.fd', staged.firmware_code.sha256}
		firmware_vars: devcore.Pin{stage + '/opt/vars.fd', staged.firmware_vars.sha256}
		linux_kernel:  devcore.Pin{stage + '/opt/linux-kernel', staged.linux_kernel.sha256}
		linux_initrd:  devcore.Pin{stage + '/opt/linux-initrd', staged.linux_initrd.sha256}
		ssh_port:      control_port()!
	}
	for local, name in {'known-hosts': 'vm-known-hosts', 'wrong-hosts': 'vm-wrong-hosts'} {
		old_host := '[127.0.0.1]:${guestsetup.installed_port} '
		known := os.read_file(stage + '/opt/' + name)!
		if !known.starts_with(old_host) { return error('expected a loopback host key pin') }
		os.write_file(out + '/' + local, '[127.0.0.1]:${config.ssh_port} ' + known[old_host.len..])!
	}
	state := out + '/vm'
	key := stage + '/opt/vm-client'
	text := json2.encode(config)
	os.write_file(out + '/config.json', text)!
	vmcore.initialise(text, state)!
	check_boot(cli, config, out, state, key, out + '/first', 'VM_X86_DIRECT_BOOTED')!
	check_boot(cli, config, out, state, key, out + '/second', 'VM_X86_DIRECT_PERSISTED')!
}

fn main() {
	qualify(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
