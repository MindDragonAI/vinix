// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import os
import sourcecommand

#include <grp.h>
#include <unistd.h>

fn C.setgroups(uint, voidptr) int
fn C.setgid(u32) int
fn C.setuid(u32) int
fn C.pause() int

const original = 'mode=review\nlimit=4\nstate=queued\nowner=team\n'
const updated = 'mode=review\nlimit=7\nstate=ready\nowner=team\nenabled=yes\n'
const unified_patch = '--- a/config/settings\n+++ b/config/settings\n@@ -1,4 +1,5 @@\n' +
	' mode=review\n-limit=4\n-state=queued\n+limit=7\n+state=ready\n owner=team\n+enabled=yes\n'

fn command(args []string, status int, work string) !string {
	result := sourcecommand.capture_full(args, {
		'LC_ALL': 'C'
		'TMPDIR': work
	}, 15, 16 * 1024,
		unsafe { nil })!
	if result.status != status {
		return error('${args.join(' ')} exited ${result.status}, expected ${status}\n${result.stdout}${result.stderr}')
	}
	return result.stdout
}

fn check_target(stage string, config string, expected string) ! {
	if os.read_file(os.join_path(config, 'settings'))! != expected {
		return error('${stage} left unexpected target bytes')
	}
	if os.ls(config)! != ['settings'] {
		return error('${stage} left an unexpected file beside the target')
	}
}

fn round_trip(work string, diff string, patch string) ! {
	os.mkdir(work, mode: 0o700)!
	before := os.join_path(work, 'before.txt')
	after := os.join_path(work, 'after.txt')
	change := os.join_path(work, 'change.patch')
	config := os.join_path(work, 'config')
	os.mkdir(config)!
	os.write_file(os.join_path(config, 'settings'), original)!
	os.write_file(before, original)!
	os.write_file(after, updated)!
	generated := command([diff, '--unified', '--label', 'a/config/settings', '--label',
		'b/config/settings', before, after], 1, work)!
	if generated != unified_patch {
		return error('unexpected unified diff bytes')
	}
	os.write_file(change, generated)!
	args := [patch, '--batch', '--fuzz=0', '--strip=1', '--get=0', '--directory', work, '--input',
		change]
	command([...args, '--forward', '--dry-run'], 0, work)!
	check_target('forward dry-run', config, original)!
	command([...args, '--forward'], 0, work)!
	check_target('forward apply', config, updated)!
	refusal := command([...args, '--forward', '--dry-run'], 1, work)!
	if !refusal.contains('Reversed (or previously applied) patch detected!') {
		return error('repeat dry-run did not reject an already applied patch\n${refusal}')
	}
	check_target('repeat dry-run', config, updated)!
	command([...args, '--reverse'], 0, work)!
	check_target('reverse apply', config, original)!
}

fn exercise(parent string, diff string, patch string) ! {
	if !command([diff, '--version'], 0, parent)!.starts_with('diff (GNU diffutils) ')
		|| !command([patch, '--version'], 0, parent)!.starts_with('GNU patch ') {
		return error('this regression requires GNU diff and GNU patch')
	}
	state := os.join_path(parent, 'vinix-diff-patch-work-${os.getpid()}')
	os.mkdir(state, mode: 0o700)!
	for name in ['first', 'second'] {
		round_trip(os.join_path(state, name), diff, patch) or {
			os.rmdir_all(state)!
			return error('${name}: ${err.msg()}')
		}
	}
	os.rmdir_all(state)!
}

fn run_guest() ! {
	os.chmod('/tmp', 0o1777)!
	if C.setgroups(0, unsafe { nil }) != 0 || C.setgid(1000) != 0 || C.setuid(1000) != 0
		|| os.getuid() != 1000 || os.getgid() != 1000 {
		return error('could not start as UID/GID 1000')
	}
	exercise('/tmp', '/usr/bin/diff', '/usr/bin/patch')!
}

fn main() {
	if os.getpid() == 1 && os.args.len == 1 {
		serial := $if arm64 { '/dev/console' } $else { '/dev/com1' }
		mut console := os.open_file(serial, 'w') or { panic(err) }
		mut status := 'HWTEST PASS native-diff-patch UID/GID 1000'
		run_guest() or {
			status = 'HWTEST FAIL native-diff-patch ${err.msg()}'
		}
		console.writeln(status) or { panic(err) }
		console.close()
		for { C.pause() }
	}
	if os.args.len != 3 {
		eprintln("Usage: v -path '@vlib|@vmodules|tools' run tests/developer-tools/diff-patch/guest.v GNU_DIFF GNU_PATCH")
		exit(1)
	}
	cache := os.join_path(os.home_dir(), '.cache')
	os.mkdir_all(cache) or { panic(err) }
	exercise(cache, os.abs_path(os.args[1]), os.abs_path(os.args[2])) or {
		eprintln(err)
		exit(1)
	}
	println('PASS GNU diff and patch round trip in two fresh workspaces')
}
