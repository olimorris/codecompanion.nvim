local h = require("tests.helpers")
local new_set = MiniTest.new_set

local child = MiniTest.new_child_neovim()

local T = new_set({
  hooks = {
    pre_case = function()
      h.child_start(child)
      child.lua([[net = require('codecompanion.utils.net')]])
    end,
    post_once = child.stop,
  },
})

---@param url string
---@return string|nil
local function extract_host(url)
  return child.lua([[return net.extract_host(...)]], { url })
end

---@param url string
---@return string|nil
local function extract_port(url)
  return child.lua([[return net.extract_port(...)]], { url })
end

---@param address string
---@return boolean
local function is_private_ip(address)
  return child.lua([[return net.is_private_ip(...)]], { address })
end

---Resolve a Location header in the child
---@param base_url string
---@param location string
---@return string|nil
local function resolve_location(base_url, location)
  return child.lua([[return net.resolve_location(...)]], { base_url, location })
end

---Stub the resolver in the child, then check the host and return the result
---@param host string
---@param resolved table|string The addresses the stub resolves to, or "unresolvable"
---@return table
local function check_host(host, resolved)
  return child.lua(
    [[
    local host, resolved = ...
    vim.uv.getaddrinfo = function(_, _, _, callback)
      if resolved == "unresolvable" then
        return callback("getaddrinfo failed", nil)
      end
      local addresses = {}
      for _, address in ipairs(resolved) do
        table.insert(addresses, { family = "inet", addr = address })
      end
      callback(nil, addresses)
    end
    local result
    net.check_host(host, function(check_result)
      result = check_result
    end)
    vim.wait(1000, function()
      return result ~= nil
    end)
    return result
  ]],
    { host, resolved }
  )
end

---Stub curl and the resolver in the child, then fetch and return the outcome
---@param url string
---@param opts { responses: table, resolved?: table|string, max_hops?: number }
---@return table
local function fetch(url, opts)
  return child.lua(
    [[
    local url, responses, resolved, max_hops = ...
    local curl = require("codecompanion.utils.curl")
    local real_get = curl.get
    local requests = {}

    vim.uv.getaddrinfo = function(_, _, _, callback)
      if resolved == "unresolvable" then
        return callback("getaddrinfo failed", nil)
      end
      local addresses = {}
      for _, address in ipairs(resolved or { "93.184.216.34" }) do
        table.insert(addresses, { family = "inet", addr = address })
      end
      callback(nil, addresses)
    end

    curl.get = function(request)
      table.insert(requests, request)
      local response = responses[math.min(#requests, #responses)]
      local body = io.open(request.output, "w")
      if body then
        body:write("<html>Hello World content</html>")
        body:close()
      end
      if response.err then
        return request.on_error(response.err)
      end
      request.callback(response)
    end

    local result
    net.fetch({ url = url, max_hops = max_hops }, function(fetch_result)
      result = fetch_result
    end)
    vim.wait(1000, function()
      return result ~= nil
    end)
    curl.get = real_get
    return { result = result, requests = requests }
  ]],
    { url, opts.responses, opts.resolved, opts.max_hops }
  )
end

T["net utils"] = new_set()

T["net utils"]["extract_host"] = new_set()

T["net utils"]["extract_host"]["extracts the hostname"] = function()
  h.eq("example.com", extract_host("https://example.com/neovim/readme.md"))
end

T["net utils"]["extract_host"]["strips the port"] = function()
  h.eq("example.com", extract_host("http://example.com:8080/page"))
end

T["net utils"]["extract_host"]["strips userinfo"] = function()
  h.eq("example.com", extract_host("https://user:password@example.com/page"))
end

T["net utils"]["extract_host"]["removes IPv6 brackets and port"] = function()
  h.eq("2001:db8::1", extract_host("http://[2001:db8::1]:443/page"))
end

T["net utils"]["extract_host"]["stops at a query or fragment"] = function()
  h.eq("example.com", extract_host("https://example.com?q=1#top"))
end

T["net utils"]["extract_host"]["returns nil when the URL has no host"] = function()
  h.eq(vim.NIL, extract_host("https://"))
end

T["net utils"]["extract_host"]["returns nil without the http(s) scheme"] = function()
  h.eq(vim.NIL, extract_host("ftp://example.com"))
end

T["net utils"]["extract_port"] = new_set()

T["net utils"]["extract_port"]["extracts an explicit port"] = function()
  h.eq("8080", extract_port("http://example.com:8080/page"))
end

T["net utils"]["extract_port"]["extracts the port of an IPv6 literal"] = function()
  h.eq("8080", extract_port("http://[2001:db8::1]:8080/page"))
end

T["net utils"]["extract_port"]["returns nil when the URL has no port"] = function()
  h.eq(vim.NIL, extract_port("https://example.com/page"))
  h.eq(vim.NIL, extract_port("http://[2001:db8::1]/page"))
end

T["net utils"]["extract_port"]["returns nil without the http(s) scheme"] = function()
  h.eq(vim.NIL, extract_port("ftp://example.com:8080"))
end

T["net utils"]["resolve_location"] = new_set()

T["net utils"]["resolve_location"]["returns an absolute location unchanged"] = function()
  h.eq("https://other.example/page", resolve_location("http://example.com/a/b", "https://other.example/page"))
end

T["net utils"]["resolve_location"]["adds the scheme to a protocol-relative location"] = function()
  h.eq("http://other.example/page", resolve_location("http://example.com/a/b", "//other.example/page"))
end

T["net utils"]["resolve_location"]["keeps the authority for an absolute path"] = function()
  h.eq("http://example.com/page", resolve_location("http://example.com/a/b", "/page"))
end

T["net utils"]["resolve_location"]["merges a relative path into the base directory"] = function()
  h.eq("http://example.com/a/page", resolve_location("http://example.com/a/b", "page"))
end

T["net utils"]["resolve_location"]["replaces the query when the location starts with one"] = function()
  h.eq("http://example.com/a/b?q=1", resolve_location("http://example.com/a/b?p=2", "?q=1"))
end

T["net utils"]["resolve_location"]["works from a URL with no path"] = function()
  h.eq("http://example.com/page", resolve_location("http://example.com", "page"))
end

T["net utils"]["resolve_location"]["returns nil for an empty location"] = function()
  h.eq(vim.NIL, resolve_location("http://example.com/a", ""))
end

T["net utils"]["is_private_ip"] = new_set()

T["net utils"]["is_private_ip"]["reports loopback IPv4 as private"] = function()
  h.eq(true, is_private_ip("127.0.0.1"))
  h.eq(true, is_private_ip("127.8.8.8"))
end

T["net utils"]["is_private_ip"]["reports the RFC1918 ranges as private"] = function()
  h.eq(true, is_private_ip("10.0.0.1"))
  h.eq(true, is_private_ip("172.16.0.1"))
  h.eq(true, is_private_ip("172.31.255.255"))
  h.eq(true, is_private_ip("192.168.0.1"))
end

T["net utils"]["is_private_ip"]["reports link-local IPv4, including cloud metadata, as private"] = function()
  h.eq(true, is_private_ip("169.254.169.254"))
end

T["net utils"]["is_private_ip"]["reports 0.0.0.0 as private"] = function()
  h.eq(true, is_private_ip("0.0.0.0"))
end

T["net utils"]["is_private_ip"]["reports public IPv4 as not private"] = function()
  h.eq(false, is_private_ip("8.8.8.8"))
  h.eq(false, is_private_ip("172.15.255.255"))
  h.eq(false, is_private_ip("172.32.0.1"))
end

T["net utils"]["is_private_ip"]["reports IPv6 loopback, link-local and ULA as private"] = function()
  h.eq(true, is_private_ip("::1"))
  h.eq(true, is_private_ip("fe80::1"))
  h.eq(true, is_private_ip("fc00::1"))
  h.eq(true, is_private_ip("fd12:3456:7890::1"))
end

T["net utils"]["is_private_ip"]["reports IPv4 addresses embedded in IPv6 as private"] = function()
  h.eq(true, is_private_ip("::ffff:127.0.0.1"))
  h.eq(true, is_private_ip("::ffff:192.168.0.1"))
  h.eq(true, is_private_ip("::10.0.0.1"))
end

T["net utils"]["is_private_ip"]["reports public IPv6, including a mapped public IPv4, as not private"] = function()
  h.eq(false, is_private_ip("2001:db8::1"))
  h.eq(false, is_private_ip("2606:4700:4700::1111"))
  h.eq(false, is_private_ip("::ffff:8.8.8.8"))
end

T["net utils"]["is_private_ip"]["reports hostnames as not private, to be resolved by check_host"] = function()
  h.eq(false, is_private_ip("localhost"))
  h.eq(false, is_private_ip("example.com"))
end

T["net utils"]["check_host"] = new_set()

T["net utils"]["check_host"]["allows a host that resolves to a public address"] = function()
  local result = check_host("example.com", { "93.184.216.34" })

  h.eq(true, result.allowed)
  h.eq({ "93.184.216.34" }, result.addresses)
end

T["net utils"]["check_host"]["returns every address it vetted"] = function()
  local result = check_host("example.com", { "93.184.216.34", "2606:4700::1111" })

  h.eq(true, result.allowed)
  h.eq({ "93.184.216.34", "2606:4700::1111" }, result.addresses)
end

T["net utils"]["check_host"]["delays the resolver callback into the main loop"] = function()
  local outcome = child.lua(
    [[
    vim.uv.getaddrinfo = function(_, _, _, callback)
      callback(nil, { { family = "inet", addr = "93.184.216.34" } })
    end
    local result
    net.check_host("example.com", function(check_result)
      result = check_result
    end)
    local called_before_loop = result ~= nil
    vim.wait(1000, function()
      return result ~= nil
    end)
    return { called_before_loop = called_before_loop, result = result }
  ]]
  )

  h.eq(false, outcome.called_before_loop)
  h.eq(true, outcome.result.allowed)
end

T["net utils"]["check_host"]["refuses a private IP literal without resolving it"] = function()
  local result = check_host("192.168.0.1", { "192.168.0.1" })

  h.eq(false, result.allowed)
  h.expect_contains("192.168.0.1 is a private address", result.reason)
end

T["net utils"]["check_host"]["refuses a host that resolves to a private address"] = function()
  local result = check_host("internal.example", { "10.0.0.5" })

  h.eq(false, result.allowed)
  h.expect_contains("internal.example resolves to the private address 10.0.0.5", result.reason)
end

T["net utils"]["check_host"]["refuses a host when any resolved address is private"] = function()
  local result = check_host("rebinding.example", { "93.184.216.34", "192.168.0.1" })

  h.eq(false, result.allowed)
end

T["net utils"]["check_host"]["refuses a host that cannot be resolved"] = function()
  local result = check_host("unresolvable.example", "unresolvable")

  h.eq(false, result.allowed)
  h.expect_contains("could not resolve unresolvable.example", result.reason)
end

T["net utils"]["fetch"] = new_set()

T["net utils"]["fetch"]["refuses a private host before any request"] = function()
  local outcome = fetch("http://internal.example/", {
    responses = { { status = 200, headers = {} } },
    resolved = { "10.0.0.5" },
  })

  h.eq("refused", outcome.result.status)
  h.expect_contains("internal.example resolves to the private address 10.0.0.5", outcome.result.reason)
  h.eq(0, #outcome.requests)
end

T["net utils"]["fetch"]["downloads a page and names it for its content type"] = function()
  local outcome = fetch("https://example.com/", {
    responses = { { status = 200, headers = { "Content-Type: text/html; charset=utf-8" } } },
  })

  h.eq("success", outcome.result.status)
  h.eq(true, outcome.result.path:find("%.html$") ~= nil)
  h.eq(1, #outcome.requests)
end

T["net utils"]["fetch"]["names the file for the URL when the content type is unknown"] = function()
  local outcome = fetch("http://example.com/report.pdf", {
    responses = { { status = 200, headers = {} } },
  })

  h.eq("success", outcome.result.status)
  h.eq(true, outcome.result.path:find("%.pdf$") ~= nil)
end

T["net utils"]["fetch"]["pins the connection to the vetted addresses"] = function()
  local outcome = fetch("https://example.com/", { responses = { { status = 200, headers = {} } } })

  h.eq(false, outcome.requests[1].location)
  h.eq(true, vim.tbl_contains(outcome.requests[1].raw, "--resolve"))
  h.eq(true, vim.tbl_contains(outcome.requests[1].raw, "example.com:443:93.184.216.34"))
  h.eq(true, vim.tbl_contains(outcome.requests[1].raw, "--noproxy"))
end

T["net utils"]["fetch"]["refuses a redirect to a private address"] = function()
  local outcome = fetch("http://public.example/", {
    responses = { { status = 302, headers = { "Location: http://192.168.0.1/secret" } } },
  })

  h.eq("refused", outcome.result.status)
  h.expect_contains("192.168.0.1 is a private address", outcome.result.reason)
  h.eq(1, #outcome.requests)
end

T["net utils"]["fetch"]["refuses a redirect to a non-http scheme"] = function()
  local outcome = fetch("http://public.example/", {
    responses = { { status = 302, headers = { "Location: file:///etc/passwd" } } },
  })

  h.eq("refused", outcome.result.status)
  h.expect_contains("file:///etc/passwd is not an http(s) URL", outcome.result.reason)
  h.eq(1, #outcome.requests)
end

T["net utils"]["fetch"]["follows a redirect to another public host"] = function()
  local outcome = fetch("http://first.example/", {
    responses = {
      { status = 302, headers = { "Location: https://second.example/page" } },
      { status = 200, headers = { "Content-Type: text/plain" } },
    },
  })

  h.eq("success", outcome.result.status)
  h.eq(2, #outcome.requests)
  h.eq("https://second.example/page", outcome.requests[2].url)
  h.eq(true, vim.tbl_contains(outcome.requests[2].raw, "second.example:443:93.184.216.34"))
  h.eq(true, outcome.result.path:find("%.txt$") ~= nil)
end

T["net utils"]["fetch"]["follows a relative redirect against the URL that produced it"] = function()
  local outcome = fetch("http://example.com/dir/page", {
    responses = {
      { status = 302, headers = { "Location: ../other" } },
      { status = 200, headers = { "Content-Type: text/html" } },
    },
  })

  h.eq("success", outcome.result.status)
  h.eq(2, #outcome.requests)
  h.eq("http://example.com/dir/../other", outcome.requests[2].url)
end

T["net utils"]["fetch"]["stops a redirect chain at the hop limit"] = function()
  local outcome = fetch("http://loop.example/", {
    responses = { { status = 302, headers = { "Location: /next" } } },
    max_hops = 3,
  })

  h.eq("error", outcome.result.status)
  h.expect_contains("more than 3 redirects", outcome.result.reason)
  h.eq(4, #outcome.requests)
end

T["net utils"]["fetch"]["reports a curl failure"] = function()
  local outcome = fetch("http://public.example/", {
    responses = { { err = { message = "GET http://public.example/ - curl error exit_code=7" } } },
  })

  h.eq("error", outcome.result.status)
  h.expect_contains("exit_code=7", outcome.result.reason)
end

T["net utils"]["fetch"]["reports an HTTP error status"] = function()
  local outcome = fetch("http://public.example/", { responses = { { status = 404, headers = {} } } })

  h.eq("error", outcome.result.status)
  h.expect_contains("HTTP 404", outcome.result.reason)
end

return T
