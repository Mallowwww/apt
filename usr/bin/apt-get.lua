local filesystem = require "system.filesystem"
local util = require "system.util"
local apt_config = require "apt.config"
local apt_cache = require "apt.cache"
local apt_get = require "apt.get"
local dpkg = require "dpkg"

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
    if not c or c:lower() ~= "y" then
        print("Abort.")
        return
    end
    local paths = {}
    for _, v in ipairs(pkgsToGet) do
        paths[v] = apt_get.download(v)
    end
    apt_get.execute(plan, paths, purge)
end

if args[1] == "update" then
    apt_get.update()
    apt_get.showStats()
    apt_cache:generate()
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
    
else error("Unknown command '" .. args[1] .. "'") end
