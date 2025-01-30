local network = require "system.network"

-- TODO: add headers and auth and stuff
return function(url)
    local getData, err = network.getData(url)
    if getData and err == 200 then return getData
    elseif getData then return nil, "HTTP status " .. err
    else return nil, err end
end
