// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module admincli

import tools.releaseversion

pub enum ReleaseComparison {
	unknown
	same_release
	cached_newer
	installed_newer
	different_channel
}

pub struct ObservedRelease {
	parsed releaseversion.Version @[skip]
pub:
	tag     string
	channel string
}

pub struct ReleaseStatus {
pub:
	version       int = 1
	installed     ?ObservedRelease @[json_null]
	cached_latest ?ObservedRelease @[json_null]
	comparison    ReleaseComparison
}

pub struct ReleaseStatusExport {
pub:
	version             int = 1
	installed_known     bool
	cached_latest_known bool
	update_available    bool
	notice_claimed      ?bool @[json_null]
}

pub fn (status ReleaseStatus) export_status(notice_claimed ?bool) ReleaseStatusExport {
	available := status.comparison == .cached_newer
	return ReleaseStatusExport{
		installed_known:     status.installed != none
		cached_latest_known: status.cached_latest != none
		update_available:    available
		notice_claimed:      if available { notice_claimed } else { none }
	}
}

fn observed_release(input ?string) ?ObservedRelease {
	tag := input?
	parsed := releaseversion.parse(tag) or { return none }
	return ObservedRelease{parsed: parsed, tag: tag, channel: parsed.channel}
}

pub fn release_status(installed_tag ?string, cached_tag ?string) ReleaseStatus {
	installed := observed_release(installed_tag)
	cached := observed_release(cached_tag)
	mut comparison := ReleaseComparison.unknown
	if current := installed {
		if latest := cached {
			comparison = if current.channel != latest.channel {
				.different_channel
			} else if latest.parsed.newer_than(current.parsed) {
				.cached_newer
			} else if current.parsed.newer_than(latest.parsed) {
				.installed_newer
			} else {
				.same_release
			}
		}
	}
	return ReleaseStatus{installed: installed, cached_latest: cached, comparison: comparison}
}
