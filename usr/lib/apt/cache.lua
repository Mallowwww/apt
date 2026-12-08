--[[

The cache file consists of four blocks:
- A small header with offsets for the next three blocks
- A trie containing the names of each package in the index, with the offset of
  the data structure representing it in the file
- A list of repositories (by URL, branch, and section), containing lists of 
  package briefs containing versions, relationships, and other info

All numbers are big-endian unless otherwise specified.

--- File header ---
This block contains the following content:
- 4 bytes: "APTL"
- 2 bytes: version number (if this is different, the cache is nuked and regenerated)
- 2 bytes: total header size (i.e. offset to trie)
- 4 bytes: offset to repo list

--- Package name trie ---
This block consists of an encoded trie (prefix tree). Tries are encoded in this
format:

- 1 byte: Number of children - 1
- For each child:
  - If the high bit is clear, this is an inner node, where the next byte is the
    key character, and another trie structure follows
  - If the high bit is set, but the next bit is clear, this is a concrete package,
    and the next four bytes are an offset to the package
  - If both the high bit and next highest bit are set, this is a virtual package,
    and the low 6 bits are a count of packages covered by this name - 1; the 4
    byte offsets of each package follow
    - Virtual packages are only present when the named package does not exist
      concretely - it is only provided by differently-named packages
    - If there are more than 64 providers of this package, only the first 64 are
      listed here - loop through all repos for the rest

--- Repository list ---
This block consists of a 1 byte count, then blocks containing the following data:
- Zero-terminated string for repo URL
- Zero-terminated string for suite name
- Zero-terminated string for component name
- Zero-terminated string for architecture
- 4 bytes: Length of the following package list block

Then for each package in the repo:
- Zero-terminated string for package name
- Zero-terminated string for version
- Zero-terminated string for filename
- 1 byte: Index of the repo that owns this package
- 1 byte: Flags
  - Bit 0: Essential
  - Bit 1: Installed?
  - Bit 2: Has MD5?
  - Bit 3: Has SHA1?
  - Bit 4: Has SHA-256?
- 16 bytes: MD5 sum for package file (0s if not present)
- 20 bytes: SHA1 sum for package file (0s if not present)
- 32 bytes: SHA-256 sum for package file (0s if not present)
- List of package offsets for Pre-Depends (see below)
- List of package offsets for reverse Pre-Depends
- List of package offsets for Depends
- List of package offsets for reverse Depends
- List of package offsets for Conflicts
- List of package offsets for reverse Conflicts
- List of package offsets for Breaks
- List of package offsets for reverse Breaks
- List of package offsets for Provides (note: all entries are strings)

Package relationship lists:
- 2 bytes: Number of packages
- Each package is in a similar format to trie nodes:
  - The high bit of the first byte indicates whether this is an offset or a package name:
    - If cleared, this is a string prefixed with a 5-bit length - 1
      - If 0x1F, the string is zero-terminated
    - If set, this is a 4-byte offset
      - This is only used if there is exactly one matching package (no Provides)
  - The next bit indicates whether a version relation follows:
    - If cleared, no relation follows
    - If set, a relation follows the offset or name
  - The next bit indicates whether this is an alternate of the last package (i.e. a | b)
  - If a relation is present:
    - 1 byte: The relation type and string length
      - Bits 7-5: Relation type
        - 0: <<
        - 1: <=
        - 2: =
        - 3: >=
        - 4: >>
      - Bits 4-0: String length - 1 (if this is 0x1F, the string is zero-terminated)
    - String for version

--]]

local expect = require "system.expect"
local filesystem = require "system.filesystem"
local control = require "dpkg.control"
local dpkg = require "dpkg"
local apt_config = require "apt.config"
local apt_repo = require "apt.repo"
local muxzcat = require "muxzcat"
local libdeflate = require "LibDeflate"
local sha2 = require "sha2"

local CACHE_VERSION = 1
local relationMap = {[0] = "<<", "<=", "=", ">=", ">>", ["<<"] = 0, ["<="] = 1, ["="] = 2, [">="] = 3, [">>"] = 4}
local offsetKeys = {"preDepends", "preDepended", "depends", "depended", "conflicts", "conflicted", "breaks", "broken"}

local apt_cache = {}

---@class Trie
---@field character string|nil
---@field children table<number,Trie>
---@field value any|nil
local Trie = {}
Trie.__mt = {__name = "Trie", __index = Trie}

--- Creates a new trie. (O(1))
---@param c? string The character to assign as a byte
---@return Trie trie The new trie
function Trie:new(c)
    expect(1, c, "string", "nil")
    return setmetatable({character = c, children = {}}, self.__mt)
end

--- Returns whether the trie is empty.
---@return boolean empty Whether the trie is empty
function Trie:isEmpty()
    return #self.children == 0
end

--- Inserts a string into the trie. (O(#str))
---@param str string The string to add
---@param v? any A value to store in the final node
function Trie:insert(str, v)
    expect(1, str, "string")
    local b = str:byte(1)
    if not self.children[b or -1] then self.children[b or -1] = Trie:new(b and string.char(b) or "") end
    if b then return self.children[b]:insert(str:sub(2), v)
    else self.children[-1].value = v end
end

--- Removes a string from the trie. (O(#str))
---@param str string The string to remove
function Trie:remove(str)
    expect(1, str, "string")
    local b = str:byte(1) or -1
    if self.children[b] then
        self.children[b]:remove(str:sub(2))
        if next(self.children[b].children) == nil then self.children[b] = nil end
    end
end

--- Returns whether the specified string is in the trie. (O(#str))
---@param str string The string to search for
---@return boolean found Whether the string was found
---@return any|nil value The value associated with the key
function Trie:find(str)
    expect(1, str, "string")
    local b = str:byte(1) or -1
    if self.character == "" and b == -1 then return true, self.value end
    if not self.children[b] then return false end
    return self.children[b]:find(str:sub(2))
end

--- Returns all completions for the specified prefix string. (O(n))
---@param str? string The string to complete; defaults to "", or all strings in the trie
---@return string[] completions The possible completion suffixes
function Trie:complete(str)
    str = expect(1, str, "string", "nil") or ""
    local b = str:byte(1)
    if b then
        if self.children[b] then return self.children[b]:complete(str:sub(2))
        else return {} end
    end
    if self.character == "" then return {""} end
    local retval = {}
    for _, v in pairs(self.children) do
        local strs = v:complete()
        for _, s in ipairs(strs) do retval[#retval+1] = v.character .. s end
    end
    return retval
end

---@param data string
---@param pos integer
---@param c string|nil
---@return Trie
---@return integer
local function readTrie(data, pos, c)
    local numChildren = data:byte(pos) + 1
    pos = pos + 1
    local trie = Trie:new(c)
    for _ = 1, numChildren do
        local ch = data:byte(pos)
        if ch >= 0xC0 then
            trie.children[-1] = Trie:new("")
            trie.children[-1].value = {(">" .. ("I"):rep(bit32.band(ch, 0x3F) + 1)):unpack(data, pos + 1)}
            pos = table.remove(trie.children[-1].value)
        elseif ch >= 0x80 then
            local offset
            offset, pos = (">I"):unpack(data, pos)
            trie.children[-1] = Trie:new("")
            trie.children[-1].value = bit32.band(offset, 0x7FFFFFFF)
        else
            trie.children[ch], pos = readTrie(data, pos + 1, string.char(ch))
        end
    end
    return trie, pos
end

---@param trie Trie
---@return integer
local function sizeTrie(trie)
    local size = 1
    for k, v in pairs(trie.children) do
        if k == -1 then
            if type(v.value) == "table" then size = size + #v.value * 4 + 1
            else size = size + 4 end
        else size = size + sizeTrie(v) + 1 end
    end
    return size
end

---@param trie Trie
---@return string
local function writeTrie(trie)
    local retval, n = "", 0
    for k, v in pairs(trie.children) do
        n = n + 1
        if k == -1 then
            if type(v.value) == "table" then retval = retval .. (">B" .. ("I"):rep(#v.value)):pack(#v.value + 0xBF, table.unpack(v.value))
            else retval = retval .. (">I"):pack(v.value + 0x80000000) end
        else retval = retval .. string.char(k) .. writeTrie(v) end
    end
    return string.char(n - 1) .. retval
end

---@class PackageRelationship
---@field package string
---@field alternate boolean
---@field relation string|nil
---@field version string|nil

---@class PackageInfo
---@field name string
---@field version string
---@field filename string
---@field repoIndex integer
---@field essential boolean
---@field installed boolean
---@field sha256 string
---@field preDepends PackageRelationship[]
---@field preDepended PackageRelationship[]
---@field depends PackageRelationship[]
---@field depended PackageRelationship[]
---@field conflicts PackageRelationship[]
---@field conflicted PackageRelationship[]
---@field breaks PackageRelationship[]
---@field broken PackageRelationship[]
---@field provides PackageRelationship[]

---@class RepoInfo
---@field url string
---@field suite string
---@field component string
---@field architecture string
---@field packages PackageInfo[]

---@class PackageDatabase
---@field fileData string
---@field nameTrie Trie
---@field packagesByName table<string,PackageInfo>
---@field packagesByOffset table<integer,PackageInfo>
---@field repos RepoInfo[]

---@param db PackageDatabase
---@param pos number
---@return PackageRelationship[]
---@return integer
local function readRelationships(db, pos)
    local num
    num, pos = (">H"):unpack(db.fileData, pos)
    local retval = {}
    for i = 1, num do
        local high = db.fileData:byte(pos)
        local rel = {}
        retval[i] = rel
        if bit32.btest(high, 0x80) then
            local offset
            offset, pos = (">I"):unpack(db.fileData, pos)
            rel.package = db.packagesByOffset[bit32.band(offset, 0x1FFFFFFF)].name
        else
            local len, name = bit32.band(high, 0x1F)
            if len == 0x1F then
                name, pos = ("z"):unpack(db.fileData, pos + 1)
            else
                name = db.fileData:sub(pos + 1, pos + len + 1)
                pos = pos + len + 2
            end
            rel.package = name
        end
        if bit32.btest(high, 0x40) then
            local typ = db.fileData:byte(pos)
            rel.relation = relationMap[bit32.extract(typ, 5, 3)]
            local len = bit32.band(typ, 0x1F)
            if len == 0x1F then
                rel.version, pos = ("z"):unpack(db.fileData, pos + 1)
            else
                rel.version = db.fileData:sub(pos + 1, pos + len + 1)
                pos = pos + len + 2
            end
        end
        rel.alternate = bit32.btest(high, 0x20)
    end
    return retval, pos
end

---@param db PackageDatabase
---@param offset integer
---@return PackageInfo
---@return integer 
local function readPackage(db, offset)
    local name, ver, filename, repo, flags, md5, sha1, sha256, pos = ("zzzBBc16c20c32"):unpack(db.fileData, offset + 1)
    local retval = { ---@type PackageInfo
        name = name, version = ver,
        filename = filename, repoIndex = repo,
        essential = bit32.btest(flags, 1),
        installed = bit32.btest(flags, 2),
        md5 = md5, sha1 = sha1, sha256 = sha256,
        preDepends = {}, preDepended = {},
        depends = {}, depended = {},
        conflicts = {}, conflicted = {},
        breaks = {}, broken = {}, provides = {}
    }
    if not rawget(db.packagesByOffset, offset) then
        db.packagesByOffset[offset] = retval
    end
    if rawget(db.packagesByName, name) then
        local cmp = dpkg.compareVersions(db.packagesByName[name].version, ver)
        if cmp == -1 then
            db.packagesByName[name .. "=" .. db.packagesByName[name].version] = db.packagesByName[name]
            db.packagesByName[name] = retval
        elseif cmp == 1 then
            db.packagesByName[name .. "=" .. db.packagesByName[name].version] = retval
        end
    else
        db.packagesByName[name] = retval
    end
    for _, k in ipairs(offsetKeys) do retval[k], pos = readRelationships(db, pos) end
    return retval, pos
end

function apt_cache:load(full)
    local file = filesystem.open(apt_config:getPath("Cache", "pkgcache"), "rb")
    if not file then
        if full then self.db = {repos = {}}
        else self.db = {fileData = "", nameTrie = Trie:new(), packagesByName = {}, packagesByOffset = {}} end
        return false
    end
    local data = file.readAll()
    file.close()
    if data:sub(1, 4) ~= "APTL" then
        error("Package cache is corrupt", 2)
    end
    if (">H"):unpack(data, 5) ~= CACHE_VERSION then
        return false
    end
    local trieOffset, repoListOffset = (">HI"):unpack(data, 7)
    if full then
        local nrepo = data:byte(repoListOffset + 1)
        local pos = repoListOffset + 2
        self.db = {repos = {}}
        local db db = {fileData = data, packagesByName = {}, packagesByOffset = setmetatable({}, {__index = function(tb, idx)
            local pkg = readPackage(db, idx)
            tb[idx] = pkg
            return pkg
        end})}
        for i = 1, nrepo do
            local url, suite, component, arch, rlen
            url, suite, component, arch, rlen, pos = (">zzzzI"):unpack(data, pos)
            local repo = {url = url, suite = suite, component = component, architecture = arch, packages = {}}
            self.db.repos[i] = repo
            local stop = pos + rlen - 1 -- ?
            while pos < stop do
                local pkg
                local offset = pos - 1
                pkg, pos = readPackage(db, offset)
                -- TODO: multiple versions
                repo.packages[pkg.name] = db.packagesByOffset[offset]
            end
        end
        self.db.packagesByName = db.packagesByName
    else
        self.db = {
            fileData = data,
            nameTrie = readTrie(data, trieOffset + 1, nil),
            packagesByName = setmetatable({}, {__index = function(tb, idx)
                return self:get(idx)
            end}),
            packagesByOffset = setmetatable({}, {__index = function(tb, idx)
                return (readPackage(self.db, idx))
            end})
        }
    end
    return true
end

--- Gets package details
---@param name string The package name
---@return PackageInfo|nil info The package info
function apt_cache:get(name)
    if not self.db then return nil end
    if self.db.repos then
        for _, v in ipairs(self.db.repos) do
            if v.packages[name] then return v.packages[name] end
        end
        return nil
    end
    local pkg = rawget(self.db.packagesByName, name)
    if pkg then return pkg end
    local ok, val = self.db.nameTrie:find(name)
    if not ok then return nil end
    if type(val) == "table" then return nil end
    return self.db.packagesByOffset[val]
end

--- Gets a list of packages implementing a virtual package
---@param name string The package name
---@return string[] pkgs The names of implementing packages
function apt_cache:getVirtual(name)
    if not self.db then error("Database not loaded", 2) end
    if self.db.repos then
        -- TODO
        return {}
    end
    local ok, val = self.db.nameTrie:find(name)
    if not ok then return {} end
    if type(val) ~= "table" then return {name} end
    local retval = {}
    for i, v in ipairs(val) do
        retval[i] = self.db.packagesByOffset[v].name
    end
    return retval
end

--- Gets the repo info for an index
---@param index integer The repo index
---@return RepoInfo|nil repo The repo
function apt_cache:getRepo(index)
    if not self.db then return nil end
    if self.db.repos then return self.db.repos[index] end
    local pos = (">I4"):unpack(self.db.fileData, 9) + 2
    local nrepos = self.db.fileData:byte(pos - 1)
    if index < 1 or index > nrepos then return nil end
    while index >= 1 do
        local url, suite, component, arch, length
        url, suite, component, arch, length, pos = (">zzzzI4"):unpack(self.db.fileData, pos)
        if index == 1 then return {url = url, suite = suite, component = component, architecture = arch, packages = {}} end
        pos = pos + length
        index = index - 1
    end
end

local function packRelationships(relationships)
    if relationships == nil then return {} end
    local deps = control.parseDependencies(relationships)
    local retval = {}
    for _, v in ipairs(deps) do
        if v.multiple then
            for i, w in ipairs(v.names) do
                retval[#retval+1] = {package = w.name, alternate = i ~= 1, relation = w.rel, version = w.version}
            end
        else
            retval[#retval+1] = {package = v.name, alternate = false, relation = v.rel, version = v.version}
        end
    end
    return retval
end

function apt_cache:update(url, suite, component, arch, Packages)
    if not self.db or not self.db.repos then error("Database not fully loaded", 2) end
    local idx = #self.db.repos+1
    for i, repo in ipairs(self.db.repos) do
        if repo.url == url and repo.suite == suite and repo.component == component and repo.architecture == arch then
            idx = i
            break
        end
    end
    local repo = {url = url, suite = suite, component = component, architecture = arch, packages = {}}
    local oldrepo = self.db.repos[idx]
    self.db.repos[idx] = repo
    local plist = control.parseControlList(Packages)
    for _, v in ipairs(plist) do
        local pkg = { ---@type PackageInfo
            name = v.Package,
            version = v.Version,
            filename = v.Filename,
            repoIndex = idx,
            essential = v.Essential == "yes",
            installed = oldrepo and oldrepo[v.Package] and oldrepo[v.Package].installed,
            md5 = v.MD5sum and v.MD5sum:gsub("%x%x", function(x) return string.char(tonumber(x, 16)) end),
            sha1 = v.SHA1 and v.SHA1:gsub("%x%x", function(x) return string.char(tonumber(x, 16)) end),
            sha256 = v.SHA256 and v.SHA256:gsub("%x%x", function(x) return string.char(tonumber(x, 16)) end),
            preDepends = packRelationships(v["Pre-Depends"]),
            preDepended = {},
            depends = packRelationships(v.Depends),
            depended = {},
            conflicts = packRelationships(v.Conflicts),
            conflicted = {},
            breaks = packRelationships(v.Breaks),
            broken = {},
            provides = packRelationships(v.Provides)
        }
        if repo.packages[v.Package] then
            local cmp = dpkg.compareVersions(repo.packages[v.Package].version, v.Version)
            if cmp == -1 then
                repo.packages[v.Package .. "=" .. repo.packages[v.Package].version] = repo.packages[v.Package]
                repo.packages[v.Package] = pkg
            elseif cmp == 1 then
                repo.packages[v.Package .. "=" .. repo.packages[v.Package].version] = pkg
            end
        else repo.packages[v.Package] = pkg end
    end
end

---@param rel PackageRelationship[]
---@param packagesByName table<string,PackageInfo>
---@param virtualPackages table<string,table<string,PackageInfo>>
---@return string
---@return [number,string][]
local function writeRelationships(rel, packagesByName, virtualPackages)
    local retval, reloc = (">H"):pack(#rel), {}
    for _, v in ipairs(rel) do
        if packagesByName[v.package] and not virtualPackages[v.package] then
            reloc[#reloc+1] = {#retval, v.package}
            retval = retval .. (">I4"):pack(0x80000000 + (v.relation and 0x40000000 or 0) + (v.alternate and 0x20000000 or 0))
        else
            retval = retval .. string.char(math.min(#v.package - 1, 0x1F) + (v.relation and 0x40 or 0) + (v.alternate and 0x20 or 0)) .. v.package
            if #v.package > 0x1F then retval = retval .. "\0" end
        end
        if v.relation then
            retval = retval .. string.char(math.min(#v.version - 1, 0x1F) + relationMap[v.relation] * 0x20) .. v.version
            if #v.version > 0x1F then retval = retval .. "\0" end
        end
    end
    return retval, reloc
end

function apt_cache:save()
    if not self.db or not self.db.repos then error("Database not fully loaded", 2) end
    -- Build name lists and reverse relationships
    local packagesByName, virtualPackages = {}, {}
    for _, repo in ipairs(self.db.repos) do
        ---@cast repo RepoInfo
        for k, v in pairs(repo.packages) do
            if packagesByName[k] then
                local cmp = dpkg.compareVersions(packagesByName[k].version, v.version)
                if cmp == -1 then
                    packagesByName[k .. "=" .. packagesByName[k].version] = packagesByName[k]
                    packagesByName[k] = v
                elseif cmp == 1 then
                    packagesByName[k .. "=" .. packagesByName[k].version] = v
                end
            else
                packagesByName[k] = v
            end
            for _, w in ipairs(v.provides) do
                virtualPackages[w.package] = virtualPackages[w.package] or {}
                virtualPackages[w.package][#virtualPackages[w.package]+1] = v
            end
        end
    end
    for _, repo in ipairs(self.db.repos) do
        ---@cast repo RepoInfo
        for k, v in pairs(repo.packages) do
            for i, r in ipairs(v.preDepends) do
                if packagesByName[r.package] then
                    packagesByName[r.package].preDepended[#packagesByName[r.package].preDepended+1] = {
                        package = v.name,
                        alternate = r.alternate or (v.depends[i+1] and v.depends[i+1].alternate),
                        relation = v.relation,
                        version = v.version
                    }
                end
            end
            for i, r in ipairs(v.depends) do
                if packagesByName[r.package] then
                    packagesByName[r.package].depended[#packagesByName[r.package].depended+1] = {
                        package = v.name,
                        alternate = r.alternate or (v.depends[i+1] and v.depends[i+1].alternate),
                        relation = v.relation,
                        version = v.version
                    }
                end
            end
            for i, r in ipairs(v.conflicts) do
                if packagesByName[r.package] then
                    packagesByName[r.package].conflicted[#packagesByName[r.package].conflicted+1] = {
                        package = v.name,
                        alternate = r.alternate or (v.depends[i+1] and v.depends[i+1].alternate),
                        relation = v.relation,
                        version = v.version
                    }
                end
            end
            for i, r in ipairs(v.breaks) do
                if packagesByName[r.package] then
                    packagesByName[r.package].broken[#packagesByName[r.package].broken+1] = {
                        package = v.name,
                        alternate = r.alternate or (v.depends[i+1] and v.depends[i+1].alternate),
                        relation = v.relation,
                        version = v.version
                    }
                end
            end
        end
    end
    if next(packagesByName) == nil then return end -- bail if no packages
    -- Build partial trie
    local nameTrie = Trie:new()
    for k, v in pairs(packagesByName) do
        nameTrie:insert(k, 0)
    end
    for k, v in pairs(virtualPackages) do
        if not packagesByName[k] then
            local t = {}
            for i = 1, math.min(#v, 64) do t[i] = 0 end
            nameTrie:insert(k, t)
        end
    end
    local trieSize = sizeTrie(nameTrie)
    local headerSize = 12
    -- Build repo/package index
    local repoIndex, offsets, reloc = string.char(#self.db.repos), {}, {}
    for i, repo in ipairs(self.db.repos) do
        ---@cast repo RepoInfo
        repoIndex = repoIndex .. (">zzzz"):pack(repo.url, repo.suite, repo.component, repo.architecture)
        local pkgIndex = ""
        for k, v in pairs(repo.packages) do
            offsets[v] = headerSize + trieSize + #repoIndex + 4 + #pkgIndex
            pkgIndex = pkgIndex .. (">zzzBBc16c20c32"):pack(
                v.name, v.version, v.filename, i,
                (v.essential and 1 or 0) + (v.installed and 2 or 0) +
                (v.md5 and 4 or 0) + (v.sha1 and 8 or 0) + (v.sha256 and 16 or 0),
                v.md5 or ("\0"):rep(16),
                v.sha1 or ("\0"):rep(20),
                v.sha256 or ("\0"):rep(32)
            )
            for _, kk in ipairs(offsetKeys) do
                local str, rreloc = writeRelationships(v[kk], packagesByName, virtualPackages)
                for _, r in ipairs(rreloc) do reloc[#reloc+1] = {r[1] + #repoIndex + 4 + #pkgIndex, r[2]} end
                pkgIndex = pkgIndex .. str
            end
        end
        repoIndex = repoIndex .. (">s4"):pack(pkgIndex)
    end
    -- Insert offsets into trie and packages
    for _, v in ipairs(reloc) do
        repoIndex = repoIndex:sub(1, v[1]) .. (">I4"):pack((">I4"):unpack(repoIndex, v[1] + 1) + offsets[packagesByName[v[2]]]) .. repoIndex:sub(v[1] + 5)
    end
    for k, v in pairs(packagesByName) do
        nameTrie:insert(k, offsets[v])
    end
    for k, v in pairs(virtualPackages) do
        if not packagesByName[k] then
            local t = {}
            for i, w in ipairs(v) do if i > 64 then break end t[i] = offsets[w] end
            nameTrie:insert(k, t)
        end
    end
    -- Write out
    local file = assert(filesystem.open(apt_config:getPath("Cache", "pkgcache"), "wb"))
    file.write((">c4HHI"):pack("APTL", CACHE_VERSION, headerSize, headerSize + trieSize))
    file.write(writeTrie(nameTrie))
    file.write(repoIndex)
    file.close()
    filesystem.chmod(apt_config:getPath("Cache", "pkgcache"), nil, "+r") -- We want users to be able to search packages, so give everyone read access
end

function apt_cache:generate()
    io.write("Reading package lists... ")
    local repos = apt_repo.readSources()
    self.db = {repos = {}}
    for _, v in ipairs(repos) do
        local Release, err = apt_repo.readRelease(v)
        if Release then
            for _, arch in ipairs(apt_config:get("APT", "Architectures")) do
                local metakey = apt_config:get("Acquire", "IndexTargets", v.type, "Packages", "MetaKey")
                    :gsub("%$%(COMPONENT%)", v.component)
                    :gsub("%$%(ARCHITECTURE%)", arch)
                local filename = filesystem.combine(v.url:gsub("^.-://", ""), "dists", v.suite, metakey):gsub("[/:]", "_")
                local path = filesystem.combine(apt_config:getPath("State", "lists"), filename)
                local data
                local file = io.open(path, "r")
                if file then
                    data = file:read("*a")
                    file:close()
                    if (Release.md5 and sha2.md5(data):lower() ~= Release.md5[v.component .. "/binary-" .. arch .. "/Packages"]) or
                        (Release.sha1 and sha2.sha1(data):lower() ~= Release.sha1[v.component .. "/binary-" .. arch .. "/Packages"]) or
                        (Release.sha256 and sha2.sha256(data):lower() ~= Release.sha256[v.component .. "/binary-" .. arch .. "/Packages"]) then
                        error("Validation failed on " .. path)
                    end
                else
                    file = io.open(path .. ".xz", "rb")
                    if file then
                        local xz = file:read("*a")
                        file:close()
                        if (Release.md5 and sha2.md5(xz) ~= Release.md5[v.component .. "/binary-" .. arch .. "/Packages.xz"]) or
                            (Release.sha1 and sha2.sha1(xz) ~= Release.sha1[v.component .. "/binary-" .. arch .. "/Packages.xz"]) or
                            (Release.sha256 and sha2.sha256(xz) ~= Release.sha256[v.component .. "/binary-" .. arch .. "/Packages.xz"]) then
                            error("Validation failed on " .. path .. ".xz")
                        end
                        data = muxzcat.DecompressXzOrLzmaString(xz)
                    else
                        file = io.open(path .. ".gz", "rb")
                        if file then
                            local gz = file:read("*a")
                            file:close()
                            if (Release.md5 and sha2.md5(gz) ~= Release.md5[v.component .. "/binary-" .. arch .. "/Packages.gz"]) or
                                (Release.sha1 and sha2.sha1(gz) ~= Release.sha1[v.component .. "/binary-" .. arch .. "/Packages.gz"]) or
                                (Release.sha256 and sha2.sha256(gz) ~= Release.sha256[v.component .. "/binary-" .. arch .. "/Packages.gz"]) then
                                error("Validation failed on " .. path .. ".gz")
                            end
                            data = libdeflate:DecompressGzip(gz)
                        end
                    end
                end
                if data then
                    self:update(v.url, v.suite, v.component, arch, data)
                end
            end
        elseif err ~= "No cached release file available" then error(v.url .. " " .. v.suite .. " " .. v.component .. ": " .. err, 2) end
    end
    self:save()
    io.write("Done.\n")
end

return apt_cache
