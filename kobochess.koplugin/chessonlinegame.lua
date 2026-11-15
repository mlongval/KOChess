--[[--
One online game, on the same board as a game on this Kobo.

This is the board widget (chesswidget.lua) with what differs for a game that
lives on the chess server:

* *The server is the judge.* A move is sent first and shown only once the
  server has accepted it; if it is refused, the piece stays where it was and
  the status line says why. The position on the board is always rebuilt
  from the server's list of moves, never edited on its own.
* *The other side's moves arrive by asking.* While the game is on screen and
  the Wi-Fi is on, the server is asked every 45 seconds whether anything
  changed (every 2 seconds while the server's computer is thinking). That
  check never switches the Wi-Fi on; Refresh asks at once, and may.
* *Nothing is saved on the Kobo.* The game is on the server; the game on
  this Kobo, waiting underneath, is not touched (saveGame does nothing here,
  and Flip is not remembered).
* *No engine on the Kobo.* Against a person there is no hint and no undo,
  as on the server; against the server's computer, Undo and Hint ask the
  server.

The buttons: Game ▾ (resign, export, copy) · Draw (against a person) or
Undo (against the computer) · Chat or Hint · Flip · Refresh · Online ▾
(the list of games, a new one, back to the game on this Kobo).

@module kobochess.chessonlinegame
--]]--

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

local Board = require("kobochess.board")
local ChessWidget = require("chesswidget")
local Online = require("kobochess.online")

-- How long between quiet checks: a person may take all day, the server's
-- computer answers within seconds.
local CHECK_PERSON = 45
local CHECK_COMPUTER = 2

local OnlineGame = ChessWidget:extend{
    view = nil,          -- the server's answer for this game (GET /api/games/<id>)
    levels = nil,        -- the server's computer levels, for names
    explained = nil,     -- shared with the board underneath
    on_back = nil,       -- back to the list of games (called after closing)
    on_local = nil,      -- back to the game on this Kobo
    on_new = nil,        -- back to the list, to start a new game
    on_close_app = nil,  -- X: leave Chess altogether
    title_text = _("Chess · Online"),
    close_help = "online_close",
}

-- An engine that is never asked anything: the base widget expects one.
local NO_ENGINE = {
    name = function() return _("none") end,
    close = function() end,
    cancel = function() end,
    reset = function() end,
}

function OnlineGame:init()
    local game, bad = Online.gameFromView(self.view)
    if not game then
        -- The two rule books disagree: show what replays, and say so.
        require("logger").warn("KOChess online: move would not replay:", bad)
        game = require("kobochess.game").new{ player_colour = Online.myColour(self.view) }
        self.replay_error = true
    end
    self.game = game
    self.ucis = {}
    for i, uci in ipairs(self.view.moves or {}) do self.ucis[i] = uci end
    self.sending = false
    self.announced = self.view.over and true or false
    self.check_task = function() self:quietCheck() end
    ChessWidget.init(self)
    self:updateChatButton()
end

function OnlineGame:selectEngine()
    self.engine_descriptor = { id = "none", kind = "none", name = "none" }
    self.engine = NO_ENGINE
end

function OnlineGame:isComputer()
    return not Online.val(self.view.names and self.view.names[2 - self.view.seat])
end

function OnlineGame:them()
    return Online.opponentName(self.view.names, self.view.seat, self.view.cpu, self.levels)
end

function OnlineGame:path(action)
    return "/api/games/" .. tostring(self.view.id) .. (action and ("/" .. action) or "")
end

--==========================================================================
-- Layout
--==========================================================================

function OnlineGame:rowSpecs()
    local specs = {
        { id = "game", text = _("Game ▾"), callback = function()
            self:explain("online_game_menu", function() self:onGameMenu() end)
        end },
    }
    if self:isComputer() then
        specs[#specs + 1] = { id = "undo", text = _("Undo"), weight = 0.8, callback = function()
            self:explain("online_undo", function() self:onServerUndo() end)
        end }
        specs[#specs + 1] = { id = "hint", text = _("Hint"), weight = 0.8, callback = function()
            self:explain("online_hint", function() self:onServerHint() end)
        end }
    else
        specs[#specs + 1] = { id = "draw", text = _("Draw"), weight = 0.8, callback = function()
            self:explain("online_draw", function() self:onDraw() end)
        end }
        specs[#specs + 1] = { id = "chat", text = _("Chat"), weight = 0.9, callback = function()
            self:explain("online_chat", function() self:onChat() end)
        end }
    end
    specs[#specs + 1] = { id = "flip", text = _("Flip"), weight = 0.8, callback = function()
        self:explain("flip", function() self:onFlip() end)
    end }
    specs[#specs + 1] = { id = "refresh", text = _("Refresh"),
        callback = function()
            self:explain("online_refresh", function() self:onForceRefresh() end)
        end,
        hold_callback = function()
            self:explain("refresh_interval", function() self:onChooseRefreshInterval() end)
        end }
    specs[#specs + 1] = { id = "online", text = _("Online ▾"), weight = 1.25, callback = function()
        self:explain("online_menu", function() self:onOnlineMenu() end)
    end }
    return specs
end

--- Your colour at the bottom.
function OnlineGame:initialFlipped()
    return Online.myColour(self.view) == Board.BLACK
end

--==========================================================================
-- Status
--==========================================================================

function OnlineGame:statusText()
    local view = self.view
    if view.over then
        return Online.resultText(view, self:them())
    end
    if self.sending then return self.sending end
    local colour = (Online.myColour(view) == Board.WHITE) and _("you play White")
        or _("you play Black")
    local text
    if Online.isMyTurn(view) then
        text = ("%s  ·  %s  ·  %s"):format(_("Your move"), self:them(), colour)
        if self.game.board:inCheck() then text = text .. "  ·  " .. _("Check!") end
    elseif self:isComputer() then
        text = ("%s %s  ·  %s"):format(self:them(), _("is thinking…"), colour)
    else
        text = ("%s %s  ·  %s"):format(self:them(), _("to move"), colour)
    end
    local offer = Online.drawOffer(view)
    if offer == "theirs" then
        text = ("%s %s"):format(self:them(), _("offers a draw: tap Draw to answer"))
    elseif offer == "mine" then
        text = text .. "  ·  " .. _("draw offered")
    end
    return text
end

function OnlineGame:updateStatus(text)
    local status = text or self:statusText()
    if self.replay_error and not text then
        status = _("This game does not replay here: open it on the web page.")
    end
    self.status_line = status
    self.status_widget:setText(status)
    self.history_widget:setText(self.game:historyText(6))
    local mine = Online.isMyTurn(self.view) and not self.sending
    if self.buttons.undo then
        self.buttons.undo:enableDisable(not self.sending and not self.view.over
            and #self.ucis > 0 and Online.isMyTurn(self.view))
    end
    if self.buttons.hint then self.buttons.hint:enableDisable(mine) end
    if self.buttons.draw then
        self.buttons.draw:enableDisable(not self.view.over and not self.sending)
    end
end

--- Chat, or "Chat (2)" when there are messages from the other side not read.
function OnlineGame:updateChatButton()
    local button = self.buttons and self.buttons.chat
    if not button then return end
    local unread = #Online.newMessages(self.view, self:chatSeen())
    local text = unread > 0 and ("%s (%d)"):format(_("Chat"), unread) or _("Chat")
    if text ~= button.text then button:setText(text, button.width) end
end

function OnlineGame:chatSeen()
    local seen = self.settings and self.settings:readSetting("online_chat_seen") or {}
    return seen[tostring(self.view.id)] or 0
end

function OnlineGame:markChatSeen()
    if not self.settings then return end
    local seen = self.settings:readSetting("online_chat_seen") or {}
    seen[tostring(self.view.id)] = #(self.view.chat or {})
    self.settings:saveSetting("online_chat_seen", seen)
    self.settings:flush()
end

function OnlineGame:announceResult()
    if self.announced then return end
    self.announced = true
    UIManager:show(InfoMessage:new{
        text = Online.resultText(self.view, self:them()),
        timeout = 6,
    })
end

local function toast(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout or 4 })
end

--==========================================================================
-- Moves
--==========================================================================

function OnlineGame:handleBoardTap(sq)
    if self.sending or self.replay_error then return end
    return ChessWidget.handleBoardTap(self, sq)
end

--- The player's move: sent to the server, shown when it is accepted.
function OnlineGame:commitPlayerMove(move)
    local board = self.game.board
    local uci = board:moveToUci(move)
    local san = board:moveToSan(move)
    local changed = self.board_view:setSelected(nil)
    self:refreshSquares(changed, "ui")
    self.sending = ("%s %s…"):format(_("Sending"), san)
    self:updateStatus()
    self:refreshStatus()
    Online.call("POST", self:path("move"), { move = uci }, function(view, err)
        self.sending = false
        if not UIManager:isWidgetShown(self) then return end
        if view and view.id then
            self:takeView(view)
        else
            self:refused(err)
        end
    end)
end

--- The server said no: the board stays as it was, and the reason is shown.
-- If the game moved on meanwhile (the other side played, or resigned),
-- the board catches up.
function OnlineGame:refused(err)
    self:updateStatus()
    self:refreshStatus()
    toast(Online.errorText(err))
    if err == "no_key" then
        Online.signOut()
    elseif err ~= "network" and err ~= "no_server" then
        self:reload()
    end
end

--- A new answer from the server: bring the board, the status line and the
-- buttons up to date, and say what is new (a message, a draw offer, the end).
function OnlineGame:takeView(view)
    local old = self.view
    self.view = view
    local moves = view.moves or {}
    local same_start = #moves >= #self.ucis
    for i = 1, math.min(#moves, #self.ucis) do
        if moves[i] ~= self.ucis[i] then same_start = false break end
    end

    local played = false
    if same_start and #moves == #self.ucis + 1 and not self.replay_error then
        -- One move more: play it, refreshing only the squares it touched.
        local move = self.game.board:moveFromUci(moves[#moves])
        if move then
            local changed = {}
            for _, sq in ipairs({ self.board_view.last_from, self.board_view.last_to,
                                  self.board_view.check_square }) do
                changed[#changed + 1] = sq
            end
            self.board_view:setSelected(nil)
            self.game:play(move)
            for _, sq in ipairs(self.board_view:setLastMove(move)) do
                changed[#changed + 1] = sq
            end
            changed[#changed + 1] = Board.moveFrom(move)
            changed[#changed + 1] = Board.moveTo(move)
            local flags = Board.moveFlags(move)
            if flags == Board.FLAG_CASTLE or flags == Board.FLAG_EP then changed = nil end
            Online.applyOutcome(self.game, view)
            self.ucis[#self.ucis + 1] = moves[#moves]
            self:afterMove(changed)     -- status, refresh, the result if over
            played = true
        end
    end
    if not played then
        if not (same_start and #moves == #self.ucis) or self.replay_error then
            -- Something else (an undo, or several moves at once): rebuild.
            local game = Online.gameFromView(view)
            if game then
                self.game = game
                self.replay_error = false
                self.ucis = {}
                for i, uci in ipairs(moves) do self.ucis[i] = uci end
                self:syncBoardToGame()
                self.moves_since_full_refresh = 0
                self:refreshAll("full")
            else
                self.replay_error = true
            end
        end
        Online.applyOutcome(self.game, view)
        self:updateStatus()
        self:refreshStatus()
        if view.over and not old.over then self:announceResult() end
    end

    -- What is new from the other side.
    if old and not view.over then
        for _, m in ipairs(Online.newMessages(view, #(old.chat or {}))) do
            toast(("%s: %s"):format(self:them(), tostring(m.text)), 6)
        end
        if Online.drawOffer(view) == "theirs" and Online.drawOffer(old) ~= "theirs" then
            toast(("%s %s"):format(self:them(), _("offers a draw. Tap Draw to answer.")), 6)
        end
    end
    self:updateChatButton()
    self:refreshStatus()
    self:scheduleCheck()
end

--==========================================================================
-- Asking the server
--==========================================================================

--- The game again, now (Refresh, or after a refusal). `loud`: say so.
function OnlineGame:reload(loud)
    if loud then
        self:updateStatus(_("Asking the server…"))
        self:refreshStatus()
    end
    Online.call("GET", self:path(), nil, function(view, err)
        if not UIManager:isWidgetShown(self) then return end
        if view and view.id then
            self:takeView(view)
        else
            self:updateStatus()
            self:refreshStatus()
            if loud then toast(Online.errorText(err)) end
            self:scheduleCheck()
        end
    end)
end

--- Has the other side played? Asked quietly: never switches the Wi-Fi on.
function OnlineGame:quietCheck()
    if not UIManager:isWidgetShown(self) or self.view.over then return end
    if self.sending or Online.busy > 0 then return self:scheduleCheck() end
    Online.quietCall("GET", self:path() .. "?v=" .. tostring(self.view.version), nil,
        function(view)
            if not UIManager:isWidgetShown(self) then return end
            if view and view.id and not self.sending then
                return self:takeView(view)        -- (schedules the next check)
            end
            self:scheduleCheck()
        end)
end

function OnlineGame:scheduleCheck()
    UIManager:unschedule(self.check_task)
    if self.view.over or not UIManager:isWidgetShown(self) then return end
    local soon = self:isComputer() and not Online.isMyTurn(self.view)
    UIManager:scheduleIn(soon and CHECK_COMPUTER or CHECK_PERSON, self.check_task)
end

function OnlineGame:stopChecks()
    UIManager:unschedule(self.check_task)
end

--- Refresh: a clean screen, and the game from the server.
function OnlineGame:onForceRefresh()
    ChessWidget.onForceRefresh(self)
    self:reload(true)
    return true
end

--- An action on the game (resign, draw, chat, undo): sent, then the answer shown.
function OnlineGame:act(action, body, sending_text)
    if self.sending then return end
    self.sending = sending_text or _("Sending…")
    self:updateStatus()
    self:refreshStatus()
    Online.call("POST", self:path(action), body or {}, function(view, err)
        self.sending = false
        if not UIManager:isWidgetShown(self) then return end
        if view and view.id then
            self:takeView(view)
        else
            self:refused(err)
        end
    end)
end

--==========================================================================
-- Buttons
--==========================================================================

function OnlineGame:onDraw()
    local offer = Online.drawOffer(self.view)
    if self.view.over then return true end
    if offer == "theirs" then
        local dialog
        dialog = ButtonDialog:new{
            title = ("%s %s"):format(self:them(), _("offers a draw.")),
            title_align = "center",
            buttons = {
                { { text = _("Accept the draw"), callback = function()
                    UIManager:close(dialog)
                    UIManager:setDirty(self, "full")
                    self:act("draw", { action = "accept" })
                end } },
                { { text = _("Decline"), callback = function()
                    UIManager:close(dialog)
                    UIManager:setDirty(self, "full")
                    self:act("draw", { action = "decline" })
                end } },
            },
            tap_close_callback = function() UIManager:setDirty(self, "full") end,
        }
        UIManager:show(dialog, "ui")
    elseif offer == "mine" then
        toast(("%s %s"):format(_("Your draw offer is waiting for the answer of"), self:them()))
    else
        UIManager:show(ConfirmBox:new{
            text = ("%s %s?"):format(_("Offer a draw to"), self:them()),
            ok_text = _("Offer draw"),
            ok_callback = function() self:act("draw", { action = "offer" }) end,
            cancel_callback = function() UIManager:setDirty(self, "full") end,
        }, "ui")
    end
    return true
end

--- The messages, and a way to send one (KOReader's keyboard).
function OnlineGame:onChat()
    local TextViewer = require("ui/widget/textviewer")
    local lines = Online.chatText(self.view, self:them())
    local viewer
    viewer = TextViewer:new{
        title = ("%s %s"):format(_("Chat with"), self:them()),
        text = #lines > 0 and table.concat(lines, "\n\n") or _("No messages yet."),
        buttons_table = { {
            { text = _("Send a message…"), callback = function()
                UIManager:close(viewer)
                self:askMessage()
            end },
            { text = _("Close"), callback = function() UIManager:close(viewer) end },
        } },
    }
    local closed = viewer.onCloseWidget
    viewer.onCloseWidget = function(this)      -- no grey shadow of the text left behind
        if closed then closed(this) end
        UIManager:setDirty(self, "full")
    end
    self:markChatSeen()
    self:updateChatButton()
    UIManager:show(viewer, "ui")
    return true
end

function OnlineGame:askMessage()
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        title = ("%s %s"):format(_("Message to"), self:them()),
        input = "",
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function()
                UIManager:close(dialog)
                UIManager:setDirty(self, "full")
            end },
            { text = _("Send"), is_enter_default = true, callback = function()
                local text = dialog:getInputText()
                UIManager:close(dialog)
                UIManager:setDirty(self, "full")
                if text and text:match("%S") then
                    self:act("chat", { text = text }, _("Sending the message…"))
                end
            end },
        } },
    }
    UIManager:show(dialog, "ui")
    dialog:onShowKeyboard()
end

--- Against the server's computer: back to before my last move.
function OnlineGame:onServerUndo()
    self:act("undo", {})
    return true
end

--- Against the server's computer: its best move, marked on the board.
function OnlineGame:onServerHint()
    if self.sending or not Online.isMyTurn(self.view) then return true end
    self.sending = _("Looking for a move…")
    self:updateStatus()
    self:refreshStatus()
    Online.call("POST", self:path("hint"), {}, function(res, err)
        self.sending = false
        if not UIManager:isWidgetShown(self) then return end
        local move = res and Online.val(res.move) and self.game.board:moveFromUci(res.move)
        if not move then
            self:updateStatus()
            self:refreshStatus()
            return toast(Online.errorText(err))
        end
        local from, to = Board.moveFrom(move), Board.moveTo(move)
        local changed = self.board_view:setSelected(from)
        self.board_view.targets = { [to] = true }
        changed[#changed + 1] = to
        self:updateStatus(("%s %s"):format(_("Try"), self.game.board:moveToSan(move)))
        self:refreshSquares(changed, "ui")
        self:refreshStatus()
    end)
    return true
end

function OnlineGame:onGameMenu()
    return self:showMenu(_("Online game"), {
        { text = _("Resign"), enabled = not self.view.over and not self.sending,
          callback = function() self:onResign() end, help = "online_resign" },
        { text = _("Export PGN"),
          callback = function() self:onExportPgn() end, help = "export_pgn" },
        { text = _("Copy FEN"),
          callback = function() self:onCopyFen() end, help = "copy_fen" },
    })
end

function OnlineGame:onOnlineMenu()
    return self:showMenu(_("Online"), {
        { text = _("Online games"), callback = function() self:onBack() end },
        { text = _("New online game"), callback = function() self:onNew() end },
        { text = _("Back to the game on this Kobo"),
          callback = function() self:onLocal() end, help = "online_local" },
    })
end

function OnlineGame:onResign()
    if self.view.over then return true end
    UIManager:show(ConfirmBox:new{
        text = ("%s %s?"):format(_("Resign this game against"), self:them()),
        ok_text = _("Resign"),
        ok_callback = function() self:act("resign", {}) end,
        cancel_callback = function() UIManager:setDirty(self, "full") end,
    })
    return true
end

function OnlineGame:onExportPgn()
    local game = self.game
    local saved = game.result
    -- the PGN token comes from the result; an agreed draw has no winner
    if self.view.over and saved == "online" then
        game.result = (game.result_winner == nil) and "agreed" or "resigned"
    end
    local path = self:pgnPath()
    local pgn = game:toPgn{
        engine_name = self:them(),
        player_name = Online.name() or _("Me"),
        event = "Online game",
        site = "Chess server",
    }
    game.result = saved
    local file, err = io.open(path, "w")
    if not file then
        toast(("%s\n%s"):format(_("Could not save PGN:"), tostring(err)))
        return true
    end
    file:write(pgn)
    file:close()
    toast(("%s\n%s"):format(_("Game saved to:"), path))
    return true
end

--- Flip, without remembering it: the game on this Kobo keeps its own.
function OnlineGame:onFlip()
    self.board_view.flipped = not self.board_view.flipped
    self.board_view:freeRotatedWidgets()
    self:refreshAll("partial")
    return true
end

-- Nothing of an online game is kept on the Kobo.
function OnlineGame:saveGame() end

--==========================================================================
-- Device menu, lifecycle
--==========================================================================

function OnlineGame:onSwipe(arg, ges)
    local ok, DeviceMenu = pcall(require, "kobo_devicemenu")
    return ok and DeviceMenu.handleSwipe(ges, {
        title = _("Chess"),
        items = {
            { text = _("Refresh screen"), callback = function() self:onForceRefresh() end },
            { text = _("Online games"), callback = function() self:onBack() end },
            { text = _("Back to the game on this Kobo"), callback = function() self:onLocal() end },
            { text = _("Show explanations again"), callback = function()
                require("chesshelpdialog").resetAll(self.settings)
                for k in pairs(self.explained or {}) do self.explained[k] = nil end
                toast(_("Each button will explain itself again the next time it is used."), 3)
            end },
        },
        close_app = function() self:onTitleClose() end,
        on_close = function() UIManager:setDirty(self, "full") end,
    }) or false
end

function OnlineGame:onShow()
    ChessWidget.onShow(self)
    UIManager:nextTick(function() self:scheduleCheck() end)
    return true
end

--- Back to the list of games (the Back key too).
function OnlineGame:onBack()
    self:stopChecks()
    UIManager:close(self)
    if self.on_back then self.on_back() end
    return true
end
OnlineGame.onClose = OnlineGame.onBack

function OnlineGame:onLocal()
    self:stopChecks()
    UIManager:close(self)
    if self.on_local then self.on_local() end
    return true
end

function OnlineGame:onNew()
    self:stopChecks()
    UIManager:close(self)
    if self.on_new then self.on_new() end
    return true
end

--- X: leave Chess altogether, back to Home.
function OnlineGame:onTitleClose()
    self:stopChecks()
    UIManager:close(self)
    if self.on_close_app then self.on_close_app() end
    return true
end

function OnlineGame:onSuspend()
    self:stopChecks()
end

function OnlineGame:onResume()
    -- after the device slept: look soon, if the Wi-Fi is on
    UIManager:unschedule(self.check_task)
    if not self.view.over then UIManager:scheduleIn(3, self.check_task) end
end

function OnlineGame:onCloseWidget()
    self:stopChecks()
    ChessWidget.onCloseWidget(self)
end

return OnlineGame
