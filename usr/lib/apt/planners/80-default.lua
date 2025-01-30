-- This file takes a list of packages to install and remove, and returns a
-- sequence of operations to meet these targets.
-- Possible operations are "install:", "configure:", "deconfigure:", and "remove:".

return function(installed, cache, actions)
    local s, nodes, plan = {}, {}, {}
    local target = 0
    for k, v in pairs(actions) do
        local pkg = assert(cache:get(k), "Could not find package '" .. k .. "' in cache")
        if v then
            local di, dc = {}, {}
            dc["install:" .. k] = true
            for _, w in ipairs(pkg.preDepends) do
                if actions[w.package] == true then di["configure:" .. w.package] = true end
            end
            for _, w in ipairs(pkg.depends) do
                if actions[w.package] == true then dc["configure:" .. w.package] = true end
            end
            for _, w in ipairs(pkg.conflicts) do
                if actions[w.package] == false then di["remove:" .. w.package] = true end
            end
            for _, w in ipairs(pkg.breaks) do
                if actions[w.package] == false then dc["deconfigure:" .. w.package] = true end
            end
            nodes["install:" .. k] = di
            nodes["configure:" .. k] = dc
            if not next(di) then s[#s+1] = "install:" .. k end
        else
            local dd, dr = {}, {}
            dr["deconfigure:" .. k] = true
            for _, w in ipairs(pkg.preDepended) do
                if actions[w.package] == false then dd["remove:" .. w.package] = true end
            end
            for _, w in ipairs(pkg.depended) do
                if actions[w.package] == false then dd["deconfigure:" .. w.package] = true end
            end
            nodes["deconfigure:" .. k] = dd
            nodes["remove:" .. k] = dr
            if not next(dd) then s[#s+1] = "deconfigure:" .. k end
        end
        target = target + 2
    end
    while #s > 0 do
        table.sort(s, function(a, b)
            local at, ap = a:match "([^:]+):(.+)"
            local bt, bp = b:match "([^:]+):(.+)"
            if at == "install" and bt == "configure" then return true
            elseif at == "configure" and bt == "install" then return false
            elseif at == "remove" and bt == "deconfigure" then return false
            elseif at == "deconfigure" and bt == "remove" then return true
            else return ap < bp end
        end)
        local n = table.remove(s, 1)
        plan[#plan+1] = n
        for k, v in pairs(nodes) do
            if v[n] then
                v[n] = nil
                if not next(v) then s[#s+1] = k end
            end
        end
    end
    if #plan < target then return nil, "Cycle in dependency graph" end
    return plan
end
