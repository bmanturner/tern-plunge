--!strict
-- Headless tests of the gallery: each page driven through plunge.headless, asserting the values its HUD
-- mirrors (the same ones the Tern scenarios in this folder check with expect-node).
local t = require("../../../engine/tests/testkit")
local plunge = require("../../../engine/src/plunge")
local gallery = require("../gallery")

t.guard(gallery)

-- A fresh gallery game starting at `start` (default: the menu), and its runner.
local function open(start: string?): any
	return plunge.headless(gallery.new({ start = start }), { seed = 1 })
end

-- The text of the HUD node `key` in the current frame, or nil.
local function hud(run: any, key: string): string?
	for _, node in run:frame().hud do
		if node.key == key then
			return node.text
		end
	end
	return nil
end

-- Whether a canvas item list holds an image item drawing `token`, at any depth.
local function drawsImage(items: { any }, token: string): boolean
	for _, item in items do
		if type(item) == "table" then
			if item[1] == "image" and item[6] == token then
				return true
			end
			if drawsImage(item, token) then
				return true
			end
		end
	end
	return false
end

-- The items of frame layer `name`.
local function layerItems(run: any, name: string): { any }
	for _, layer in run:frame().layers do
		if layer.name == name then
			return layer.items
		end
	end
	return {}
end

t.test("menu: lists every page by its key, opens one by key and by arrows+Enter, Escape returns", function()
	local run = open()
	run:steps(1)
	t.eq(run:scene().name, "menu")
	t.eq(hud(run, "g-title"), "PLUNGE GALLERY")
	t.eq(hud(run, "g-item-1"), "1 Game loop")
	t.eq(hud(run, "g-item-12"), "c Tweens and timers")
	t.eq(hud(run, "g-pages"), `pages={#gallery.PAGES}/25`)
	run:tap("3"):steps(1)
	t.eq(run:scene().name, "g_sprites")
	t.eq(hud(run, "g-caption"), "#3 Sprites")
	t.eq(hud(run, "g-back"), "Esc menu")
	run:tap("Escape"):steps(1)
	t.eq(run:scene().name, "menu")
	run:tap("down"):tap("ok"):steps(1) -- the selection stayed on Sprites; down moves to Camera
	t.eq(run:scene().name, "g_camera")
	t.eq(hud(run, "g-caption"), "#4 Camera")
end)

t.test("menu: every page has a unique key and opens its scene", function()
	for _, page in gallery.PAGES do
		local run = open()
		run:steps(1)
		run:tap(if page.feature <= 9 then tostring(page.feature) else string.char(96 + page.feature - 9)):steps(1)
		t.eq(run:scene().name, page.scene, page.title)
	end
end)

t.test("loop: counts steps, pauses on P, single-steps on N while paused, resumes on P", function()
	local run = open("g_loop")
	local game = run.game
	run:steps(10)
	local s = run:scene()
	t.eq(s.stepsRun, 10)
	t.eq(s.box.x, 30)
	run:tap("pause")
	t.truthy(game.paused, "P paused the game")
	t.eq(s.stepsRun, 11)
	t.eq(game:advance(1000), 0)
	t.eq(s.stepsRun, 11, "no steps while paused")
	run:press("n"):release("n"):press("n"):release("n")
	t.eq(s.stepsRun, 13, "two single steps")
	t.eq(hud(run, "g-loop-paused"), "paused=yes")
	t.eq(hud(run, "g-loop-since"), "since pause=2")
	t.eq(hud(run, "g-loop-single"), "single steps=2")
	run:press("p")
	t.truthy(not game.paused, "P resumed")
	t.truthy(game:advance(100) > 0, "steps run again")
	t.truthy(s.stepsRun > 13)
	t.eq(hud(run, "g-loop-paused"), "paused=no")
end)

t.test("scene tree: moons inherit the hub's rotation and scale; detach keeps world position", function()
	local run = open("g_tree")
	run:steps(30)
	t.eq(hud(run, "g-tree-inherit"), "inherit=ok")
	t.eq(hud(run, "g-tree-attached"), "attached=4/4")
	t.eq(hud(run, "g-tree-count"), "entities=6")
	run:tap("detach")
	local s = run:scene()
	local moon = s.moons[4]
	t.eq(moon.parent, nil)
	local x, y = moon:world()
	run:steps(20)
	local x2, y2 = moon:world()
	t.near(x2, x)
	t.near(y2, y)
	t.eq(hud(run, "g-tree-attached"), "attached=3/4")
	t.eq(hud(run, "g-tree-inherit"), "inherit=ok")
	run:tap("action"):steps(10)
	t.eq(hud(run, "g-tree-attached"), "attached=4/4")
	t.eq(hud(run, "g-tree-inherit"), "inherit=ok")
end)

t.test("sprites: the hero animates, a copy is flipped, one draws the red tint sheet; Space cycles", function()
	local run = open("g_sprites")
	run:steps(30)
	local s = run:scene()
	t.eq(s.hero.sprite.anim, "run")
	t.eq(hud(run, "g-spr-anim"), "hero anim=run")
	t.eq(hud(run, "g-spr-seen"), "frames seen=2")
	t.eq(hud(run, "g-spr-flip"), "flipX=yes")
	t.eq(hud(run, "g-spr-tint"), "tint=red")
	t.truthy(drawsImage(layerItems(run, "world"), "chars_red"), "the tinted copy draws chars_red")
	t.truthy(drawsImage(layerItems(run, "world"), "chars"), "sprites draw the chars sheet")
	t.truthy(drawsImage(layerItems(run, "world"), "dungeon"), "and the dungeon sheet")
	t.truthy(drawsImage(layerItems(run, "bg"), "platformer"), "the ground draws the tiles sheet")
	run:tap("action"):steps(10)
	t.eq(hud(run, "g-spr-anim"), "hero anim=jump")
	t.eq(hud(run, "g-spr-seen"), "frames seen=1")
	run:tap("action"):tap("action"):steps(1)
	t.eq(hud(run, "g-spr-anim"), "hero anim=run")
end)

t.test("camera: the hero walks right, the camera follows and lands on it; Z zooms", function()
	local run = open("g_camera")
	run:steps(1)
	local s = run:scene()
	t.eq(hud(run, "g-cam-hero"), "hero=104,168")
	t.eq(hud(run, "g-cam-cam"), "cam=160,168") -- clamped: the view starts at the map's left edge
	run:press("right"):steps(90):release("right"):steps(120)
	t.near(s.hero.x, 194, 1e-6)
	t.near(s.camera.x, 194, 0.01)
	t.eq(hud(run, "g-cam-follow"), "follow=locked")
	t.eq(hud(run, "g-cam-moved"), "moved=yes")
	t.eq(hud(run, "g-cam-scrolled"), "scrolled=yes")
	run:tap("zoom"):steps(1)
	t.eq(s.camera.zoom, 2)
	t.eq(hud(run, "g-cam-zoom"), "zoom=2")
	local world = layerItems(run, "world")
	t.eq(world[1][1], "transform")
	t.eq(world[1][2][1], 2)
end)

t.test("camera: walls stop the hero (moveAndCollide against the map)", function()
	local run = open("g_camera")
	run:press("up"):steps(80)
	-- cell (6, 6) is a wall: the 10 px hitbox rests against it at y = 7 * 16 + 5
	t.near(run:scene().hero.y, 117, 1e-3)
	t.eq(run:scene().hero.x, 104)
end)

t.test("input: pressed/held/released per action and the pointer", function()
	local run = open("g_input")
	run:steps(1)
	run:tap("action"):steps(1):tap("action"):steps(1)
	t.eq(hud(run, "g-in-action"), "action p=2 h=0 r=2")
	run:press("left"):steps(5)
	t.eq(hud(run, "g-in-left"), "left p=1 h=1 r=0")
	t.eq(run:scene().caps.left.rect.fill, "#e8b04a")
	run:release("left"):steps(1)
	t.eq(hud(run, "g-in-left"), "left p=1 h=0 r=1")
	run:pointer(100, 50, true):steps(1)
	t.eq(hud(run, "g-in-fire"), "fire p=1 h=1 r=0")
	t.eq(hud(run, "g-in-ptr"), "ptr=100,50")
	t.eq(#run:scene().dots, 1)
	run:pointer(100, 50, false):steps(1)
	t.eq(hud(run, "g-in-fire"), "fire p=1 h=0 r=1")
	run:tap("x"):steps(1)
	t.eq(hud(run, "g-in-fire"), "fire p=2 h=0 r=2")
end)

t.test("collision: the probe stops flush at the east wall and takes the coin; shapes bounce and overlap", function()
	local run = open("g_collide")
	run:steps(1)
	run:press("right"):steps(200):release("right"):steps(1)
	local s = run:scene()
	t.near(s.probe.x, 298, 1e-3)
	t.eq(hud(run, "g-col-probe"), "probe x=298 wall=yes")
	t.eq(hud(run, "g-col-coins"), "coins=1/1")
	t.eq(hud(run, "g-col-bounced"), "bounced=yes")
	t.truthy(s.pairs >= 1, "the still box and circle overlap")
	for _, m in s.movers do
		local x, y = m.x, m.y
		t.truthy(x > 16 and x < 304 and y > 16 and y < 160, "movers stay inside the arena")
	end
end)

t.test("assets: the loading scene preloads the manifest one per step, then shows what loaded", function()
	local run = open("g_assets")
	local ok, n = run:stepUntil(function(r: any): boolean
		local sc = r:scene()
		return sc ~= nil and sc.name == "g_assets_done"
	end, 30)
	t.truthy(ok, "reached g_assets_done")
	t.truthy(n >= 7, "one asset per step")
	t.eq(hud(run, "g-as-progress"), "progress=7/7")
	t.eq(hud(run, "g-as-cached"), "cached=7")
	t.eq(hud(run, "g-as-sounds"), "sounds=click,jingle,laser")
	t.eq(hud(run, "g-as-atlases"), "atlases=chars,dungeon,tiles")
	t.eq(hud(run, "g-as-maps"), "maps=sample (32x20 tiles)")
	t.eq(hud(run, "g-as-images"), "images=4 dungeon=203x186")
end)

t.test("scenes: title -> level (push/pop pause) -> over -> title, with enter/exit counts", function()
	local run = open("g_scenes")
	run:steps(1)
	t.eq(hud(run, "g-sc-title"), "title in=1 out=0")
	t.eq(hud(run, "g-sc-stack"), "stack=title")
	run:tap("ok"):steps(1)
	t.eq(run:scene().name, "g_level")
	t.eq(hud(run, "g-sc-title"), "title in=1 out=1")
	t.eq(hud(run, "g-sc-level"), "level in=1 out=0")
	run:tap("pause"):steps(1)
	t.eq(run:scene().name, "g_pause")
	t.eq(hud(run, "g-sc-stack"), "stack=level>pause")
	local banner = hud(run, "g-sc-banner")
	run:steps(5)
	t.eq(hud(run, "g-sc-banner"), banner, "the level does not step under the pause")
	run:tap("pause"):steps(1)
	t.eq(hud(run, "g-sc-pause"), "pause in=1 out=1")
	t.eq(hud(run, "g-sc-stack"), "stack=level")
	run:tap("action"):steps(1)
	t.eq(run:scene().name, "g_over")
	t.eq(hud(run, "g-sc-over"), "over in=1 out=0")
	t.eq(hud(run, "g-sc-level"), "level in=1 out=1")
	t.truthy(run:scene().score > 0, "the level's score reached game over")
	run:tap("ok"):steps(1)
	t.eq(hud(run, "g-sc-title"), "title in=2 out=1")
	t.eq(hud(run, "g-sc-over"), "over in=1 out=1")
	t.eq(hud(run, "g-sc-stack"), "stack=title")
end)

t.test("tilemaps: the converted sample map, its layers, solid cells and toggles", function()
	local run = open("g_tilemap")
	run:steps(1)
	t.eq(hud(run, "g-tm-size"), "map=32x20 solid=340")
	t.eq(hud(run, "g-tm-layers"), "layers=Dungeon,Objects,Carts")
	t.eq(hud(run, "g-tm-probe1"), "cell 13,9 id=58 solid=yes")
	t.eq(hud(run, "g-tm-probe2"), "cell 6,10 id=49 solid=no")
	t.eq(hud(run, "g-tm-shown"), "objects=on carts=on solid=off")
	t.truthy(drawsImage(layerItems(run, "bg"), "dungeon"), "tiles draw the dungeon sheet")
	run:pointer(104, 168):steps(1)
	t.eq(hud(run, "g-tm-pointer"), "pointer cell 6,10 id=49 solid=no")
	run:tap("objects"):tap("solid"):steps(1)
	t.eq(hud(run, "g-tm-shown"), "objects=off carts=on solid=on")
	local overlay = 0
	for _, item in layerItems(run, "fg") do
		if item[1] == "rect" and item.fill == "#ff303060" then
			overlay += 1
		end
	end
	t.eq(overlay, 340)
	run:press("right"):steps(30):release("right")
	t.near(run:scene().camera.x, 220, 1e-6)
end)

t.test("tweens: eased values at a known step, endpoints, timers and the sequence", function()
	local run = open("g_tweens")
	run:steps(61) -- the tweens start in enter: step 60 is half way (60 of 120 ticks)
	local s = run:scene()
	t.near(s.boxes[1].x, 197, 1e-9) -- linear: 104 + 186 * 0.5
	t.near(s.boxes[2].x, 243.5, 1e-9) -- outQuad: 104 + 186 * 0.75
	t.eq(hud(run, "g-tw-1"), "linear x=197")
	t.eq(hud(run, "g-tw-done"), "done=0/6")
	t.eq(hud(run, "g-tw-timer"), "timer=2/4")
	run:steps(60)
	for _, box in s.boxes do
		t.near(box.x, 290, 1e-9)
	end
	t.eq(hud(run, "g-tw-done"), "done=6/6")
	t.eq(hud(run, "g-tw-timer"), "timer=4/4")
	t.eq(hud(run, "g-tw-after"), "after 2.5s=no")
	run:steps(30)
	t.eq(hud(run, "g-tw-after"), "after 2.5s=yes")
	t.eq(hud(run, "g-tw-seq"), "sequence=done")
	t.near(s.seqBox.x, 104, 1e-9)
	run:tap("action")
	t.eq(hud(run, "g-tw-done"), "done=0/6")
	t.eq(hud(run, "g-tw-timer"), "timer=0/4")
end)

-- The HUD node `key` itself (for value, sel, on fields), or nil.
local function findNode(list: { any }, key: string): any
	for _, n in list do
		if n.key == key then
			return n
		end
		if type(n.children) == "table" then
			local found = findNode(n.children, key)
			if found ~= nil then
				return found
			end
		end
	end
	return nil
end

local function node(run: any, key: string): any
	return findNode(run:frame().hud, key)
end

-- The `line` of every audio message drained since the last call.
local function audioLines(run: any): { string }
	local out = {}
	for _, msg in run:drain() do
		if msg.kind == "audio" then
			table.insert(out, msg.line)
		end
	end
	return out
end

t.test("audio: Space and X send play lines (load first), M music, volume; helper replies show", function()
	local run = open("g_audio")
	run:steps(1)
	audioLines(run)
	run:tap("action"):steps(1)
	local lines = audioLines(run)
	t.eq(lines[1], "load click sounds/click.ogg")
	t.truthy(string.find(lines[2], "^play click") ~= nil, lines[2])
	t.eq(run.game.audio:played("click"), 1)
	t.eq(hud(run, "g-au-plays"), "clicks=1 lasers=0")
	run:receive({ kind = "helper", line = "loaded click 4410" }):steps(1)
	t.eq(hud(run, "g-au-helper1"), "helper: loaded click 4410")
	run:tap("fire"):steps(1)
	t.eq(audioLines(run), { "load laser sounds/laser.ogg", "play laser vol=0.8 pan=-0.8" })
	run:tap("m"):steps(1)
	t.eq(hud(run, "g-au-music"), "music=jingle")
	t.eq(audioLines(run), { "load jingle sounds/jingle.ogg", "music jingle loop=0" })
	run:tap("down"):steps(1)
	t.eq(hud(run, "g-au-volume"), "master=0.9")
	t.eq(audioLines(run), { "volume master 0.9" })
end)

t.test("HUD and menus: menu selection, toggle, slider, button and the hearts bar", function()
	local run = open("g_hud")
	run:steps(1)
	t.eq(node(run, "g-hud-menu").sel, "heal")
	t.eq(node(run, "g-hud-hp").value, 5)
	run:tap("down"):steps(1)
	t.eq(node(run, "g-hud-menu").sel, "crt")
	run:tap("ok"):steps(1)
	t.eq(hud(run, "g-hud-state"), "crt=off volume=0.6 heals=0")
	t.eq(node(run, "g-hud-menu/crt").on, false)
	run:tap("down"):tap("right"):steps(1)
	t.eq(hud(run, "g-hud-state"), "crt=off volume=0.7 heals=0")
	run:tap("action"):tap("action"):tap("action"):steps(1)
	t.eq(node(run, "g-hud-hp").value, 3.5)
	t.eq(node(run, "g-hud-coins").text, "x3")
	run:input({ type = "hud", key = "g-hud-menu/heal", action = "click" }):steps(2)
	t.eq(node(run, "g-hud-hp").value, 5)
	t.eq(hud(run, "g-hud-state"), "crt=off volume=0.7 heals=1")
end)

t.test("particles: a burst of 40 sparks lives 0.75 s; two emitters keep running; a click bursts coins", function()
	local run = open("g_particles")
	run:steps(30)
	run:tap("action")
	t.eq(hud(run, "g-pt-sparks"), "sparks=40")
	run:steps(44)
	t.eq(hud(run, "g-pt-sparks"), "sparks=40")
	run:steps(1)
	t.eq(hud(run, "g-pt-sparks"), "sparks=0")
	t.eq(hud(run, "g-pt-emitters"), "emitters=2")
	t.truthy(run:scene().particles:count("flame") > 0, "the torch burns")
	run:pointer(200, 60, true):steps(1):pointer(200, 60, false):steps(1)
	t.eq(run:scene().particles:count("coin"), 8)
	t.eq(hud(run, "g-pt-bursts"), "bursts=2")
end)

t.test("save: presses persist through the host; L loads them back (round trip ok)", function()
	local run = open("g_save")
	local host = plunge.saveHost(run)
	run:steps(2)
	t.eq(hud(run, "g-sv-ready"), "ready=yes")
	run:tap("action"):tap("action"):tap("action"):steps(40)
	t.eq(hud(run, "g-sv-presses"), "presses=3")
	t.eq(host.store.gallery.presses, 3)
	run:drain()
	run:tap("l")
	-- the memory host answers the save feature's own loads; answer the page's load as the Tern host does
	local asked = false
	for _, msg in run:drain() do
		if msg.kind == "load" and msg.slot == "gallery" then
			asked = true
		end
	end
	t.truthy(asked, "L sent a load")
	run:receive({ kind = "loaded", slot = "gallery", data = table.clone(host.store.gallery) }):steps(1)
	t.eq(hud(run, "g-sv-stored"), "stored=3")
	t.eq(hud(run, "g-sv-trip"), "round trip=ok")
	-- a new game with the same store starts from the saved count
	local again = open("g_save")
	plunge.saveHost(again, host.store)
	again:steps(2)
	t.eq(hud(again, "g-sv-presses"), "presses=3")
end)

t.test("replay: records 180 steps, replays them with every checkpoint equal; a dropped key diverges", function()
	local run = open("g_replay")
	local ok = run:stepUntil(function(r: any): boolean
		local sc = r:scene()
		return sc ~= nil and sc.result ~= "-"
	end, 400)
	t.truthy(ok, "the replay finished")
	t.eq(hud(run, "g-rp-verify"), "verify=ok")
	t.eq(hud(run, "g-rp-steps"), "replayed=180/180")
	run:tap("detach")
	ok = run:stepUntil(function(r: any): boolean
		local sc = r:scene()
		return sc ~= nil and sc.result ~= "-"
	end, 400)
	t.truthy(ok, "the tampered replay finished")
	t.eq(hud(run, "g-rp-verify"), "verify=diverged at step 60")
end)

t.test("agent play: the board state hash is plunge.hash of the plain board after the same presses", function()
	local run = open("g_agents")
	run:steps(1)
	for _, k in { "right", "right", "down", "right", "down", "down" } do
		run:tap(k):steps(1)
	end
	local board = { x = 3, y = 3, moves = 6, gems = 2, taken = { "2,0", "3,2" } }
	t.eq(run:snapshot().state.board, board)
	t.eq(hud(run, "g-ag-hash"), `hash={plunge.hash(board)}`)
	t.eq(hud(run, "g-ag-hash"), "hash=3403fa81c423859d") -- the value tests/16-agents.txt expects
	t.eq(hud(run, "g-ag-gems"), "gems=2/5")
end)

t.test("debug: F1 overlay with hitbox outlines, F3 pause, F4 one step", function()
	local run = open("g_debug")
	run:steps(10)
	run:press("F1")
	t.eq(hud(run, "g-db-overlay"), "overlay=on hitboxes=on")
	t.truthy(#layerItems(run, "debug-overlay") >= 7, "outlines for six shapes and the hero")
	run:release("F1"):press("F3")
	t.truthy(run.game.paused, "F3 paused")
	t.eq(run.game:advance(500), 0)
	local before = run:scene().stepsRun
	run:release("F3"):press("F4")
	t.eq(run:scene().stepsRun, before + 1)
	t.eq(hud(run, "g-db-paused"), "paused=yes single steps=1")
	run:release("F4"):press("F3")
	t.truthy(not run.game.paused, "F3 resumed")
	run:release("F3"):press("F1")
	t.eq(#layerItems(run, "debug-overlay"), 0)
end)

t.test("post effects: the CRT preset is the frame filter; C removes it; Space pulses a blur", function()
	local run = open("g_post")
	run:steps(1)
	t.eq(run:frame().filter, "retro(1px 12 .3) crt(.25 .3 .3)")
	t.eq(hud(run, "g-pf-filter"), "filter=retro(1px 12 .3) crt(.25 .3 .3)")
	run:tap("c"):steps(1)
	t.eq(run:frame().filter, nil)
	t.eq(hud(run, "g-pf-filter"), "filter=none")
	run:tap("action")
	t.truthy(string.find(run:frame().filter or "", "^blur%(") ~= nil, tostring(run:frame().filter))
	run:steps(30)
	t.eq(run:frame().filter, nil, "the pulse ended")
	t.eq(hud(run, "g-pf-crt"), "crt=off pulses=1")
end)

t.test("anim states: run while held, dance locks until its animation ends, then idle by itself", function()
	local run = open("g_animstates")
	run:steps(1)
	t.eq(run:scene().hero.stateName, "idle")
	run:press("right"):steps(5)
	t.eq(run:scene().hero.stateName, "run")
	t.eq(run:scene().hero.sprite.anim, "run")
	run:release("right"):steps(1)
	t.eq(run:scene().hero.stateName, "idle")
	run:tap("fire"):press("left"):steps(30)
	local hero = run:scene().hero
	t.eq(hero.stateName, "dance", "locked: run requests are refused")
	local ok = run:stepUntil(function(): boolean
		return hero.stateName ~= "dance"
	end, 60)
	t.truthy(ok, "the dance ended")
	run:release("left"):steps(2)
	t.eq(hero.stateName, "idle")
	t.eq(hud(run, "g-st-entered"), "entered idle=3 run=2 jump=0 dance=1")
	run:tap("action")
	t.eq(hero.stateName, "jump")
	ok = run:stepUntil(function(): boolean
		return hero.stateName == "idle"
	end, 120)
	t.truthy(ok, "landed back in idle")
end)

t.test("physics: crates fall, bounce and settle; the hero jumps and lands", function()
	local run = open("g_physics")
	run:steps(240)
	t.eq(hud(run, "g-ph-crates"), "crates grounded=5/5")
	t.eq(hud(run, "g-ph-hero"), "hero grounded=yes jumps=0")
	local hero = run:scene().hero
	local y = hero.y
	t.near(y, 150, 0.02) -- resting on the floor (top at 160, body 20 tall)
	run:press("action"):steps(10)
	t.truthy(hero.y < y - 20, "in the air")
	t.eq(hud(run, "g-ph-hero"), "hero grounded=no jumps=1")
	run:release("action")
	local ok = run:stepUntil(function(): boolean
		return hero.body.grounded
	end, 120)
	t.truthy(ok, "landed")
	t.near(hero.y, y, 0.02)
end)

t.test("pathfinding: the spread search finds the same path as findNow; the bat walks it to the goal", function()
	local run = open("g_paths")
	run:steps(1)
	local s = run:scene()
	t.eq(s.req.status, "pending")
	local ok = run:stepUntil(function(): boolean
		return s.req.status == "found"
	end, 20)
	t.truthy(ok, "found within a few steps")
	local ref = s.paths:findNow(8 + 16, 9 * 16 + 8, 28 * 16 + 8, 7 * 16 + 8, { diagonal = true })
	t.eq(s.req.path, ref.path)
	for i, p in ref.path do
		t.eq({ s.dots[i].x, s.dots[i].y }, { p.x, p.y }, "the dots mark the path")
	end
	t.eq(s.req.cost, ref.cost)
	t.eq(hud(run, "g-pa-path"), `points={#ref.path} cost={math.floor(ref.cost * 100 + 0.5) / 100}`)
	ok = run:stepUntil(function(): boolean
		return s.arrived
	end, 900)
	t.truthy(ok, "arrived")
	t.near(s.bat.x, 28 * 16 + 8, 1e-6)
	t.near(s.bat.y, 7 * 16 + 8, 1e-6)
	run:tap("action")
	t.eq(hud(run, "g-pa-arrived"), "arrived=no arrivals=1")
end)

t.test("lighting: torch, wisp and three lamps are drawn into the light layer; Space puts the torch out", function()
	local run = open("g_lighting")
	run:steps(5)
	t.eq(hud(run, "g-li-drawn"), "lights drawn=5")
	local items = layerItems(run, "light")
	t.truthy(#items >= 1, "the darkness is drawn")
	run:tap("action"):steps(1)
	t.eq(hud(run, "g-li-drawn"), "lights drawn=4")
	t.eq(hud(run, "g-li-torch"), "torch=off ambient=0.9")
end)

t.test("2.5D planes: floor bands and billboards are drawn; turning changes the angle", function()
	local run = open("g_planes")
	run:steps(1)
	t.eq(hud(run, "g-pl-bands"), "floor bands=45")
	t.eq(hud(run, "g-pl-bb"), "billboards=5 culled=0")
	t.truthy(#layerItems(run, "strips") > 0, "the strip is drawn")
	run:press("right"):steps(30):release("right"):steps(1)
	t.eq(hud(run, "g-pl-cam"), `angle={math.floor(math.deg(1.5 * 30 / 60) + 0.5)}deg turned=yes`)
end)

t.test("gamepad: pad buttons and the stick drive the same actions; connections and last device", function()
	local run = open("g_gamepad")
	run:steps(1)
	local pads = 0
	for _, line in audioLines(run) do
		if line == "pads on" then
			pads += 1
		end
	end
	t.eq(pads, 1, "binding the first pad button asks the helper for pads")
	run:receive({ kind = "helper", line = "pad 0 connected Test Pad" }):steps(1)
	t.eq(hud(run, "g-gp-pad"), "pad 0=Test Pad connected")
	run:receive({ kind = "pad", pad = 0, button = "a", down = true }):steps(1)
	run:receive({ kind = "pad", pad = 0, button = "a", down = false }):steps(1)
	run:receive({ kind = "pad", pad = 0, button = "b", down = true }):steps(1)
	run:receive({ kind = "pad", pad = 0, button = "b", down = false }):steps(1)
	t.eq(hud(run, "g-gp-presses"), "action=1 fire=1")
	t.eq(hud(run, "g-gp-buttons"), "pad A=yes B=yes")
	local x = run:scene().dot.x
	run:receive({ kind = "pad", pad = 0, axis = "lx", value = 0.9 }):steps(10)
	t.truthy(run:scene().dot.x > x + 10, "the stick moves the dot")
	t.eq(hud(run, "g-gp-stick"), "stick moved=yes")
	t.eq(hud(run, "g-gp-device"), "last device=pad")
	run:tap("action"):steps(1)
	t.eq(hud(run, "g-gp-presses"), "action=2 fire=1")
	t.eq(hud(run, "g-gp-device"), "last device=keyboard")
	-- a second visit restarts the helper's controller script
	run:tap("Escape"):steps(1):tap("o"):steps(1)
	t.eq(audioLines(run), { "pads off", "pads on" })
end)

t.test("hot reload: R restores the game from its own snapshot; counter, entities and ticks survive", function()
	local run = open("g_reload")
	run:steps(5)
	run:tap("action"):tap("action"):steps(3)
	local ticks = run:scene().ticks
	t.eq(hud(run, "g-hr-counter"), "counter=2")
	run:press("r")
	t.eq(hud(run, "g-hr-reloads"), "in place=1 restored=1")
	t.eq(hud(run, "g-hr-counter"), "counter=2")
	t.eq(hud(run, "g-hr-gems"), "gems attached=4")
	t.eq(run:scene().ticks, ticks)
	run:release("r"):tap("action"):steps(1)
	t.eq(hud(run, "g-hr-counter"), "counter=3")
	-- the same into a fresh game (what the Tern adapter does after a code reload)
	local fresh = open("g_reload")
	fresh.game:restore(run:snapshot())
	t.eq(hud(fresh, "g-hr-counter"), "counter=3")
	t.eq(hud(fresh, "g-hr-reloads"), "in place=1 restored=2")
end)

t.test("every page survives a hot reload (game:restore into a fresh game) and keeps running", function()
	for _, page in gallery.PAGES do
		local run = open(page.scene)
		run:steps(30)
		local fresh = open(page.scene)
		fresh.game:restore(run:snapshot())
		fresh:steps(30)
		local f = fresh:frame()
		t.truthy(fresh:scene() ~= nil, page.title)
		t.truthy(table.find(page.scenes or { page.scene }, fresh:scene().name) ~= nil, page.title)
		t.truthy(#f.layers > 0, page.title)
	end
end)

t.test("map pages load their map again after a hot reload and keep their state", function()
	for _, name in { "g_camera", "g_lighting", "g_paths", "g_collide", "g_physics" } do
		local run = open(name)
		run:steps(20)
		local fresh = open(name)
		fresh.game:restore(run:snapshot())
		fresh:steps(1)
		local tiles = 0
		for _, item in layerItems(fresh, "bg") do
			tiles += if item[1] == "transform" then #item[3] else 1
		end
		t.truthy(tiles > 100, `{name}: the map draws again ({tiles} items)`)
		t.eq(fresh:scene().ticks, 21, name)
	end
	-- the camera page keeps walking where it was
	local run = open("g_camera")
	run:press("right"):steps(30)
	local x = run:scene().hero.x
	local fresh = open("g_camera")
	fresh.game:restore(run:snapshot())
	fresh:steps(10)
	t.near(fresh:scene().hero.x, x + 10, 1e-6)
end)

-- Canvas items per frame layer, children of clips and transforms included.
local function itemCounts(run: any): { [string]: number }
	local function count(items: { any }): number
		local n = 0
		for _, item in items do
			n += 1
			local inner = if item[1] == "transform" then item[3] elseif item[1] == "clip" then item[6] else nil
			if type(inner) == "table" then
				n += count(inner)
			end
		end
		return n
	end
	local out = {}
	for _, layer in run:frame().layers do
		out[layer.name] = count(layer.items)
	end
	return out
end

t.test("pages that keep their state through a hot reload draw the same frame afterwards", function()
	for _, name in { "g_loop", "g_tree", "g_sprites", "g_camera", "g_input", "g_collide", "g_scenes", "g_tilemap",
		"g_particles", "g_save", "g_agents", "g_debug", "g_post", "g_paths", "g_lighting", "g_gamepad", "g_reload",
		"g_hud", "g_animstates", "g_planes", "g_physics" } do
		local run = open(name)
		run:steps(40):tap("solid"):steps(5)
		local fresh = open(name)
		fresh.game:restore(run:snapshot())
		run:steps(3)
		fresh:steps(3)
		t.eq(itemCounts(fresh), itemCounts(run), name)
		if name ~= "g_reload" then -- that page counts its restores
			t.eq(fresh:snapshot().state, run:snapshot().state, name)
		end
	end
end)

t.test("anim states and the HUD menu keep working after a hot reload", function()
	local run = open("g_animstates")
	run:steps(2):tap("fire"):steps(10)
	local fresh = open("g_animstates")
	fresh.game:restore(run:snapshot())
	local hero = fresh:scene().hero
	t.eq(hero.stateName, "dance")
	t.truthy(fresh:stepUntil(function(): boolean
		return hero.stateName == "idle"
	end, 90), "the locked dance still ends by itself")
	t.eq(hud(fresh, "g-st-entered"), "entered idle=2 run=0 jump=0 dance=1")
	local menu = open("g_hud")
	menu:steps(1):tap("down"):steps(1)
	local again = open("g_hud")
	again.game:restore(menu:snapshot())
	again:steps(1)
	t.eq(node(again, "g-hud-menu").sel, "crt")
	again:tap("ok"):steps(1)
	t.eq(hud(again, "g-hud-state"), "crt=off volume=0.6 heals=0")
end)

t.done()
