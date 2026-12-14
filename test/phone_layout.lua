--[[--
The layout of the board screens, measured in the real KOReader (headless).

Run with KOTerm's harness, from ~/Projects/KOTerm:

    export KOREADER_DIR=…/koreader  KOTERM_SHOTS=<dir>
    export EXTRA_PLUGINS="$HOME/Projects/KoboChess/kobochess.koplugin"
    test/run-koreader.sh ../KoboChess/test/phone_layout.lua            # 1440x720: the PinePhone
    test/run-koreader.sh ../KoboChess/test/phone_layout.lua 1404x1872  # the Elipsa, portrait
    grep "chess-test" $KOTERM_SHOTS/koreader.log

Every line is "chess-test: …"; checks end in PASS or FAIL, and the last line
gives the number of failures. At a landscape size it checks the phone layout
(board at the left, buttons in rows of three at the bottom right); at a
portrait size, that the one-row layout is what is built.
--]]--

local Device = require("device")
local Screen = Device.screen
local UIManager = require("ui/uimanager")
local logger = require("logger")

local fails = 0
local function log(...) logger.info("chess-test:", ...) end
local function check(name, ok, detail)
    if not ok then fails = fails + 1 end
    log(ok and "PASS" or "FAIL", name, detail or "")
end
local function rect(d)
    return ("x=%d y=%d w=%d h=%d"):format(d.x or -1, d.y or -1, d.w, d.h)
end
local function overlap(a, b)
    return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h
end
local function inside(a, w, h)
    return a.x >= 0 and a.y >= 0 and a.x + a.w <= w and a.y + a.h <= h
end
local function tapAt(widget, sq)
    local r = widget.board_view:squareRect(sq)
    widget:onTap(nil, { pos = { x = r.x + math.floor(r.w / 2), y = r.y + math.floor(r.h / 2) } })
end

local E2, E4 = 1 * 16 + 4, 3 * 16 + 4
local rotation0, phone

--- The geometry every board screen must have. `info` is the line near the
-- buttons (moves / info), `count` the number of buttons expected.
local function measure(label, w, info, count)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    w:paintTo(Screen.bb, 0, 0)
    local bv = w.board_view
    local board = bv.dimen
    log(label, "screen", sw, sh, "rotation", Screen:getRotationMode())
    log(label, "board", rect(board), "square", bv.square)
    log(label, "title", rect(w.title_bar.dimen), "status", rect(w.status_container.dimen),
        "info", rect(info.dimen))
    check(label .. " not rotated", Screen:getRotationMode() == rotation0 and Screen:getWidth() == sw)
    check(label .. " board inside screen", inside(board, sw, sh))

    local n, rows = 0, {}
    local all = {}
    for id, b in pairs(w.buttons) do
        n = n + 1
        local d = b.dimen
        log(label, "button", id, rect(d))
        rows[d.y] = (rows[d.y] or 0) + 1
        all[#all + 1] = { id = id, d = d }
        check(label .. " button " .. id .. " inside, clear of board",
              inside(d, sw, sh) and not overlap(d, board))
        check(label .. " button " .. id .. " clear of the text",
              not overlap(d, info.dimen) and not overlap(d, w.status_container.dimen)
              and not overlap(d, w.title_bar.dimen))
        if phone then
            check(label .. " button " .. id .. " finger-sized", d.w >= 110 and d.h >= 110)
            check(label .. " button " .. id .. " right of board", d.x >= board.x + board.w)
        end
    end
    for i = 1, #all do
        for j = i + 1, #all do
            if overlap(all[i].d, all[j].d) then
                check(label .. " buttons overlap " .. all[i].id .. "/" .. all[j].id, false)
            end
        end
    end
    check(label .. " button count", n == count, n)
    local nrows = 0
    for _, c in pairs(rows) do
        nrows = nrows + 1
        if phone then check(label .. " at most 3 in a row", c <= 3, c) end
    end
    log(label, "button rows", nrows)
    for _, c in ipairs({ w.status_container, info, w.title_bar }) do
        check(label .. " text inside, clear of board", inside(c.dimen, sw, sh) and not overlap(c.dimen, board))
    end
    check(label .. " status above info", w.status_container.dimen.y + w.status_container.dimen.h <= info.dimen.y
          or not phone)
    if phone then
        check(label .. " board at the left", board.x == 0 and board.y == 0)
        check(label .. " board side ~ screen height", board.h >= sh - 8 and board.w == board.h, board.h)
        check(label .. " text right of board", w.status_container.dimen.x >= board.x + board.w
              and info.dimen.x >= board.x + board.w and w.title_bar.dimen.x >= board.x + board.w)
        check(label .. " status fits", w.status_widget:getSize().w <= w.status_container.dimen.w,
              w.status_widget:getSize().w)
    else
        check(label .. " one row of buttons (old layout)", nrows == 1, nrows)
        check(label .. " board centred under the title", board.y > w.title_bar.dimen.y
              and math.abs(board.x + board.w / 2 - sw / 2) <= 1)
    end
end

local chess

return {
    { wait = 2, lua = function()
        rotation0 = Screen:getRotationMode()
        phone = Device:isSDL() and Screen:getWidth() > Screen:getHeight()
        log("start", Screen:getWidth(), Screen:getHeight(), "phone", tostring(phone))
        local ui = require("apps/reader/readerui").instance or require("apps/filemanager/filemanager").instance
        ui.kobochess:openChess()
        chess = ui.kobochess.chess_widget
        -- no first-use explanations in the way of the handlers below
        chess.explain = function(_, _, fn) return fn() end
    end },
    { wait = 1, lua = function()
        check("phone_layout flag", (chess.phone_layout or false) == phone)
        check("not forced portrait", not chess.forced_portrait)
        measure("game", chess, chess.history_container, phone and 6 or 7)
        check("game refresh reachable", phone and chess.refresh_in_menu and not chess.buttons.refresh
              or (not phone and chess.buttons.refresh ~= nil))

        -- flip: the same square is found where it is now drawn
        local before = chess.board_view:squareRect(E2)
        chess:onFlip()
        chess:paintTo(Screen.bb, 0, 0)
        local after = chess.board_view:squareRect(E2)
        log("flip e2", rect(before), "->", rect(after))
        check("flip moves e2", chess.board_view.flipped and after.y < before.y and after.x ~= before.x)
        tapAt(chess, E2)
        check("flipped: tap e2 selects e2", chess.board_view.selected == E2, tostring(chess.board_view.selected))
        tapAt(chess, 4 * 16)      -- a5, empty and no target: puts the piece down
        chess:onFlip()
        chess:paintTo(Screen.bb, 0, 0)
        check("unflipped", not chess.board_view.flipped and chess.board_view.selected == nil)

        -- e2 then e4
        tapAt(chess, E2)
        check("tap e2 selects e2", chess.board_view.selected == E2, tostring(chess.board_view.selected))
        check("e4 is a target", chess.board_view.targets[E4] == true)
        tapAt(chess, E4)
        log("moves", table.concat(chess.game.moves_san or {}, " "), chess.game:historyText(6))
    end },
    { wait = 0.5, lua = function()
        local Board = require("kobochess.board")
        local b = chess.game.board
        -- (the engine may be thinking on a copy; the live board has the move)
        check("e2e4 was played", b.sq[E2] == Board.EMPTY and b.sq[E4] == Board.WHITE * 8 + Board.PAWN,
              chess.game:historyText(6))
        chess:cancelSearch()
        chess:updateStatus()
        chess:refreshStatus()
        log("status", chess.status_line, "w", chess.status_widget:getSize().w)
        if phone then
            local o = chess.opening_container.dimen
            log("opening line", chess.opening_widget.text, rect(o))
            check("opening has its own line", chess.opening_widget.text ~= ""
                  and not chess.status_line:find(chess.opening_widget.text, 1, true)
                  and o.y >= chess.status_container.dimen.y + chess.status_container.dimen.h
                  and o.x >= chess.board_view.dimen.w)
        else
            check("opening on the status line (old layout)", chess.opening_widget == nil
                  and select(2, chess.status_line:gsub("  ·  ", "")) == 2, chess.status_line)
        end

        -- two players with a clock: two more lines in the layout
        chess.game.two_player = true
        chess.time_control = 2
        chess.clock = chess:newClock()
        chess:rebuildLayout()
        chess.explain = function(_, _, fn) return fn() end
    end },
    { wait = 0.5, lua = function()
        measure("clock", chess, chess.history_container, phone and 6 or 7)
        local far, near, board = chess.clock_far.dimen, chess.clock_near.dimen, chess.board_view.dimen
        log("clock far", rect(far), "near", rect(near))
        check("clocks clear of board, in order", not overlap(far, board) and not overlap(near, board)
              and far.y < near.y and inside(far, Screen:getWidth(), Screen:getHeight())
              and inside(near, Screen:getWidth(), Screen:getHeight()))
        for id, b in pairs(chess.buttons) do
            check("clock clear of button " .. id, not overlap(b.dimen, far) and not overlap(b.dimen, near))
        end
        check("clocks clear of text", not overlap(far, chess.status_container.dimen)
              and not overlap(near, chess.history_container.dimen) and not overlap(far, chess.title_bar.dimen))
        local running = chess.clock:isRunning()
        chess:onTap(nil, { pos = { x = near.x + 10, y = near.y + 5 } })
        check("tap on a clock toggles it", chess.clock:isRunning() ~= running)
        chess:onTap(nil, { pos = { x = far.x + 10, y = far.y + 5 } })
        -- (the engine has answered 1. e4 already: White again)
        tapAt(chess, 1 * 16 + 3); tapAt(chess, 3 * 16 + 3)
        local Board = require("kobochess.board")
        check("d2d4 was played (two players)", chess.game.board.sq[3 * 16 + 3] == Board.WHITE * 8 + Board.PAWN,
              chess.game:historyText(6))
        chess.clock:pause(0)
        chess:stopClockTick()
    end },

    -- training, on top of the game
    { wait = 0.5, lua = function() chess:openTraining("puzzles") end },
    { wait = 1, lua = function()
        local t = chess.train_widget
        measure("puzzles", t, t.info_container, 6)
        local s = t.session
        local side = t:playerSide()
        local from
        for sq = 0, 119 do
            if bit.band(sq, 0x88) == 0 and s.board.sq[sq] ~= 0 and math.floor(s.board.sq[sq] / 8) == side then
                from = sq; break
            end
        end
        tapAt(t, from)
        check("puzzles: tap selects the tapped square", t.board_view.selected == from,
              tostring(from) .. " flipped " .. tostring(t.board_view.flipped))
        tapAt(t, from)
        t:enterMode("masters")
    end },
    { wait = 0.5, lua = function()
        local t = chess.train_widget
        measure("masters", t, t.info_container, 6)
        t:enterMode("openings")
    end },
    { wait = 0.5, lua = function()
        local t = chess.train_widget
        measure("openings", t, t.info_container, 6)
        t:onFlip()
        t:paintTo(Screen.bb, 0, 0)
        check("openings: flip", t.board_view.flipped == true)
        t:onFlip()
        UIManager:close(t)
        chess.train_widget = nil
    end },

    -- an online game, built from a made-up answer of the server and never
    -- shown (showing it would start asking the server)
    { wait = 0.5, lua = function()
        local OnlineGame = require("chessonlinegame")
        for _, names in ipairs({ { "doc", "friend" }, { "doc" } }) do
            local g = OnlineGame:new{
                view = { id = 1, seat = 1, white = 1, version = 1, names = names, cpu = 3,
                         moves = { "e2e4", "e7e5" }, over = false, chat = {} },
                levels = {}, settings = chess.settings, plugin_path = chess.plugin_path, explained = {},
            }
            local label = #names == 2 and "online" or "online-cpu"
            measure(label, g, g.history_container, 6)
            log(label, "status", g.status_line, "w", g.status_widget:getSize().w)
            tapAt(g, 1 * 16 + 3)
            check(label .. ": tap d2 selects d2", g.board_view.selected == 1 * 16 + 3,
                  tostring(g.board_view.selected))
            g:onCloseWidget()
        end
    end },
    { wait = 0.5, lua = function()
        chess:onClose()
        check("rotation as before", Screen:getRotationMode() == rotation0)
        log("failures", fails)
    end },
}
