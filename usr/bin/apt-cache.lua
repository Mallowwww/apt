local filesystem = require "system.filesystem"
local util = require "system.util"
local apt_config = require "apt.config"
local apt_cache = require "apt.cache"
local muxzcat = require "muxzcat"
local libdeflate = require "LibDeflate"

local args = assert(util.argparse({
    p = true, ["pkg-cache"] = "@p",
    s = true, ["src-cache"] = "@s",
    q = false, quiet = "@q",
    i = false, important = "@i",
    ["no-pre-depends"] = false,
    ["no-depends"] = false,
    ["no-recommends"] = false,
    ["no-suggests"] = false,
    ["no-conflictss"] = false,
    ["no-breaks"] = false,
    ["no-replaces"] = false,
    ["no-enhances"] = false,
    implicit = false,
    f = false, full = "@f",
    a = false, ["all-versions"] = "@a",
    g = false, generate = "@g",
    ["no-generate"] = false,
    n = false, ["names-only"] = "@n",
    ["all-names"] = false,
    recurse = false,
    installed = false,
    ["with-source"] = true,
    h = false, help = "@h",
    v = false, version = "@v",
    c = true, ["config-file"] = "@c",
    o = "multiple", option = "@o"
}, ...))

if args.v then
    print("apt-cache 1.0")
    return
end

if not args[1] or args.h then
    print[[
Usage: apt-cache [options] command
       apt-cache [options] show pkg1 [pkg2 ...]

apt-cache queries and displays available information about installed
and installable packages. It works exclusively on the data acquired
into the local cache via the 'update' command of e.g. apt-get. The
displayed information may therefore be outdated if the last update was
too long ago, but in exchange apt-cache works independently of the
availability of the configured sources (e.g. offline).

Most used commands:
  showsrc - Show source records
  search - Search the package list for a regex pattern
  depends - Show raw dependency information for a package
  rdepends - Show reverse dependency information for a package
  show - Show a readable record for the package
  pkgnames - List the names of all packages in the system
  policy - Show policy settings

See apt-cache(8) for more information about the available commands.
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

if args[1] == "gencaches" then
    apt_cache:generate()
elseif args[1] == "showpkg" then
    if not args["no-generate"] then apt_cache:generate() end
    apt_cache:load()
    for i = 2, #args do
        local pkg = apt_cache:get(args[i])
        -- TODO: multiple versions in one cache
        if pkg then
            print("Package: " .. pkg.name)
            print("Versions:")
            print(pkg.version)
            print("Reverse Depends:")
            for _, v in ipairs(pkg.depended) do print("  " .. v.package .. "," .. pkg.name .. " " .. (v.version or "")) end
            print("Dependencies:")
            io.write(pkg.version .. " - ")
            for _, v in ipairs(pkg.depends) do io.write(v.package .. " (" .. (v.relation or "0") .. " " .. (v.version or "(null)") .. ") ") end
            print()
            print("Provides:")
            io.write(pkg.version .. " - ")
            for _, v in ipairs(pkg.provides) do io.write(v.package .. "(= " .. (v.version or "(null)") .. ") ") end
            print()
        end
    end
elseif args[1] == "stats" then

elseif args[1] == "showsrc" then

elseif args[1] == "dump" then

elseif args[1] == "dumpavail" then

elseif args[1] == "unmet" then

elseif args[1] == "show" then
    if not args["no-generate"] then apt_cache:generate() end
    apt_cache:load()
    for i = 2, #args do
        local pkg = apt_cache:get(args[i])
        -- TODO: multiple versions in one cache
        if pkg then
            local repo = assert(apt_cache:getRepo(pkg.repoIndex))
            local metakey = apt_config:get("Acquire", "IndexTargets", "deb", "Packages", "MetaKey")
                :gsub("%$%(COMPONENT%)", repo.component)
                :gsub("%$%(ARCHITECTURE%)", repo.architecture)
            local filename = filesystem.combine(repo.url:gsub("^.-://", ""), "dists", repo.suite, metakey):gsub("[/:]", "_")
            local path = filesystem.combine(apt_config:getPath("State", "lists"), filename)
            local data
            local file = io.open(path, "r")
            if file then
                data = file:read("*a")
                file:close()
            else
                file = io.open(path .. ".xz", "rb")
                if file then
                    local xz = file:read("*a")
                    file:close()
                    data = muxzcat.DecompressXzOrLzmaString(xz)
                else
                    file = io.open(path .. ".gz", "rb")
                    if file then
                        local gz = file:read("*a")
                        file:close()
                        data = libdeflate:DecompressGzip(gz)
                    end
                end
            end
            if data then
                print(data:match("(Package: " .. pkg.name .. ".-)\n\n") or data:match("(Package: " .. pkg.name .. ".-)$") or "Could not find package in Packages list.")
            else
                error("Could not find Packages file for owner repository.")
            end
        end
    end
elseif args[1] == "search" then
    -- TODO: make this more robust
    if not args["no-generate"] then apt_cache:generate() end
    apt_cache:load(true)
    local res = {}
    for k, v in pairs(apt_cache.db.packagesByName) do
        if k:find(args[2], 1, true) then
            local repo = apt_cache:getRepo(v.repoIndex)
            res[#res+1] = k .. "/" .. repo.suite .. " " .. v.version .. " " .. repo.architecture
        end
    end
    table.sort(res)
    for _, v in ipairs(res) do print(v) end
elseif args[1] == "depends" then

elseif args[1] == "rdepends" then

elseif args[1] == "pkgnames" then

else error("Unknown command '" .. args[1] .. "'") end
