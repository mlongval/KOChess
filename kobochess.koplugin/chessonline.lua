--[[--
Online play's first screen: the list of your games on the chess server.

Opened from the board's Game ▾ › Online games…, on top of the board, so the
game on this Kobo waits underneath exactly as it was. Same look as the
board: title bar with X (Home), a bold status line, the games (your move
first, then the ones waiting for the other side, then the finished ones),
and one row of framed buttons:

    ◀ Board | New game | Record | Refresh | Account ▾

Signed out, the list is replaced by a Sign in button: name and password,
the same as on the chess server's web page. The Kobo then remembers the
player (the key the server gives back, never the password).

The server is asked when the screen opens only if the Wi-Fi is already on;
Refresh, signing in and starting a game may switch it on (they were asked
for). The requests are in kobochess/online.lua.

@module kobochess.chessonline
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local TopContainer = require("ui/widget/container/topcontainer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")

local HelpDialog = require("chesshelpdialog")
local Online = require("kobochess.online")

local Screen = Device.screen
local val = Online.val

local OnlineList = InputContainer:extend{
    settings = nil,
    plugin_path = nil,
    explained = nil,      -- shared with the board: an explanation is shown once
    on_back = nil,        -- back to the board (called after closing)
    on_close_app = nil,   -- X: leave Chess altogether
    covers_fullscreen = true,
}

local function toast(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout or 3 })
end

function OnlineList:init()
    Online.settings = self.settings
    self.explained = self.explained or {}
    self.home = nil       -- the server's answer: me, players, games, stats (+ meta)
    self.message = nil    -- what the status line says instead of the usual
    self.page = 1
    self.screen_w, self.screen_h = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }
    local full = Geom:new{ x = 0, y = 0, w = self.screen_w, h = self.screen_h }
    self.ges_events = {
        Swipe = { GestureRange:new{ ges = "swipe", range = full } },
        TwoFingerSwipe = { GestureRange:new{ ges = "two_finger_swipe", range = full } },
    }
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    -- the games, if the Wi-Fi is already on: opening the list must not switch it on
    if Online.key() and Online.online() then
        self.message = _("Asking the server…")
        UIManager:nextTick(function() self:reload() end)
    end
    self:build()
end

function OnlineList:explain(key, fn)
    HelpDialog.explainOnce(self, self.settings, self.explained, key, fn)
end

--==========================================================================
-- Layout
--==========================================================================

function OnlineList:statusText()
    if self.message then return self.message end
    if not Online.key() then return _("Sign in to play on your chess server.") end
    if not self.home then return _("Refresh shows your online games (needs Wi-Fi).") end
    local mine, waiting = 0, 0
    for _, g in ipairs(self.home.games or {}) do
        if not g.over then
            if g.my_turn then mine = mine + 1 else waiting = waiting + 1 end
        end
    end
    return ("%s  ·  %s %d  ·  %s %d"):format(self.home.me and self.home.me.name or "?",
        _("your move in"), mine, _("waiting in"), waiting)
end

function OnlineList:levels()
    return self.home and self.home.meta and self.home.meta.levels
end

function OnlineList:build()
    local w, h = self.screen_w, self.screen_h
    local margin = Size.padding.large
    local span = Size.padding.default

    self.title_bar = TitleBar:new{
        width = w, fullscreen = true, align = "center",
        title = _("Chess · Online"),
        with_bottom_line = true,
        close_callback = function()
            self:explain("online_close", function() self:onCloseApp() end)
        end,
        show_parent = self,
    }
    local status = TextWidget:new{
        text = self:statusText(),
        face = Font:getFace("cfont", 20), bold = true,
        max_width = w - 2 * margin,
    }
    local signed = Online.key() ~= nil
    local row = self:buttonRow({
        { text = _("◀ Board"), callback = function()
            self:explain("online_back", function() self:onBack() end) end },
        { text = _("New game"), enabled = self.home ~= nil, callback = function()
            self:explain("online_new", function() self:newGame() end) end },
        { text = _("Record"), enabled = self.home ~= nil, weight = 0.85, callback = function()
            self:explain("online_record", function() self:showRecord() end) end },
        { text = _("Refresh"), weight = 0.85, callback = function()
            self:explain("online_list_refresh", function() self:reload(true) end) end },
        { text = _("Account ▾"), weight = 1.15, callback = function()
            self:explain("online_account", function() self:accountMenu() end) end },
    }, margin)

    local list_w = w - 2 * margin
    local fixed = self.title_bar:getHeight() + status:getSize().h + row:getSize().h + span * 6
    local list_h = h - fixed
    local list = VerticalGroup:new{ align = "center" }
    table.insert(list, VerticalSpan:new{ width = span * 2 })

    if not signed then
        table.insert(list, VerticalSpan:new{ width = Screen:scaleBySize(40) })
        table.insert(list, TextBoxWidget:new{
            text = _("Play chess against another player, turn by turn, on your own chess server: the same games as on its web page.\n\nSign in with the name and password you use there."),
            face = Font:getFace("infofont"), width = math.floor(list_w * 0.8), alignment = "center",
        })
        table.insert(list, VerticalSpan:new{ width = Screen:scaleBySize(40) })
        table.insert(list, Button:new{
            text = _("Sign in"), width = math.floor(list_w / 2), text_font_size = 24,
            callback = function() self:explain("online_signin", function() self:signIn() end) end,
            show_parent = self,
        })
    elseif self.home then
        local games = Online.sortGames(self.home.games)
        if #games == 0 then
            table.insert(list, VerticalSpan:new{ width = Screen:scaleBySize(60) })
            table.insert(list, TextWidget:new{ text = _("No games yet. New game starts one."),
                face = Font:getFace("infofont") })
        end
        local row_h = math.floor(Screen:scaleBySize(58))
        local per_page = math.max(1, math.floor((list_h - span * 2 - row_h) / (row_h + span * 2)))
        local pages = math.max(1, math.ceil(#games / per_page))
        if self.page > pages then self.page = pages end
        local first = (self.page - 1) * per_page + 1
        for i = first, math.min(#games, first + per_page - 1) do
            local g = games[i]
            table.insert(list, VerticalSpan:new{ width = span * 2 })
            table.insert(list, Button:new{
                text = Online.gameLine(g, self:levels()), width = list_w, align = "left",
                padding_h = Size.padding.large,
                text_font_size = 19, text_font_bold = not g.over and g.my_turn,
                height = row_h,
                callback = function() self:openGame(g.id) end,
                show_parent = self,
            })
        end
        if pages > 1 then
            table.insert(list, VerticalSpan:new{ width = span * 2 })
            local half = math.floor((list_w - span) / 2)
            table.insert(list, HorizontalGroup:new{ align = "center",
                Button:new{ text = _("◀ Newer"), width = half, enabled = self.page > 1,
                    callback = function() self.page = self.page - 1; self:redraw() end,
                    show_parent = self },
                HorizontalSpan:new{ width = span },
                Button:new{ text = ("%s ▶  (%d/%d)"):format(_("Older"), self.page, pages),
                    width = half, enabled = self.page < pages,
                    callback = function() self.page = self.page + 1; self:redraw() end,
                    show_parent = self },
            })
        end
    end

    self[1] = FrameContainer:new{
        width = w, height = h,
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0, padding = 0, margin = 0,
        VerticalGroup:new{
            align = "center",
            self.title_bar,
            VerticalSpan:new{ width = span },
            CenterContainer:new{ dimen = Geom:new{ w = w, h = status:getSize().h }, status },
            VerticalSpan:new{ width = span },
            TopContainer:new{ dimen = Geom:new{ w = w, h = list_h },
                CenterContainer:new{ dimen = Geom:new{ w = w, h = list:getSize().h }, list } },
            VerticalSpan:new{ width = span * 2 },
            row,
        },
    }
end

function OnlineList:buttonRow(specs, margin)
    local gap = Size.padding.default
    local total = 0
    for _, spec in ipairs(specs) do total = total + (spec.weight or 1) end
    local unit = (self.screen_w - 2 * margin - gap * (#specs - 1)) / total
    local group = HorizontalGroup:new{ align = "center" }
    for i, spec in ipairs(specs) do
        table.insert(group, Button:new{
            text = spec.text, width = math.floor(unit * (spec.weight or 1)),
            enabled = spec.enabled ~= false,
            callback = spec.callback, show_parent = self,
        })
        if i < #specs then table.insert(group, HorizontalSpan:new{ width = gap }) end
    end
    return group
end

function OnlineList:redraw()
    self:build()
    UIManager:setDirty(self, "full")
end

--==========================================================================
-- The server
--==========================================================================

--- Fetch the games again (also when a game screen closes). `loud`: say so,
-- and switch the Wi-Fi on if need be (the player asked).
function OnlineList:reload(loud)
    if not Online.key() or self.loading then return end
    self.loading = true
    if loud then
        self.message = _("Asking the server…")
        self:redraw()
    end
    local function fetch()
        local home, err, info = Online.request("GET", "/api/home")
        if not home then return nil, err, info end
        -- the computer's levels, for its name in the list (asked each time:
        -- one small request, and the server may have gained a Stockfish)
        home.meta = Online.request("GET", "/api/meta") or false
        return home
    end
    local function done(res, err)
        self.loading = false
        if not UIManager:isWidgetShown(self) then return end
        if res then
            self.home, self.message = res, nil
            if not val(self.home.meta) then self.home.meta = nil end
        elseif err == "no_key" then
            Online.signOut()
            self.home, self.message = nil, Online.errorText(err)
        else
            self.message = Online.errorText(err)
        end
        self:redraw()
    end
    -- Only a loud one (the player asked) may turn the Wi-Fi on.
    if loud then
        local ok, NetworkMgr = pcall(require, "ui/network/manager")
        if ok and not Online.online() then
            -- not "loading" while waiting: if the Wi-Fi never comes, the
            -- next Refresh must still be able to try
            self.loading = false
            return NetworkMgr:turnOnWifiAndWaitForConnection(function()
                if self.loading then return end
                self.loading = true
                Online.inBackground(fetch, done)
            end)
        end
    elseif not Online.online() then
        self.loading = false
        return
    end
    Online.inBackground(fetch, done)
end

--- Open one game: ask for it, then show it on a board.
function OnlineList:openGame(id)
    if self.game_widget then return end
    self.message = _("Opening the game…")
    self:redraw()
    Online.call("GET", "/api/games/" .. tostring(id), nil, function(view, err)
        if not UIManager:isWidgetShown(self) then return end
        self.message = nil
        if not (view and view.id) then
            self.message = Online.errorText(err)
            return self:redraw()
        end
        self:redraw()
        self:showGame(view)
    end)
end

function OnlineList:showGame(view)
    local OnlineGame = require("chessonlinegame")
    self.game_widget = OnlineGame:new{
        view = view,
        levels = self:levels(),
        settings = self.settings,
        plugin_path = self.plugin_path,
        explained = self.explained,
        on_back = function()
            self.game_widget = nil
            self:afterGame()
        end,
        on_new = function()
            self.game_widget = nil
            self:afterGame()
            if self.home then self:newGame() end
        end,
        on_local = function()
            self.game_widget = nil
            self:onBack()
        end,
        on_close_app = function()
            self.game_widget = nil
            self:onCloseApp()
        end,
    }
    UIManager:show(self.game_widget, "full")
end

--- A game screen closed: the lines of this one, up to date.
function OnlineList:afterGame()
    UIManager:setDirty(self, "full")
    if Online.key() and Online.online() then self:reload() end
end

function OnlineList:signIn()
    local MultiInputDialog = require("ui/widget/multiinputdialog")
    local dialog
    dialog = MultiInputDialog:new{
        title = _("Sign in to your chess server"),
        fields = {
            { text = Online.name() or "", hint = _("Your name") },
            { text = "", hint = _("Password"), text_type = "password" },
        },
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function()
                UIManager:close(dialog)
                UIManager:setDirty(self, "full")
            end },
            { text = _("Sign in"), is_enter_default = true, callback = function()
                local fields = dialog:getFields()
                UIManager:close(dialog)
                self.message = _("Signing in…")
                self:redraw()
                Online.call("POST", "/api/login", { name = fields[1], password = fields[2] },
                    function(res, err)
                        if res and val(res.key) then
                            Online.signedIn(res.key, val(res.name) or fields[1])
                            self.message = nil
                            self:reload(true)
                        else
                            self.message = Online.errorText(err)
                            self:redraw()
                        end
                    end)
            end },
        } },
    }
    UIManager:show(dialog, "ui")
    dialog:onShowKeyboard()
end

function OnlineList:askServer()
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        title = _("The chess server's address"),
        description = _("For example myserver.example.net (https and port 8540 are assumed), or a full address such as http://192.168.1.10:8540.\n\nLeave it empty to use the machine of the reading devices' home server."),
        input = Online.ownUrl(),
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function()
                UIManager:close(dialog)
                UIManager:setDirty(self, "full")
            end },
            { text = _("Save"), is_enter_default = true, callback = function()
                local text = dialog:getInputText()
                UIManager:close(dialog)
                Online.setUrl(text)
                self.home = nil
                self.message = nil
                if Online.key() then self:reload(true) else self:redraw() end
            end },
        } },
    }
    UIManager:show(dialog, "ui")
    dialog:onShowKeyboard()
end

function OnlineList:accountMenu()
    local dialog
    local function run(fn)
        return function()
            UIManager:close(dialog)
            UIManager:setDirty(self, "full")
            fn()
        end
    end
    local rows = {}
    if Online.key() then
        table.insert(rows, { { text = _("Sign out"), callback = run(function()
            Online.signOut()
            self.home, self.message = nil, nil
            self:redraw()
        end) } })
    else
        table.insert(rows, { { text = _("Sign in"), callback = run(function() self:signIn() end) } })
    end
    table.insert(rows, { { text = _("Server…"), callback = run(function()
        self:explain("online_server", function() self:askServer() end)
    end) } })
    local url = Online.url()
    dialog = ButtonDialog:new{
        title = (Online.key() and ("%s %s"):format(_("Signed in as"), Online.name() or "?")
            or _("Not signed in")) .. "\n" .. (url or _("(no server set)")),
        title_align = "center",
        buttons = rows,
        tap_close_callback = function() UIManager:setDirty(self, "full") end,
    }
    UIManager:show(dialog, "ui")
end

--- New game: against whom, then which colour.
function OnlineList:newGame()
    if not self.home then return end
    local dialog
    local rows = {}
    local function pick(opponent, level)
        return function()
            UIManager:close(dialog)
            self:pickColour(opponent, level)
        end
    end
    for _, p in ipairs(self.home.players or {}) do
        table.insert(rows, { { text = p.name, callback = pick(p.id) } })
    end
    local meta = self.home.meta
    if meta and meta.stockfish then
        table.insert(rows, { { text = _("Stockfish (the server's computer)…"), callback = function()
            UIManager:close(dialog)
            self:pickLevel()
        end } })
    end
    if #rows == 0 then
        return toast(_("There is nobody else on the server yet."))
    end
    dialog = ButtonDialog:new{
        title = _("New game: against whom?"), title_align = "center", buttons = rows,
        tap_close_callback = function() UIManager:setDirty(self, "full") end,
    }
    UIManager:show(dialog, "ui")
end

function OnlineList:pickLevel()
    local dialog
    local rows = {}
    for _, lv in ipairs(self:levels() or {}) do
        local elo = val(lv.elo)
        table.insert(rows, { { text = elo and ("%s (%d)"):format(lv.name, elo) or lv.name,
            callback = function()
                UIManager:close(dialog)
                self:pickColour("cpu", lv.id)
            end } })
    end
    dialog = ButtonDialog:new{
        title = _("Stockfish: how strong?"), title_align = "center", buttons = rows,
        tap_close_callback = function() UIManager:setDirty(self, "full") end,
    }
    UIManager:show(dialog, "ui")
end

function OnlineList:pickColour(opponent, level)
    local dialog
    local function start(colour)
        return function()
            UIManager:close(dialog)
            self.message = _("Starting the game…")
            self:redraw()
            Online.call("POST", "/api/games", { opponent = opponent, colour = colour, level = level },
                function(res, err)
                    if not UIManager:isWidgetShown(self) then return end
                    self.message = nil
                    if res and val(res.id) then
                        self:openGame(res.id)
                        self:reload()
                    else
                        self.message = Online.errorText(err)
                        self:redraw()
                    end
                end)
        end
    end
    dialog = ButtonDialog:new{
        title = _("Your colour"), title_align = "center",
        buttons = {
            { { text = _("White (you move first)"), callback = start("white") } },
            { { text = _("Black"), callback = start("black") } },
            { { text = _("Either (the server draws lots)"), callback = start("random") } },
        },
        tap_close_callback = function() UIManager:setDirty(self, "full") end,
    }
    UIManager:show(dialog, "ui")
end

function OnlineList:showRecord()
    local st = self.home and self.home.stats
    if not st then return end
    local lines = {}
    local function row(name, r)
        table.insert(lines, ("%s:  %d %s, %d %s, %d %s"):format(name,
            r.w or 0, _("won"), r.l or 0, _("lost"), r.d or 0, _("drawn")))
    end
    table.insert(lines, _("Between players"))
    for _, r in ipairs(st.table or {}) do row(r.name, r) end
    local mine = st.mine or {}
    local detail = {}
    for name, r in pairs(type(mine.vs) == "table" and mine.vs or {}) do
        table.insert(detail, { ("%s %s"):format(_("Against"), name), r })
    end
    for level, r in pairs(type(mine.cpu) == "table" and mine.cpu or {}) do
        table.insert(detail, { Online.opponentName(nil, 0, tonumber(level), self:levels()), r })
    end
    if #detail > 0 then
        table.sort(detail, function(a, b) return a[1] < b[1] end)
        table.insert(lines, "")
        table.insert(lines, _("Your games"))
        for _, d in ipairs(detail) do row(d[1], d[2]) end
    end
    local TextViewer = require("ui/widget/textviewer")
    local viewer = TextViewer:new{ title = _("Record"), text = table.concat(lines, "\n") }
    local closed = viewer.onCloseWidget
    viewer.onCloseWidget = function(this)      -- no grey shadow of the text left behind
        if closed then closed(this) end
        UIManager:setDirty(nil, "full")
    end
    UIManager:show(viewer, "ui")
end

--==========================================================================
-- Gestures, rotation, closing
--==========================================================================

function OnlineList:onSwipe(arg, ges)
    local ok, DeviceMenu = pcall(require, "kobo_devicemenu")
    return ok and DeviceMenu.handleSwipe(ges, {
        title = _("Chess"),
        items = {
            { text = _("Refresh screen"), callback = function() self:redraw() end },
            { text = _("Back to the game on this Kobo"), callback = function() self:onBack() end },
            { text = _("Show explanations again"), callback = function()
                HelpDialog.resetAll(self.settings)
                for k in pairs(self.explained) do self.explained[k] = nil end
                toast(_("Each button will explain itself again the next time it is used."))
            end },
        },
        close_app = function() self:onCloseApp() end,
        on_close = function() UIManager:setDirty(self, "full") end,
    }) or false
end

function OnlineList:onTwoFingerSwipe(arg, ges)
    local ok, DeviceMenu = pcall(require, "kobo_devicemenu")
    return ok and DeviceMenu.lightGesture(ges) or false
end

-- Laid out for portrait like the board: only upright <-> upside down follows.
function OnlineList:onSetRotationMode(mode)
    local ok, DeviceMenu = pcall(require, "kobo_devicemenu")
    if ok and DeviceMenu.followRotation(mode, true) then
        UIManager:setDirty("all", "full")
    end
    return true
end

function OnlineList:onShow()
    UIManager:setDirty(self, "full")
    return true
end

--- Back to the board and the game on this Kobo (the Back key too).
function OnlineList:onBack()
    if self.game_widget then
        local game = self.game_widget
        self.game_widget = nil
        game.on_back = nil
        UIManager:close(game)
    end
    UIManager:close(self)
    if self.on_back then self.on_back() end
    return true
end
OnlineList.onClose = OnlineList.onBack

--- X: leave Chess altogether, back to Home.
function OnlineList:onCloseApp()
    UIManager:close(self)
    if self.on_close_app then self.on_close_app() end
    return true
end

function OnlineList:onCloseWidget()
    UIManager:setDirty(nil, "full")
end

return OnlineList
