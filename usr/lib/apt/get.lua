local filesystem = require "system.filesystem"
local apt_config = require "apt.config"
local apt_cache = require "apt.cache"
local apt_repo = require "apt.repo"
local dpkg_query = require "dpkg.query"
local dpkg_trigger = require "dpkg.trigger"
local dpkg = require "dpkg"
local sha2 = require "sha2"
local LibDeflate = require "LibDeflate"

local apt_get = {}

local dlcount = 1
local totalSize = 0
local startTime = os.time()

function apt_get.update()
    local releases = {}
    local sources = apt_repo.readSources()
    for _, repo in ipairs(sources) do
        if releases[repo.suite] == nil then
            local filename = filesystem.combine(repo.url:gsub("^.-://", ""), "dists", repo.suite):gsub("[/:]", "_")
            local path = filesystem.combine(apt_config:getPath("State", "lists"), filename)
            local method = require("apt.methods." .. repo.url:match("^[^:]+"))
            local InRelease, err = method(repo.url .. "dists/" .. repo.suite .. "/InRelease")
            if InRelease then
                local updated = true
                local file = io.open(path .. "_InRelease", "r")
                if file then
                    local data = file:read("*a")
                    file:close()
                    updated = data ~= InRelease
                end
                if updated then
                    file = assert(io.open(path .. "_InRelease", "w"))
                    file:write(InRelease)
                    file:close()
                    releases[repo.suite] = true
                    print("Get:" .. dlcount .. " " .. repo.url .. " " .. repo.suite .. " InRelease [" .. math.floor(#InRelease / 1024) .. " kB]")
                    dlcount = dlcount + 1
                    totalSize = totalSize + #InRelease
                else
                    releases[repo.suite] = false
                    print("Hit:" .. dlcount .. " " .. repo.url .. " " .. repo.suite .. " InRelease")
                    dlcount = dlcount + 1
                end
            else
                print("Err:" .. dlcount .. " " .. repo.url .. " " .. repo.suite .. " InRelease (" .. err .. ")")
                dlcount = dlcount + 1
                local Release, err = method(repo.url .. "dists/" .. repo.suite .. "/Release")
                if Release then
                    local updated = true
                    local file = io.open(path .. "_Release", "r")
                    if file then
                        local data = file:read("*a")
                        file:close()
                        updated = data ~= Release
                    end
                    if updated then
                        file = assert(io.open(path .. "_Release", "w"))
                        file:write(Release)
                        file:close()
                        print("Get:" .. dlcount .. " " .. repo.url .. " " .. repo.suite .. " Release [" .. math.floor(#Release / 1024) .. " kB]")
                        dlcount = dlcount + 1
                        totalSize = totalSize + #Release
                        local ReleaseGpg, err = method(repo.url .. "dists/" .. repo.suite .. "/Release.gpg", {encoding = "binary"})
                        if ReleaseGpg then
                            file = assert(io.open(path .. "_Release.gpg", "wb"))
                            file:write(ReleaseGpg)
                            file:close()
                            releases[repo.suite] = true
                            print("Get:" .. dlcount .. " " .. repo.url .. " " .. repo.suite .. " Release.gpg [" .. math.floor(#ReleaseGpg / 1024) .. " kB]")
                            dlcount = dlcount + 1
                            totalSize = totalSize + #ReleaseGpg
                        else
                            -- TODO: be graceful
                            releases[repo.suite] = false
                            print("Err:" .. dlcount .. " " .. repo.url .. " " .. repo.suite .. " Release.gpg (" .. err .. ")")
                            dlcount = dlcount + 1
                        end
                    else
                        releases[repo.suite] = false
                        print("Hit:" .. dlcount .. " " .. repo.url .. " " .. repo.suite .. " Release")
                        dlcount = dlcount + 1
                    end
                else
                    releases[repo.suite] = false
                    print("Err:" .. dlcount .. " " .. repo.url .. " " .. repo.suite .. " Release (" .. err .. ")")
                    dlcount = dlcount + 1
                end
            end
        end
    end
    for _, repo in ipairs(sources) do
        if releases[repo.suite] then
            local method = require("apt.methods." .. repo.url:match("^[^:]+"))
            for _, arch in ipairs(repo.options.arch or apt_config.apt.architectures) do
                for k, v in pairs(apt_config.acquire.indextargets[repo.type]) do
                    local rep = {
                        ["$(RELEASE)"] = repo.suite,
                        ["$(COMPONENT)"] = repo.component,
                        ["$(LANGUAGE)"] = "en",
                        ["$(ARCHITECTURE)"] = arch,
                        ["$(NATIVE_ARCHITECTURE)"] = apt_config.apt.architecture
                    }
                    local metaKey = v.metakey:gsub("%$%b()", rep)
                    local filename = filesystem.combine(repo.url:gsub("^.-://", ""), "dists", repo.suite, metaKey):gsub("[/:]", "_")
                    local path = filesystem.combine(apt_config:getPath("State", "lists"), filename)
                    local getData, err = method(repo.url .. "dists/" .. repo.suite .. "/" .. metaKey)
                    if getData then
                        local file = assert(io.open(path, "wb"))
                        file:write(getData)
                        file:close()
                        print("Get:" .. dlcount .. " " .. repo.url .. " " .. v.description:gsub("%$%b()", rep) .. " [" .. math.floor(#getData / 1024) .. " kB]")
                        dlcount = dlcount + 1
                        totalSize = totalSize + #getData
                    else
                        getData, err = method(repo.url .. "dists/" .. repo.suite .. "/" .. metaKey .. ".gz")
                        if getData then
                            local file = assert(io.open(path, "wb"))
                            file:write(LibDeflate:DecompressGzip(getData))
                            file:close()
                            print("Get:" .. dlcount .. " " .. repo.url .. " " .. v.description:gsub("%$%b()", rep) .. " [" .. math.floor(#getData / 1024) .. " kB]")
                            dlcount = dlcount + 1
                            totalSize = totalSize + #getData
                        else
                            print("Err:" .. dlcount .. " " .. repo.url .. " " .. v.description:gsub("%$%b()", rep) .. " (" .. err .. ")")
                            dlcount = dlcount + 1
                        end
                    end
                end
            end
        end
    end
end

function apt_get.download(package)
    if not apt_cache.db then apt_cache:load() end
    local pkg = apt_cache:get(package)
    if not pkg then return nil end
    local repo = assert(apt_cache:getRepo(pkg.repoIndex), "Invalid info in cache")
    local filename = pkg.name .. "_" .. pkg.version .. "_" .. repo.architecture .. ".deb"
    local path = filesystem.combine(apt_config:getPath("Cache", "archives"), filename)
    if filesystem.exists(path) then
        local file = assert(io.open(path, "rb"))
        local data = file:read("*a")
        file:close()
        if sha2.sha256(data) == sha2.bin_to_hex(pkg.sha256) then return path end
    end
    local method = require("apt.methods." .. repo.url:match("^[^:]+"))
    local getData, err = method(repo.url .. pkg.filename)
    if getData and sha2.sha256(getData) ~= sha2.bin_to_hex(pkg.sha256) then
        getData, err = nil, "Failed to verify package integrity"
    end
    if getData then
        local file = assert(io.open(path, "wb"))
        file:write(getData)
        file:close()
        print("Get:" .. dlcount .. " " .. repo.url .. " " .. repo.suite .. "/" .. repo.component .. " " .. repo.architecture .. " " .. pkg.name .. " " .. repo.architecture .. " " .. pkg.version .. " [" .. math.floor(#getData / 1024) .. " kB]")
        dlcount = dlcount + 1
        totalSize = totalSize + #getData
        return path
    else
        print("Err:" .. dlcount .. " " .. repo.url .. " " .. repo.suite .. "/" .. repo.component .. " " .. repo.architecture .. " " .. pkg.name .. " " .. repo.architecture .. " " .. pkg.version .. " (" .. err .. ")")
        dlcount = dlcount + 1
        return nil
    end
end

function apt_get.showStats()
    if totalSize == 0 then return end
    local dt = os.difftime(os.time(), startTime)
    print("Fetched " .. math.ceil(totalSize / 1024) .. " kB in " .. dt .. "s (" .. math.ceil(totalSize / dt / 1024) .. " kB/s)")
end

function apt_get.plan(status, changes, options)
    io.write("Building dependency tree... ")
    local solution
    for _, path in ipairs(apt_config:get("Dir", "Bin", "solvers") or {}) do
        for _, name in ipairs(filesystem.list(path)) do
            if name:match "%.lua$" then
                local solver = dofile(filesystem.combine(path, name))
                solution = solver(status, apt_cache, changes, options)
                if solution then break end
            end
        end
        if solution then break end
    end
    io.write("Done.\n")
    if not solution then return nil, "Could not find a valid install strategy" end
    local plan
    for _, path in ipairs(apt_config:get("Dir", "Bin", "planners") or {}) do
        for _, name in ipairs(filesystem.list(path)) do
            if name:match "%.lua$" then
                local planner = dofile(filesystem.combine(path, name))
                plan = planner(status, apt_cache, solution, options)
                if plan then break end
            end
        end
        if plan then break end
    end
    if not plan then return nil, "Failed to create plan for installation" end
    local acquire = {}
    for k, v in pairs(solution) do if v then acquire[#acquire+1] = k end end
    return plan, solution, acquire
end

function apt_get.planUpgrade(status, full, options)
    io.write("Calculating upgrade... ")
    local upgraded = {}
    for k, v in pairs(status) do
        local pkg = apt_cache:get(k)
        if pkg and dpkg.compareVersions(pkg.version, v.Version) > 0 then
            upgraded[k] = true
        end
    end
    if full then print("Done.") return upgraded, {}, apt_get.plan(status, upgraded, options) end
    -- We try planning a full upgrade first because it's the fastest.
    -- If there are state changes, then we can do binary searches to find which
    -- upgrades are bringing in those changes, so we can hold them back.
    local held = {}
    while true do
        local solution
        for _, path in ipairs(apt_config:get("Dir", "Bin", "solvers") or {}) do
            for _, name in ipairs(filesystem.list(path)) do
                if name:match "%.lua$" then
                    local solver = dofile(filesystem.combine(path, name))
                    solution = solver(status, apt_cache, upgraded, options)
                    if solution then break end
                end
            end
            if solution then break end
        end
        if not solution then
            print("Done.")
            return nil
        end
        local foreign
        for k, v in pairs(solution) do
            if (status[k] ~= nil) ~= v then
                foreign = k
                break
            end
        end
        if not foreign then
            print("Done.")
            return upgraded, held, apt_get.plan(status, upgraded, options)
        end
        -- Binary search for a package that's introducing the foreign package
        local t = upgraded
        local count = 0
        for _ in pairs(upgraded) do count = count + 1 end
        while count > 1 do
            local a, b = {}, {}
            local half = math.floor(count / 2)
            local i = 0
            for k, v in pairs(t) do
                if i >= half then b[k] = v
                else a[k] = v end
                i = i + 1
            end
            local solutionA, solutionB
            for _, path in ipairs(apt_config:get("Dir", "Bin", "solvers") or {}) do
                for _, name in ipairs(filesystem.list(path)) do
                    if name:match "%.lua$" then
                        local solver = dofile(filesystem.combine(path, name))
                        if not solutionA then solutionA = solver(status, apt_cache, a, options) end
                        if not solutionB then solutionB = solver(status, apt_cache, b, options) end
                        if solutionA and solutionB then break end
                    end
                end
                if solutionA and solutionB then break end
            end
            if not solutionA or not solutionB then error("Something went wrong while calculating the upgrade.") end -- TODO
            if solutionA[foreign] ~= nil then t, count = a, half
            elseif solutionB[foreign] ~= nil then t, count = b, math.ceil(count / 2)
            else error("Something went wrong while calculating the upgrade.") end -- TODO
        end
        -- Entry left in `t` is the offending package, remove it
        local k = next(t)
        upgraded[k] = nil
        held[k] = true
    end
end

local function updateStatus(package, id, status)
    local stati = {string.match(package.Status, "(%S+) (%S+) (%S+)")}
    stati[id] = status
    package.Status = table.concat(stati, " ")
    return package.Status
end

function apt_get.execute(plan, paths, purge)
    -- TODO: handle errors
    local packages = {}
    for _, action in ipairs(plan) do
        local op, name = action:match "^([^:]+):(.*)$"
        if op == "install" then
            if not packages[name] then packages[name] = dpkg.package(paths[name]) end
            dpkg.package.packagedb[name] = dpkg.package.packagedb[name] or {Status = "unknown ok not-installed"}
            updateStatus(dpkg.package.packagedb[name], 1, "install")
            packages[name].unpack()
        elseif op == "configure" then
            if not packages[name] then packages[name] = dpkg.package(name) end
            packages[name].configure()
        elseif op == "deconfigure" then
            -- TODO
        elseif op == "remove" then
            if not packages[name] then packages[name] = dpkg.package(name) end
            packages[name].remove()
            if purge then
                packages[name].purge()
                updateStatus(dpkg.package.packagedb[name], 1, "purge")
            else
                updateStatus(dpkg.package.packagedb[name], 1, "deinstall")
            end
        else error("Unknown operation " .. op .. " in plan", 2) end
    end
    for k,v in pairs(dpkg.package.packagedb) do if v["Triggers-Pending"] then
        dpkg.print("Processing triggers for " .. k .. " (" .. v.Version .. ") ...")
        dpkg_trigger.commit(k, dpkg.package.triggerdb, dpkg.package.packagedb)
    end end
    dpkg_query.writeDatabase(dpkg.package.packagedb)
end

return apt_get
