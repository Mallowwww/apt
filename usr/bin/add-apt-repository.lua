local network = require "system.network"
local serialization = require "system.serialization"
local util = require "system.util"
local pgp = require "pgp"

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

local url, release, component = nil, args.p or "release", args.c and table.concat(args.c, " ") or "main"

if args.P then
    local user, ppa = args.P:match "^ppa:(%w+)/(%w+)$"
    if not user then
        user, ppa = args.P:match "^(%w+)/(%w+)$"
        if not user then
            user, ppa = args.P:match "^%w+$", "ppa"
            if not user then error("Invalid PPA specification") end
        end
    end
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
    local file = assert(io.open("/etc/apt/trusted.gpg.d/ppa-" .. user .. "-" .. ppa .. ".gpg", "wb"))
    file.write(key)
    file.close()
elseif args.C then

elseif args.U then

elseif args.S then

else

end