// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import accountcore
import crypto.sha256
import encoding.base64
import os
import tools.fleet.fleetcore
import tools.sourcecommand
import x.json2

const verb = '--review-fleet-renewals'
const first_principal = 'Alice.Cert@example.test'
const second_principal = 'alice.second@example.test'

struct SignedFixture {
	name      string
	principal string
	validity  string
	authority string = 'ca'
}

struct ReportRow {
	host    string                             @[required]
	account string                             @[required]
	status  accountcore.SshCertificateRenewal  @[required]
}

struct Report {
	format         int         @[required]
	receipt_sha256 string      @[required]
	certificates   []ReportRow @[required]
}

fn keygen(args []string) ! {
	result := sourcecommand.capture_full(args, {'LC_ALL': 'C'}, 15, 16 * 1024, unsafe { nil })!
	if result.status != 0 { return error('could not generate the isolated OpenSSH fixture: ${result.stderr}') }
}

fn fixture_certificates(output string) !string {
	work := sourcecommand.temporary('vinix-fleet-renewal-keys')!
	defer { os.rmdir_all(work) or {} }
	binary := os.find_abs_path_of_executable('ssh-keygen')!
	for name in ['ca', 'other-ca', 'subject'] {
		keygen([binary, '-q', '-t', 'ed25519', '-N', '', '-f', work + '/' + name])!
	}
	for index, fixture in [SignedFixture{name: 'valid', principal: first_principal, validity: '-1h:+1h'},
		SignedFixture{name: 'expired', principal: first_principal, validity: '-2h:-1h'},
		SignedFixture{name: 'future', principal: first_principal, validity: '+1h:+2h'},
		SignedFixture{name: 'second', principal: second_principal, validity: '-1h:+1h'},
		SignedFixture{name: 'case', principal: first_principal.to_lower(), validity: '-1h:+1h'},
		SignedFixture{name: 'foreign', principal: first_principal, validity: '-1h:+1h', authority: 'other-ca'}] {
		keygen([binary, '-q', '-s', work + '/' + fixture.authority, '-I', 'test-private-comment',
			'-n', fixture.principal, '-V', fixture.validity, '-z', (index + 1).str(), work + '/subject.pub'])!
		os.cp(work + '/subject-cert.pub', output + '/' + fixture.name + '.pub')!
	}
	ca, pin := accountcore.ssh_ed25519_public_key(os.read_file(work + '/ca.pub')!)!
	os.write_file(output + '/ca.pub', ca + '\n')!
	parts := os.read_file(output + '/valid.pub')!.fields()
	mut payload := base64.decode(parts[1])
	payload[payload.len - 1] ^= u8(1)
	os.write_file(output + '/tampered.pub', parts[0] + ' ' + base64.encode(payload) + '\n')!
	os.symlink('valid.pub', output + '/linked.pub')!
	return pin
}

// Preserve the captured scope and snapshots. Only the isolated copy uses
// the ephemeral authority and optionally records a matched second host.
fn fixture_receipt(original string, directory string, pin string, second_matches bool) !string {
	mut lines := original.split('\n')
	if lines.len != 7 || !lines[0].starts_with('vinix-ssh-reconciliation-fleet\t1\tSHA256:') {
		return error('expected the complete retained two-host fleet receipt')
	}
	old_pin := lines[0].all_after_last('\t')
	lines[0] = lines[0].replace(old_pin, pin)
	for index in 4 .. 6 {
		mut fields := lines[index].split_nth('\t', 7)
		if fields.len != 7 { return error('invalid retained host row') }
		mut report := base64.decode_str(fields[6])
		if report.count('\t' + old_pin + '\t') != 2 { return error('unexpected retained authority scope') }
		report = report.replace('\t' + old_pin + '\t', '\t' + pin + '\t')
		if fields[0] == 'second' && second_matches {
			drift := 'result\tdrift\ndirectory-principal\t${first_principal}\n'
			if report.count(drift) != 1 { return error('expected exactly one retained drift row') }
			report = report.replace(drift, 'result\tmatch\ndirectory-principal\t${second_principal}\n')
		}
		fields[6] = base64.encode_str(report)
		lines[index] = fields.join('\t')
	}
	text := lines.join('\n')
	fleetcore.write_receipt(directory, text)!
	return sha256.hexhash(text)
}

fn capture(output string, label string, args []string) !sourcecommand.Output {
	// Keep the search path empty during the sanitizer replay too.
	result := sourcecommand.capture_full(args, {
		'LC_ALL':       'C'
		'PATH':         output + '/empty'
		'ASAN_OPTIONS': 'symbolize=0'
	}, 15, 32 * 1024, unsafe { nil })!
	os.write_file(output + '/' + label + '.stdout', result.stdout)!
	os.write_file(output + '/' + label + '.stderr', result.stderr)!
	return result
}

fn accepted(output string, label string, args []string, digest string, states []string, serials []u64,
	due []bool, horizon u32) ! {
	result := capture(output, label, args)!
	if result.status != 0 || result.stderr != '' || result.stdout.contains('ssh-ed25519')
		|| result.stdout.contains('test-private-comment') || result.stdout.contains('.pub')
		|| result.stdout.contains('@example.test') {
		return error('${label} failed or disclosed input details: ${result.stderr}')
	}
	report := json2.decode[Report](result.stdout, strict: true)!
	if report.format != 1 || report.receipt_sha256 != digest || report.certificates.len != states.len {
		return error('${label} reported the wrong format, approval or row count')
	}
	checked_at := report.certificates[0].status.checked_at
	for index, row in report.certificates {
		status := row.status
		expected_host := if index == 0 { 'first' } else { 'second' }
		if checked_at == 0 || row.host != expected_host || row.account != 'alice'
			|| status.version != 1 || status.checked_at != checked_at || status.horizon_seconds != horizon
			|| status.state != states[index] || status.serial != serials[index] || status.renewal_due != due[index]
			|| status.valid_after >= status.valid_before
			|| (status.state == 'valid' && (status.valid_after > checked_at || status.valid_before <= checked_at
			|| status.remaining_seconds != status.valid_before - checked_at))
			|| (status.state != 'valid' && status.remaining_seconds != 0) {
			return error('${label} reported the wrong verified status or order')
		}
	}
}

fn replay(directory string, binary string, data string, arch string, pin string) ! {
	file := data + '/' + arch + '-input/directory-review/' + fleetcore.receipt_file
	original := os.read_file(file)!
	output := directory + '/' + arch
	os.mkdir(output, mode: 0o700)!
	os.mkdir(output + '/empty', mode: 0o700)!
	retained := output + '/retained'
	fleetcore.write_receipt(retained, original)!
	approval := fixture_receipt(original, output + '/review', pin, true)!
	drift_approval := fixture_receipt(original, output + '/drift-review', pin, false)!
	prefix := [binary, verb, output + '/review', approval]
	a := ['first', 'alice', directory + '/valid.pub']
	b := ['second', 'alice', directory + '/second.pub']
	accepted(output, 'mixed', [...prefix, '7200', ...b, ...a], approval, ['valid', 'valid'],
		[u64(1), 4], [true, true], 7200)!
	accepted(output, 'outside', [...prefix, '0', ...a], approval, ['valid'], [u64(1)], [false], 0)!
	accepted(output, 'expired', [...prefix, '0', 'first', 'alice', directory + '/expired.pub'], approval,
		['expired'], [u64(2)], [true], 0)!
	accepted(output, 'future', [...prefix, '604800', 'first', 'alice', directory + '/future.pub'], approval,
		['not_yet_valid'], [u64(3)], [false], 604800)!
	for label, args in {
		'wrong-approval': [binary, verb, output + '/review', '0'.repeat(64), '0', ...a]
		'retained-unrelated-ca': [binary, verb, retained, sha256.hexhash(original), '0', ...a]
		'drift-late': [binary, verb, output + '/drift-review', drift_approval, '0', ...a, ...b]
		'absent': [...prefix, '0', ...a, 'first', 'retired', directory + '/valid.pub']
		'unknown-host': [...prefix, '0', 'unknown', 'alice', directory + '/valid.pub']
		'unknown-account': [...prefix, '0', 'first', 'unknown', directory + '/valid.pub']
		'foreign': [...prefix, '0', 'first', 'alice', directory + '/foreign.pub']
		'principal-case': [...prefix, '0', 'first', 'alice', directory + '/case.pub']
		'wrong-host-certificate': [...prefix, '0', ...a, 'second', 'alice', directory + '/valid.pub']
		'tampered': [...prefix, '0', 'first', 'alice', directory + '/tampered.pub']
		'linked': [...prefix, '0', 'first', 'alice', directory + '/linked.pub']
		'directory': [...prefix, '0', 'first', 'alice', output]
		'bad-horizon': [...prefix, '604801', ...a]
		'duplicate': [...prefix, '0', ...a, ...a]
		'incomplete': [...prefix, '0', ...a, 'second', 'alice']
	} {
		result := capture(output, label, args)!
		if result.status != 1 || result.stdout != '' || result.stderr == '' {
			return error('${arch}/${label} did not refuse with empty standard output')
		}
	}
	for name, digest in {'retained': sha256.hexhash(original), 'review': approval,
		'drift-review': drift_approval} {
		if sha256.hexhash(os.read_file(output + '/' + name + '/' + fleetcore.receipt_file)!) != digest {
			return error('${arch}/${name} receipt changed')
		}
	}
	println('${arch}: four verified renewal reports and 15 refusals with empty stdout')
}

fn main() {
	if os.args.len != 4 { panic('expected VINIX_SSH_DIRECTORY RETAINED_CAPTURE_INPUTS NEW_STATE_DIR') }
	binary, data, output := os.abs_path(os.args[1]), os.abs_path(os.args[2]), os.abs_path(os.args[3])
	os.mkdir(output, mode: 0o700)!
	pin := fixture_certificates(output)!
	for arch in ['arm', 'x86'] {
		replay(output, binary, data, arch, pin)!
	}
}
