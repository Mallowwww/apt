local network = require "system.network"
local ftp = require "ftp"

-- TODO: login
return function(url)
    local uri = network.parseURI(url)
    local client = ftp.client(uri.host, uri.port or 21)
    local file, err = client:open(uri.path, "rb")
    if not file then
        client:close()
        return nil, err
    end
    local data = file.readAll()
    file.close()
    client:close()
    return data
end
