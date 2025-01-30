return function(url)
    local file, err = io.open(url:gsub("^file://", ""):gsub("^[^/]", "/%0"), "rb")
    if not file then return nil, err end
    local data = file:read("*a")
    file:close()
    return data
end
