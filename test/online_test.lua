--[[--
Tests for the online client's plain parts (kobochess/online.lua): the
server's address, turning the server's JSON answers into a game on the
board, and the texts made from them. No network and no KOReader needed.

    luajit test/online_test.lua

With KOReader's Lua libraries on hand, the JSON decoding of real answers is
tested too:

    KOREADER=/path/to/koreader luajit test/online_test.lua
--]]--

package.path = "kobochess.koplugin/?.lua;" .. package.path

local koreader = os.getenv("KOREADER")
if koreader then
    package.path = koreader .. "/common/?.lua;" .. package.path
end

local Board = require("kobochess.board")
local Online = require("kobochess.online")

local failures = 0

local function check(ok, what)
    print(("  %-5s %s"):format(ok and "ok" or "FAIL", what))
    if not ok then failures = failures + 1 end
end

local function eq(got, want, what)
    check(got == want, ("%s (got %s, want %s)"):format(what, tostring(got), tostring(want)))
end

-- KOReader's JSON library decodes null to a sentinel, not nil.
local NULL = function() end

print("=== the server's address ===")
do
    eq(Online.normalise("myserver.example.net"), "https://myserver.example.net:8540",
       "a bare name means https on the chess port")
    eq(Online.normalise("  http://10.0.0.5:18549/ "), "http://10.0.0.5:18549",
       "a full address is kept, without the slash")
    eq(Online.normalise("https://host.example.net"), "https://host.example.net:8540",
       "the port is added when missing")
    eq(Online.normalise(""), nil, "empty means: follow the home server")
    eq(Online.resolveUrl(nil, "https://hub.example.net:8470"), "https://hub.example.net:8540",
       "the home server's machine, with the chess port")
    eq(Online.resolveUrl(nil, "hub.example.net"), "https://hub.example.net:8540",
       "a home server given as a bare name")
    eq(Online.resolveUrl("http://127.0.0.1:18549", "https://hub.example.net:8470"),
       "http://127.0.0.1:18549", "an address set by hand wins")
    eq(Online.resolveUrl("", nil), nil, "nothing known: no server")
end

-- A game as GET /api/games/<id> returns it: I am seat 1, playing Black.
local function sampleView()
    return {
        id = 7, version = 5, cpu = NULL,
        names = { "Alpha", "Bravo" }, seat = 1, white = 0,
        moves = { "e2e4", "e7e5", "g1f3" }, sans = { "e4", "e5", "Nf3" },
        turn = 1, over = false, result = NULL, reason = NULL, winner = NULL,
        draw_offer = NULL,
        chat = { { p = 0, text = "hello", t = 1 }, { p = 1, text = "hi", t = 2 } },
    }
end

print("=== a game from the server ===")
do
    local view = sampleView()
    eq(Online.myColour(view), Board.BLACK, "seat 1 with white = 0 plays Black")
    local game = Online.gameFromView(view)
    check(game ~= nil, "the moves replay")
    eq(#game.moves, 3, "all three moves")
    eq(game.board.side, Board.BLACK, "Black to move")
    eq(game.player_colour, Board.BLACK, "the player is Black")
    check(not game.two_player, "not a two-player game on one Kobo")
    check(game:isPlayerTurn(), "my move")
    check(Online.isMyTurn(view), "the server agrees it is my move")
    eq(Online.opponentName(view.names, view.seat, nil), "Alpha", "the opponent's name")
    eq(Online.drawOffer(view), nil, "no draw offer (null)")
    eq(game.board:getFen():match("^%S+"), "rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R",
       "the position")

    view.moves[4] = "e9e5"
    local bad, uci = Online.gameFromView(view)
    check(bad == nil and uci == "e9e5", "a move that does not replay is reported")
end

print("=== castling, promotion and the end ===")
do
    -- Scholar's mate, then the server's verdict
    local view = sampleView()
    view.seat = 0
    view.moves = { "e2e4", "e7e5", "f1c4", "b8c6", "d1h5", "g8f6", "h5f7" }
    view.over, view.result, view.reason, view.winner = true, "1-0", "checkmate", 0
    local game = Online.gameFromView(view)
    check(game:isOver(), "the game is over")
    eq(game.result_winner, Board.WHITE, "White won")
    check(not game:isPlayerTurn(), "no more moves")
    eq(Online.resultText(view, "Alpha"), "You win by checkmate", "from the winner's side")
    view.seat = 1
    eq(Online.resultText(view, "Bravo"), "Bravo wins by checkmate", "from the loser's side")

    local castle = sampleView()
    castle.moves = { "e2e4", "e7e5", "g1f3", "b8c6", "f1c4", "g8f6", "e1g1" }
    local g2 = Online.gameFromView(castle)
    check(g2 and #g2.moves == 7, "castling written as the king's move (e1g1)")

    local promo = sampleView()
    promo.moves = { "a2a4", "b7b5", "a4b5", "a7a6", "b5a6", "c8b7", "a6b7", "b8c6", "b7a8q" }
    local g3 = Online.gameFromView(promo)
    check(g3 and #g3.moves == 9, "a promotion (b7a8q)")
    eq(g3 and g3.sans[9], "bxa8=Q", "written bxa8=Q")
end

print("=== resignation and draws, decided by the server ===")
do
    local view = sampleView()
    view.over, view.result, view.reason, view.winner = true, "1-0", "resign", 0
    local game = Online.gameFromView(view)
    check(game:isOver(), "a resignation ends the game on the board too")
    eq(Online.resultText(view, "Alpha"), "Alpha wins by resignation", "I resigned")

    view.result, view.reason, view.winner = "1/2-1/2", "agreed", -1
    game = Online.gameFromView(view)
    eq(game.result_winner, nil, "a draw has no winner")
    eq(Online.resultText(view, "Alpha"), "Draw by agreement", "an agreed draw")

    local offer = sampleView()
    offer.draw_offer = 0
    eq(Online.drawOffer(offer), "theirs", "the other side offered")
    offer.draw_offer = 1
    eq(Online.drawOffer(offer), "mine", "I offered")
    offer.over = true
    eq(Online.drawOffer(offer), nil, "no offer once the game is over")

    -- the server is the judge: a position the Kobo would call a draw is not
    -- over until the server says so
    local open = sampleView()
    game = Online.gameFromView(open)
    game.result = "repetition"
    Online.applyOutcome(game, open)
    eq(game.result, nil, "not over while the server says it is not")
end

print("=== chat ===")
do
    local view = sampleView()
    local lines = Online.chatText(view, "Alpha")
    eq(#lines, 2, "two messages")
    eq(lines[1], "Alpha:  hello", "theirs, with their name")
    eq(lines[2], "You:  hi", "mine")
    local new = Online.newMessages(view, 0)
    eq(#new, 1, "only the other side's messages count as new")
    eq(#Online.newMessages(view, 2), 0, "nothing new after both were seen")
end

print("=== the list of games ===")
do
    local games = {
        { id = 1, them = "Alpha", colour = "w", my_turn = false, over = true, won = "yes",
          moves = 20, last = "Qxf7#", last_mine = true },
        { id = 2, them = "Bravo", colour = "b", my_turn = false, over = false, won = NULL,
          moves = 3, last = "Nf3", last_mine = true },
        { id = 3, them = NULL, cpu = 3, colour = "w", my_turn = true, over = false, won = NULL,
          moves = 0, last = NULL, last_mine = false },
    }
    local sorted = Online.sortGames(games)
    eq(sorted[1].id, 3, "my move first")
    eq(sorted[2].id, 2, "then waiting")
    eq(sorted[3].id, 1, "finished last")
    local levels = { { id = 3, name = "Casual" } }
    eq(Online.gameLine(sorted[1], levels),
       "Stockfish (Casual)  ·  you White  ·  YOUR MOVE  ·  not started", "a game against the computer")
    eq(Online.gameLine(sorted[2], levels),
       "Bravo  ·  you Black  ·  waiting  ·  2. Nf3 (you)", "a game waiting for the other side")
    eq(Online.gameLine(sorted[3], levels),
       "Alpha  ·  you White  ·  Won  ·  10. Qxf7# (you)", "a finished game")
    eq(#Online.sortGames(nil), 0, "no list at all")
end

print("=== errors ===")
do
    eq(Online.errorText("illegal_move"), "The server did not accept that move.", "a refused move")
    eq(Online.errorText("something_new"), Online.ERRORS.generic, "an unknown key")
    eq(Online.errorText(nil), Online.ERRORS.generic, "no key")
end

if koreader then
    print("=== decoding real answers (KOReader's JSON) ===")
    local ok, json = pcall(require, "json")
    check(ok, "KOReader's JSON library loads")
    if ok then
        local text = [[{"id": 7, "version": 5, "cpu": null, "names": ["Alpha", "Bravo"],
            "seat": 1, "white": 0, "moves": ["e2e4"], "sans": ["e4"], "fen": "x",
            "turn": 1, "over": false, "result": null, "reason": null, "winner": null,
            "draw_offer": null, "chat": [], "opening": null}]]
        local view = Online.decode(200, text)
        check(type(view) == "table", "a game decodes")
        check(Online.isnull(view.cpu), "null is recognised")
        eq(Online.val(view.winner), nil, "null reads as nil")
        eq(Online.drawOffer(view), nil, "a null draw offer is no offer")
        local game = Online.gameFromView(view)
        eq(game and #game.moves, 1, "and replays")
        local res, err = Online.decode(409, [[{"error": "illegal_move"}]])
        check(res == nil and err == "illegal_move", "an error answer gives its key")
        res, err = Online.decode(502, "<html>Bad gateway</html>")
        check(res == nil and err == "network", "something that is not JSON is a network error")
        res, err = Online.decode(200, [[{"same": true}]])
        check(res and res.same == true, "an unchanged game")
    end
else
    print("(KOREADER not set: the JSON decoding tests are skipped)")
end

print()
if failures > 0 then
    print(("%d FAILED"):format(failures))
    os.exit(1)
end
print("all passed")
