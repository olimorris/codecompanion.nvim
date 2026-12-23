local curl = require("codecompanion.utils.curl")
local files = require("codecompanion.utils.files")

local fmt = string.format

local M = {}

---Parse an IPv4 address into its four octets
---@param address string
---@return table|nil octets
local function parse_ipv4(address)
  local a, b, c, d = address:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then
    return nil
  end
  local octets = { tonumber(a), tonumber(b), tonumber(c), tonumber(d) }
  for _, octet in ipairs(octets) do
    if octet > 255 then
      return nil
    end
  end
  return octets
end

---Report whether IPv4 octets are loopback, link-local, RFC1918 or "this network"
local function is_private_ipv4_octets(octets)
  local first, second = octets[1], octets[2]

  -- 0.0.0.0/8 ("this network"), 10.0.0.0/8 (RFC1918) and 127.0.0.0/8 (loopback)
  if first == 0 or first == 10 or first == 127 then
    return true
  end
  -- 172.16.0.0/12 (RFC1918)
  if first == 172 and second >= 16 and second <= 31 then
    return true
  end
  -- 169.254.0.0/16 (link-local, including the 169.254.169.254 cloud metadata endpoints)
  if first == 169 and second == 254 then
    return true
  end
  -- 192.168.0.0/16 (RFC1918)
  if first == 192 and second == 168 then
    return true
  end

  return false
end

---Split colon-separated IPv6 groups, rejecting anything that isn't 1-4 hex digits
---@param text string
---@return table|nil groups
local function split_groups(text)
  if text == "" then
    return {}
  end

  local groups = {}
  for part in text:gmatch("[^:]+") do
    if #part > 4 then
      return nil
    end
    local group = tonumber(part, 16)
    if not group then
      return nil
    end
    table.insert(groups, group)
  end
  return groups
end

---Parse an IPv6 address into eight 16-bit groups
---@param address string
---@return table|nil groups
local function parse_ipv6(address)
  -- A zone id only appears on link-local addresses and never changes the address itself
  address = address:gsub("%%.*$", "")

  -- An IPv4 tail, as in ::ffff:192.168.0.1, fills the last two groups
  local ipv4_tail = address:match("(%d+%.%d+%.%d+%.%d+)$")
  if ipv4_tail then
    local octets = parse_ipv4(ipv4_tail)
    if not octets then
      return nil
    end
    address = address:sub(1, #address - #ipv4_tail)
      .. string.format("%x:%x", octets[1] * 256 + octets[2], octets[3] * 256 + octets[4])
  end

  local before_compression, after_compression = address:match("^(.-)::(.-)$")
  if not before_compression then
    local groups = split_groups(address)
    if groups and #groups == 8 then
      return groups
    end
    return nil
  end
  if after_compression:find("::", 1, true) then
    return nil
  end

  local groups_before_compression = split_groups(before_compression)
  local groups_after_compression = split_groups(after_compression)
  if not groups_before_compression or not groups_after_compression then
    return nil
  end
  -- The "::" must stand for at least one group
  if #groups_before_compression + #groups_after_compression > 7 then
    return nil
  end

  local groups = {}
  vim.list_extend(groups, groups_before_compression)
  for _ = 1, 8 - #groups_before_compression - #groups_after_compression do
    table.insert(groups, 0)
  end
  vim.list_extend(groups, groups_after_compression)
  return groups
end

---Report whether IPv6 groups are loopback, link-local, ULA or an embedded private IPv4 address
local function is_private_ipv6_groups(groups)
  local leading_zero_groups = 0
  for _, group in ipairs(groups) do
    if group ~= 0 then
      break
    end
    leading_zero_groups = leading_zero_groups + 1
  end

  -- ::1 (loopback)
  if leading_zero_groups == 7 and groups[8] == 1 then
    return true
  end

  -- IPv4-mapped (::ffff:a.b.c.d) and compatible forms hold the address in the last two groups
  if (leading_zero_groups == 5 and groups[6] == 0xffff) or leading_zero_groups >= 6 then
    return is_private_ipv4_octets({
      math.floor(groups[7] / 256),
      groups[7] % 256,
      math.floor(groups[8] / 256),
      groups[8] % 256,
    })
  end

  -- fc00::/7 (unique local) and fe80::/10 (link-local)
  if groups[1] >= 0xfc00 and groups[1] <= 0xfdff then
    return true
  end
  if groups[1] >= 0xfe80 and groups[1] <= 0xfebf then
    return true
  end

  return false
end

---Extract the host from an http(s) URL: a hostname, or an IP literal with its brackets removed
---@param url string
---@return string|nil host
M.extract_host = function(url)
  -- Everything between the scheme and the path, query or fragment
  local authority = url:match("^https?://([^/?#]+)")
  if not authority then
    return nil
  end

  -- Drop any userinfo (user:password@) before the host
  local host_with_port = authority:match("@([^@]+)$") or authority

  -- An IPv6 literal sits in brackets and may carry a port after them
  local host = host_with_port:match("^%[([^%]]+)%]") or host_with_port:match("^([^:]+)")
  if host == nil or host == "" then
    return nil
  end
  return host
end

---Report whether a host is an IP literal, which needs no DNS resolution to pin
---@param host string
---@return boolean
local function is_ip_literal(host)
  return parse_ipv4(host) ~= nil or parse_ipv6(host) ~= nil
end

---Extract the port an http(s) URL names explicitly
---@param url string
---@return string|nil port
M.extract_port = function(url)
  local authority = url:match("^https?://([^/?#]+)")
  if not authority then
    return nil
  end

  local host_with_port = authority:match("@([^@]+)$") or authority
  local _, port = host_with_port:match("^([^:]+):(%d+)$")
  return port or host_with_port:match("^%[[^%]]+%]:(%d+)$")
end

---Resolve a Location header against the URL it came from
---@param base_url string
---@param location string
---@return string|nil absolute_url
M.resolve_location = function(base_url, location)
  if location == nil or location == "" then
    return nil
  end

  if location:find("://", 1, true) then
    return location
  end

  local scheme = base_url:match("^(%w+)://")
  local authority = base_url:match("^%w+://([^/?#]+)")
  if not scheme or not authority then
    return nil
  end

  if location:sub(1, 2) == "//" then
    return scheme .. ":" .. location
  end
  if location:sub(1, 1) == "/" then
    return scheme .. "://" .. authority .. location
  end

  local path = base_url:match("^%w+://[^/?#]+([^?#]*)") or ""
  if location:sub(1, 1) == "?" or location:sub(1, 1) == "#" then
    return scheme .. "://" .. authority .. path .. location
  end
  return scheme .. "://" .. authority .. (path:match("^(.*/)") or "/") .. location
end

---Report whether an IP address is loopback, link-local, RFC1918, "this network" or IPv6 ULA
---@param address string
---@return boolean
M.is_private_ip = function(address)
  if type(address) ~= "string" then
    return false
  end

  local octets = parse_ipv4(address)
  if octets then
    return is_private_ipv4_octets(octets)
  end

  local groups = parse_ipv6(address)
  if groups then
    return is_private_ipv6_groups(groups)
  end

  -- Not an address: hostnames are classified by resolving them in check_host
  return false
end

---Resolve a host and report whether connecting to it is allowed
---@param host string
---@param callback fun(result: { allowed: boolean, reason?: string, addresses?: string[] })
---@return nil
M.check_host = function(host, callback)
  if M.is_private_ip(host) then
    return callback({ allowed = false, reason = fmt("%s is a private address", host) })
  end

  -- libuv callbacks run in a fast event context, where the request pipeline that follows cannot call vim.fn
  vim.uv.getaddrinfo(host, nil, nil, vim.schedule_wrap(function(err, addresses)
    local resolved = {}
    for _, entry in ipairs(addresses or {}) do
      if entry.addr then
        table.insert(resolved, entry.addr)
      end
    end

    if err or #resolved == 0 then
      return callback({ allowed = false, reason = fmt("could not resolve %s", host) })
    end

    for _, address in ipairs(resolved) do
      if M.is_private_ip(address) then
        return callback({ allowed = false, reason = fmt("%s resolves to the private address %s", host, address) })
      end
    end

    -- Callers pin the connection to these addresses, so the host cannot be re-resolved to a private one
    return callback({ allowed = true, addresses = resolved })
  end))
end

-- The file's extension tells an adapter that converts local files which converter to apply
local CONTENT_TYPE_EXTENSIONS = {
  ["application/json"] = "json",
  ["application/pdf"] = "pdf",
  ["application/xhtml+xml"] = "html",
  ["application/xml"] = "xml",
  ["text/csv"] = "csv",
  ["text/html"] = "html",
  ["text/plain"] = "txt",
  ["text/xml"] = "xml",
}

---Read a header from the lines the curl wrapper returns
---@param headers string[]
---@param name string The lower-case header name
---@return string|nil value
local function header_value(headers, name)
  for _, line in ipairs(headers or {}) do
    local key, value = line:match("^([^:]+):%s*(.+)$")
    if key and key:lower() == name then
      return vim.trim(value)
    end
  end
  return nil
end

---Pick the extension for a downloaded file, from its content type or its URL
---@param url string
---@param content_type string|nil
---@return string extension
local function extension_for(url, content_type)
  local mimetype = content_type and vim.trim(content_type:match("^([^;]+)")) or nil
  local extension = mimetype and CONTENT_TYPE_EXTENSIONS[mimetype]
  if extension then
    return extension
  end
  return url:gsub("[?#].*$", ""):match("/[^/]+%.(%w+)$") or "html"
end

---The state one download carries across its redirect hops
---@class (private) CodeCompanion.Net.Download
---@field origin string The URL the download started from, which its errors name
---@field max_hops number
---@field timeout number
---@field body_path string
---@field callback fun(result: { status: "success"|"refused"|"error", path?: string, reason?: string })

---Build the curl args that pin one hop to the addresses check_host vetted
---@param opts { host: string, port: number, check: { addresses: string[] } }
---@return string[]
local function pinned_curl_args(opts)
  local raw = {}
  if not is_ip_literal(opts.host) then
    -- Pinning stops curl re-resolving the host between the check and the connection
    local pinned = table.concat(opts.check.addresses, ",")
    vim.list_extend(raw, { "--resolve", fmt("%s:%d:%s", opts.host, opts.port, pinned) })
  end
  -- A proxy would resolve the host itself, bypassing the pinned addresses
  vim.list_extend(raw, { "--noproxy", "*" })
  return raw
end

---Classify a response as a redirect to follow, an error to report, or the finished page
---@param download CodeCompanion.Net.Download
---@param opts { url: string, hops_left: number, response: CodeCompanion.Curl.Response }
---@return { redirect?: string, error?: string }
local function classify_response(download, opts)
  local response = opts.response
  if response.status >= 300 and response.status < 400 then
    local location = header_value(response.headers, "location")
    local target = location and M.resolve_location(opts.url, location)
    if not target then
      return { error = fmt("redirect from %s has no usable Location header", opts.url) }
    end
    if opts.hops_left < 1 then
      return { error = fmt("more than %d redirects from %s", download.max_hops, download.origin) }
    end
    return { redirect = target }
  end
  if response.status < 200 or response.status >= 300 then
    return { error = fmt("HTTP %d from %s", response.status, opts.url) }
  end
  return {}
end

---Deliver a fetch result, deleting the body file unless the result carries its path
---@param download CodeCompanion.Net.Download
---@param result { status: "success"|"refused"|"error", path?: string, reason?: string }
local function deliver(download, result)
  if not result.path then
    files.delete(download.body_path)
  end
  return download.callback(result)
end

---Hand the finished download to the caller under a name that carries its type
---@param download CodeCompanion.Net.Download
---@param opts { url: string, response: CodeCompanion.Curl.Response }
local function accept(download, opts)
  local extension = extension_for(opts.url, header_value(opts.response.headers, "content-type"))
  local named_path = download.body_path .. "." .. extension
  local renamed, rename_error = files.rename(download.body_path, named_path)
  if not renamed then
    return deliver(download, { status = "error", reason = rename_error })
  end
  return deliver(download, { status = "success", path = named_path })
end

---Request one URL, having vetted its host, and follow the chain the response starts
---@param download CodeCompanion.Net.Download
---@param opts { url: string, hops_left: number }
local function fetch_hop(download, opts)
  local url, hops_left = opts.url, opts.hops_left
  local scheme = url:match("^(https?)://")
  local host = M.extract_host(url)
  if not scheme or not host then
    return deliver(download, { status = "refused", reason = fmt("redirect target %s is not an http(s) URL", url) })
  end
  local port = tonumber(M.extract_port(url)) or (scheme == "https" and 443 or 80)

  M.check_host(host, function(check)
    if not check.allowed then
      return deliver(download, { status = "refused", reason = check.reason })
    end

    curl.get({
      url = url,
      output = download.body_path,
      location = false,
      raw = pinned_curl_args({ host = host, port = port, check = check }),
      timeout = download.timeout,
      callback = function(response)
        local step = classify_response(download, {
          url = url,
          hops_left = hops_left,
          response = response,
        })
        if step.error then
          return deliver(download, { status = "error", reason = step.error })
        end
        if step.redirect then
          return fetch_hop(download, { url = step.redirect, hops_left = hops_left - 1 })
        end
        return accept(download, { url = url, response = response })
      end,
      on_error = function(err)
        return deliver(download, { status = "error", reason = err.message })
      end,
    })
  end)
end

---Fetch a URL, vetting the host of the URL and of every redirect before connecting
---@param opts { url: string, max_hops?: number, timeout?: number }
---@param callback fun(result: { status: "success"|"refused"|"error", path?: string, reason?: string })
---@return nil
M.fetch = function(opts, callback)
  -- Real redirect chains are one or two hops; 5 leaves room and still stops a loop
  local download = {
    origin = opts.url,
    max_hops = opts.max_hops or 5,
    timeout = opts.timeout or 30000,
    body_path = vim.fn.tempname(),
    callback = callback,
  }
  return fetch_hop(download, { url = opts.url, hops_left = download.max_hops })
end

return M
