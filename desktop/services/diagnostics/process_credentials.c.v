// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import desktop.activityproc

const process_credentials_syntax = 'process-credentials-json PID'

struct ProcessCredentialsReport {
	version        int = 1
	pid            int
	filesystem_uid ?u64
	filesystem_gid ?u64
	umask          ?string
	capabilities   ?ProcessCapabilityMasks
}

struct ProcessCapabilityMasks {
	inheritable ?string
	permitted   ?string
	effective   ?string
	bounding    ?string
	ambient     ?string
}

fn format_capability_mask(mask ?u64) ?string {
	value := mask?
	return value.hex_full()
}

fn format_capability_masks(caps activityproc.ProcessCapabilities) ?ProcessCapabilityMasks {
	if caps == activityproc.ProcessCapabilities{} { return none }
	return ProcessCapabilityMasks{
		inheritable: format_capability_mask(caps.inheritable)
		permitted:   format_capability_mask(caps.permitted)
		effective:   format_capability_mask(caps.effective)
		bounding:    format_capability_mask(caps.bounding)
		ambient:     format_capability_mask(caps.ambient)
	}
}

fn (report ProcessCredentialsReport) release() {
	if mask := report.umask { unsafe { mask.free() } }
	if caps := report.capabilities {
		for mask in [caps.inheritable, caps.permitted, caps.effective, caps.bounding, caps.ambient]! {
			if value := mask { unsafe { value.free() } }
		}
	}
}

fn process_credentials_report(pid int, identity u64, text string) !ProcessCredentialsReport {
	if live_process_identity(pid, parse_task_status(text)!)! != identity {
		return error('process changed during credential inspection')
	}
	status := activityproc.process_status(text)
	credentials := status.filesystem_credentials
	if credentials == activityproc.ProcessFilesystemCredentials{}
		&& status.capabilities == activityproc.ProcessCapabilities{} {
		return error('process credentials are unavailable')
	}
	return ProcessCredentialsReport{
		pid:            pid
		filesystem_uid: credentials.uid
		filesystem_gid: credentials.gid
		umask:          if mask := credentials.umask { ?string('${mask:04o}') } else { none }
		capabilities:   format_capability_masks(status.capabilities)
	}
}

fn read_process_credentials(args []string) !ProcessCredentialsReport {
	if args.len != 1 { return error('usage: vinix-diagnostics ${process_credentials_syntax}') }
	pid := positive_id(args[0])!
	inspection := open_process_inspection(pid, 'credentials')!
	defer { inspection.close() }
	mut data := [2048]u8{}
	defer { clear_task_bytes(&data[0], uint(data.len)) }
	text := read_task_status_text(inspection.status_fd, &data[0], data.len)!
	inspection.verify('credentials')!
	return process_credentials_report(pid, inspection.identity, text)
}
