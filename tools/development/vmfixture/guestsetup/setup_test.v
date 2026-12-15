// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module guestsetup

fn test_direct_agent_requires_exact_read_only_commands_and_isolated_interfaces() ! {
	info := '{"version":"fixture","supported_commands":[' +
		'{"name":"guest-ping","enabled":true},{"name":"guest-info","enabled":true},' +
		'{"name":"guest-sync-delimited","enabled":true},' +
		'{"name":"guest-network-get-interfaces","enabled":true},' +
		'{"name":"guest-shutdown","enabled":false}]}'
	mut replies := {
		'guest-info':    info
		'guest-network': '[{"name":"lo"}]'
		'guest-ping':    '{}'
	}
	assert check_direct(replies)! == 'fixture'
	replies['guest-network'] = '[{"name":"lo"},{"name":"eth0"}]'
	if _ := check_direct(replies) {
		assert false, 'accepted an additional guest network interface'
	}
	if _ := check_direct_network(replies, true) {
		assert false, 'accepted an unconfigured adapter on the private QEMU network'
	}
	private_network := '[{"name":"lo"},{"name":"eth0","ip-addresses":[{"ip-address":"10.0.2.15"}]}]'
	replies['guest-network'] = private_network
	assert check_direct_network(replies, true)! == 'fixture'
	replies['guest-network'] = private_network.replace('10.0.2.15', '10.0.2.16')
	if _ := check_direct_network(replies, true) {
		assert false, 'accepted an unexpected IPv4 address on the private QEMU network'
	}
	replies['guest-network'] = private_network[..private_network.len - 1] + ',{"name":"eth1"}]'
	if _ := check_direct_network(replies, true) {
		assert false, 'accepted an additional adapter on the private QEMU network'
	}
	replies['guest-network'] = '[{"name":"lo"}]'
	replies['guest-info'] = info.replace('"guest-shutdown","enabled":false', '"guest-shutdown","enabled":true')
	if _ := check_direct(replies) {
		assert false, 'accepted an additional agent command'
	}
}
