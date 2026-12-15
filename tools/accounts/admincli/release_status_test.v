// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module admincli

import json2

fn test_release_status_uses_numeric_order_within_the_same_channel() {
	assert release_status('iso-2026-12-01-2', 'iso-2026-12-01-10').comparison == .cached_newer
	assert release_status('iso-2026-12-02', 'iso-2026-12-01-10').comparison == .installed_newer
	assert release_status('iso-preview-2026-12-01', 'iso-preview-2026-12-01').comparison == .same_release
	assert release_status('iso-preview-2026-12-01', 'iso-2026-12-02').comparison == .different_channel
}

fn test_release_status_json_excludes_invalid_tags_and_internal_version_fields() {
	valid := release_status('iso-preview-2024-02-29', 'iso-2024-02-30')
	assert json2.encode(valid) == '{"version":1,"installed":{"tag":"iso-preview-2024-02-29","channel":"preview"},"cached_latest":null,"comparison":"unknown"}'
	assert json2.encode(release_status('iso-invalid', none)) == '{"version":1,"installed":null,"cached_latest":null,"comparison":"unknown"}'
}

fn test_release_status_export_contains_availability_without_release_identity() {
	newer := release_status('iso-2026-12-01-2', 'iso-2026-12-01-10')
	assert json2.encode(newer.export_status(true)) == '{"version":1,"installed_known":true,"cached_latest_known":true,"update_available":true,"notice_claimed":true}'
	assert json2.encode(newer.export_status(false)).ends_with('"notice_claimed":false}')
	assert json2.encode(newer.export_status(none)).ends_with('"notice_claimed":null}')
	cross_channel := release_status('iso-preview-2026-12-01', 'iso-2026-12-02')
	assert json2.encode(cross_channel.export_status(true)) == '{"version":1,"installed_known":true,"cached_latest_known":true,"update_available":false,"notice_claimed":null}'
	assert json2.encode(release_status(none, 'invalid').export_status(false)) == '{"version":1,"installed_known":false,"cached_latest_known":false,"update_available":false,"notice_claimed":null}'
}
