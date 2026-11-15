--[[--
Online games: the Kobo's side of a chess server (the companion web app of
this plugin, see the README), over the network.

Two halves:

* The client: where the server is, signing in, and the requests. A request
  blocks, so it runs in a subprocess (Online.inBackground) and the screen
  stays alive. When the server cannot be reached at all, Tailscale is
  started (or checked) and the request tried once more: Wi-Fi being up does
  not always mean Tailscale is.
* The game logic that has nothing to do with the network: turning the
  server's answers (JSON) into a game on the board, the line for a game in
  the list, the status line, the result. These are plain functions so they
  can be tested without KOReader (test/online_test.lua).

Where the server is, in this order: the setting "online_url" (Server… in the
online list), or the address of the reading devices' home server (KOReader's
setting "kobohub_url", or the file kobohub-address.txt) with the chess
server's port (8540) in its place, since both live on the same machine. A
bare name ("myserver.example.net") means https on port 8540.

The server's API, as used here:

    POST /api/login {name, password}        -> {key, name}
    GET  /api/home                          -> {me, players, games, stats}
    GET  /api/meta                          -> {levels, stockfish}
    GET  /api/games/<id>[?v=<version>]      -> a game, or {same = true}
    POST /api/games {opponent, colour, level} -> {id}
    POST /api/games/<id>/move {move = "e2e4"}  -> the game
    POST /api/games/<id>/resign | draw {action} | chat {text} | undo
    POST /api/games/<id>/hint               -> {move}   (against the computer)

Every request but the login carries the player's key in the X-Key header.
Errors come back as {error = "not_your_turn"} and the like.

@module kobochess.online
--]]

local Board = require("kobochess.board")
local Game = require("kobochess.game")

local Online = {
    PORT = "8540",
    HUB_FILE = "/mnt/onboard/.adds/koreader/kobohub-address.txt",
    CTL = "/mnt/onboard/.adds/tailscale/tailscale-ctl.sh",
    settings = nil,   -- the plugin's LuaSettings (set by whoever opens online play)
    busy = 0,         -- background requests running
}

local function log(...)
    local ok, logger = pcall(require, "logger")
    if ok then logger.warn("KOChess online:", ...) end
end

--==========================================================================
-- Plain helpers (no KOReader needed)
--==========================================================================

--- JSON null, whatever the JSON library makes of it (KOReader's decodes it
-- to a sentinel function, not nil, so `if v then` is not enough).
function Online.isnull(v)
    local t = type(v)
    return not (t == "string" or t == "number" or t == "boolean" or t == "table")
end
local isnull = Online.isnull

--- A value from the server, or nil for null/missing.
local function val(v)
    if isnull(v) then return nil end
    return v
end
Online.val = val

--- "name", "name:port", "http://name:port/" -> a base URL without a slash at
-- the end; https and the chess port are assumed when not given.
function Online.normalise(text)
    text = type(text) == "string" and text:match("^%s*(.-)%s*$") or ""
    if text == "" then return nil end
    if not text:match("^https?://") then text = "https://" .. text end
    if not text:match("^https?://[^/]+:%d+") then
        text = text:gsub("^(https?://[^/]+)", "%1:" .. Online.PORT, 1)
    end
    return (text:gsub("/+$", ""))
end

--- The host of the home server's address ("https://host:8470" -> "host").
function Online.hostOf(url)
    if type(url) ~= "string" then return nil end
    return url:match("^%s*https?://([^/:%s]+)") or url:match("^%s*([^/:%s]+)")
end

--- The chess server's address, given its own setting and the home server's.
function Online.resolveUrl(own, hub)
    if type(own) == "string" and own ~= "" then return own end
    local host = Online.hostOf(hub)
    if host then return "https://" .. host .. ":" .. Online.PORT end
end

--- The colour I play in a game ("w" or "b" in the list, seat numbers in a
-- game): Board.WHITE or Board.BLACK.
function Online.myColour(view)
    return (view.white == view.seat) and Board.WHITE or Board.BLACK
end

--- The opponent's name, or "Stockfish (Level)" for the server's computer.
-- `levels` is the server's list ({id, name}), when known.
function Online.opponentName(names, seat, cpu, levels)
    local them = type(names) == "table" and val(names[2 - (seat or 0)])
    if them then return them end
    local level
    for _, lv in ipairs(type(levels) == "table" and levels or {}) do
        if lv.id == cpu then level = lv.name end
    end
    if level then return ("Stockfish (%s)"):format(level) end
    return "Stockfish"
end

--- Rebuild a game for the board from the server's moves. Returns the game,
-- or nil and the first move that would not replay (the two rule books
-- disagreeing, which should never happen).
function Online.gameFromView(view)
    local game = Game.new{
        player_colour = Online.myColour(view),
        two_player = false,
    }
    for _, uci in ipairs(type(view.moves) == "table" and view.moves or {}) do
        local move = game.board:moveFromUci(uci)
        if not move then return nil, uci end
        game:play(move)
    end
    Online.applyOutcome(game, view)
    return game
end

--- Copy the server's verdict onto the game: it is the judge, and it knows
-- things the position does not (resignation, a draw agreed).
function Online.applyOutcome(game, view)
    if view.over then
        game.result = game.result or "online"
        local winner = val(view.winner)
        if winner == -1 or winner == nil then
            game.result_winner = nil
        else
            game.result_winner = (winner == view.white) and Board.WHITE or Board.BLACK
        end
    else
        game.result, game.result_winner = nil, nil
    end
end

local REASONS = {
    checkmate = "by checkmate",
    stalemate = "by stalemate",
    material = "(not enough material)",
    fifty = "by the fifty-move rule",
    repetition = "by repetition",
    resign = "by resignation",
    agreed = "by agreement",
}

--- How the game ended, from my side: "You win by checkmate".
function Online.resultText(view, them)
    if not view.over then return nil end
    local reason = val(view.reason)
    reason = reason and (REASONS[reason] or ("(" .. tostring(reason) .. ")")) or ""
    local winner = val(view.winner)
    local text
    if winner == -1 or winner == nil then
        text = "Draw"
    elseif winner == view.seat then
        text = "You win"
    else
        text = ("%s wins"):format(them or "Your opponent")
    end
    if reason ~= "" then text = text .. " " .. reason end
    return text
end

--- Whose turn it is, in words.
function Online.isMyTurn(view)
    return not view.over and view.turn == view.seat
end

--- The draw offer, from my side: "mine" (I offered), "theirs" (to answer),
-- or nil.
function Online.drawOffer(view)
    local offer = val(view.draw_offer)
    if offer == nil or view.over then return nil end
    return offer == view.seat and "mine" or "theirs"
end

--- The games of the list, my turn first, then waiting, then finished
-- (each group in the server's order, the most recent first).
function Online.sortGames(games)
    local out = {}
    for _, pass in ipairs({ "mine", "theirs", "over" }) do
        for _, g in ipairs(type(games) == "table" and games or {}) do
            local kind = g.over and "over" or (g.my_turn and "mine" or "theirs")
            if kind == pass then out[#out + 1] = g end
        end
    end
    return out
end

--- One game's line in the list.
function Online.gameLine(g, levels)
    local them = val(g.them) or Online.opponentName(nil, 0, val(g.cpu), levels)
    local colour = (g.colour == "w") and "White" or "Black"
    local state
    if g.over then
        state = (g.won == "yes") and "Won" or (g.won == "no") and "Lost" or "Draw"
    else
        state = g.my_turn and "YOUR MOVE" or "waiting"
    end
    local last
    if val(g.last) then
        local who = g.last_mine and "you" or "them"
        last = ("%d. %s (%s)"):format(math.floor(((g.moves or 1) + 1) / 2), g.last, who)
    else
        last = "not started"
    end
    return ("%s  ·  you %s  ·  %s  ·  %s"):format(them, colour, state, last)
end

--- The messages of a game, as lines of text ("You: …", "Name: …").
function Online.chatText(view, them)
    local lines = {}
    for _, m in ipairs(type(view.chat) == "table" and view.chat or {}) do
        local who = (m.p == view.seat) and "You" or (them or "Them")
        lines[#lines + 1] = ("%s:  %s"):format(who, tostring(m.text or ""))
    end
    return lines
end

--- The messages that are new since `seen` (a count), from the other side.
function Online.newMessages(view, seen)
    local out = {}
    local chat = type(view.chat) == "table" and view.chat or {}
    for i = (seen or 0) + 1, #chat do
        if chat[i].p ~= view.seat then out[#out + 1] = chat[i] end
    end
    return out
end

--- Words for the server's error keys.
Online.ERRORS = {
    illegal_move = "The server did not accept that move.",
    not_your_turn = "It is not your move.",
    game_over = "This game is over.",
    bad_login = "Wrong name or password.",
    locked = "Too many tries. Wait a minute and try again.",
    no_key = "Please sign in again.",
    no_game = "That game is not on the server (any more).",
    no_engine = "The server has no Stockfish.",
    no_undo = "There is no move to take back.",
    thinking = "Wait for the computer's move.",
    keeper_only = "Only the server's keeper can do that.",
    bad_request = "The server did not understand that.",
    no_server = "Server unknown: set it in Account ▾ › Server…",
    network = "No answer from the server. Is the Wi-Fi (and Tailscale) on?",
    generic = "That did not work.",
}

function Online.errorText(err)
    return Online.ERRORS[err or "generic"] or Online.ERRORS.generic
end

--==========================================================================
-- Settings
--==========================================================================

local function setting(key)
    return Online.settings and Online.settings:readSetting(key)
end

local function save(key, value)
    if not Online.settings then return end
    if value == nil then
        Online.settings:delSetting(key)
    else
        Online.settings:saveSetting(key, value)
    end
    Online.settings:flush()
end

local function hubUrl()
    local url = G_reader_settings and G_reader_settings:readSetting("kobohub_url")
    if url and url ~= "" then return url end
    local f = io.open(Online.HUB_FILE, "r")
    if f then
        url = f:read("*l")
        f:close()
        return url
    end
end

--- The server's address, or nil when nothing says where it is.
function Online.url()
    return Online.resolveUrl(setting("online_url"), hubUrl())
end

--- The address set by hand ("" when it follows the home server).
function Online.ownUrl()
    return setting("online_url") or ""
end

function Online.setUrl(text)
    save("online_url", Online.normalise(text))
end

function Online.key() return setting("online_key") end
function Online.name() return setting("online_name") end

function Online.signedIn(key, name)
    save("online_key", key)
    save("online_name", name)
end

function Online.signOut()
    save("online_key", nil)
end

--==========================================================================
-- Requests
--==========================================================================

local function ctl(cmd)
    local p = io.popen("/bin/sh " .. Online.CTL .. " " .. cmd .. " 2>/dev/null")
    local out = p and p:read("*a") or ""
    if p then p:close() end
    return out
end

--- Make sure Tailscale is up and its names are known; blocks up to about a
-- minute. True if it is up. (Only on a Kobo with the Tailscale add-on.)
function Online.ensureTailscale()
    local f = io.open(Online.CTL, "r")
    if not f then return false end
    f:close()
    if ctl("status"):match("^Tailscale: up") then
        ctl("hosts sync")
        return true
    end
    ctl("start")
    return ctl("status"):match("^Tailscale: up") ~= nil
end

--- Decode one answer: (result) or (nil, error key, whole answer).
-- Separate from the request so it can be tested.
function Online.decode(code, text)
    local JSON = require("json")
    local ok, res = pcall(JSON.decode, text or "")
    if not ok or type(res) ~= "table" then return nil, "network" end
    if code ~= 200 then
        local err = val(res.error)
        return nil, type(err) == "string" and err or "generic", res
    end
    return res
end

-- One HTTP request.
local function once(method, path, body)
    local JSON = require("json")
    local ltn12 = require("ltn12")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local base = Online.url()
    if not base then return nil, "no_server" end
    local url = base .. path
    local http = url:match("^https:") and require("ssl.https") or require("socket.http")
    local src = body and JSON.encode(body)
    local headers = { ["X-Key"] = Online.key() or "" }
    if src then
        headers["Content-Type"] = "application/json"
        headers["Content-Length"] = tostring(#src)
    end
    local sink = {}
    socketutil:set_timeout(15, 60)
    local code, answered = socket.skip(1, http.request{
        url = url,
        method = method,
        sink = ltn12.sink.table(sink),
        source = src and ltn12.source.string(src) or nil,
        headers = headers,
    })
    socketutil:reset_timeout()
    if not answered then return nil, "network" end
    return Online.decode(code, table.concat(sink))
end

--- A request to the server (blocks: run it through Online.inBackground).
function Online.request(method, path, body)
    local res, err, info = once(method, path, body)
    if res == nil and err == "network" and Online.ensureTailscale() then
        res, err, info = once(method, path, body)
    end
    return res, err, info
end

--- Run fn() in a subprocess without blocking the screen; callback(result,
-- err, info) gets what fn returned (sent back as JSON). Gives up after
-- `timeout` seconds (default 90).
function Online.inBackground(fn, callback, timeout)
    local UIManager = require("ui/uimanager")
    local ffiutil = require("ffi/util")
    local JSON = require("json")
    timeout = timeout or 90
    local pid, fd = ffiutil.runInSubProcess(function(_, child_fd)
        local ok, res, err, info = pcall(fn)
        if not ok then
            log("request failed:", res)
            res, err, info = nil, "generic", nil
        end
        ffiutil.writeToFD(child_fd, JSON.encode({ res = res or false, err = err or false,
            info = info or false }), true)
    end, true)
    if not pid then return callback(nil, "generic") end
    Online.busy = Online.busy + 1
    local waited = 0
    local function check()
        local done = ffiutil.isSubProcessDone(pid)
        if done or ffiutil.getNonBlockingReadSize(fd) ~= 0 then
            Online.busy = Online.busy - 1
            local ok, out = pcall(JSON.decode, ffiutil.readAllFromFD(fd))
            if not done then
                UIManager:scheduleIn(1, function() ffiutil.isSubProcessDone(pid) end)
            end
            if ok and type(out) == "table" then
                return callback(out.res or nil, val(out.err) or nil, val(out.info) or nil)
            end
            return callback(nil, "network")
        end
        waited = waited + 0.25
        if waited > timeout then
            Online.busy = Online.busy - 1
            ffiutil.terminateSubProcess(pid)
            ffiutil.readAllFromFD(fd)
            return callback(nil, "network")
        end
        UIManager:scheduleIn(0.25, check)
    end
    UIManager:scheduleIn(0.25, check)
end

--- True when the Wi-Fi is on and connected (for the quiet checks that must
-- never switch it on). Without a network manager (the emulator), true.
function Online.online()
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if not ok then return true end
    local ok2, on = pcall(function() return NetworkMgr:isWifiOn() and NetworkMgr:isConnected() end)
    return not ok2 or on and true or false
end

-- The Wi-Fi on (asking KOReader to connect if it is off), then fn. Only for
-- something the player asked for: the quiet checks use Online.online().
local function whenOnline(fn)
    local ok, NetworkMgr = pcall(require, "ui/network/manager")
    if not ok or Online.online() then
        fn()
    else
        NetworkMgr:turnOnWifiAndWaitForConnection(fn)
    end
end

--- The usual call, for something the player asked for: the Wi-Fi on if need
-- be, the request in the background, then callback(result, err, info).
function Online.call(method, path, body, callback)
    whenOnline(function()
        Online.inBackground(function() return Online.request(method, path, body) end, callback)
    end)
end

--- A quiet request: only when the Wi-Fi is already on (callback(nil,
-- "offline") otherwise).
function Online.quietCall(method, path, body, callback)
    if not Online.online() then return callback(nil, "offline") end
    Online.inBackground(function() return Online.request(method, path, body) end, callback)
end

return Online
