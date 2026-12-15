// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import accountcore
import time
import tools.fleet.fleetcore
import tools.packages.pkgcore
import x.json2

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

const fleet_renewal_usage = '  vinix-ssh-directory --review-fleet-renewals RECEIPT_DIR SHA256 HORIZON_SECONDS HOST_ALIAS ACCOUNT CERTIFICATE [HOST_ALIAS ACCOUNT CERTIFICATE ...]\n'
const max_renewal_nominations = fleetcore.batch_limit * accountcore.max_ssh_reconciliation_batch

struct FleetRenewalNomination {
	host        string
	account     string
	certificate string
}

struct FleetRenewalRow {
	host    string
	account string
	status  accountcore.SshCertificateRenewal
}

struct FleetRenewalReport {
	format         int = 1
	receipt_sha256 string
	certificates   []FleetRenewalRow
}

fn parse_fleet_renewal_nominations(args []string) ![]FleetRenewalNomination {
	if args.len == 0 || args.len % 3 != 0 || args.len / 3 > max_renewal_nominations {
		return error('supply 1 to ${max_renewal_nominations} host, account and certificate triples')
	}
	mut nominations := []FleetRenewalNomination{cap: args.len / 3}
	mut seen := map[string]bool{}
	for index := 0; index < args.len; index += 3 {
		host, account, path := args[index], args[index + 1], args[index + 2]
		if host.len > 48 || !pkgcore.identifier(host) || !accountcore.valid_name(account) || path == '' {
			return error('invalid fleet renewal nomination')
		}
		key := '${host}\t${account}'
		if key in seen {
			return error('duplicate fleet renewal nomination for ${host}/${account}')
		}
		seen[key] = true
		nominations << FleetRenewalNomination{host, account, path}
	}
	nominations.sort_with_compare(fn (a &FleetRenewalNomination, b &FleetRenewalNomination) int {
		if a.host != b.host { return a.host.compare(b.host) }
		return a.account.compare(b.account)
	})
	return nominations
}

fn read_fleet_renewal_certificate(path string) !string {
	fd := C.open(path.str, C.O_RDONLY | C.O_NONBLOCK | C.O_NOFOLLOW | C.O_CLOEXEC)
	if fd < 0 {
		return error('cannot open the nominated SSH certificate')
	}
	defer { C.close(fd) }
	mut info := C.stat{}
	if C.fstat(fd, unsafe { &info }) != 0 || info.st_mode & C.S_IFMT != C.S_IFREG {
		return error('the nominated SSH certificate must be a regular file')
	}
	return accountcore.read_ssh_certificate_fd(fd)
}

fn fleet_renewal_rows(receipt FleetReceipt, nominations []FleetRenewalNomination, checked_at u64,
	horizon u32) ![]FleetRenewalRow {
	mut reviews := map[string]accountcore.SshDirectoryReview{}
	for entry in receipt.entries {
		if entry.report == '' { continue }
		for review in parse_review_batch(entry.report)! {
			reviews['${entry.host.name}\t${review.snapshot.account}'] = review
		}
	}
	mut rows := []FleetRenewalRow{cap: nominations.len}
	for nomination in nominations {
		target := '${nomination.host}/${nomination.account}'
		review := reviews['${nomination.host}\t${nomination.account}'] or {
			return error('${target}: enrollment is absent from the approved receipt')
		}
		if review.result != 'match' {
			return error('${target}: approved directory review reports ${review.result}')
		}
		identity := accountcore.SshOrganizationIdentity{
			principal: review.snapshot.principal
			fingerprint: receipt.authority
		}
		certificate := read_fleet_renewal_certificate(nomination.certificate) or {
			return error('${target}: ${err.msg()}')
		}
		status := identity.check_certificate_renewal(certificate, checked_at, horizon) or {
			return error('${target}: ${err.msg()}')
		}
		rows << FleetRenewalRow{nomination.host, nomination.account, status}
	}
	return rows
}

fn review_fleet_renewals(args []string) !string {
	if args.len < 3 { return error(usage) }
	nominations := parse_fleet_renewal_nominations(args[3..])!
	horizon := accountcore.parse_ssh_renewal_horizon(args[2])!
	receipt := load_approved_fleet_receipt(args[0], args[1])!
	now := time.utc().unix()
	if now < 0 { return error('set the workstation clock before reviewing renewal') }
	rows := fleet_renewal_rows(receipt, nominations, u64(now), horizon)!
	return json2.encode(FleetRenewalReport{receipt_sha256: args[1], certificates: rows}) + '\n'
}
