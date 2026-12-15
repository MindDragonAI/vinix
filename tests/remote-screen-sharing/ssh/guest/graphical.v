// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.sessionipc
import encoding.binary
import net
import os
import time
import x.json2

#include <errno.h>
#include <sys/inotify.h>
#include <sys/ioctl.h>

fn C.inotify_init1(int) int
fn C.inotify_add_watch(int, &char, u32) int
fn C.ioctl(int, u64, ...) int

const sndctl_dsp_setfmt = u64(0xc0045005)
const outgoing_name = 'outgoing.bin'
const outgoing_payload = '\x00graphical outgoing file\xff\r\n'
const reload_request_path = '/home/${owner}/.vinix-fixture-reload'

fn configure_graphical_password() ! {
	// The fixture creates disposable credentials. Use the same work factor as
	// the account suite so CPU emulation does not dominate the login checks.
	os.mkdir_all('/etc/vinix')!
	os.write_file('/etc/vinix/auth.conf', 'scrypt_ln = 10\n')!
	password := work + '/local-password'
	os.write_file(password, 'localtestpass\n')!
	defer { os.rm(password) or {} }
	mut account := os.new_process('/usr/sbin/vinix-account')
	defer { account.close() }
	account.set_args(['passwd', owner])
	account.set_stdin_path(password)
	account.run()
	account.wait()
	if account.code != 0 { return error('guest could not configure the graphical password') }
}

fn read_desktop_frame(mut viewer net.TcpConn) ! {
	version := []u8{len: rfb_version.len}
	sessionipc.session_read_exact(viewer.sock.handle, version.data, version.len, 27000)!
	if version.bytestr() != rfb_version { return error('unexpected RFB version') }
	viewer.write_string(rfb_version)!
	expected(viewer, [u8(1), 1])!
	viewer.write([u8(1)])!
	expected(viewer, [u8(0), 0, 0, 0])!
	viewer.write([u8(1)])!
	header := receive(viewer, 24)!
	width := int(header[0]) * 256 + int(header[1])
	height := int(header[2]) * 256 + int(header[3])
	if width < 16 || width > 640 || height < 16 || height > 480 || header[4] != 32
		|| header[20..] != [u8(0), 0, 0, 20] {
		return error('unexpected desktop framebuffer geometry or format')
	}
	expected(viewer, 'Vinix Screen Sharing'.bytes())!
	viewer.write([u8(3), 0, 0, 0, 0, 0, 0, 16, 0, 16])!
	frame := receive(viewer, 16)!
	if frame[..4] != [u8(0), 0, 0, 1] || frame[4..8] != [u8(0), 0, 0, 0]
		|| frame[12..] != [u8(0), 0, 0, 0] {
		return error('unexpected raw framebuffer rectangle')
	}
	rectangle_width := int(frame[8]) * 256 + int(frame[9])
	rectangle_height := int(frame[10]) * 256 + int(frame[11])
	if rectangle_width < 16 || rectangle_width > width || rectangle_height < 16
		|| rectangle_height > height {
		return error('unexpected framebuffer rectangle bounds')
	}
	pixels := receive(viewer, rectangle_width * rectangle_height * 4)!
	if pixels.all(it == 0) { return error('compositor framebuffer was blank') }
}

fn graphical_audio(path string, active string, uid u32) ! {
	audio := path + '-audio'
	if os.exists(audio) { return error('audio socket existed before the local consent action') }
	wait_path(audio, true, sessionipc.monotonic_millis() + 20000)!
	report('GRAPHICAL SSH local audio consent opened')
	wait_path(audio, false, sessionipc.monotonic_millis() + 15000)!
	report('GRAPHICAL SSH one-shot audio socket consumed')
	wait_path(audio, true, sessionipc.monotonic_millis() + 10000)!
	report('GRAPHICAL SSH local audio consent opened again')
	wait_path(active, false, sessionipc.monotonic_millis() + 10000)!
	wait_path(audio, false, sessionipc.monotonic_millis() + 3000)!
	report('GRAPHICAL SSH lock retired outstanding audio consent')
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	info := os.lstat(journal)!
	if info.uid != uid || info.mode & 0o777 != 0o600 {
		return error('audio completion journal is not owner-only')
	}
	mut completions := 0
	for line in os.read_lines(journal)! {
		record := json2.decode[json2.Any](line)!.as_map()
		if record['kind']!.str() != 'screen_share_audio_playback_completed' { continue }
		for field in record.keys() {
			if field !in ['version', 'time_unix', 'uptime_ms', 'kind', 'component', 'pid', 'value', 'boot_id']! {
				return error('audio completion exposed a private field')
			}
		}
		if record['version']!.str() != '1' || record['component']!.str() != 'screen-share'
			|| record['pid']!.str() != '0' || record['value']!.str() != '0' {
			return error('audio completion journal fields changed')
		}
		completions++
	}
	if completions != 1 { return error('expected one private playback completion, got ${completions}') }
	report('GRAPHICAL SSH completed clip recorded once and locked clip omitted')
}

fn check_dsp_busy() ! {
	probe := C.open(c'/dev/dsp', C.O_WRONLY | C.O_CLOEXEC | C.O_NONBLOCK)
	if probe < 0 { return error('guest DSP probe could not open the playback device') }
	defer { C.close(probe) }
	mut format := i32(0x10) // AFMT_S16_LE
	if C.ioctl(probe, sndctl_dsp_setfmt, &format) != -1 || C.errno != C.EBUSY {
		return error('guest DSP probe did not get EBUSY from format negotiation')
	}
}

fn graphical_audio_failure(path string, active string, uid u32) ! {
	// A separate open file description claims the actual OSS device for the
	// duration of the upload. A second descriptor hits the same format ioctl
	// that the production playback worker uses.
	dsp := C.open(c'/dev/dsp', C.O_WRONLY | C.O_CLOEXEC | C.O_NONBLOCK)
	if dsp < 0 { return error('guest could not open the playback device') }
	defer { C.close(dsp) }
	mut format := i32(0x10)
	if C.ioctl(dsp, sndctl_dsp_setfmt, &format) != 0 || format != 0x10 {
		return error('guest could not claim the playback device as S16LE')
	}
	check_dsp_busy()!
	report('GRAPHICAL SSH OSS playback device busy')
	audio := path + '-audio'
	if os.exists(audio) { return error('audio socket existed before the local consent action') }
	wait_path(audio, true, sessionipc.monotonic_millis() + 20000)!
	report('GRAPHICAL SSH local audio consent opened')
	wait_path(audio, false, sessionipc.monotonic_millis() + 15000)!
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	wait_sharing_record(journal, 'screen_share_audio_playback_failed', 1)!
	check_dsp_busy()!
	if os.read_file(active)!.trim_space() != uid.str() {
		return error('playback failure retired the active seat')
	}
	report('GRAPHICAL SSH playback failure recorded with active seat')
	check_sharing_journal(active, uid, journal, ['screen_share_started', 'screen_share_handshake_completed',
		'screen_share_audio_receive_approved', 'screen_share_audio_playback_failed', 'screen_share_stopped',
		'screen_share_stopped_session_switch'])!
	report('GRAPHICAL SSH owner-only journal contains one audio failure and no completion')
}

fn visible_file_entries(path string) ![]string {
	mut entries := os.ls(path)!.filter(!it.starts_with('.'))
	entries.sort()
	return entries
}

fn graphical_file(path string, active string, uid u32, paused bool) ! {
	upload := path + '-upload'
	home := '/home/${owner}'
	occupied := home + '/old'
	saved := home + '/new'
	os.write_file(occupied, file_fixture)!
	os.chown(occupied, int(uid), int(uid))!
	os.chmod(occupied, 0o600)!
	journal := home + '/.vinix-diagnostics/events.jsonl'
	if paused {
		wait_sharing_record(journal, 'screen_share_video_paused', 1)!
		report('GRAPHICAL SSH local video pause recorded')
	}
	before_upload := if paused { visible_file_entries(home)! } else { []string{} }
	if os.exists(upload) { return error('upload socket existed before local file consent') }
	wait_path(upload, true, sessionipc.monotonic_millis() + 20000)!
	report('GRAPHICAL SSH local file consent opened')
	wait_path(upload, false, sessionipc.monotonic_millis() + 15000)!
	if os.exists(saved) || (paused && visible_file_entries(home)! != before_upload) {
		return error('remote file was saved before local picker approval')
	}
	report('GRAPHICAL SSH file socket consumed with no local save')
	wait_path(saved, true, sessionipc.monotonic_millis() + 20000)!
	stat := os.stat(saved)!
	payload := '\x00graphical transfer\xff\n'
	if os.read_file(saved)! != payload || os.read_file(occupied)! != file_fixture
		|| stat.uid != uid || stat.mode & 0o777 != 0o600 {
		return error('local picker changed the upload bytes, ownership, mode or existing file')
	}
	report('GRAPHICAL SSH local picker preserved the existing file and saved exact owner-only bytes')
	entries := if paused { visible_file_entries(home)! } else { []string{} }
	wait_path(upload, true, sessionipc.monotonic_millis() + 10000)!
	report('GRAPHICAL SSH local file consent opened again')
	wait_path(upload, false, sessionipc.monotonic_millis() + 10000)!
	report('GRAPHICAL SSH second upload awaiting a local save')
	if paused {
		wait_sharing_record(journal, 'screen_share_video_resumed', 1)!
		if visible_file_entries(home)! != entries {
			return error('the second upload changed the owner’s visible entries without local save')
		}
		report('GRAPHICAL SSH local video resume recorded')
	}
	wait_path(active, false, sessionipc.monotonic_millis() + 10000)!
	if os.exists(upload) || os.read_file(saved)! != payload || os.read_file(occupied)! != file_fixture {
		return error('lock left the upload available or changed the owner’s files')
	}
	if paused {
		if visible_file_entries(home)! != entries {
			return error('lock saved the unconfirmed second upload')
		}
		check_sharing_journal(active, uid, journal, ['screen_share_started', 'screen_share_handshake_completed',
			'screen_share_video_paused', 'screen_share_file_receive_approved', 'screen_share_file_receive_saved',
			'screen_share_file_receive_approved', 'screen_share_video_resumed', 'screen_share_stopped',
			'screen_share_stopped_session_switch'])!
		report('GRAPHICAL SSH owner-only journal contains two approvals and one file save between pause and resume')
	}
	report('GRAPHICAL SSH lock retired the share with the second upload unsaved')
}

fn graphical_file_receive_expiry(path string, active string, uid u32) ! {
	upload := path + '-upload'
	home := '/home/${owner}'
	journal := home + '/.vinix-diagnostics/events.jsonl'
	saved := home + '/new'
	entries := visible_file_entries(home)!
	if os.exists(upload) || os.exists(saved) || os.exists(home + '/stale') {
		return error('incoming expiry fixture began with an existing endpoint or destination')
	}
	wait_path(upload, true, sessionipc.monotonic_millis() + 25_000)!
	report('GRAPHICAL SSH local file consent opened')
	wait_path(upload, false, sessionipc.monotonic_millis() + 15_000)!
	consumed := sessionipc.monotonic_millis()
	if visible_file_entries(home)! != entries { return error('an upload changed the home before local approval') }
	report('GRAPHICAL SSH file socket consumed with no local save')
	// The save deadline starts at acknowledgement, shortly after the listener closes.
	time.sleep(55 * time.second)
	wait_sharing_record_for(journal, 'screen_share_file_receive_expired', 1, 15_000)!
	elapsed := sessionipc.monotonic_millis() - consumed
	if elapsed < 58_000 || elapsed > 70_000 || os.exists(upload)
		|| os.read_file(active)!.trim_space() != uid.str() || visible_file_entries(home)! != entries {
		return error('expiry did not preserve the active desktop and unchanged home at ${elapsed} ms')
	}
	report('GRAPHICAL SSH acknowledged upload expired with the desktop seat active')
	wait_path(upload, true, sessionipc.monotonic_millis() + 15_000)!
	if visible_file_entries(home)! != entries { return error('a stale acceptance published the expired file') }
	report('GRAPHICAL SSH local file consent opened again')
	wait_path(saved, true, sessionipc.monotonic_millis() + 20_000)!
	info := os.lstat(saved)!
	if info.uid != uid || info.mode & 0o777 != 0o600
		|| os.read_file(saved)! != '\x00replacement incoming file\xff\n' {
		return error('the saved upload did not match the independently approved bytes or permissions')
	}
	report('GRAPHICAL SSH saved only the separately approved replacement bytes')
	check_sharing_journal(active, uid, journal, ['screen_share_started', 'screen_share_handshake_completed',
		'screen_share_file_receive_approved', 'screen_share_file_receive_expired',
		'screen_share_file_receive_approved', 'screen_share_file_receive_saved', 'screen_share_stopped',
		'screen_share_stopped_session_switch'])!
	mut expected_entries := entries.clone()
	expected_entries << 'new'
	expected_entries.sort()
	if os.exists(upload) || visible_file_entries(home)! != expected_entries {
		return error('file expiry and lock left an upload endpoint or unexpected destination')
	}
	report('GRAPHICAL SSH owner-only journal contains one file expiry and one separate save')
}

fn sharing_records(journal string) ![]string {
	contents := os.read_file(journal)!
	// Ignore a line that was still being appended when the polling read ran.
	mut records := []string{}
	for line in contents.all_before_last('\n').split_into_lines() {
		record := json2.decode[json2.Any](line)!.as_map()
		if record['component']!.str() == 'screen-share' { records << line }
	}
	return records
}

fn wait_sharing_record(journal string, kind string, count int) ! {
	wait_sharing_record_for(journal, kind, count, 20_000)!
}

fn wait_sharing_record_for(journal string, kind string, count int, timeout_ms i64) ! {
	deadline := sessionipc.monotonic_millis() + timeout_ms
	for sessionipc.monotonic_millis() < deadline {
		if records := sharing_records(journal) {
			mut matches := 0
			for line in records {
				record := json2.decode[json2.Any](line)!.as_map()
				if record['kind']!.str() == kind { matches++ }
			}
			if matches >= count { return }
		}
		time.sleep(75 * time.millisecond)
	}
	return error('expected ${count} records for ${kind}')
}

fn check_sharing_journal(active string, uid u32, journal string, expected []string) ! {
	wait_path(active, false, sessionipc.monotonic_millis() + 15000)!
	wait_sharing_record(journal, 'screen_share_stopped_session_switch', 1)!
	check_sharing_records(journal, uid, expected)!
}

fn check_sharing_records(journal string, uid u32, expected []string) ![]i64 {
	dir_info := os.lstat(os.dir(journal))!
	info := os.lstat(journal)!
	if dir_info.uid != uid || dir_info.mode & 0o777 != 0o700
		|| info.uid != uid || info.mode & 0o777 != 0o600 {
		return error('screen sharing journal is not owner-only')
	}
	mut kinds := []string{}
	mut uptimes := []i64{}
	for line in sharing_records(journal)! {
		record := json2.decode[json2.Any](line)!.as_map()
		for field in record.keys() {
			if field !in ['version', 'time_unix', 'uptime_ms', 'kind', 'component', 'pid', 'value', 'boot_id']! {
				return error('screen sharing journal exposed a private field')
			}
		}
		if record['version']!.str() != '1' || record['pid']!.str() != '0'
			|| record['value']!.str() != '0' {
			return error('screen sharing journal fields changed')
		}
		kinds << record['kind']!.str()
		uptimes << record['uptime_ms']!.str().i64()
		report('GRAPHICAL SSH private journal ${line}')
	}
	if kinds != expected {
		return error('unexpected screen sharing journal sequence ${kinds}')
	}
	return uptimes
}

fn graphical_cancel_transfers(path string, active string, uid u32) ! {
	home := '/home/${owner}'
	journal := home + '/.vinix-diagnostics/events.jsonl'
	upload := path + '-upload'
	audio := path + '-audio'
	entries := visible_file_entries(home)!
	if os.exists(upload) || os.exists(audio) {
		return error('bulk cancellation fixture began with open endpoints')
	}
	wait_sharing_record(journal, 'screen_share_clipboard_receive_approved', 1)!
	report('GRAPHICAL SSH bulk clipboard receive approved')
	wait_sharing_record(journal, 'screen_share_file_receive_approved', 1)!
	wait_path(upload, true, sessionipc.monotonic_millis() + 5_000)!
	report('GRAPHICAL SSH bulk file receive approved')
	wait_sharing_record(journal, 'screen_share_audio_receive_approved', 1)!
	wait_path(audio, true, sessionipc.monotonic_millis() + 5_000)!
	if !os.exists(upload) { return error('the file approval ended before the audio approval') }
	report('GRAPHICAL SSH bulk upload and audio endpoints live together')
	wait_sharing_record(journal, 'screen_share_transfers_cancelled', 1)!
	if os.exists(upload) || os.exists(audio) || os.read_file(active)!.trim_space() != uid.str() {
		return error('bulk cancellation retained an endpoint or lost the active desktop')
	}
	report('GRAPHICAL SSH bulk cancellation retired both endpoints')
	check_sharing_journal(active, uid, journal, ['screen_share_started', 'screen_share_handshake_completed',
		'screen_share_clipboard_receive_approved', 'screen_share_file_receive_approved',
		'screen_share_audio_receive_approved', 'screen_share_transfers_cancelled', 'screen_share_stopped',
		'screen_share_stopped_session_switch'])!
	if visible_file_entries(home)! != entries || os.exists(upload) || os.exists(audio) {
		return error('a late transfer changed the owner files or reopened an endpoint')
	}
	report('GRAPHICAL SSH owner-only journal contains one bulk cancellation and no transfer completions')
}

fn graphical_clipboard(active string, uid u32) ! {
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	wait_sharing_record(journal, 'screen_share_clipboard_receive_approved', 1)!
	report('GRAPHICAL SSH local clipboard consent recorded')
	wait_sharing_record(journal, 'screen_share_clipboard_receive_copied', 1)!
	report('GRAPHICAL SSH local clipboard copy recorded')
	wait_sharing_record(journal, 'screen_share_clipboard_receive_approved', 2)!
	report('GRAPHICAL SSH second clipboard consent recorded')
	wait_sharing_record(journal, 'screen_share_clipboard_receive_cancelled', 1)!
	report('GRAPHICAL SSH local clipboard cancellation recorded')
	check_sharing_journal(active, uid, journal, ['screen_share_started', 'screen_share_handshake_completed',
		'screen_share_clipboard_receive_approved', 'screen_share_clipboard_receive_copied',
		'screen_share_clipboard_receive_approved', 'screen_share_clipboard_receive_cancelled',
		'screen_share_stopped', 'screen_share_stopped_session_switch'])!
	report('GRAPHICAL SSH owner-only journal contains one clipboard copy and one cancellation')
}

fn graphical_clipboard_send(active string, uid u32) ! {
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	wait_sharing_record(journal, 'screen_share_clipboard_send_approved', 1)!
	report('GRAPHICAL SSH local clipboard send approved')
	wait_sharing_record(journal, 'screen_share_clipboard_send_completed', 1)!
	report('GRAPHICAL SSH local clipboard send completed')
	wait_sharing_record(journal, 'screen_share_clipboard_send_approved', 2)!
	report('GRAPHICAL SSH second clipboard send approved')
	wait_sharing_record(journal, 'screen_share_clipboard_send_cancelled', 1)!
	report('GRAPHICAL SSH local clipboard send cancelled')
	check_sharing_journal(active, uid, journal, ['screen_share_started', 'screen_share_handshake_completed',
		'screen_share_clipboard_send_approved', 'screen_share_clipboard_send_completed',
		'screen_share_clipboard_send_approved', 'screen_share_clipboard_send_cancelled',
		'screen_share_stopped', 'screen_share_stopped_session_switch'])!
	report('GRAPHICAL SSH owner-only journal contains one completed clipboard send and one cancellation')
}

fn outgoing_socket_creations(watch int, name string) !int {
	// An inotify read returns whole records. Watch creation as well as relying
	// on pathname checks so a socket that opens and closes between probes fails.
	mut records := []u8{len: 4096}
	mut creations := 0
	for {
		read := C.read(watch, records.data, records.len)
		if read < 0 {
			if C.errno == C.EINTR { continue }
			if C.errno == C.EAGAIN { return creations }
			return error('cannot read outgoing socket watch')
		}
		if read == 0 { return error('outgoing socket watch closed') }
		mut at := 0
		for at < read {
			if read - at < 16 { return error('incomplete outgoing socket watch event') }
			mask := binary.little_endian_u32_at(records, at + 4)
			length := binary.little_endian_u32_at(records, at + 12)
			at += 16
			if mask & C.IN_Q_OVERFLOW != 0 || u64(length) > u64(read - at) {
				return error('outgoing socket watch lost events')
			}
			end := at + int(length)
			if mask & C.IN_CREATE != 0 && records[at..end].bytestr().all_before('\x00') == name {
				creations++
			}
			at = end
		}
	}
	return creations
}

enum GraphicalOutgoingFileMode {
	active
	paused
	expiring
}

fn graphical_file_send(path string, active string, uid u32, mode GraphicalOutgoingFileMode) ! {
	file_socket := path + '-file'
	home := '/home/${owner}'
	selected := home + '/' + outgoing_name
	journal := home + '/.vinix-diagnostics/events.jsonl'
	os.write_file(selected, outgoing_payload)!
	os.chmod(selected, 0o600)!
	os.chown(selected, int(uid), int(uid))!
	wait_sharing_record(journal, 'screen_share_handshake_completed', 1)!
	// The picker lists the same directory entries in filesystem order.
	names := os.ls(home)!
	row := names.index(outgoing_name)
	if row < 0 || row >= 128 { return error('outgoing fixture is outside the picker’s ${names.len} entries') }
	if os.exists(file_socket) { return error('outgoing file socket existed before local consent') }
	watch := C.inotify_init1(C.IN_CLOEXEC | C.IN_NONBLOCK)
	if watch < 0 { return error('cannot create outgoing socket watch') }
	defer { C.close(watch) }
	if C.inotify_add_watch(watch, os.dir(file_socket).str, C.IN_CREATE) < 0 {
		return error('cannot watch outgoing socket creation')
	}
	report('GRAPHICAL SSH outgoing picker ready at row ${row}')
	if mode == .paused {
		wait_sharing_record(journal, 'screen_share_video_paused', 1)!
		report('GRAPHICAL SSH local video pause recorded')
	}
	offers := if mode == .paused { 1 } else { 2 }
	for count in 1 .. offers + 1 {
		wait_sharing_record(journal, 'screen_share_file_send_approved', count)!
		if !os.exists(file_socket) { return error('local approval did not open the file socket') }
		report(if count == 1 { 'GRAPHICAL SSH local outgoing file offer available' } else {
			'GRAPHICAL SSH second local outgoing file offer available'
		})
		expiring := mode == .expiring && count == 1
		completed := if mode == .expiring { count == 2 } else { count == 1 }
		if expiring {
			listener := os.lstat(file_socket)!
			if listener.uid != uid || listener.mode & 0o170000 != 0o140000 {
				return error('the approved file offer did not open an owner socket')
			}
			wait_path(file_socket, false, sessionipc.monotonic_millis() + 65_000)!
			wait_sharing_record_for(journal, 'screen_share_file_send_expired', 1, 5_000)!
		} else if completed {
			wait_sharing_record(journal, 'screen_share_file_send_completed', 1)!
		} else {
			wait_sharing_record(journal, 'screen_share_file_send_cancelled', 1)!
		}
		if os.exists(file_socket) || os.read_file(active)!.trim_space() != uid.str() {
			return error('closing a file offer left a socket or retired the active desktop')
		}
		if outgoing_socket_creations(watch, os.base(file_socket))! != 1 {
			return error('the outgoing socket watch did not record exactly one approved offer')
		}
		report(if expiring { 'GRAPHICAL SSH approved outgoing file expired with the desktop seat active' }
			else if completed { 'GRAPHICAL SSH outgoing file downloaded once' }
			else { 'GRAPHICAL SSH second outgoing file locally cancelled' })
	}
	if mode == .expiring {
		wait_path(active, false, sessionipc.monotonic_millis() + 15_000)!
		wait_sharing_record(journal, 'screen_share_stopped_session_switch', 1)!
		uptimes := check_sharing_records(journal, uid, ['screen_share_started', 'screen_share_handshake_completed',
			'screen_share_file_send_approved', 'screen_share_file_send_expired', 'screen_share_file_send_approved',
			'screen_share_file_send_completed', 'screen_share_stopped', 'screen_share_stopped_session_switch'])!
		elapsed_ms := uptimes[3] - uptimes[2]
		if uptimes[2] <= 0 || elapsed_ms < 59_750 || elapsed_ms > 65_000 {
			return error('guest journal recorded outgoing file expiry ${elapsed_ms} ms after approval')
		}
		if outgoing_socket_creations(watch, os.base(file_socket))! != 0 || os.exists(file_socket)
			|| os.read_file(selected)! != outgoing_payload {
			return error('lock reopened the file socket or changed the selected source file')
		}
		report('GRAPHICAL SSH owner-only journal recorded outgoing file expiry at ${elapsed_ms} ms and one replacement completion')
		return
	}
	if mode == .paused {
		wait_sharing_record(journal, 'screen_share_video_resumed', 1)!
		report('GRAPHICAL SSH local video resume recorded')
		check_sharing_journal(active, uid, journal, ['screen_share_started', 'screen_share_handshake_completed',
			'screen_share_video_paused', 'screen_share_file_send_approved', 'screen_share_file_send_completed',
			'screen_share_video_resumed', 'screen_share_stopped', 'screen_share_stopped_session_switch'])!
		if outgoing_socket_creations(watch, os.base(file_socket))! != 0 || os.exists(file_socket)
			|| os.read_file(selected)! != outgoing_payload {
			return error('resume or lock reopened the file socket or changed the selected source file')
		}
		report('GRAPHICAL SSH owner-only journal records one file approval and completion between pause and resume')
		return
	}
	report('GRAPHICAL SSH outgoing picker lock watch armed')
	check_sharing_journal(active, uid, journal, ['screen_share_started', 'screen_share_handshake_completed',
		'screen_share_file_send_approved', 'screen_share_file_send_completed',
		'screen_share_file_send_approved', 'screen_share_file_send_cancelled', 'screen_share_stopped',
		'screen_share_stopped_session_switch'])!
	if outgoing_socket_creations(watch, os.base(file_socket))! != 0 || os.exists(file_socket)
		|| os.read_file(selected)! != outgoing_payload {
		return error('lock exposed the unconfirmed file or changed the selected source file')
	}
	report('GRAPHICAL SSH lock opened no file socket for the unconfirmed selection')
	report('GRAPHICAL SSH owner-only journal contains one completed file send and one cancellation')
}

fn graphical_control_takeback(active string, uid u32) ! {
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	wait_sharing_record(journal, 'screen_share_control_granted', 1)!
	report('GRAPHICAL SSH local input grant recorded')
	wait_sharing_record(journal, 'screen_share_control_revoked', 1)!
	if os.read_file(active)!.trim_space() != uid.str() {
		return error('input takeback retired the desktop seat')
	}
	report('GRAPHICAL SSH local input revoked keyboard and pointer control')
	check_sharing_journal(active, uid, journal, ['screen_share_started', 'screen_share_control_granted',
		'screen_share_handshake_completed', 'screen_share_control_revoked', 'screen_share_stopped',
		'screen_share_stopped_session_switch'])!
	report('GRAPHICAL SSH owner-only journal contains one control grant, one revocation and one lock stop')
}

fn graphical_expire_control(active string, uid u32) ! {
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	wait_sharing_record(journal, 'screen_share_control_granted', 1)!
	report('GRAPHICAL SSH local control deadline started')
	// The fixture has no collector. Read the journal near the fixed deadline.
	time.sleep(280 * time.second)
	wait_sharing_record_for(journal, 'screen_share_control_expired', 1, 35_000)!
	if os.read_file(active)!.trim_space() != uid.str() {
		return error('control expiry retired the desktop seat')
	}
	report('GRAPHICAL SSH control expired while viewing remained active')
	wait_path(active, false, sessionipc.monotonic_millis() + 15000)!
	wait_sharing_record(journal, 'screen_share_stopped_session_switch', 1)!
	uptimes := check_sharing_records(journal, uid, ['screen_share_started', 'screen_share_control_granted',
		'screen_share_handshake_completed', 'screen_share_control_revoked', 'screen_share_control_expired',
		'screen_share_stopped', 'screen_share_stopped_session_switch'])!
	elapsed_ms := uptimes[4] - uptimes[1]
	if uptimes[1] <= 0 || elapsed_ms < 299_750 || elapsed_ms > 305_000 {
		return error('guest journal recorded control expiry ${elapsed_ms} ms after approval')
	}
	report('GRAPHICAL SSH owner-only journal measured control expiry at ${elapsed_ms} ms')
}

fn graphical_pause(active string, uid u32) ! {
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	wait_sharing_record(journal, 'screen_share_video_paused', 1)!
	report('GRAPHICAL SSH local video pause recorded')
	wait_sharing_record(journal, 'screen_share_video_resumed', 1)!
	report('GRAPHICAL SSH local video resume recorded')
	wait_sharing_record(journal, 'screen_share_video_paused', 2)!
	report('GRAPHICAL SSH second local video pause recorded')
	check_sharing_journal(active, uid, journal, ['screen_share_started', 'screen_share_handshake_completed',
		'screen_share_video_paused', 'screen_share_video_resumed', 'screen_share_video_paused',
		'screen_share_stopped', 'screen_share_stopped_session_switch'])!
	report('GRAPHICAL SSH owner-only journal contains two pauses, one resume and one lock stop')
}

fn graphical_pause_audio(path string, active string, uid u32, expire_first bool) ! {
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	audio := path + '-audio'
	wait_sharing_record(journal, 'screen_share_video_paused', 1)!
	if os.exists(audio) { return error('pausing video opened an audio socket without consent') }
	report('GRAPHICAL SSH local video pause recorded')
	wait_path(audio, true, sessionipc.monotonic_millis() + 20000)!
	wait_sharing_record(journal, 'screen_share_audio_receive_approved', 1)!
	report('GRAPHICAL SSH local paused audio consent opened')
	if expire_first {
		wait_sharing_record_for(journal, 'screen_share_audio_receive_expired', 1, 40_000)!
		if os.exists(audio) || os.read_file(active)!.trim_space() != uid.str() {
			return error('audio expiry left the socket open or lost the active desktop')
		}
		report('GRAPHICAL SSH audio approval expired with the desktop seat active')
		wait_path(audio, true, sessionipc.monotonic_millis() + 15_000)!
		wait_sharing_record(journal, 'screen_share_audio_receive_approved', 2)!
		report('GRAPHICAL SSH fresh audio approval opened')
	}
	wait_path(audio, false, sessionipc.monotonic_millis() + 15000)!
	wait_sharing_record(journal, 'screen_share_audio_playback_completed', 1)!
	report('GRAPHICAL SSH paused audio playback completed')
	wait_sharing_record(journal, 'screen_share_video_resumed', 1)!
	report('GRAPHICAL SSH local video resume recorded')
	mut expected := ['screen_share_started', 'screen_share_handshake_completed',
		'screen_share_video_paused', 'screen_share_audio_receive_approved']
	if expire_first { expected << ['screen_share_audio_receive_expired', 'screen_share_audio_receive_approved'] }
	expected << ['screen_share_audio_playback_completed', 'screen_share_video_resumed',
		'screen_share_stopped', 'screen_share_stopped_session_switch']
	wait_path(active, false, sessionipc.monotonic_millis() + 15_000)!
	wait_sharing_record(journal, 'screen_share_stopped_session_switch', 1)!
	uptimes := check_sharing_records(journal, uid, expected)!
	if expire_first {
		elapsed := uptimes[4] - uptimes[3]
		if elapsed < 29_900 || elapsed > 32_000 { return error('audio approval expired after ${elapsed} ms') }
		report('GRAPHICAL SSH owner-only journal records audio expiry after ${elapsed} ms')
	}
	report('GRAPHICAL SSH owner-only journal contains one audio playback between pause and resume')
}

fn graphical_pause_clipboard(active string, uid u32) ! {
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	wait_sharing_record(journal, 'screen_share_video_paused', 1)!
	report('GRAPHICAL SSH local video pause recorded')
	wait_sharing_record(journal, 'screen_share_clipboard_send_approved', 1)!
	report('GRAPHICAL SSH local clipboard send approved')
	wait_sharing_record(journal, 'screen_share_clipboard_send_completed', 1)!
	report('GRAPHICAL SSH local clipboard send completed')
	wait_sharing_record(journal, 'screen_share_video_resumed', 1)!
	report('GRAPHICAL SSH local video resume recorded')
	check_sharing_journal(active, uid, journal, ['screen_share_started', 'screen_share_handshake_completed',
		'screen_share_video_paused', 'screen_share_clipboard_send_approved', 'screen_share_clipboard_send_completed',
		'screen_share_video_resumed', 'screen_share_stopped', 'screen_share_stopped_session_switch'])!
	report('GRAPHICAL SSH owner-only journal contains one clipboard send between pause and resume')
}

fn graphical_limit_view(active string, uid u32) ! {
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	wait_sharing_record(journal, 'screen_share_view_limited', 1)!
	report('GRAPHICAL SSH local viewing deadline recorded')
	check_sharing_journal(active, uid, journal, ['screen_share_started', 'screen_share_handshake_completed',
		'screen_share_view_limited', 'screen_share_stopped', 'screen_share_stopped_session_switch'])!
	report('GRAPHICAL SSH owner-only journal contains one viewing deadline and one lock stop')
}

fn graphical_expire_view(path string, active string, uid u32) ! {
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	wait_sharing_record(journal, 'screen_share_view_limited', 1)!
	report('GRAPHICAL SSH local viewing deadline recorded')
	// The fixture runs without a collector. Avoid repeatedly parsing retained
	// journal records during the five minutes before expiry is expected.
	time.sleep(280 * time.second)
	report('GRAPHICAL SSH checking the journal near the viewing deadline')
	wait_sharing_record_for(journal, 'screen_share_view_expired', 1, 35_000)!
	if os.read_file(active)!.trim_space() != uid.str() || os.exists(path) {
		return error('viewing expiry changed the active seat or left an invitation available')
	}
	report('GRAPHICAL SSH viewing limit expired with active seat and retired invitation')
	// The host locks only after checking EOF and probing the original SSH forward.
	wait_path(active, false, sessionipc.monotonic_millis() + 15000)!
	uptimes := check_sharing_records(journal, uid, ['screen_share_started',
		'screen_share_handshake_completed', 'screen_share_view_limited', 'screen_share_stopped',
		'screen_share_view_expired'])!
	elapsed_ms := uptimes[4] - uptimes[2]
	if uptimes[2] <= 0 || elapsed_ms < 299_750 || elapsed_ms > 305_000 {
		return error('guest journal recorded viewing expiry ${elapsed_ms} ms after choosing the five-minute limit')
	}
	report('GRAPHICAL SSH owner-only journal recorded expiry at ${elapsed_ms} ms')
}

enum GraphicalReinviteMode {
	approved
	pending
	consent_deadline
	invitation_deadline
}

fn graphical_unused_invitation(path string, active string, uid u32, invited i64) ! {
	listener := os.lstat(path)!
	seat_inode := os.lstat(active)!.inode
	if listener.uid != uid || listener.mode & 0o170000 != 0o140000 {
		return error('the unused invitation did not start with an owner socket')
	}
	// Watch the socket path without connecting to it. A connection would start
	// the separate local-consent timer and remove this listening socket.
	wait_path(path, false, invited + 125_000)!
	elapsed_ms := sessionipc.monotonic_millis() - invited
	if elapsed_ms < 119_750 || elapsed_ms > 125_000
		|| os.lstat(active)!.inode != seat_inode || os.read_file(active)!.trim_space() != uid.str() {
		return error('unused invitation retired at ${elapsed_ms} ms or changed the active seat')
	}
	report('GRAPHICAL SSH unused invitation socket retired at ${elapsed_ms} ms without a viewer')
}

fn graphical_reinvite(path string, active string, uid u32, mode GraphicalReinviteMode) ! {
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	mut expected := []string{}
	pending := mode != .approved
	if pending {
		if os.exists(journal) && sharing_records(journal)!.len != 0 {
			return error('screen sharing was journaled before local consent')
		}
	} else {
		wait_sharing_record(journal, 'screen_share_viewer_disconnected', 1)!
		expected << ['screen_share_started', 'screen_share_handshake_completed',
			'screen_share_stopped', 'screen_share_viewer_disconnected']
	}
	if os.read_file(active)!.trim_space() != uid.str() || os.exists(path) {
		return error('disconnect changed the active seat or left the old invitation available')
	}
	report(match mode {
		.approved { 'GRAPHICAL SSH first viewer disconnected with the desktop seat active' }
		.invitation_deadline { 'GRAPHICAL SSH expired unused invitation has no share journal entry' }
		else { 'GRAPHICAL SSH pending consent has no share journal entry' }
	})
	reinvite_timeout := if mode in [.consent_deadline, .invitation_deadline]! { 50_000 } else { 20_000 }
	wait_path(path, true, sessionipc.monotonic_millis() + reinvite_timeout)!
	if mode in [.consent_deadline, .invitation_deadline]! {
		if os.exists(journal) && sharing_records(journal)!.len != 0 {
			return error('screen sharing was journaled before the replacement viewer arrived')
		}
		report(if mode == .consent_deadline { 'GRAPHICAL SSH expired consent produced no share journal entry' }
			else { 'GRAPHICAL SSH new invitation still has no share journal entry' })
	}
	report('GRAPHICAL SSH replacement invitation ready')
	wait_path(path, false, sessionipc.monotonic_millis() + 15000)!
	report('GRAPHICAL SSH replacement viewer waiting for local consent')
	expected << ['screen_share_started',
		'screen_share_handshake_completed', 'screen_share_stopped', 'screen_share_stopped_session_switch']
	check_sharing_journal(active, uid, journal, expected)!
	report(if pending { 'GRAPHICAL SSH owner-only journal contains only the replacement share' }
		else { 'GRAPHICAL SSH owner-only journal contains two approved viewers and one disconnect' })
}

fn managed_graphical_desktop_pid(manager int, uid u32) !int {
	pids := checked(['/bin/busybox', 'pidof', 'vinix-desktop'])!.fields()
	mut matching := []int{}
	for text in pids {
		pid := text.int()
		if pid <= 1 || text != pid.str() { continue }
		process := '/proc/${pid}'
		status := os.read_file(process + '/status') or { continue }
		if status.contains('\nPPid:\t${manager}\n')
			&& status.contains('\nUid:\t${uid}\t${uid}\t${uid}\t${uid}\n')
			&& os.real_path(process + '/exe') == '/usr/bin/vinix-desktop' {
			matching << pid
		}
	}
	if matching.len != 1 { return error('expected one ordinary compositor owned by the session manager') }
	return matching[0]
}

fn graphical_reload(path string, active string, ready string, manager int, uid u32) ! {
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	wait_sharing_record(journal, 'screen_share_video_paused', 1)!
	pid := managed_graphical_desktop_pid(manager, uid)!
	active_inode := os.lstat(active)!.inode
	if os.exists(reload_request_path) { return error('stale graphical reload request') }
	report('GRAPHICAL SSH reload armed after local video pause')
	wait_path(reload_request_path, true, sessionipc.monotonic_millis() + 20000)!
	if os.lstat(reload_request_path)!.uid != uid { return error('reload request did not come from the ordinary fixture account') }
	os.rm(reload_request_path)!
	// The old ready file predates reload. Only the replacement's first
	// frame can publish a fresh copy for this still-active ordinary seat.
	os.rm(ready)!
	if managed_graphical_desktop_pid(manager, uid)! != pid || C.kill(pid, C.SIGHUP) != 0 {
		return error('could not signal the verified compositor for reload')
	}
	wait_sharing_record(journal, 'screen_share_stopped_session_end', 1)!
	deadline := sessionipc.monotonic_millis() + 15000
	for (os.read_file(ready) or { '' }) != 'ready\n' {
		if sessionipc.monotonic_millis() >= deadline { return error('replacement compositor did not publish its first frame') }
		time.sleep(25 * time.millisecond)
	}
	if os.lstat(ready)!.uid != uid || managed_graphical_desktop_pid(manager, uid)! != pid
		|| os.lstat(active)!.inode != active_inode || os.read_file(active)!.trim_space() != uid.str()
		|| os.exists(path) {
		return error('reload replaced the managed process or seat, or left the old invitation available')
	}
	check_sharing_records(journal, uid, ['screen_share_started', 'screen_share_handshake_completed',
		'screen_share_video_paused', 'screen_share_stopped', 'screen_share_stopped_session_end'])!
	report('GRAPHICAL SSH owner-only journal contains one compositor teardown after local video pause')
	report('GRAPHICAL SSH compositor replaced with the ordinary seat active')
}

fn graphical_local_stop(path string, active string, manager int, uid u32) ! {
	journal := '/home/${owner}/.vinix-diagnostics/events.jsonl'
	pid := managed_graphical_desktop_pid(manager, uid)!
	active_inode := os.lstat(active)!.inode
	wait_sharing_record(journal, 'screen_share_video_paused', 1)!
	report('GRAPHICAL SSH local video pause recorded')
	wait_sharing_record(journal, 'screen_share_stopped_locally', 1)!
	if os.exists(path) || os.lstat(active)!.inode != active_inode
		|| os.read_file(active)!.trim_space() != uid.str() || managed_graphical_desktop_pid(manager, uid)! != pid {
		return error('local stop did not retire the invitation and preserve the compositor and active seat')
	}
	check_sharing_records(journal, uid, ['screen_share_started', 'screen_share_handshake_completed',
		'screen_share_video_paused', 'screen_share_stopped', 'screen_share_stopped_locally'])!
	report('GRAPHICAL SSH local stop retired the invitation with the ordinary seat active')
}

fn graphical_share(uid u32) ! {
	configure_graphical_password()!
	$if graphical_ssh_file_send ? || graphical_ssh_cancel_transfers ? || graphical_ssh_pause_audio ? || graphical_ssh_pause_clipboard ? || graphical_ssh_pause_file ? || graphical_ssh_expire_file_receive ? || graphical_ssh_expire_view ? || graphical_ssh_expire_control ? || graphical_ssh_reinvite_pending ? || graphical_ssh_reload ? || graphical_ssh_stop_paused ? {
		// QMP captures the desktop after RFB sends the frame. Hide clock
		// seconds in fixtures that compare every pixel across those captures.
		preferences := '/home/${owner}/.vinix-desktop-settings'
		os.write_file(preferences, 'version=1\nclock_show_seconds=false\n')!
		os.chmod(preferences, 0o600)!
		os.chown(preferences, int(uid), int(uid))!
	}
	// The QEMU runner owns cleanup. Terminating the live session manager
	// in PID 1 would switch off the machine before the locked screen is read.
	mut manager := os.new_process('/usr/sbin/vinix-session')
	manager.set_args(['graphical', '--desktop', '/usr/bin/vinix-desktop'])
	report('GRAPHICAL SSH wait for login')
	manager.run()
	ready := runtime(uid) + '/vinix-desktop-ready'
	wait_path(ready, true, sessionipc.monotonic_millis() + 45000)!
	active := '/run/vinix/session/active'
	if os.read_file(active)!.trim_space() != uid.str() || !manager.is_alive() {
		return error('ordinary desktop did not establish an active seat')
	}
	report('GRAPHICAL SSH ordinary desktop ready UID=${uid}')
	path := socket_path(uid)
	wait_path(path, true, sessionipc.monotonic_millis() + 20000)!
	$if external_graphical_ssh ? {
		invited := sessionipc.monotonic_millis()
		report('GRAPHICAL SSH invitation ready')
		$if graphical_ssh_reinvite_unused ? {
			graphical_unused_invitation(path, active, uid, invited)!
		} $else {
			wait_path(path, false, invited + 30000)!
			report('GRAPHICAL SSH viewer waiting for local consent')
		}
		$if graphical_ssh_audio ? {
			graphical_audio(path, active, uid)!
		} $else $if graphical_ssh_audio_failure ? {
			graphical_audio_failure(path, active, uid)!
		} $else $if graphical_ssh_cancel_transfers ? {
			graphical_cancel_transfers(path, active, uid)!
		} $else $if graphical_ssh_clipboard ? {
			graphical_clipboard(active, uid)!
		} $else $if graphical_ssh_clipboard_send ? {
			graphical_clipboard_send(active, uid)!
		} $else $if graphical_ssh_control_takeback ? {
			graphical_control_takeback(active, uid)!
		} $else $if graphical_ssh_expire_control ? {
			graphical_expire_control(active, uid)!
		} $else $if graphical_ssh_file ? {
			graphical_file(path, active, uid, false)!
		} $else $if graphical_ssh_expire_file_receive ? {
			graphical_file_receive_expiry(path, active, uid)!
		} $else $if graphical_ssh_file_send ? {
			mode := $if graphical_ssh_pause_file_send ? { GraphicalOutgoingFileMode.paused }
				$else $if graphical_ssh_expire_file_send ? { GraphicalOutgoingFileMode.expiring }
				$else { GraphicalOutgoingFileMode.active }
			graphical_file_send(path, active, uid, mode)!
		} $else $if graphical_ssh_reinvite ? {
			graphical_reinvite(path, active, uid, .approved)!
		} $else $if graphical_ssh_reinvite_pending ? {
			mode := $if graphical_ssh_reinvite_expired ? { GraphicalReinviteMode.consent_deadline }
				$else $if graphical_ssh_reinvite_unused ? { GraphicalReinviteMode.invitation_deadline }
				$else { GraphicalReinviteMode.pending }
			graphical_reinvite(path, active, uid, mode)!
		} $else $if graphical_ssh_reload ? {
			graphical_reload(path, active, ready, manager.pid, uid)!
			if !manager.is_alive() { return error('session manager exited during compositor reload') }
			return
		} $else $if graphical_ssh_stop_paused ? {
			graphical_local_stop(path, active, manager.pid, uid)!
			if !manager.is_alive() { return error('session manager exited during local screen sharing stop') }
			return
		} $else $if graphical_ssh_pause ? {
			graphical_pause(active, uid)!
		} $else $if graphical_ssh_pause_audio ? {
			expire_first := $if graphical_ssh_expire_audio ? { true } $else { false }
			graphical_pause_audio(path, active, uid, expire_first)!
		} $else $if graphical_ssh_pause_clipboard ? {
			graphical_pause_clipboard(active, uid)!
		} $else $if graphical_ssh_pause_file ? {
			graphical_file(path, active, uid, true)!
		} $else $if graphical_ssh_limit_view ? {
			graphical_limit_view(active, uid)!
		} $else $if graphical_ssh_expire_view ? {
			graphical_expire_view(path, active, uid)!
		} $else {
			wait_path(active, false, sessionipc.monotonic_millis() + 15000)!
		}
		if os.exists(path) || !manager.is_alive() {
			return error('local lock did not leave a live manager and retired invitation')
		}
		report('GRAPHICAL SSH lock retired the active seat and invitation')
		return
	}
	mut tunnel := start_forward(owner, 22244, path)
	defer { stop_child(mut tunnel) }
	mut viewer := connect_viewer(mut tunnel, 22244)!
	defer { viewer.close() or {} }
	wait_path(path, false, sessionipc.monotonic_millis() + 5000)!
	if readable(viewer.sock.handle, 300) { return error('RFB data arrived before local approval') }
	report('GRAPHICAL SSH viewer waiting for local consent')
	read_desktop_frame(mut viewer)!
	report('GRAPHICAL SSH real framebuffer received')
	wait_path(active, false, sessionipc.monotonic_millis() + 20000)!
	disconnected(viewer)!
	if os.exists(path) || !manager.is_alive() {
		return error('local lock did not leave a live manager and retired invitation')
	}
	report('GRAPHICAL SSH lock retired the active seat and viewer')
}
