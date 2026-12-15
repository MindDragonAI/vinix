// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import crypto.rand
import crypto.sha256
import hwhost
import json2
import os
import time
import tools.development.devcore
import tools.development.jobcore
import tools.sourcecommand

const home = '/home/remote-ci'
const sdk = '/opt/ci-sdk'
const account_proof = 'uid=1000 gid=1000 credentials=absent\n'
const result_text = 'Vinix remote CI: 42\n'
const build_timeout = 900
const job_timeout = 1200
const project_source = 'package main

import "os"

func double(n int) int {
	result := make(chan int)
	go func() { result <- 2 * n }()
	return <-result
}

func main() {
	if double(21) != 42 { os.Exit(2) }
	if err := os.WriteFile("result.txt", []byte("Vinix remote CI: 42\\n"), 0600); err != nil {
		panic(err)
	}
}
'
const project_test = 'package main

import "testing"

func TestDouble(t *testing.T) {
	for input, want := range map[int]int{-9: -18, 0: 0, 21: 42} {
		if got := double(input); got != want {
			t.Errorf("double(%d) = %d, want %d", input, got, want)
		}
	}
}
'

struct ToolsStage {
	architecture string
	complete bool
	binaries map[string]string
}

struct GoStage {
	architecture string
	complete bool
	sdk_sha256 string
}

struct Client {
	state string
	port int
	token string
}

fn (client Client) capture(argv []string, input string, timeout int) !sourcecommand.Output {
	env := {
		'PATH': os.getenv('PATH')
		'HOME': client.state
		'LC_ALL': 'C'
		'GIT_CONFIG_NOSYSTEM': '1'
		'GIT_CONFIG_GLOBAL': '/dev/null'
	}
	result := if input == '' {
		sourcecommand.capture(argv, env, timeout, 64 * 1024, hwhost.interrupted)!
	} else {
		mut file := os.open(input)!
		defer { file.close() }
		sourcecommand.capture_input(argv, env, file.fd, timeout, 64 * 1024)!
	}
	if result.stdout.contains(client.token) || result.stderr.contains(client.token) {
		return error('a CI credential escaped into command output')
	}
	mut log := os.open_append(client.state + '/commands.log')!
	defer { log.close() }
	log.writeln('${argv.join(" ")} [${result.status}]\n${result.stdout}${result.stderr}')!
	return result
}

fn success(result sourcecommand.Output) !string {
	if result.status != 0 { return error('command failed (${result.status}): ${result.stdout}${result.stderr}') }
	return result.stdout
}

fn (client Client) ssh_options(identity string, hosts string) []string {
	return ['-F', '/dev/null', '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes',
		'-o', 'HostKeyAlias=vinix-remote-ci', '-o', 'UserKnownHostsFile="${client.state}/${hosts}"',
		'-o', 'GlobalKnownHostsFile=none', '-o', 'HostKeyAlgorithms=ssh-ed25519', '-o',
		'IdentityAgent=none', '-o', 'IdentitiesOnly=yes', '-o', 'ConnectTimeout=3', '-i',
		client.state + '/' + identity]
}

fn (client Client) ssh(command string, input string, timeout int, identity string, hosts string) !sourcecommand.Output {
	return client.capture(['ssh', ...client.ssh_options(identity, hosts), '-T', '-p',
		client.port.str(), 'remote-ci@127.0.0.1', command], input, timeout)
}

fn (client Client) remote(command string, timeout int) !string {
	return success(client.ssh(command, '', timeout, 'client', 'known_hosts')!)
}

fn (client Client) upload(path string, input string) ! {
	success(client.ssh('umask 077 && /bin/busybox cat > ${os.quoted_path(path)}', input, 10,
		'client', 'known_hosts')!)!
}

fn (client Client) fetch(source string, destination string) ! {
	success(client.capture(['scp', ...client.ssh_options('client', 'known_hosts'), '-P',
		client.port.str(), 'remote-ci@127.0.0.1:${source}', destination], '', 25)!)!
}

fn (client Client) prepare_keys(root string) ! {
	host_key := root + '/etc/ssh/fixture-host'
	for key in [host_key, client.state + '/client', client.state + '/wrong-client'] {
		os.mkdir_all(os.dir(key))!
		success(client.capture(['ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', key], '', 10)!)!
	}
	for name, key in {'known_hosts': host_key, 'wrong_hosts': client.state + '/wrong-client'} {
		fields := os.read_file(key + '.pub')!.fields()
		if fields.len < 2 || fields[0] != 'ssh-ed25519' { return error('invalid fixture key') }
		os.write_file(client.state + '/' + name, 'vinix-remote-ci ${fields[0]} ${fields[1]}\n')!
	}
	os.cp(client.state + '/client.pub', root + '/root/fixture-client.pub')!
	os.write_file(root + '/root/fixture-password', rand.bytes(32)!.hex() + '\n')!
	os.chmod(root + '/root/fixture-password', 0o600)!
}

fn (client Client) wait_login(mut vm hwhost.Child, arch string) ! {
	deadline := hwhost.now_ms() + if arch == 'aarch64' { 120_000 } else { 300_000 }
	for hwhost.now_ms() < deadline && !hwhost.interrupted() && !vm.poll() {
		serial := os.read_file(client.state + '/serial.log') or { '' }
		if serial.contains('REMOTE CI GUEST FAIL:') || serial.contains('KERNEL PANIC') { break }
		login := client.ssh('/bin/busybox id -u && /bin/busybox id -g', '', 5, 'client', 'known_hosts')!
		if login.status == 0 {
			if login.stdout != '1000\n1000\n' { return error('unexpected SSH account') }
			return
		}
		if login.stderr.contains('Host key verification failed') || login.stderr.contains('Permission denied') {
			return error('pinned SSH login failed: ${login.stderr}')
		}
		time.sleep(250 * time.millisecond)
	}
	return error('guest did not reach authenticated SSH\n' + hwhost.log_tail(client.state + '/serial.log', 20) +
		'\n' + hwhost.log_tail(client.state + '/qemu.log', 10))
}

fn (client Client) check_denials() ! {
	wrong_host := client.ssh('/bin/busybox true', '', 5, 'client', 'wrong_hosts')!
	wrong_key := client.ssh('/bin/busybox true', '', 5, 'wrong-client', 'known_hosts')!
	if wrong_host.status == 0 || !wrong_host.stderr.contains('Host key verification failed')
		|| wrong_key.status == 0 || !wrong_key.stderr.contains('Permission denied (publickey)') {
		return error('SSH accepted a mismatched host key or unauthorized client key')
	}
}

fn (client Client) push_source() !(string, string) {
	project := client.state + '/project'
	os.mkdir(project, mode: 0o755)!
	for name, contents in {'go.mod': 'module example.invalid/remote-ci\n\ngo 1.23\n',
		'main.go': project_source, 'main_test.go': project_test} {
		os.write_file(project + '/' + name, contents)!
		os.chmod(project + '/' + name, 0o644)!
	}
	source_sha := devcore.tree_hash(project)!
	git := ['git', '-C', project, '-c', 'user.name=Vinix CI fixture', '-c',
		'user.email=fixture@localhost', '-c', 'init.templateDir=']
	success(client.capture([...git, 'init', '--initial-branch=main'], '', 10)!)!
	success(client.capture([...git, 'add', '--', 'go.mod', 'main.go', 'main_test.go'], '', 10)!)!
	success(client.capture([...git, 'commit', '-m', 'Add CI reference project'], '', 10)!)!
	commit := success(client.capture([...git, 'rev-parse', 'HEAD'], '', 10)!)!.trim_space()
	if commit.len != 40 || !commit.bytes().all(it.is_hex_digit()) { return error('invalid Git commit') }
	client.remote('umask 077 && /usr/bin/git init --bare --initial-branch=main "$HOME/project.git"', 10)!
	ssh := ['ssh', ...client.ssh_options('client', 'known_hosts')].map(os.quoted_path(it)).join(' ')
	success(client.capture([...git, '-c', 'core.sshCommand=${ssh}', 'push',
		'ssh://remote-ci@127.0.0.1:${client.port}${home}/project.git', 'main'], '', 25)!)!
	remote_commit := client.remote('/usr/bin/git --git-dir="$HOME/project.git" rev-parse refs/heads/main', 10)!
	if remote_commit.trim_space() != commit { return error('Vinix did not receive the pushed commit') }
	client.remote('umask 077 && /bin/busybox mkdir -m 755 "$HOME/source" && ' +
		'/usr/bin/git --git-dir="$HOME/project.git" archive --output="$HOME/source.tar" ${commit} && ' +
		'cd "$HOME/source" && /bin/busybox tar -xf "$HOME/source.tar" && ' +
		'/bin/busybox chmod 644 go.mod main.go main_test.go', 10)!
	guest_sha := client.remote('/usr/bin/vinix-build hash "$HOME/source"', 10)!
	if guest_sha.trim_space() != source_sha { return error('exported Git source does not match the build pin') }
	return commit, source_sha
}

fn (client Client) run_builds(plan devcore.BuildPlan, fixture_sha string) !(string, string) {
	build_text := json2.encode(plan) + '\n'
	build_file := client.state + '/build.json'
	os.write_file(build_file, build_text)!
	client.upload(home + '/build.json', build_file)!
	job := jobcore.Plan{
		uid: 1000
		jobs: [jobcore.Job{
			id: 'ci'
			executable: devcore.Pin{'/sbin/init', fixture_sha}
			arguments: ['run-build', home + '/build.json', home + '/ci-{attempt}']
			expand_attempt: true
			directory: home
			interval_seconds: 1
			timeout_seconds: job_timeout
			environment: {'CI_TOKEN_SHA256': sha256.sum(client.token.bytes()).hex()}
			credential_files: {'CI_TOKEN': home + '/token'}
		}]
	}
	job_text := json2.encode(job) + '\n'
	job_file := client.state + '/job.json'
	os.write_file(job_file, job_text)!
	client.upload(home + '/schedule.json', job_file)!
	credential := client.state + '/credential'
	mut file := os.open_file(credential, 'w', 0o600)!
	defer { os.rm(credential) or {} }
	file.write_string(client.token)!
	file.close()
	client.upload(home + '/token', credential)!
	client.remote('/usr/bin/vinix-jobs init "$HOME/schedule.json" "$HOME/schedule"', 10)!
	mut previous := i64(0)
	for attempt in 1 .. 3 {
		if attempt > 1 { time.sleep(1100 * time.millisecond) }
		tick := client.ssh('UNSELECTED_PARENT_SECRET=fixture /usr/bin/vinix-jobs run-due "$HOME/schedule"',
			'', job_timeout + 20, 'client', 'known_hosts')!
		if tick.status != 0 || tick.stdout != 'ci: 0\n' {
			for name in ['receipt.json', 'check.log', 'test.log', 'build.log', 'run.log'] {
				client.fetch('${home}/ci-${attempt}/${name}', '${client.state}/failed-${attempt}-${name}') or {}
			}
			return error('scheduled build ${attempt} failed (${tick.status}): ${tick.stdout}${tick.stderr}')
		}
		status := client.remote('/usr/bin/vinix-jobs status "$HOME/schedule"', 10)!
		os.write_file('${client.state}/schedule-${attempt}.json', status)!
		state := json2.decode[jobcore.State](status, strict: true)!
		j := state.jobs['ci'] or { return error('missing CI job receipt') }
		if state.schema != 1 || state.uid != 1000 || state.plan_sha256 != sha256.sum(job_text.bytes()).hex()
			|| state.jobs.len != 1 || j.in_flight || j.attempts != u64(attempt) || j.runs != u64(attempt)
			|| j.exit_code != 0 || j.detail != 'finished' || j.started <= 0 || j.started < previous
			|| j.finished < j.started || j.next_due != j.finished + 1 {
			return error('invalid scheduled attempt ${attempt}')
		}
		previous = j.next_due
	}
	if client.remote('/bin/busybox stat -c "%u:%g:%a" "$HOME/schedule" "$HOME/schedule/plan.json" "$HOME/token"', 10)!
		!= '1000:1000:700\n1000:1000:600\n1000:1000:600\n' {
		return error('schedule or credential permissions changed')
	}
	return sha256.sum(build_text.bytes()).hex(), sha256.sum(job_text.bytes()).hex()
}

fn (client Client) read_results(plan devcore.BuildPlan, plan_sha string, arch string) !string {
	mut digest := ''
	for attempt in 1 .. 3 {
		prefix := '${client.state}/ci-${attempt}'
		remote := '${home}/ci-${attempt}'
		os.mkdir(prefix, mode: 0o700)!
		for name in ['receipt.json', 'test.log', 'work/project', 'work/result.txt', 'work/account.txt'] {
			client.fetch(remote + '/' + name, prefix + '/' + os.base(name))!
		}
		for name in ['receipt.json', 'test.log', 'result.txt', 'account.txt'] {
			if os.read_file(prefix + '/' + name)!.contains(client.token) {
				return error('a CI credential escaped into ${name}')
			}
		}
		receipt := json2.decode[devcore.BuildReceipt](os.read_file(prefix + '/receipt.json')!, strict: true)!
		if receipt.schema != 1 || receipt.uid != 1000 || receipt.kernel != 'Vinix' || !receipt.complete
			|| receipt.plan_sha256 != plan_sha || receipt.source != plan.source || receipt.inputs != plan.inputs
			|| receipt.tools != plan.tools || receipt.epoch != plan.epoch || receipt.steps.len != plan.steps.len {
			return error('invalid build receipt for attempt ${attempt}')
		}
		for i, step in receipt.steps {
			spec := plan.steps[i]
			mut hashes := map[string]string{}
			for name in spec.artifacts { hashes[name] = devcore.file_hash(prefix + '/' + name)! }
			argv := spec.argv.map(it.replace('{check}', '/sbin/init').replace('{go}', sdk + '/bin/go')
				.replace('{work}', remote + '/work'))
			if step.name != spec.name || step.argv != argv || step.exit_code != 0 || step.detail != ''
				|| step.artifacts != hashes { return error('build step evidence changed for ${spec.name}') }
		}
		if os.read_file(prefix + '/account.txt')! != account_proof
			|| os.read_file(prefix + '/result.txt')! != result_text
			|| !os.read_file(prefix + '/test.log')!.contains('--- PASS: TestDouble') {
			return error('remote program/test/credential evidence differs')
		}
		verify_elf(prefix + '/project', arch)!
		current := devcore.file_hash(prefix + '/project')!
		if digest != '' && digest != current { return error('fresh remote CI builds produced different binaries') }
		digest = current
	}
	return digest
}

fn verify_elf(path string, arch string) ! {
	mut file := os.open(path)!
	defer { file.close() }
	mut header := []u8{len: 20}
	if file.read(mut header)! != header.len || header[..6] != [u8(0x7f), `E`, `L`, `F`, 2, 1]
		|| header[18] != if arch == 'aarch64' { u8(183) } else { u8(62) } || header[19] != 0 {
		return error('not a native ELF64 for ${arch}: ${path}')
	}
}

fn (client Client) stage(host hwhost.Host, base string, network string, accounts string, tools string, go_stage string) !(string, string) {
	root := client.state + '/rootfs'
	os.mkdir(root)!
	hwhost.run_tool(['cp', '-RPp', network + '/.', root], {}, client.state + '/image.log', 30)!
	for dir in ['bin', 'etc/ssh', 'etc/vinix', 'opt', 'root', 'run', 'home', 'tmp'] {
		os.mkdir_all(root + '/' + dir)!
	}
	os.chmod(root + '/tmp', 0o1777)!
	for path in ['bin/busybox', 'etc/passwd', 'etc/group', 'etc/shadow'] {
		os.cp(base + '/' + path, root + '/' + path)!
	}
	os.symlink('busybox', root + '/bin/sh')!
	os.chmod(root + '/etc/shadow', 0o600)!
	for path in ['usr/bin/vinix-auth', 'usr/sbin/vinix-authd', 'usr/sbin/vinix-account'] {
		verify_elf(accounts + '/' + path, host.arch)!
		os.cp(accounts + '/' + path, root + '/' + path)!
	}
	os.write_file(root + '/etc/vinix/auth.conf', 'scrypt_ln = 10\n')!
	os.write_file(root + '/etc/ssh/remote-ci.conf', 'UsePAM yes\nPAMServiceName vinix-sshd\n' +
		'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n' +
		'AllowUsers remote-ci\nDisableForwarding yes\nHostKey /etc/ssh/fixture-host\n' +
		'ListenAddress 10.0.2.15\nPort 22222\nSubsystem sftp internal-sftp\n')!
	stage := json2.decode[ToolsStage](os.read_file(tools + '/development-tools.json')!)!
	if !stage.complete || stage.architecture != host.arch { return error('wrong development tool stage') }
	for name in ['vinix-build', 'vinix-jobs'] {
		path := '/usr/bin/' + name
		devcore.verify(devcore.Pin{tools + path, stage.binaries[name]})!
		verify_elf(tools + path, host.arch)!
		os.cp(tools + path, root + path)!
	}
	go_receipt := json2.decode[GoStage](os.read_file(go_stage + '/reference-sdk.json')!)!
	if !go_receipt.complete || go_receipt.architecture != host.arch { return error('wrong native Go stage') }
	go_source := go_stage + '/sdk'
	devcore.verify(devcore.Pin{go_source, go_receipt.sdk_sha256})!
	verify_elf(go_source + '/bin/go', host.arch)!
	devcore.copy_tree(go_source, root + sdk)!
	devcore.verify(devcore.Pin{root + sdk, go_receipt.sdk_sha256})!
	client.prepare_keys(root)!
	fixture := hwhost.build_program(host, os.dir(@FILE) + '/guest', client.state + '/guest', 'init', [])!
	return fixture, go_receipt.sdk_sha256
}

fn run() ! {
	if os.args.len != 10 || os.args[1] !in ['aarch64', 'x86_64'] {
		return error('usage: run ARCH KERNEL BASE-ROOT NETWORK-ROOT ACCOUNT-ROOT DEVELOPMENT-STAGE GO-STAGE NEW-STATE PORT')
	}
	arch := os.args[1]
	port := os.args[9].int()
	if port < 1024 || port > 65535 || port.str() != os.args[9] { return error('invalid loopback port') }
	host := hwhost.find_host(hwhost.find_root(@FILE)!, arch, '')!
	inputs := os.args[2..8].map(os.real_path(it))
	requested := os.abs_path(os.args[8])
	state := os.real_path(os.dir(requested)) + '/' + os.base(requested)
	if inputs.any(state == it || state.starts_with(it + '/')) { return error('state must be outside its inputs') }
	os.mkdir(state, mode: 0o700)!
	hwhost.watch_interrupts()
	client := Client{state, port, rand.bytes(32)!.hex()}
	defer {
		os.rm(state + '/client') or {}
		os.rm(state + '/wrong-client') or {}
	}
	verify_elf(inputs[0], arch)!
	kernel_sha := devcore.file_hash(inputs[0])!
	fixture, go_sha := client.stage(host, inputs[1], inputs[2], inputs[3], inputs[4], inputs[5])!
	fixture_sha := devcore.file_hash(fixture)!
	archive := hwhost.build_initramfs(fixture, 'remote-ci', state, '')!
	media := hwhost.boot_media(host, inputs[0], archive, '', state)!
	devcore.verify(devcore.Pin{inputs[0], kernel_sha})!
	mut argv := [host.qemu, '-machine', if arch == 'aarch64' { 'virt,gic-version=3' } else { 'q35,smm=off' },
		...host.accelerator(), '-m', '2048', '-smp', '4', '-no-reboot', '-display', 'none',
		'-monitor', 'none', '-serial', 'file:${state}/serial.log', '-netdev',
		'user,id=ci,restrict=on,hostfwd=tcp:127.0.0.1:${port}-10.0.2.15:22222', '-device',
		if arch == 'aarch64' { 'virtio-net-device,netdev=ci' } else { 'e1000,netdev=ci' }]
	if arch == 'aarch64' {
		argv << ['-nodefaults', '-device', 'ramfb']
	} else {
		argv << ['-nic', 'none']
	}
	argv << media
	os.write_file(state + '/qemu.argv.json', json2.encode(argv) + '\n')!
	mut vm := hwhost.start_child(argv, {}, state + '/qemu.log')!
	defer { vm.stop() }
	client.wait_login(mut vm, arch)!
	client.check_denials()!
	commit, source_sha := client.push_source()!
	if client.remote('/usr/bin/vinix-build hash ${sdk}', 180)!.trim_space() != go_sha {
		return error('the guest SDK differs from the staged input')
	}
	go_binary := sdk + '/bin/go'
	plan := devcore.BuildPlan{
		source: devcore.Pin{home + '/source', source_sha}
		inputs: [devcore.Pin{sdk, go_sha}]
		tools: {'go': devcore.Pin{go_binary, devcore.file_hash(inputs[5] + '/sdk/bin/go')!},
			'check': devcore.Pin{'/sbin/init', fixture_sha}}
		epoch: 1700000000
		timeout_seconds: build_timeout
		environment: {'CGO_ENABLED': '0', 'GOTOOLCHAIN': 'local', 'GOPROXY': 'off', 'GOSUMDB': 'off',
			'GOCACHE': '{output}/home/go-cache', 'GOPATH': '{output}/home/go'}
		steps: [
			devcore.BuildStep{name: 'check', argv: ['{check}', 'check-environment'], artifacts: ['account.txt']},
			devcore.BuildStep{name: 'test', argv: ['{go}', 'test', '-trimpath', '-buildvcs=false', '-p=2', '-count=1', '-v', '.']},
			devcore.BuildStep{name: 'build', argv: ['{go}', 'build', '-trimpath', '-buildvcs=false', '-p=2', '-o', 'project', '.'], artifacts: ['project']},
			devcore.BuildStep{name: 'run', argv: ['{work}/project'], artifacts: ['result.txt']},
		]
	}
	build_sha, job_sha := client.run_builds(plan, fixture_sha)!
	artifact_sha := client.read_results(plan, build_sha, arch)!
	vm.stop()
	serial := os.read_file(state + '/serial.log')!
	if serial.contains(client.token) || serial.contains('REMOTE CI GUEST FAIL:') || serial.contains('KERNEL PANIC') {
		return error('serial log contains a credential or guest failure')
	}
	os.write_file(state + '/receipt.json', json2.encode({
		'architecture': arch
		'kernel_sha256': kernel_sha
		'fixture_sha256': fixture_sha
		'archive_sha256': devcore.file_hash(archive)!
		'serial_sha256': devcore.file_hash(state + '/serial.log')!
		'commit': commit
		'source_sha256': source_sha
		'go_sdk_sha256': go_sha
		'build_plan_sha256': build_sha
		'job_plan_sha256': job_sha
		'artifact_sha256': artifact_sha
		'result': 'passed'
	}, prettify: true) + '\n')!
	println('REMOTE CI PASS (${arch}). Evidence in ${state}')
}

fn main() {
	run() or { eprintln(err); exit(1) }
}
