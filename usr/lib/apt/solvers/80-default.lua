-- This solver determines what packages need to be installed and removed from a
-- system, being given a list of currently installed packages, and a list of
-- packages to install or remove.
--
-- It does this through the following steps:
-- 1. Compute a set of logical expressions from dependencies of currently
--    installed packages
-- 2. Add unit clauses for packages that are to be added or removed
-- 3. Add clauses for related packages if not present
-- 4. Run a DPLL algorithm on the set to determine the solvability of the
--    scenario, and the packages that would be installed on the system
-- 5. Convert the result into a differential from the currently installed packages
--
-- Better solvers (e.g. ones not using DPLL) can be placed in the same directory
-- with a name that is lower alphanumerically.

local dpkg = require "dpkg"

local function simplify(scenario)
    local i = 1
    while i <= #scenario do
        local j, del = 1, false
        while j <= #scenario[i] do
            if scenario[i][j] == true then
                table.remove(scenario, i)
                del = true
                break
            elseif scenario[i][j] == false then
                table.remove(scenario[i], j)
            else
                j = j + 1
            end
        end
        if not del then i = i + 1 end
    end
    return scenario
end

local function expandVar(scenario, symbol, value)
    for i, v in ipairs(scenario) do
        for j, w in ipairs(v) do
            if w == symbol then v[j] = value
            elseif w == "!" .. symbol then v[j] = not value end
        end
    end
    return simplify(scenario)
end

local function copyScenario(scenario)
    local retval = {}
    for i, v in ipairs(scenario) do
        local clause = {}
        for j, w in ipairs(v) do clause[j] = w end
        retval[i] = clause
    end
    return retval
end

local function dpll(scenario, installed)
    local retval, bounds = {}, {}
    repeat
        local found = false
        for i, v in ipairs(scenario) do
            if #v == 1 then
                local neg, name = v[1]:match "^(!?)(.*)$"
                if name:sub(1, 1) == "*" then
                    local nn, rel, ver = name:match "%*(%S+) %(([<=>]+) ([^)]+)%)"
                    if bounds[nn] then
                        if rel == "<<" then
                            if bounds[nn].lower and dpkg.compareVersions(ver, bounds[nn].lower) <= 0 then return nil end
                            if not bounds[nn].upper or dpkg.compareVersions(ver, bounds[nn].upper) <= 0 then bounds[nn].upper, bounds[nn].upperTight = ver, true end
                        elseif rel == "<=" then
                            if bounds[nn].lower and dpkg.compareVersions(ver, bounds[nn].lower) < 0 then return nil end
                            if not bounds[nn].upper or dpkg.compareVersions(ver, bounds[nn].upper) < 0 then bounds[nn].upper, bounds[nn].upperTight = ver, false end
                        elseif rel == "=" then
                            if bounds[nn].lower and dpkg.compareVersions(ver, bounds[nn].lower) ~= 0 then return nil end
                            if bounds[nn].upper and dpkg.compareVersions(ver, bounds[nn].upper) ~= 0 then return nil end
                            bounds[nn] = {lower = ver, lowerTight = false, upper = ver, upperTight = false}
                        elseif rel == ">=" then
                            if bounds[nn].upper and dpkg.compareVersions(ver, bounds[nn].upper) > 0 then return nil end
                            if not bounds[nn].lower or dpkg.compareVersions(ver, bounds[nn].lower) > 0 then bounds[nn].lower, bounds[nn].lowerTight = ver, false end
                        elseif rel == ">>" then
                            if bounds[nn].upper and dpkg.compareVersions(ver, bounds[nn].upper) >= 0 then return nil end
                            if not bounds[nn].lower or dpkg.compareVersions(ver, bounds[nn].lower) >= 0 then bounds[nn].lower, bounds[nn].lowerTight = ver, true end
                        else error("Invalid version relation " .. rel) end
                    else
                        if rel == "<<" then bounds[nn] = {upper = ver, upperTight = true}
                        elseif rel == "<=" then bounds[nn] = {upper = ver, upperTight = false}
                        elseif rel == "=" then bounds[nn] = {lower = ver, lowerTight = false, upper = ver, upperTight = false}
                        elseif rel == ">=" then bounds[nn] = {lower = ver, lowerTight = false}
                        elseif rel == ">>" then bounds[nn] = {lower = ver, lowerTight = true}
                        else error("Invalid version relation " .. rel) end
                    end
                    table.remove(scenario, i)
                else
                    retval[name] = neg == ""
                    table.remove(scenario, i)
                    expandVar(scenario, name, neg == "")
                end
                found = true
                break
            end
        end
    until not found
    repeat
        local found = false
        local vars = {}
        for _, v in ipairs(scenario) do
            for _, w in ipairs(v) do
                local p, n = w:match "^(!?)%*?(%S*)"
                vars[n] = vars[n] or {}
                if p == "!" then vars[n][2] = true
                else vars[n][1] = true end
            end
        end
        for k, v in pairs(vars) do
            if v[1] and not v[2] then
                expandVar(scenario, k, true)
                found = true
            elseif not v[1] and v[2] then
                expandVar(scenario, k, false)
                found = true
            end
        end
    until not found
    if #scenario == 0 then return retval, bounds end
    for _, v in ipairs(scenario) do
        if #v == 0 then return nil end
    end
    local l = scenario[1][1]:gsub("^!", "") -- cheap chooser
    local val = installed[l] ~= nil
    local res, resb = dpll(expandVar(copyScenario(scenario), l, val), installed)
    if not res then
        val = not val
        res, resb = dpll(expandVar(copyScenario(scenario), l, val), installed)
        if not res then return nil end
    end
    for k, v in pairs(res) do retval[k] = v end
    retval[l] = val
    for k, v in pairs(resb) do
        if bounds[k] then
            if bounds[k].upper and v.upper then
                local c = dpkg.compareVersions(v.upper, bounds[k].upper)
                if c < 0 then bounds[k].upper, bounds[k].upperTight = v.upper, v.upperTight
                elseif c == 0 then bounds[k].upperTight = bounds[k].upperTight or v.upperTight end
            else bounds[k].upper, bounds[k].upperTight = bounds[k].upper or v.upper, bounds[k].upperTight or v.upperTight end
            if bounds[k].lower and v.lower then
                local c = dpkg.compareVersions(v.lower, bounds[k].lower)
                if c > 0 then bounds[k].lower, bounds[k].lowerTight = v.lower, v.lowerTight
                elseif c == 0 then bounds[k].lowerTight = bounds[k].lowerTight or v.lowerTight end
            else bounds[k].lower, bounds[k].lowerTight = bounds[k].lower or v.lower, bounds[k].lowerTight or v.lowerTight end
        else bounds[k] = v end
        if bounds[k].lower and bounds[k].upper and dpkg.compareVersions(bounds[k].lower, bounds[k].upper) > ((bounds[k].lowerTight or bounds[k].upperTight) and -1 or 0) then return nil end
    end
    return retval, bounds
end

-- TODO: virtual packages
local function addDependencies(cache, scenario, pkg)
    if scenario[pkg] then return end
    scenario[pkg] = true
    for _, v in ipairs(pkg.preDepends) do
        local p = cache:get(v.package)
        if p then
            if v.alternate then scenario[#scenario][#scenario[#scenario]+1] = v.package
            else scenario[#scenario+1] = {"!" .. pkg.name, v.package} end
            if v.version then scenario[#scenario+1] = {"!" .. v.package, "*" .. v.package .. " (" .. v.relation .. " " .. v.version .. ")"} end
            addDependencies(cache, scenario, p)
        else
            if v.alternate then scenario[#scenario][#scenario[#scenario]+1] = false
            else scenario[#scenario+1] = {"!" .. pkg.name, false} end
        end
    end
    for _, v in ipairs(pkg.depends) do
        local p = cache:get(v.package)
        if p then
            if v.alternate then scenario[#scenario][#scenario[#scenario]+1] = v.package
            else scenario[#scenario+1] = {"!" .. pkg.name, v.package} end
            if v.version then scenario[#scenario+1] = {"!" .. v.package, "*" .. v.package .. " (" .. v.relation .. " " .. v.version .. ")"} end
            addDependencies(cache, scenario, p)
        else
            if v.alternate then scenario[#scenario][#scenario[#scenario]+1] = false
            else scenario[#scenario+1] = {"!" .. pkg.name, false} end
        end
    end
    for _, v in ipairs(pkg.conflicts) do
        local p = cache:get(v.package)
        if p then
            if v.alternate then scenario[#scenario][#scenario[#scenario]+1] = "!" .. v.package
            else scenario[#scenario+1] = {"!" .. pkg.name, "!" .. v.package} end
            if v.version then scenario[#scenario+1] = {"!" .. v.package, "!*" .. v.package .. " (" .. v.relation .. " " .. v.version .. ")"} end
            addDependencies(cache, scenario, p)
        else
            if v.alternate then scenario[#scenario][#scenario[#scenario]+1] = true
            else scenario[#scenario+1] = {"!" .. pkg.name, true} end
        end
    end
    for _, v in ipairs(pkg.breaks) do
        local p = cache:get(v.package)
        if p then
            if v.alternate then scenario[#scenario][#scenario[#scenario]+1] = "!" .. v.package
            else scenario[#scenario+1] = {"!" .. pkg.name, "!" .. v.package} end
            if v.version then scenario[#scenario+1] = {"!" .. v.package, "!*" .. v.package .. " (" .. v.relation .. " " .. v.version .. ")"} end
            addDependencies(cache, scenario, p)
        else
            if v.alternate then scenario[#scenario][#scenario[#scenario]+1] = true
            else scenario[#scenario+1] = {"!" .. pkg.name, true} end
        end
    end
    for _, v in ipairs(pkg.preDepended) do
        addDependencies(cache, scenario, assert(cache:get(v.package), "Could not find package '" .. v.package .. "' in cache"))
    end
    for _, v in ipairs(pkg.depended) do
        addDependencies(cache, scenario, assert(cache:get(v.package), "Could not find package '" .. v.package .. "' in cache"))
    end
    for _, v in ipairs(pkg.conflicted) do
        addDependencies(cache, scenario, assert(cache:get(v.package), "Could not find package '" .. v.package .. "' in cache"))
    end
    for _, v in ipairs(pkg.broken) do
        addDependencies(cache, scenario, assert(cache:get(v.package), "Could not find package '" .. v.package .. "' in cache"))
    end
end

return function(installed, cache, actions, options)
    local scenario = {}
    for k, v in pairs(actions) do
        scenario[#scenario+1] = {(v and "" or "!") .. k}
        addDependencies(cache, scenario, assert(cache:get(k), "Could not find package '" .. k .. "' in cache"))
    end
    local plan, bounds = dpll(scenario, installed)
    if not plan then return nil end
    for k, v in pairs(bounds) do
        -- TODO: handle multiple versions in cache
        local pkg = assert(cache:get(k), "Could not find package '" .. k .. "' in cache")
        if (v.lower and dpkg.compareVersions(v.lower, pkg.version) > (v.lowerTight and -1 or 0)) or
            (v.upper and dpkg.compareVersions(v.upper, pkg.version) < (v.upperTight and 1 or 0)) then return nil end
    end
    local retval = {}
    for k, v in pairs(plan) do
        if (installed[k] ~= nil) ~= v or
            (v and not installed[k].Status:match " installed$") or
            (actions[k] and v and (options.reinstall or dpkg.compareVersions(cache:get(k).version, installed[k].Version) ~= 0)) or
            (bounds[k] and (
                (bounds[k].lower and dpkg.compareVersions(bounds[k].lower, installed[k].Version) > (bounds[k].lowerTight and -1 or 0)) or
                (bounds[k].upper and dpkg.compareVersions(bounds[k].upper, installed[k].Version) < (bounds[k].upperTight and 1 or 0))))
        then retval[k] = v end
    end
    return retval, bounds
end
