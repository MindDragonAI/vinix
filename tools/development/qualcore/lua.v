// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (c) 2026 Alexander Medvednikov
module qualcore

import os

const lua_main = '
package.path = assert(arg[1])
package.cpath = ""
local answer = require("answer")
local value = answer.total({7, 11, 24})
assert(value == 42)
local result = assert(io.open(arg[2], "wb"))
assert(result:write(tostring(value)))
assert(result:close())
print("VINIX-TOOLCHAIN:PASS")
'

const lua_module = '
local function total(values)
    local sum = 0
    for _, value in ipairs(values) do
        sum = sum + value
    end
    return sum
end

return {total = total}
'

fn (mut runner Runner) lua_project() ! {
	lua := tool('lua')!
	luac := tool('luac')!
	os.mkdir(runner.work + '/source')!
	os.mkdir(runner.work + '/bytecode')!
	runner.write('source/project.lua', lua_main)!
	runner.write('source/answer.lua', lua_module)!
	if runner.command(lua, ['-E', 'source/project.lua', 'source/?.lua', 'source.data'])!.trim_space() != marker
		|| os.read_file(runner.work + '/source.data')! != '42' {
		return error('Lua source execution returned unexpected output')
	}
	for name in ['project', 'answer'] {
		output := 'bytecode/' + name + '.luac'
		runner.command(luac, ['-o', output, 'source/' + name + '.lua'])!
		mut bytecode := os.open(runner.work + '/' + output)!
		defer { bytecode.close() }
		mut header := []u8{len: 4}
		if bytecode.read(mut header)! != header.len || header != [u8(0x1b), `L`, `u`, `a`] {
			return error('invalid Lua bytecode header: ' + output)
		}
	}
	if runner.command(lua, ['-E', 'bytecode/project.luac', 'bytecode/?.luac', 'project.data'])!.trim_space() != marker
		|| os.read_file(runner.work + '/project.data')! != '42' {
		return error('Lua bytecode execution returned unexpected output')
	}
}
