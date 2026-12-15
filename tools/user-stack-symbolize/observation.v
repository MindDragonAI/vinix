// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module main

import crypto.sha256
import encoding.base64
import json2

const observation_sample_limit = 31
const observation_limit = 32 * 1024
const encoded_maps_limit = 4 * ((maps_limit + 2) / 3)
const capture_limit = encoded_maps_limit + observation_limit + 512

struct ObservedTask {
	version int @[required]
	pid     int @[required]
	tid     int @[required]
}

struct ObservationSample {
	elapsed_ms i64          @[required]
	task       ObservedTask @[required]
	stack      Stack        @[required]
}

struct Observation {
	version int                 @[required]
	samples []ObservationSample @[required]
}

struct CapturedObservation {
	version       int         @[required]
	boot_id       string      @[required]
	accounting_id string      @[required]
	maps_base64   string      @[required]
	observation   Observation @[required]
}

struct ResolvedSample {
	elapsed_ms i64
	status     string
	frames     []Frame
}

struct ObservationReport {
	version            int = 1
	pid                int
	tid                int
	observation_sha256 string
	maps_sha256        string
	boot_id            ?string
	accounting_id      ?string
	samples            []ResolvedSample
}

fn parse_observation(data string) !Observation {
	observation := json2.decode[Observation](data) or { return error('invalid stack observation JSON') }
	validate_observation(observation)!
	return observation
}

fn validate_observation(observation Observation) ! {
	if observation.version != 1 || observation.samples.len < 2
		|| observation.samples.len > observation_sample_limit {
		return error('invalid version 1 stack observation')
	}
	target := observation.samples[0].task
	mut previous := i64(-1)
	for sample in observation.samples {
		if sample.elapsed_ms <= previous {
			return error('stack observation times must be nonnegative and increasing')
		}
		previous = sample.elapsed_ms
		validate_stack(sample.stack)!
		if sample.task.version != 1 || sample.task.pid != target.pid || sample.task.tid != target.tid
			|| sample.task.pid != sample.stack.pid || sample.task.tid != sample.stack.tid {
			return error('stack observation must describe the same task throughout')
		}
	}
}

fn validate_capture_boot_id(id string) ! {
	if id.len != 36 || id[14] != `4` || id[19] !in [`8`, `9`, `a`, `b`] {
		return error('invalid capture boot ID')
	}
	for index, byte in id {
		valid := if index in [8, 13, 18, 23] { byte == `-` } else { hex_digit(byte) }
		if !valid { return error('invalid capture boot ID') }
	}
}

fn parse_captured_observation(data string) !(CapturedObservation, []u8) {
	capture := json2.decode[CapturedObservation](data) or { return error('invalid stack capture JSON') }
	if capture.version != 1 { return error('unsupported stack capture version') }
	validate_capture_boot_id(capture.boot_id)!
	validate_accounting_id(capture.accounting_id)!
	validate_observation(capture.observation)!
	if capture.maps_base64.len == 0 || capture.maps_base64.len > encoded_maps_limit {
		return error('invalid captured maps size')
	}
	maps := base64.decode(capture.maps_base64)
	if maps.len == 0 || maps.len > maps_limit || base64.encode(maps) != capture.maps_base64 {
		return error('invalid captured maps encoding')
	}
	return capture, maps
}

fn symbolize_observation(args []string, source_lines bool, captured_maps bool) !ObservationReport {
	if captured_maps {
		data := pinned_bytes(args[0], args[1], capture_limit, 'stack capture')!
		capture, maps := parse_captured_observation(data.bytestr())!
		resolved := resolve_observation(capture.observation, maps, args[1], sha256.sum(maps).hex(), args[2..], source_lines)!
		return ObservationReport{...resolved, boot_id: capture.boot_id, accounting_id: capture.accounting_id}
	}
	data := pinned_bytes(args[0], args[1], observation_limit, 'observation')!
	observation := parse_observation(data.bytestr())!
	maps := pinned_bytes(args[2], args[3], maps_limit, 'maps')!
	return resolve_observation(observation, maps, args[1], args[3], args[4..], source_lines)
}

fn resolve_observation(observation Observation, maps []u8, observation_sha256 string, maps_sha256 string, artifacts []string, source_lines bool) !ObservationReport {
	mappings := parse_maps(maps.bytestr())!
	mut unique := []string{}
	mut index := map[string]int{}
	for sample in observation.samples {
		for address in sample.stack.frames {
			if address !in index {
				index[address] = unique.len
				unique << address
			}
		}
	}
	frames := symbolize_mapped_frames(artifacts, mappings, unique, source_lines)!
	mut samples := []ResolvedSample{cap: observation.samples.len}
	for sample in observation.samples {
		samples << ResolvedSample{
			elapsed_ms: sample.elapsed_ms
			status:     sample.stack.status
			frames:     sample.stack.frames.map(frames[index[it]])
		}
	}
	return ObservationReport{
		pid:                observation.samples[0].task.pid
		tid:                observation.samples[0].task.tid
		observation_sha256: observation_sha256
		maps_sha256:        maps_sha256
		samples:            samples
	}
}
