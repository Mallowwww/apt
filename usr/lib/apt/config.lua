local filesystem = require "system.filesystem"
local process = require "system.process"

local apt_config = {
    apt = {
        architecture = "phoenix",
        architectures = {"phoenix"},
        compressor = {
            ["."] = {
                name = ".",
                extension = "",
                library = "",
                method = "",
                cost = "0"
            },
            gzip = {
                name = "gzip",
                extension = ".gz",
                library = "LibDeflate",
                compressmethod = "CompressGzip",
                decompressmethod = "DecompressGzip",
                cost = "100",
                passself = "1"
            },
            xz = {
                name = "xz",
                extension = ".xz",
                library = "muxzcat",
                decompressmethod = "DecompressXzOrLzmaString",
                cost = "200",
                passself = "0"
            },
            lzma = {
                name = "lzma",
                extension = ".lzma",
                library = "muxzcat",
                decompressmethod = "DecompressXzOrLzmaString",
                cost = "200",
                passself = "0"
            }
        },
        ["install-recommends"] = "1",
        ["install-suggests"] = "0",
        sandbox = {
            user = "_apt"
        }
    },
    dir = {
        _ = "/",
        state = {
            _ = "var/lib/apt",
            lists = "lists/",
            extended_states = "extended_states",
            status = "/var/lib/dpkg/status"
        },
        cache = {
            _ = "var/cache/apt",
            archives = "archives/",
            pkgcache = "pkgcache.bin"
        },
        etc = {
            _ = "etc/apt",
            sourcelist = "sources.list",
            sourceparts = "sources.list.d",
            main = "apt.conf",
            netrc = "auth.conf",
            netrcparts = "auth.conf.d",
            parts = "apt.conf.d",
            preferences = "preferences",
            preferencesparts = "preferences.d",
            trusted = "trusted.gpg",
            trustedparts = "trusted.gpg.d"
        },
        bin = {
            methods = "/usr/lib/apt/methods",
            solvers = {"/usr/lib/apt/solvers"},
            planners = {"/usr/lib/apt/planners"},
            dpkg = "/usr/bin/dpkg.lua",
            gzip = "/usr/bin/gzip.lua",
            xz = "/usr/bin/xz.lua",
            lzma = "/usr/bin/xz.lua"
        },
        log = {
            _ = "var/log/apt",
            terminal = "term.log",
            history = "history.log",
            planner = "eipp.log.xz"
        },
        ["ignore-files-silently"] = {"~$", "%.disabled$", "%.bak$", "%.dpkg%-[a-z]+$", "%.ucf%-[a-z]+$", "%.save$", "%.orig$", "%.distUpgrade$"}
    },
    acquire = {
        allowinsecurerepositories = "0",
        allowweakrepositories = "0",
        allowdowngradetoinsecurerepositories = "0",
        indextargets = {
            deb = {
                packages = {
                    metakey = "$(COMPONENT)/binary-$(ARCHITECTURE)/Packages",
                    flatmetakey = "Packages",
                    shortdescription = "Packages",
                    description = "$(RELEASE)/$(COMPONENT) $(ARCHITECTURE)/Packages",
                    flatdescription = "$(RELEASE) Packages",
                    optional = "0"
                }
            }
        },
        compressiontypes = {
            xz = "xz",
            lzma = "lzma",
            gz = "gzip"
        }
    },
    dpkg = {
        path = "/usr/sbin:/usr/bin:/sbin:/bin"
    },
    binary = {
        apt = {
            apt = {
                color = "1",
                cache = {
                    show = {
                        version = "2"
                    },
                    allversions = "0",
                    showvirtuals = "1",
                    search = {
                        version = "2"
                    },
                    showdependencytype = "1",
                    showversion = 1
                },
                get = {
                    ["upgrade-allow-new"] = "1",
                    update = {
                        interactivereleaseinfochanges = "1"
                    }
                },
                cmd = {
                    ["show-update-stats"] = "1",
                    ["pattern-only"] = "1"
                },
                ["keep-downloaded-packages"] = "0"
            },
            dpkg = {
                ["progress-fancy"] = "1",
                lock = {
                    timeout = "-1"
                }
            }
        }
    }
}

local function findmin(...)
    local min, idx = math.huge, nil
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        if v and v < min then
            idx, min = i, v
        end
    end
    return idx
end

local function parser(config, text)
    local pos = 1
    local namespaces = {}
    local fields = {}
    local insert = true
    local first = true
    while true do
        local comment = text:find("//", pos)
        local blockcomment = text:find("/%*", pos)
        local word = text:find("[A-Za-z0-9/%-%._+]", pos)
        local namespace = text:find("{", pos)
        local namespaceend = text:find("}", pos)
        local field = text:find("::", pos)
        local quote = text:find('"', pos)
        local cmd = text:find("#", pos)
        local min = findmin(comment, blockcomment, word, namespace, namespaceend, field, quote, cmd)
        if min == nil then return
        elseif min == 1 then
            local p = text:match("//.-\n()", pos)
            if not p then return end
            pos = p
        elseif min == 2 then
            local p = text:match("/%*.-%*/()", pos)
            if not p then return end
            pos = p
        elseif min == 3 then
            if not insert then error("Syntax error near " .. text:match("[A-Za-z0-9/%-%._+]+", pos)) end
            fields[#fields+1], pos = text:match("([A-Za-z0-9/%-%._+]+)()", pos)
            insert = false
        elseif min == 4 then
            if #fields == 0 then error("Syntax error near {") end
            if insert then error("Syntax error near " .. fields[1] .. ":: {") end
            for i = 1, #fields do namespaces[#namespaces+1] = fields[i] end
            fields = {}
            insert = true
            first = true
            pos = text:match("{()", pos)
        elseif min == 5 then
            if #fields > 0 then error("Syntax error near " .. table.concat(fields, "::") .. " }") end
            namespaces[#namespaces] = nil
            first = false
            pos = text:match("}()", pos)
        elseif min == 6 then
            if insert then error("Syntax error near :: ::") end
            insert = true
            pos = text:match("::()", pos)
        elseif min == 7 then
            local str, e = text:match('"([^"]-)"()', pos)
            if not str then error("Syntax error: unfinished string") end
            if #fields == 0 and #namespaces == 0 then error("Syntax error near \"" .. str .. "\"") end
            local tab = config
            if #fields == 0 then
                for i = 1, #namespaces - 1 do
                    local k = namespaces[i]:lower()
                    if not tab[k] then tab[k] = {} end
                    tab = tab[k]
                end
                local k = namespaces[#namespaces]:lower()
                if first or not tab[k] then tab[k] = {} end
                tab = tab[k]
                tab[#tab+1] = str
            else
                for _, k in ipairs(namespaces) do
                    k = k:lower()
                    if not tab[k] then tab[k] = {} end
                    tab = tab[k]
                end
                for i = 1, #fields - 1 do
                    local k = fields[i]:lower()
                    if not tab[k] then tab[k] = {} end
                    tab = tab[k]
                end
                if insert then
                    local k = fields[#fields]:lower()
                    if not tab[k] then tab[k] = {} end
                    tab = tab[k]
                    tab[#tab+1] = str
                else
                    tab[fields[#fields]:lower()] = str
                end
            end
            pos = text:match("^%s*;()", e)
            first = false
            if not pos then error("Syntax error: missing semicolon near \"" .. str .. "\"") end
        elseif min == 8 then
            local str, e = text:match("#(%a+);()")
            if not str then error("Syntax error: malformed command") end
            if str == "clear" then
                -- TODO: figure out how this works
            else error("Syntax error: unknown command " .. str) end
            pos = e
        end
    end
end

local function merge(dst, src)
    for k, v in pairs(src) do
        if type(v) == "table" then
            if not dst[k] then dst[k] = {} end
            merge(dst[k], v)
        else dst[k] = v end
    end
end

function apt_config:load()
    self = self or apt_config
    local envconf = process.getenv().APT_CONFIG
    if envconf then
        local file = io.open(envconf, "r")
        if file then
            local data = file:read("*a")
            file:close()
            parser(self, data)
        end
    end
    local parts = self:getPath("Etc", "Parts")
    if filesystem.isDir(parts) then
        for _, p in ipairs(filesystem.list(parts)) do
            local file = io.open(filesystem.combine(parts, p), "r")
            if file then
                local data = file:read("*a")
                file:close()
                parser(self, data)
            end
        end
    end
    local file = io.open(self:getPath("Etc", "main"), "r")
    if file then
        local data = file:read("*a")
        file:close()
        parser(self, data)
    end
    local name = process.getname():match("[^/]+$")
    if name then
        name = name:gsub("%.lua$", "")
        self.binary._ = name
        if self.binary[name] then
            merge(self, self.binary[name])
        end
    end
end

function apt_config:append(str)
    parser(self, str)
end

local function constructPath(area, key, ...)
    if type(area) == "string" then return area end
    if not key then return area._ or "" end
    return filesystem.combine(area._ or "", constructPath(area[key:lower()] or {}, ...))
end

--- Constructs a path from a broken down config path
--- Example: apt_config:getPath("Etc", "SourceList") -> `/etc/apt/sources.list`
---@param ... string Keys from the config (after Dir::)
---@return string path
function apt_config:getPath(...)
    return constructPath(self.dir, ...)
end

--- Safely gets a key from the config
---@param ... string Keys to look up
---@return string|table|nil value
function apt_config:get(...)
    local k = ...
    if not k then return self end
    if not self[k:lower()] then return nil end
    return apt_config.get(self[k:lower()], select(2, ...))
end

return apt_config