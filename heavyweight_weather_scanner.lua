-- NNVN Hub | Heavyweight Fishing weather reporter
-- Put your public bot URL below, for example: https://your-bot.example.com

local BOT_BASE_URL = "https://veterinary-coordinate-demographic-counter.trycloudflare.com"
local REPORT_KEY = "f6fb1020de488d3f070e2cd84b8675bd94ddcfb793429bbb595853d5bcf95657" -- Must match WEATHER_REPORT_KEY in the bot's .env.
local REPORTER_URL = "" -- Raw URL of this file; used to continue scanning after teleport.
local SCANNER_ENABLED = true
local WEATHER_LOAD_TIMEOUT = 25
local SERVER_DWELL_TIME = 12
local VISITED_RESET_SECONDS = 30 * 60
local VISITED_FILE = "NNVNHub/heavyweight-weather-visited.json"

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")

if game.PlaceId ~= 98502499119821 then
	warn("[NNVN Weather] This reporter only supports Heavyweight Fishing.")
	return
end

local requestFunction = request
	or http_request
	or (syn and syn.request)
	or (http and http.request)

if type(requestFunction) ~= "function" then
	warn("[NNVN Weather] This executor does not provide an HTTP request function.")
	return
end

local environment = getgenv()
if environment.NNVN_HEAVYWEIGHT_WEATHER and environment.NNVN_HEAVYWEIGHT_WEATHER.Stop then
	environment.NNVN_HEAVYWEIGHT_WEATHER.Stop()
end

local state = {
	Running = true,
	LastReported = nil,
	Teleporting = false,
}
environment.NNVN_HEAVYWEIGHT_WEATHER = state

function state.Stop()
	state.Running = false
end

local specialWeather = {
	["foggy"] = true,
	["blazing sun"] = true,
	["snowy"] = true,
	["windy"] = true,
	["rainy"] = true,
	["thunderstorm"] = true,
}

local function ensureDataFolder()
	if type(isfolder) == "function" and type(makefolder) == "function" and not isfolder("NNVNHub") then
		pcall(makefolder, "NNVNHub")
	end
end

local function loadVisitedServers()
	ensureDataFolder()
	local data = { resetAt = os.time() + VISITED_RESET_SECONDS, ids = {} }
	if type(isfile) == "function" and type(readfile) == "function" and isfile(VISITED_FILE) then
		local ok, decoded = pcall(function()
			return HttpService:JSONDecode(readfile(VISITED_FILE))
		end)
		if ok and type(decoded) == "table" and type(decoded.ids) == "table" then
			data = decoded
		end
	end
	if tonumber(data.resetAt) == nil or os.time() >= data.resetAt then
		data = { resetAt = os.time() + VISITED_RESET_SECONDS, ids = {} }
	end
	return data
end

local function saveVisitedServers(data)
	ensureDataFolder()
	if type(writefile) == "function" then
		pcall(writefile, VISITED_FILE, HttpService:JSONEncode(data))
	end
end

local function queueReporterAfterTeleport()
	local queueFunction = queue_on_teleport
		or (syn and syn.queue_on_teleport)
		or (fluxus and fluxus.queue_on_teleport)
	if type(queueFunction) == "function" and REPORTER_URL ~= "" then
		queueFunction(string.format("loadstring(game:HttpGet(%q))()", REPORTER_URL))
	end
end

local function getWeatherValue()
	local playerGui = Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	local mainGui = playerGui and playerGui:FindFirstChild("MainGui")
	local outerInfo = mainGui and mainGui:FindFirstChild("Info")
	local innerInfo = outerInfo and outerInfo:FindFirstChild("Info")
	local weatherFrame = innerInfo and innerInfo:FindFirstChild("Weather")
	local valueObject = weatherFrame and weatherFrame:FindFirstChild("Value")
	if not valueObject then
		return "clear", false
	end

	local value
	if valueObject:IsA("TextLabel") or valueObject:IsA("TextButton") then
		value = valueObject.Text
	elseif valueObject:IsA("StringValue") then
		value = valueObject.Value
	end

	local weather = tostring(value or "clear")
		:gsub("^[Ww]eather:%s*", "")
		:match("^%s*(.-)%s*$")
		:lower()
	return weather, true
end

local function waitForWeatherValue()
	local started = os.clock()
	repeat
		local weather, ready = getWeatherValue()
		if ready or os.clock() - started >= WEATHER_LOAD_TIMEOUT then
			return weather
		end
		task.wait(1)
	until not state.Running
	return "clear"
end

local function reportWeather(weather)
	if BOT_BASE_URL:find("YOUR%-BOT%-DOMAIN") then
		warn("[NNVN Weather] Configure BOT_BASE_URL before running the reporter.")
		return false
	end

	local headers = {
		["Content-Type"] = "application/json",
	}
	if REPORT_KEY ~= "" then
		headers["x-weather-key"] = REPORT_KEY
	end

	local ok, response = pcall(requestFunction, {
		Url = BOT_BASE_URL:gsub("/$", "") .. "/api/heavyweight-weather",
		Method = "POST",
		Headers = headers,
		Body = HttpService:JSONEncode({
			jobId = game.JobId,
			placeId = game.PlaceId,
			weather = weather,
			players = #Players:GetPlayers(),
			maxPlayers = Players.MaxPlayers,
			ping = math.floor(Players.LocalPlayer:GetNetworkPing() * 1000 + 0.5),
		}),
	})

	local statusCode = ok and response and (response.StatusCode or response.Status)
	if statusCode and statusCode >= 200 and statusCode < 300 then
		print(string.format("[NNVN Weather] Reported %s in server %s", weather, game.JobId))
		return true
	end

	warn("[NNVN Weather] Report failed:", statusCode or response)
	return false
end

local function getNextPublicServer(visited)
	local cursor = nil
	for _ = 1, 50 do
		local url = string.format(
			"https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100",
			game.PlaceId
		)
		if cursor then
			url ..= "&cursor=" .. HttpService:UrlEncode(cursor)
		end

		local ok, page = pcall(function()
			return HttpService:JSONDecode(game:HttpGet(url))
		end)
		if not ok or type(page) ~= "table" or type(page.data) ~= "table" then
			return nil
		end

		for _, server in ipairs(page.data) do
			local jobId = tostring(server.id or "")
			if jobId ~= "" and jobId ~= game.JobId and not visited.ids[jobId]
				and tonumber(server.playing) < tonumber(server.maxPlayers) then
				return jobId
			end
		end

		cursor = page.nextPageCursor
		if not cursor then
			break
		end
	end
	return nil
end

local function hopToNextServer(visited)
	if state.Teleporting then
		return
	end
	local nextJobId = getNextPublicServer(visited)
	if not nextJobId then
		visited = { resetAt = os.time() + VISITED_RESET_SECONDS, ids = { [game.JobId] = true } }
		saveVisitedServers(visited)
		nextJobId = getNextPublicServer(visited)
	end
	if not nextJobId then
		warn("[NNVN Weather] No joinable public server was found.")
		return
	end

	visited.ids[nextJobId] = true
	saveVisitedServers(visited)
	queueReporterAfterTeleport()
	state.Teleporting = true
	print("[NNVN Weather] Scanning next Job ID:", nextJobId)
	local ok, errorMessage = pcall(function()
		TeleportService:TeleportToPlaceInstance(game.PlaceId, nextJobId, Players.LocalPlayer)
	end)
	if not ok then
		state.Teleporting = false
		warn("[NNVN Weather] Teleport failed:", errorMessage)
	end
end

task.spawn(function()
	local visited = loadVisitedServers()
	visited.ids[game.JobId] = true
	saveVisitedServers(visited)

	local weather = waitForWeatherValue()
	print(string.format("[NNVN Weather] Job %s detected weather: %s", game.JobId, weather))
	if specialWeather[weather] then
		reportWeather(weather)
	end

	if SCANNER_ENABLED and state.Running then
		task.wait(SERVER_DWELL_TIME)
		hopToNextServer(visited)
	end
end)
