local filesystem = require "system.filesystem"
local network = require "system.network"
local serialization = require "system.serialization"
local util = require "system.util"
local pgp = require "pgp"
local apt_repo = require "apt.repo"

local args = assert(util.argparse({
    h = false, help = "@h",
    d = false, debug = "@d",
    r = false, remove = "@r",
    s = false, ["enable-source"] = "@s",
    c = "multiple", component = "@c",
    p = true, pocket = "@p",
    y = false, yes = "@y",
    l = false, login = "@l",
    ["dry-run"] = false,
    L = false, list = "@L",
    P = true, ppa = "@P",
    C = true, cloud = "@C",
    U = true, uri = "@U",
    S = false, sourceslist = "@S"
}, ...))

if args.L then
    local sources = apt_repo.readSources()
    local repos = {}
    for _, source in ipairs(sources) do
        repos[source.url] = repos[source.url] or {}
        repos[source.url][source.suite] = repos[source.url][source.suite] or {}
        repos[source.url][source.suite][#repos[source.url][source.suite]+1] = source.component
    end
    for url, v in pairs(repos) do
        for suite, components in pairs(v) do
            print("deb " .. url .. " " .. suite .. " " .. table.concat(components, " "))
        end
    end
    return
end

local url, release, component = nil, args.p or "release", args.c and table.concat(args.c, " ") or "main"

local function getPPA(user, ppa)
    url = "https://ppa.launchpadcontent.net/" .. user .. "/" .. ppa .. "/ubuntu/"

    print("Querying Launchpad for PPA information...")
    local data = assert(network.getData("https://api.launchpad.net/1.0/~" .. user .. "/+archive/" .. ppa, {Accept = "application/json"}))
    local info = assert(serialization.json.decode(data))
    print(info.displayname .. ": " .. info.description)
    io.write("Continue adding PPA? (Y/n) ")
    if args.y then
        print("y")
    else
        local response = io.read()
        if not response:lower():find("y") then
            print("Abort.")
            return
        end
    end
    local keyid = assert(info.signing_key_fingerprint)
    print("Adding key ID " .. keyid .. " to trusted.gpg.d...")
    local keyasc = assert(network.getData("https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x" .. keyid))
    local key = pgp.decodeASC(keyasc)
    if not args["dry-run"] then
        local file = assert(io.open("/etc/apt/trusted.gpg.d/ppa-" .. user .. "-" .. ppa .. ".gpg", "wb"))
        file:write(key)
        file:close()
    end
end

if args.P then
    local user, ppa = args.P:match "^ppa:(%w+)/(%w+)$"
    if not user then
        user, ppa = args.P:match "^(%w+)/(%w+)$"
        if not user then
            user, ppa = args.P:match "^%w+$", "ppa"
            if not user then error("Invalid PPA specification") end
        end
    end
    getPPA(user, ppa)
elseif args.C then
    error("Unsupported option -C")
elseif args.U then
    if args.U:match "^ppa:" then
        local user, ppa = args.U:match "^ppa:(%w+)/(%w+)$"
        if not user then
            user, ppa = args.U:match "^(%w+)/(%w+)$"
            if not user then
                user, ppa = args.U:match "^%w+$", "ppa"
                if not user then error("Invalid PPA specification") end
            end
        end
        getPPA(user, ppa)
    elseif args.U:match "^https?://ppa%.launchpadc?o?n?t?e?n?t?%.net/[^/]+/[^/]+/ubuntu" then
        getPPA(args.U:match "^https?://ppa%.launchpadc?o?n?t?e?n?t?%.net/([^/]+)/([^/]+)/ubuntu")
    else
        url = args.U
    end
elseif args.S then
    local line = assert(apt_repo.parseSources(args.S)[1], "No deb source line found.")
    url, release, component = line.url, line.suite, line.component
else
    assert(args[1], "Not enough arguments")
    if args[1] == "-" then args[1] = assert(io.read()) end
    if args[1]:match "^ppa:" then
        local user, ppa = args[1]:match "^ppa:(%w+)/(%w+)$"
        if not user then
            user, ppa = args[1]:match "^(%w+)/(%w+)$"
            if not user then
                user, ppa = args[1]:match "^%w+$", "ppa"
                if not user then error("Invalid PPA specification") end
            end
        end
        getPPA(user, ppa)
    elseif args[1]:match "^https?://ppa%.launchpadc?o?n?t?e?n?t?%.net/[^/]+/[^/]+/ubuntu" then
        getPPA(args[1]:match "^https?://ppa%.launchpadc?o?n?t?e?n?t?%.net/([^/]+)/([^/]+)/ubuntu")
    elseif args[1]:match "^deb " then
        local line = assert(apt_repo.parseSources(args[1])[1], "No deb source line found.")
        url, release, component = line.url, line.suite, line.component
    else
        url = args[1]
        if args[2] then component = table.concat(args, " ", 2) end
    end
end

if args.r then
    local function remove(path)
        local file = io.open(path, "r")
        if file then
            local rewrite = {}
            for line in file:lines() do
                if line:match("^deb " .. url .. " " .. release) then
                    local ogline = line
                    for c in component:gmatch "%S+" do
                        line = line:gsub(c .. "%s?", "")
                    end
                    if not line:match("^deb " .. url .. " " .. release .. "%s*$") then
                        rewrite[#rewrite+1] = line
                        if args["dry-run"] then
                            print("Modified source line: " .. ogline .. " -> " .. line)
                        end
                    elseif args["dry-run"] then
                        print("Removed source line: " .. ogline)
                    end
                else
                    rewrite[#rewrite+1] = line
                end
            end
            file:close()
            if not args["dry-run"] then
                file = assert(io.open(path, "w"))
                for _, line in ipairs(rewrite) do file:write(line .. "\n") end
                file:close()
            end
        end
    end
    remove("/etc/apt/sources.list")
    if filesystem.isDir("/etc/apt/sources.list.d") then
        for _, p in ipairs(filesystem.list("/etc/apt/sources.list.d")) do
            remove("/etc/apt/sources.list.d/" .. p)
        end
    end
else
    local function add(path)
        local file = assert(io.open(path, "r"))
        local rewrite = {}
        local found = false
        for line in file:lines() do
            if line:match("^deb " .. url .. " " .. release) then
                local ogline = line
                for c in component:gmatch "%S+" do
                    if not line:match(c) then
                        line = line .. " " .. c
                    end
                end
                found = true
                if args["dry-run"] then
                    print("Modified source line: " .. ogline .. " -> " .. line)
                end
            end
            rewrite[#rewrite+1] = line
        end
        file:close()
        if not found then
            rewrite[#rewrite+1] = "deb " .. url .. " " .. release .. " " .. component .. "\n"
            if args["dry-run"] then
                print("Added source line: " .. rewrite[#rewrite])
            end
        end
        if not args["dry-run"] then
            file = assert(io.open(path, "w"))
            for _, line in ipairs(rewrite) do file:write(line .. "\n") end
            file:close()
        end
    end
    if filesystem.isDir("/etc/apt/sources.list.d") then
        local filename = "/etc/apt/sources.list.d/" .. url:gsub("^https?://", ""):gsub("[/\\<>:\"|?*]", "-") .. ".list"
        if filesystem.isFile(filename) then
            add(filename)
        else
            if args["dry-run"] then
                print("Creating file " .. filename)
            else
                local file = assert(io.open(filename, "w"))
                file:write("deb " .. url .. " " .. release .. " " .. component .. "\n")
                file:close()
            end
        end
    else
        add("/etc/apt/sources.list")
    end
end

if not args.n then
    require "apt.config":load()
    local apt_get = require "apt.get"
    apt_get.update()
    apt_get.showStats()
    require "apt.cache":generate()
end