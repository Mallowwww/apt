local util = require "system.util"
local apt_config = require "apt.config"

local args = assert(util.argparse({
    empty = false,
    ["no-empty"] = false,
    format = true,
    h = false, help = "@h",
    v = false, version = "@v",
    c = true, ["config-file"] = "@c",
    o = "multiple", option = "@o"
}, ...))

if args.v then
    print("apt-config 1.0")
    return
end

if not args[1] or args.h then
    print[[
Usage: apt-config [options] command

apt-config is an interface to the configuration settings used by
all APT tools, mainly intended for debugging and shell scripting.

Most used commands:
  shell - get configuration values via shell evaluation
  dump - show the active configuration setting

See apt-config(8) for more information about the available commands.
Configuration options and syntax is detailed in apt.conf(5).
Information about how to configure sources can be found in sources.list(5).
Package and version choices can be expressed via apt_preferences(5).
Security details are available in apt-secure(8).
]]
    return
end

apt_config:load()
if args.c then
    local file = assert(io.open(args.c, "r"))
    local data = file:read("*a")
    file:close()
    apt_config:append(data)
end
if args.o then
    for _, v in ipairs(args.o) do
        local name, value = v:match("^([A-Za-z0-9/%-:%._+])=(.*)$")
        if not name then error("Invalid option: " .. v) end
        local keys = {}
        for k in name:match("[^:]+") do keys[#keys+1] = k end
        local tab = apt_config
        for i = 1, #keys - 1 do
            local k = keys[i]:lower()
            if not tab[k] then tab[k] = {} end
            tab = tab[k]
        end
        tab[keys[#keys]] = value
    end
end

if args[1] == "dump" then
    local format = args.f or '%f "%v";%n'
    local function fmttab(prefix, name, value)
        return {
            ["%f"] = prefix .. name,
            ["%t"] = name,
            ["%v"] = value,
            ["%n"] = "\n",
            ["%%"] = "%"
        }
    end
    local function dump(prefix, t)
        for k, v in pairs(t) do
            if type(v) == "table" then
                local vv = v._ or ""
                if not args["no-empty"] or vv ~= "" then
                    local s = format:gsub("%%%a", fmttab(prefix, k, vv))
                    io.write(s)
                end
                dump(prefix .. k .. "::", v)
            elseif type(v) == "string" and (not args["no-empty"] or v ~= "") then
                local s = format:gsub("%%%a", fmttab(prefix, k, v))
                io.write(s)
            end
        end
    end
    dump("", apt_config)
else error("Unknown command '" .. args[1] .. "'") end
