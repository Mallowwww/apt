local filesystem = require "system.filesystem"
local util = require "system.util"
local apt_config = require "apt.config"
local apt_cache = require "apt.cache"
local apt_get = require "apt.get"
local dpkg = require "dpkg"
local muxzcat = require "muxzcat"
local libdeflate = require "LibDeflate"

local args = assert(util.argparse({
    
}, ...))

apt_config:load()

local function doInstall(purge, actions, held, plan, changes, pkgsToGet)
    if not plan then error("Some packages could not be installed. This may mean that you have requested an impossible situation.") end
    local toInstall, toRemove, toUpgrade, notUpgraded = 0, 0, 0, 0
    for k, v in pairs(changes) do
        if v then
            if dpkg.package.packagedb[k] and dpkg.package.packagedb[k].Status:match " installed$" then toUpgrade = toUpgrade + 1
            else toInstall = toInstall + 1 end
        else toRemove = toRemove + 1 end
    end
    for k, v in pairs(dpkg.package.packagedb) do
        local pkg = apt_cache:get(k)
        if pkg and dpkg.compareVersions(pkg.version, v.Version) > 0 and changes[k] == nil then notUpgraded = notUpgraded + 1 end
    end
    if held and next(held) then
        print("The following packages have been kept back:")
        io.write("  ")
        for k in pairs(held) do io.write(k .. " ") end
        print("")
    end
    if toUpgrade > 0 then
        print("The following packages will be upgraded:")
        io.write("  ")
        for k, v in pairs(changes) do if v and dpkg.package.packagedb[k] then io.write(k .. " ") end end
        print("")
    end
    if toInstall > #args - 1 then
        print("The following additional packages will be installed:")
        io.write("  ")
        for k, v in pairs(changes) do if v and not actions[k] then io.write(k .. " ") end end
        print("")
    end
    if toInstall > 0 then
        print("The following packages will be installed:")
        io.write("  ")
        for k, v in pairs(changes) do if v then io.write(k .. " ") end end
        print("")
    end
    if toRemove > 0 then
        print("The following packages will be REMOVED:")
        io.write("  ")
        for k, v in pairs(changes) do if not v then io.write(k .. " ") end end
        print("")
    end
    print(("%d upgraded, %d newly installed, %d to remove and %d not upgraded."):format(toUpgrade, toInstall, toRemove, notUpgraded))
    if #plan == 0 then return end
    -- TODO: "Need to get %f %sB of archives."
    -- TODO: "After this operation, %f %sB of additional disk space will be used."
    io.write("Do you want to continue? [Y/n] ")
    local c = io.read()
    if not c or (c ~= "" and c:lower() ~= "y") then
        print("Abort.")
        return
    end
    local paths = {}
    for _, v in ipairs(pkgsToGet) do
        paths[v] = apt_get.download(v)
    end
    apt_get.execute(plan, paths, purge)
end

if #args == 0 then
    print("Usage:")
    print("      apt <command> (<package>)")
    print("Run \"apt help\" to list all commands")
    return
end

if args[1] == "update" then
    apt_get.update()
    apt_get.showStats()
    apt_cache:generate()
elseif args[1] == "help" then
    print("APT package manager for PhoenixOS")
    print("  Commands:")
    print("    apt update -> Updates package list (Needs root)")
    print("    apt upgrade -> Upgrades all packages (Needs root)")
    print("    apt download <...paths> -> Downloads packages/repos from paths (Needs root)")
    print("    apt install <...packages> -> Finds and installs the specified packages (Needs root)")
    print("    apt remove <...packages> -> Removes the specified package (Needs root)")
    print("    apt autoremove -> Removes unneeded packages (WIP) (Needs root)")
    print("    apt satisfy -> (WIP)")
    print("    apt upgrade -> Upgrades all packages (Needs root)")
    print("    apt search <name> -> Searches package list for the specified name")
    print("    apt show <...packages> -> Shows information about specified packages")
    print("    apt list -> Shows all installed packages")
elseif args[1] == "download" then
    apt_cache:load()
    for i = 2, #args do
        local path = apt_get.download(args[i])
        if path then filesystem.copy(path, filesystem.basename(path)) end
    end
    apt_get.showStats()
elseif args[1] == "install" then
    local actions = {}
    for i = 2, #args do actions[args[i]] = true end
    io.write("Reading state information... ")
    dpkg.package.setPackageDB()
    dpkg.package.setTriggerDB()
    dpkg.package.setFileDB()
    apt_cache:load()
    print("Done.")
    doInstall(false, actions, nil, apt_get.plan(dpkg.package.packagedb, actions, {}))
elseif args[1] == "remove" or args[1] == "purge" then
    local actions = {}
    for i = 2, #args do actions[args[i]] = false end
    io.write("Reading state information... ")
    dpkg.package.setPackageDB()
    dpkg.package.setTriggerDB()
    dpkg.package.setFileDB()
    apt_cache:load()
    print("Done.")
    doInstall(args[1] == "purge", actions, nil, apt_get.plan(dpkg.package.packagedb, actions, {}))
elseif args[1] == "upgrade" or args[1] == "dist-upgrade" or args[1] == "full-upgrade" then
    io.write("Reading state information... ")
    dpkg.package.setPackageDB()
    dpkg.package.setTriggerDB()
    dpkg.package.setFileDB()
    apt_cache:load()
    print("Done.")
    doInstall(false, apt_get.planUpgrade(dpkg.package.packagedb, args[1] == "dist-upgrade" or args[1] == "full-upgrade", {}))
elseif args[1] == "autoremove" then

elseif args[1] == "satisfy" then
    
elseif args[1] == "search" then
    -- TODO: make this more robust
    if not (apt_cache:load(true)) then
        error("Could not load package database.")
        return
    end
    local res = {}
    for k, v in pairs(apt_cache.db.packagesByName) do
        if k:find(args[2], 1, true) then
            local repo = apt_cache:getRepo(v.repoIndex)
            res[#res+1] = k .. "/" .. repo.suite .. " " .. v.version .. " " .. repo.architecture
        end
    end
    table.sort(res)
    for _, v in ipairs(res) do print(v) end
elseif args[1] == "show" then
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
elseif args[1] == "list" then
    if not (apt_cache:load(true)) then
        error("Could not load package database.")
        return
    end
    local res = {}
    for k, v in pairs(apt_cache.db.packagesByName) do
        local repo = apt_cache:getRepo(v.repoIndex)
        res[#res+1] = k .. "/" .. repo.suite .. " " .. v.version .. " " .. repo.architecture
    end
    table.sort(res)
    for _, v in ipairs(res) do print(v) end

else error("Unknown command '" .. args[1] .. "'") end
