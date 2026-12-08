// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import alpinecore
import apkprovenance
import os
import sourcecommand

const max_archive_bytes = 256 * 1024 * 1024

struct LayerSelection {
	name  string
	roots []string
}

fn release_key(architecture string) !(string, string) {
	return match architecture {
		'aarch64' { '616ae350', 'd11f6b21c61b4274e182eb888883a8ba8acdbf820dcc7a6d82a7d9fc2fd2836d' }
		'x86_64' { '6165ee59', '207e4696d3c05f7cb05966aee557307151f1f00217af4143c1bcaf33b8df733f' }
		else { return error('unsupported Alpine userland architecture: ${architecture}') }
	}
}

fn layer_selections(architecture string, mode string) ![]LayerSelection {
	toolchain := LayerSelection{'toolchain', if architecture == 'aarch64' {
		['build-base', 'vim', 'btop']
	} else {
		['build-base']
	}}
	utilities := LayerSelection{'utilities', if architecture == 'aarch64' {
		['zsh', 'vim', 'btop']
	} else {
		['zsh', 'vim', 'btop', 'libuuid']
	}}
	return match mode {
		'all' { [toolchain, utilities] }
		'toolchain' { [toolchain] }
		'utilities' { [utilities] }
		else { return error('expected all, toolchain or utilities') }
	}
}

fn snapshot_input(cache string, destination string, url string) !bool {
	stored := os.join_path(cache, os.file_name(destination))
	if info := os.lstat(stored) {
		if info.get_filetype() != .regular || os.file_size(stored) > max_archive_bytes {
			return error('invalid cached Alpine input: ${stored}')
		}
		os.cp(stored, destination)!
		return false
	} else {
		if err.code() != C.ENOENT { return err }
	}
	println('    fetching ${os.file_name(destination)}')
	result := sourcecommand.capture(['curl', '-fsSL', '--retry', '3', '--max-filesize',
		max_archive_bytes.str(), '-o', destination, '--', url], os.environ(), 300, 64 * 1024,
		unsafe { nil })!
	if result.status != 0 { return error('fetching ${url}: ${result.stderr.trim_space()}') }
	return true
}

fn C.mkdtemp(&char) &char

fn publish_downloads(cache string, archives string, names []string) ! {
	if names.len == 0 { return }
	mut template := (os.join_path(cache, '.alpine-userland.XXXXXX') + '\x00').bytes()
	if isnil(C.mkdtemp(template.data)) { return os.error_posix() }
	publication := template[..template.len - 1].bytestr()
	defer { os.rmdir_all(publication) or {} }
	for name in names {
		// A later edit to the public cache cannot alter the authenticated copy
		// used to write the installed provenance receipt.
		private := os.join_path(publication, name)
		os.cp(os.join_path(archives, name), private)!
		os.link(private, os.join_path(cache, name)) or {
			if err.code() != C.EEXIST { return err }
		}
	}
}

fn prepare(architecture string, repository string, cache string, work string, mode string) ! {
	key_id, key_sha256 := release_key(architecture)!
	key := '${os.dir(@FILE)}/alpine-keys/alpine-devel@lists.alpinelinux.org-${key_id}.rsa.pub'
	layers := layer_selections(architecture, mode)!
	archives := os.join_path(work, 'archives')
	os.mkdir(archives)!
	mut downloaded := []string{}
	mut packages := []alpinecore.Package{}
	for name in ['main', 'community'] {
		filename := '${name}_APKINDEX.tar.gz'
		archive := os.join_path(archives, filename)
		if snapshot_input(cache, archive, '${repository}/${name}/${architecture}/APKINDEX.tar.gz')! {
			downloaded << filename
		}
		index := apkprovenance.read_signed_index(archive, key, key_sha256)!
		packages << alpinecore.parse_text(index, name)!
	}

	mut selected := map[string]bool{}
	mut identities := ''
	for layer in layers {
		mut manifest := ''
		for package in alpinecore.resolve(packages, layer.roots)! {
			name := '${package.name}-${package.version}.apk'
			manifest += '${package.repository}\t${name}\n'
			if name in selected { continue }
			identities += apkprovenance.signed_package_row(package.repository, name,
				package.archive_identity)!
			if snapshot_input(cache, os.join_path(archives, name),
				'${repository}/${package.repository}/${architecture}/${name}')! {
				downloaded << name
			}
			selected[name] = true
		}
		os.write_file(os.join_path(work, '${layer.name}.packages'), manifest)!
	}
	selection := os.join_path(work, 'package-identities')
	os.write_file(selection, identities)!
	count := apkprovenance.verify_packages(architecture, selection, archives,
		os.join_path(work, 'payloads'), key, key_sha256)!
	publish_downloads(cache, archives, downloaded)!
	println('verified ${count} Alpine userland packages for ${architecture}')
}

fn main() {
	if os.args.len != 6 {
		eprintln('usage: prepare-alpine-userland ARCH REPOSITORY_ROOT DOWNLOADS WORKSPACE all|toolchain|utilities')
		exit(2)
	}
	prepare(os.args[1], os.args[2].trim_right('/'), os.args[3], os.args[4], os.args[5]) or {
		eprintln('prepare-alpine-userland: ${err}')
		exit(1)
	}
}
