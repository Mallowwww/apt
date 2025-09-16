local filesystem = require "system.filesystem"
local control = require "dpkg.control"
local pgp = require "pgp"
local apt_config = require "apt.config"

local apt_repo = {}

---@class APTRepoOptions
---@field arch string[]|nil
---@field lang string[]|nil
---@field targets string[]|nil
---@field pdiffs boolean|nil
---@field byHash boolean|nil|"force"
---@field allowInsecure boolean|nil
---@field allowWeak boolean|nil
---@field allowDowngradeToInsecure boolean|nil
---@field trusted boolean|nil
---@field signedBy string[]|PGPKey[]|nil
---@field checkValidUntil boolean|nil
---@field validUntilMin number|nil
---@field validUntilMax number|nil
---@field checkDate boolean|nil
---@field dateMaxFuture number|nil
---@field inreleasePath string|nil
---@field snapshot string|nil

---@class APTRepoInfo
---@field type "deb"|"deb-src"
---@field url string
---@field suite string
---@field component string
---@field options APTRepoOptions

---@class APTRelease
---@field architectures string[]
---@field origin string|nil
---@field label string|nil
---@field suite string|nil
---@field codename string|nil
---@field version string|nil
---@field date string
---@field validUntil string|nil
---@field components string[]
---@field md5 table<string,string>|nil
---@field sha1 table<string,string>|nil
---@field sha256 table<string,string>|nil
---@field notAutomatic boolean|nil
---@field butAutomaticUpgrades boolean|nil
---@field acquireByHash boolean|nil
---@field signedBy string|nil
---@field packagesRequireAuthorization boolean|nil
---@field changelogs string|nil
---@field snapshots string|nil

--- Parse a sources.list file.
---@param sources string
---@return APTRepoInfo[]
function apt_repo.parseSources(sources)
    local retval = {}
    for line in sources:gmatch "[^\r\n]+" do
        line = line:gsub("#.*$", "")
        if line:match "^deb " then
            local type, options, uri, suite, components = line:match "^(deb)%s+(%b[])%s+(%S+)%s+(%S+)%s*(.*)$"
            if not type then type, uri, suite, components = line:match "^(deb)%s+(%S+)%s+(%S+)%s*(.*)$" end
            if not type then error("Malformed line in sources.list:\n" .. line, 2) end
            local opts = {}
            if options then
                for opt in options:gsub("^%[", ""):gsub("%]$", ""):gmatch "%S+" do
                    -- TODO: support +=/-=
                    local k, v = opt:match("^([^=]+)=(.+)$")
                    if not k then error("Malformed option in sources.list: " .. opt, 2) end
                    opts[k] = v
                end
            end
            for component in components:gmatch "%S+" do
                local repo = {type = type, url = uri, suite = suite, component = component, options = {}}
                retval[#retval+1] = repo
                if opts.arch then
                    repo.options.arch = {}
                    for str in opts.arch:gmatch "[^,]+" do repo.options.arch[#repo.options.arch+1] = str end
                end
                if opts.lang then
                    repo.options.lang = {}
                    for str in opts.lang:gmatch "[^,]+" do repo.options.lang[#repo.options.lang+1] = str end
                end
                if opts.targets then
                    repo.options.targets = {}
                    for str in opts.targets:gmatch "[^,]+" do repo.options.targets[#repo.options.targets+1] = str end
                end
                if opts.pdiffs then repo.options.pdiffs = opts.pdiffs == "yes" end
                if opts["by-hash"] then
                    if opts["by-hash"] == "force" then repo.options.byHash = "force"
                    else repo.options.byHash = opts["by-hash"] == "yes" end
                end
                if opts["allow-insecure"] then repo.options.allowInsecure = opts["allow-insecure"] == "yes" end
                if opts["allow-weak"] then repo.options.allowWeak = opts["allow-weak"] == "yes" end
                if opts["allow-downgrade-to-insecure"] then repo.options.allowDowngradeToInsecure = opts["allow-downgrade-to-insecure"] == "yes" end
                if opts.trusted then repo.options.trusted = opts.trusted == "yes" end
                if opts["signed-by"] then
                    if opts["signed-by"]:match("%-%-%-%-%-BEGIN PGP PUBLIC KEY BLOCK%-%-%-%-%-") then
                        repo.options.signedBy = pgp.readKeys(pgp.decodeASC(opts["signed-by"]))
                    else
                        repo.options.signedBy = {}
                        for str in opts["signed-by"]:gmatch "[^,]+" do repo.options.signedBy[#repo.options.signedBy+1] = str end
                    end
                end
                if opts["check-valid-until"] then repo.options.checkValidUntil = opts["check-valid-until"] == "yes" end
                if opts["valid-until-min"] then repo.options.validUntilMin = tonumber(opts["valid-until-min"]) end
                if opts["valid-until-max"] then repo.options.validUntilMax = tonumber(opts["valid-until-max"]) end
                if opts["check-date"] then repo.options.checkDate = opts["check-date"] == "yes" end
                if opts["date-max-future"] then repo.options.dateMaxFuture = tonumber(opts["date-max-future"]) end
                repo.options.inreleasePath = opts["inrelease-path"]
                repo.options.snapshot = opts.snapshot
            end
        end
    end
    return retval
end

--- Parses a deb822-style repo.source file.
---@param sources string
---@return APTRepoInfo[]
function apt_repo.parseDeb822(sources)
    local list = control.parseControlList(sources)
    local retval = {}
    for _, opts in ipairs(list) do
        for type in opts.Types:gmatch "%S+" do
            for component in opts.Components:gmatch "%S+" do
                local repo = {type = type, url = opts.URIs, suite = opts.Suites, component = component, options = {}}
                retval[#retval+1] = repo
                if opts.Architectures then
                    repo.options.arch = {}
                    for str in opts.Architectures:gmatch "%S+" do repo.options.arch[#repo.options.arch+1] = str end
                end
                if opts.Languages then
                    repo.options.lang = {}
                    for str in opts.Languages:gmatch "%S+" do repo.options.lang[#repo.options.lang+1] = str end
                end
                if opts.Targets then
                    repo.options.targets = {}
                    for str in opts.Targets:gmatch "%S+" do repo.options.targets[#repo.options.targets+1] = str end
                end
                if opts.PDiffs then repo.options.pdiffs = opts.PDiffs == "yes" end
                if opts["By-Hash"] then
                    if opts["By-Hash"] == "force" then repo.options.byHash = "force"
                    else repo.options.byHash = opts["By-Hash"] == "yes" end
                end
                if opts["Allow-Insecure"] then repo.options.allowInsecure = opts["Allow-Insecure"] == "yes" end
                if opts["Allow-Weak"] then repo.options.allowWeak = opts["Allow-Weak"] == "yes" end
                if opts["Allow-Downgrade-To-Insecure"] then repo.options.allowDowngradeToInsecure = opts["Allow-Downgrade-To-Insecure"] == "yes" end
                if opts.Trusted then repo.options.trusted = opts.Trusted == "yes" end
                if opts["Signed-By"] then
                    if opts["Signed-By"]:match("%-%-%-%-%-BEGIN PGP PUBLIC KEY BLOCK%-%-%-%-%-") then
                        repo.options.signedBy = pgp.readKeys(pgp.decodeASC(opts["Signed-By"]))
                    else
                        repo.options.signedBy = {}
                        for str in opts["Signed-By"]:gmatch "%S+" do repo.options.signedBy[#repo.options.signedBy+1] = str end
                    end
                end
                if opts["Check-Valid-Until"] then repo.options.checkValidUntil = opts["Check-Valid-Until"] == "yes" end
                if opts["Valid-Until-Min"] then repo.options.validUntilMin = tonumber(opts["Valid-Until-Min"]) end
                if opts["Valid-Until-Max"] then repo.options.validUntilMax = tonumber(opts["Valid-Until-Max"]) end
                if opts["Check-Date"] then repo.options.checkDate = opts["Check-Date"] == "yes" end
                if opts["Date-Max-Future"] then repo.options.dateMaxFuture = tonumber(opts["Date-Max-Future"]) end
                repo.options.inreleasePath = opts["InRelease-Path"]
                repo.options.snapshot = opts.Snapshot
            end
        end
    end
    return retval
end

--- Reads sources.list and sources.list.d/*
---@return APTRepoInfo[]
function apt_repo.readSources()
    local retval = {}
    local path = apt_config:getPath("Etc", "sourcelist")
    local file = io.open(path, "r")
    if file then
        local data = file:read("*a")
        file:close()
        local list = apt_repo.parseSources(data)
        for _, v in ipairs(list) do retval[#retval+1] = v end
    end
    local parts = apt_config:getPath("Etc", "sourceparts")
    if filesystem.isDir(parts) then
        for _, name in ipairs(filesystem.list(parts)) do
            file = io.open(filesystem.combine(parts, name), "r")
            if file then
                local data = file:read("*a")
                file:close()
                local list = name:match "%.sources$" and apt_repo.parseDeb822(data) or apt_repo.parseSources(data)
                for _, v in ipairs(list) do retval[#retval+1] = v end
            end
        end
    end
    return retval
end

--- Reads all trusted key files
---@return PGPKey[]
function apt_repo.readTrustedKeys()
    local retval = {}
    local path = apt_config:getPath("Etc", "trusted")
    if filesystem.exists(path) then
        local file = assert(io.open(path, "rb"))
        local data = file:read("*a")
        file:close()
        retval = pgp.readKeys(data)
    end
    local parts = apt_config:getPath("Etc", "trustedparts")
    if filesystem.isDir(parts) then
        for _, p in ipairs(filesystem.list(parts)) do
            local file = assert(io.open(filesystem.combine(parts, p), "rb"))
            local data = file:read("*a")
            file:close()
            local keys = pgp.readKeys(data)
            for _, v in ipairs(keys) do retval[#retval+1] = v end
        end
    end
    return retval
end

--- Reads a Release file for a repo, checking signatures if available
---@param repo APTRepoInfo
---@return APTRelease|nil
---@return nil|string
function apt_repo.readRelease(repo)
    local filename = filesystem.combine(repo.url:gsub("^.-://", ""), "dists", repo.suite):gsub("[/:]", "_")
    local path = filesystem.combine(apt_config:getPath("State", "lists"), filename)
    local keys
    if repo.options.signedBy then
        if type(repo.options.signedBy[1]) == "table" then
            keys = repo.options.signedBy ---@type PGPKey[]
        else
            keys = apt_repo.readTrustedKeys()
            local i = 1
            while i < #keys do
                local found = false
                for _, v in ipairs(repo.options.signedBy) do
                    ---@cast v string
                    if keys[i].fingerprint:lower() == v:lower() or keys[i].keyID:lower() == v:lower() then
                        found = true break
                    end
                end
                if found then i = i + 1
                else table.remove(keys, i) end
            end
        end
    else keys = apt_repo.readTrustedKeys() end
    local Release
    if repo.options.inreleasePath then
        local file, err = io.open(path .. "_" .. filesystem.combine(repo.options.inreleasePath):gsub("[/:]", "_"), "r")
        if not file then return nil, err end
        local data = file:read("*a")
        file:close()
        local ok
        ok, Release = pgp.verifyMessage(data, keys)
        if not ok then return nil, "No valid keys found for InRelease" end
    elseif filesystem.exists(path .. "_InRelease") then
        local file, err = io.open(path .. "_InRelease", "r")
        if not file then return nil, err end
        local data = file:read("*a")
        file:close()
        local ok
        ok, Release = pgp.verifyMessage(data, keys)
        if not ok then return nil, "No valid keys found for InRelease" end
    elseif filesystem.exists(path .. "_Release") then
        local file, err = io.open(path .. "_Release", "r")
        if not file then return nil, err end
        Release = file:read("*a")
        file:close()
        file, err = io.open(path .. "_Release.gpg", "rb")
        if file then
            local sig = file:read("*a")
            file:close()
            if sig:match("^%-%-%-%-%-") then sig = pgp.decodeASC(sig) end
            if not pgp.verify(Release, sig, keys) then return nil, "No valid keys found for Release" end
        elseif not repo.options.allowInsecure then return nil, "Could not find signed Release file" end
    else return nil, "No cached release file available" end
    local info = control.parseControl(Release)
    local retval = { ---@type APTRelease
        architectures = {},
        origin = info.Origin,
        label = info.Label,
        suite = info.Suite,
        codename = info.Codename,
        version = info.Version,
        date = info.Date,
        validUntil = info["Valid-Until"],
        components = {},
        notAutomatic = info.NotAutomatic == "yes",
        butAutomaticUpgrades = info.ButAutomaticUpgrades == "yes",
        acquireByHash = (info["Acquire-By-Hash"] == "yes" or repo.options.byHash == "force") and repo.options.byHash ~= false,
        signedBy = info["Signed-By"],
        packagesRequireAuthorization = info["Packages-Require-Authorization"] == "yes",
        changelogs = info.Changelogs,
        snapshots = info.Snapshots
    }
    for str in info.Architectures:gmatch "%S+" do retval.architectures[#retval.architectures+1] = str end
    for str in info.Components:gmatch "%S+" do retval.components[#retval.components+1] = str end
    if info.MD5Sum then
        retval.md5 = {}
        for line in info.MD5Sum:gmatch "[^\n]+" do
            local hash, size, key = line:match "(%x+)%s+(%d+)%s+(.+)"
            if hash then retval.md5[key] = hash end
        end
    end
    if info.SHA1 then
        retval.sha1 = {}
        for line in info.SHA1:gmatch "[^\n]+" do
            local hash, size, key = line:match "(%x+)%s+(%d+)%s+(.+)"
            if hash then retval.sha1[key] = hash end
        end
    end
    if info.SHA256 then
        retval.sha256 = {}
        for line in info.SHA256:gmatch "[^\n]+" do
            local hash, size, key = line:match "(%x+)%s+(%d+)%s+(.+)"
            if hash then retval.sha256[key] = hash end
        end
    end
    return retval
end

return apt_repo
