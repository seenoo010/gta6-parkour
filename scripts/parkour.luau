--!nonstrict
-- Parkour 1.2.1 by seenoo, for GTA VI (game build 1.0.2.1) under VISE. Story mode only.
-- One file: scripts\parkour.luau. Delete it to remove the mod. MIT licence, see LICENSE.txt.
-- Made with the help of Claude (Anthropic).
-- Moves, all on the game's own jump button:
--   Long jump   jump while sprinting.
--   Climb       keep jump held near any edge: a wall, a roof, a balcony, an air conditioner. High ones are run up first.
--   Wall step   jump again in the air beside a wall: a foot on it, and on ahead, faster. (Or run along it: a switch on the page.)
--   Wall kick   keep jump held in the air at a wall with no edge in reach. Three at most before landing.
--   Flips       on the spot: hold R2 / RT (or Alt), press jump. Stick back (S): a backflip. At a run: a flip through the air, on ahead, and over a gap from roof to roof. Hands empty, not while fighting.
--   Roll        when you land out of a move or a fall, still moving. Falls up to 8 m do no harm then.
-- On / off: hold R1 / RB and d-pad down, or Ctrl+Shift+J, or VISE menu > Extensions & Custom Menus > Parkour.
-- The animations are the game's own (gameplay@traversal@generic). Angles are radians in this game.

local JUMP = 0xD9D0E1C0 -- INPUT_JUMP
local PUNCH = { 0x07CE1E61, 0xB2F377E8 } -- attack, melee: the same button as the flip
local trigger = { on = false, fight = false }
local SOLID = 17 -- walls and ground, objects
local BODY = 19 -- and vehicles: for whoever is carried without collision, or he ends up inside a car
local kinds = SOLID
local MAX_KICKS = 3
local GRAVITY = 9.8
local FENCE_MORE = 0.7 -- metres more for something thin, a fence or a garden wall: there the feet find a hold
local ARM = 0.45 -- metres between you and the wall you climb
local ZERO = "0x0"

local function num(key: string, default: number, lo: number, hi: number): number
	return math.clamp(tonumber(vise.storage.get(key) or "") or default, lo, hi)
end
local cfg = {
	on = vise.storage.get("on") ~= "0",
	long = vise.storage.get("long") ~= "0",
	climb = vise.storage.get("climb") ~= "0",
	kick = vise.storage.get("kick") ~= "0",
	run = vise.storage.get("run") ~= "0", -- a foot on the wall beside you, and on ahead
	along = vise.storage.get("along") == "1", -- run along it instead
	roll = vise.storage.get("roll") ~= "0",
	tricks = vise.storage.get("tricks") ~= "0", -- flips on the spot
	flip = vise.storage.get("flip") == "1", -- a front flip in the long jump
	style = num("style10", 1, 1, 3), -- which landing
	oldroll = vise.storage.get("oldroll") == "1", -- the roll of 1.2.0 and before
	up = num("up13", 1, 1, 4), -- which way up a wall
	details = vise.storage.get("details") == "1", -- every move into vise.log, for a bug report
	quick = vise.storage.get("quick") ~= "0", -- up a wall in one go, a foot on it; fences are climbed hand over hand as before
	jump = num("jump2", 1.7, 1.0, 2.5), -- long jump, times the running speed
	reach = num("reach14", 2.7, 1.0, 6.0), -- metres from your chest up to the edge: 2.7 is a wall of 3.7 m

}
local function keep(key: string, v: any)
	vise.storage.set(key, if type(v) == "boolean" then (if v then "1" else "0") else tostring(v))
end

local logged = 0
local function log(text: string, always: boolean?)
	if (cfg.details or always) and logged < 700 then
		logged += 1
		vise.log("[parkour] " .. text)
	end
end

local missing = {}
local function N(name: string, sig: string, ...: any): (any, any, any)
	local ok, a, b, c = pcall(vise.native.call, name, sig, ...)
	if ok then return a, b, c end
	if not missing[name] then
		missing[name] = true
		vise.log("[parkour] " .. name .. ": " .. tostring(a))
	end
	return nil, nil, nil
end

local function finite(...: any): boolean
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if type(v) ~= "number" or v ~= v or math.abs(v) > 1e6 then return false end
	end
	return true
end

-- What a line hits first: x, y, z and the way that surface faces. nil: nothing.
local step = 0 -- the game hands points back with 8 or 4 bytes between the numbers; found with the first hit
local b_hit, b_at, b_way, b_what = buffer.create(64), buffer.create(64), buffer.create(64), buffer.create(64)
local function ray(me: any, ax: number, ay: number, az: number, bx: number, by: number, bz: number, mask: number?): any
	local lx, ly, lz = bx - ax, by - ay, bz - az
	local len = math.sqrt(lx * lx + ly * ly + lz * lz)
	if not finite(len) or len < 0.01 then return nil end
	local id = N("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE", "v3,v3,i32,h,i32->i32", ax, ay, az, bx, by, bz, mask or kinds, me, 7)
	if type(id) ~= "number" or id == 0 then return nil end
	for _, b in { b_hit, b_at, b_way, b_what } do buffer.fill(b, 0, 0) end
	local status = N("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->u32", id, b_hit, b_at, b_way, b_what, false)
	if status ~= 2 or buffer.readu8(b_hit, 0) == 0 then return nil end
	for _, s in { 8, 4 } do
		if step == 0 or step == s then
			local x, y, z = buffer.readf32(b_at, 0), buffer.readf32(b_at, s), buffer.readf32(b_at, s * 2)
			local nx, ny, nz = buffer.readf32(b_way, 0), buffer.readf32(b_way, s), buffer.readf32(b_way, s * 2)
			if finite(x, y, z, nx, ny, nz) then
				local px, py, pz = x - ax, y - ay, z - az
				local along = (px * lx + py * ly + pz * lz) / len
				local off = math.sqrt(math.max(0, px * px + py * py + pz * pz - along * along))
				local size = math.sqrt(nx * nx + ny * ny + nz * nz)
				if along > -0.05 and along < len + 0.05 and off < 0.1 and math.abs(size - 1) < 0.1 then
					if step == 0 then
						step = s
						log("rays work, step " .. s)
					end
					return { x = x, y = y, z = z, nx = nx, ny = ny, nz = nz, d = along }
				end
			end
		end
	end
	return { blind = true } -- it hit something but will not say where
end

-- You -----------------------------------------------------------------------------------------------------------------
local placed: any = nil -- where we have put somebody in this very frame: the game does it a little later
local function position(me: any): (number?, number, number)
	if placed ~= nil and placed[1] == me then return placed[2], placed[3], placed[4] end
	local x, y, z = N("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, true)
	if finite(x, y, z) then return x, y, z end
	return nil, 0, 0
end
local moving: any = nil -- the speed of somebody who is carried by coordinates: the game itself says 0 then
local function velocity(me: any): (number, number, number)
	if moving ~= nil then return moving[1], moving[2], moving[3] end
	local x, y, z = N("ENTITY::GET_ENTITY_VELOCITY", "h,i32->v3", me, -1)
	if finite(x, y, z) then return x, y, z end
	return 0, 0, 0
end
local function push(me: any, x: number, y: number, z: number)
	if finite(x, y, z) then N("ENTITY::SET_ENTITY_VELOCITY", "h,v3->", me, x, y, z) end
end
local function in_air(me: any): boolean return N("ENTITY::IS_ENTITY_IN_AIR", "h->b", me) == true end
local function game_climbs(me: any): boolean
	return N("PED::IS_PED_CLIMBING", "h->b", me) == true or N("PED::IS_PED_VAULTING", "h->b", me) == true
end
local function free(me: any): boolean -- nothing else has hold of you
	if N("PED::IS_PED_ON_FOOT", "h->b", me) ~= true then return false end
	if N("ENTITY::IS_ENTITY_DEAD", "h->b", me) ~= false then return false end
	if N("PED::IS_PED_RAGDOLL", "h->b", me) == true then return false end
	if N("PED::IS_PED_SWIMMING", "h->b", me) == true then return false end
	if N("ENTITY::IS_ENTITY_ATTACHED", "h->b", me) == true then return false end
	local chute = N("PED::GET_PED_PARACHUTE_STATE", "h->i32", me)
	if type(chute) == "number" and chute > 0 then return false end
	return not game_climbs(me)
end

-- While a move lasts a wall does not knock you over. A long fall still does.
-- A release the game did not hear would leave you stuck, so it is said again: four times in the first second,
-- then once a second for eight more. A new hold ends that.
local owed: { [string]: any } = {}
local function owe(what: string, me: any, again: () -> ()) owed[what] = { me = me, again = again, left = 12, t = 0.25 } end
local steady: any = nil
local function hold_steady(me: any)
	if steady == nil then
		steady = me
		owed.ragdoll = nil
		N("PED::SET_PED_CAN_RAGDOLL", "h,b->", me, false)
	end
end
local function let_go()
	if steady ~= nil then
		local me = steady
		steady = nil
		local function again() N("PED::SET_PED_CAN_RAGDOLL", "h,b->", me, true) end
		if vise.native.handle_valid(me) then again() end
		owe("ragdoll", me, again)
	end
end

-- Animations ----------------------------------------------------------------------------------------------------------
local T = "gameplay@traversal@generic@"
local LADDER = T .. "ladders@default@vertical@normal@"
local CATCH = { T .. "ledge_grab@wall@normal@stand@run@chest", "enter_fwd_lf_med" } -- hands on the edge, and up
-- Up a wall. fast: speed at the start, in m/s; it wears off like a leap. game: the pull over the edge is the game's own.
-- The game's own climb over a tall iron fence, 3.667 s long. Measured on 2026-12-29, times in the clip:
--   0.55 to 1.0 the leap to it, 1.2 to 2.2 hand over hand with the feet on it (0.95 m/s), 2.35 to 3.5 over the top.
-- The hands are 0.4 m in front of the chest. The middle goes round and round until the top is there.
local FENCE, FENCE_T = T .. "climb_over@grab@normal@stand@safety_a@enter@idle@315", 3.667
local F_LEAP = { FENCE, "enter_fwd_0", from = 0.5 / FENCE_T, rate = 1.15 }
local F_CLIMB = { FENCE, "enter_fwd_0", from = 1.2 / FENCE_T, rate = 1.2, quiet = true }
local F_OVER = { FENCE, "enter_fwd_0", from = 2.35 / FENCE_T, rate = 1.15 }
local F_TOP = { { 2.35, -0.30 }, { 2.6, -0.10 }, { 2.8, 0.05 }, { 3.0, 0.55 }, { 3.2, 0.75 }, { 3.5, 1.02 } } -- the chest above the top, by the time in the clip
-- The game's own run up a wall of 2 m and of 2.6 m, measured on 2026-12-30. rise: the chest above the edge, by the time in
-- the clip, from the moment the hands are on it. on: how far of the way onto the roof is done.
local UPW = T .. "climb_up@wall@normal@stand@high_a@enter@run@"
local RUN_LOW = { clip = UPW .. "200", name = "enter_fwd_rf_0", long = 2.267, from = 0.69, stop = 2.02, rate = 1.5,
	rise = { { 0.69, -0.74 }, { 0.78, -0.33 }, { 0.89, 0.11 }, { 1.02, 0.56 }, { 1.15, 0.88 }, { 1.28, 1.0 } },
	on = { { 1.28, 0 }, { 1.41, 0.05 }, { 1.55, 0.22 }, { 1.73, 0.51 }, { 1.93, 0.85 }, { 2.02, 1 } } }
local RUN_HIGH = { clip = UPW .. "260", name = "enter_fwd_lf_0", long = 2.9, from = 1.16, stop = 2.2, rate = 1.5, tail = 1.41,
	rise = { { 1.16, -1.19 }, { 1.29, -0.52 }, { 1.47, -0.10 }, { 1.62, 0.23 }, { 1.74, 0.52 }, { 1.89, 0.74 }, { 2.0, 0.84 }, { 2.18, 0.99 }, { 2.2, 1.0 } },
	on = { { 2.2, 0 }, { 2.3, 0 } } }
local function along(list: any, at: number): number
	if at <= list[1][1] then return list[1][2] end
	for i = 2, #list do
		local a, b = list[i - 1], list[i]
		if at < b[1] then return a[2] + (b[2] - a[2]) * (at - a[1]) / (b[1] - a[1]) end
	end
	return list[#list][2]
end
local function run_part(r: any, at: number, blend: number): any return { r.clip, r.name, from = at / r.long, rate = r.rate, blend = blend } end
local UPS = {
	{ FENCE, "enter_fwd_0", from = F_LEAP.from, rate = F_LEAP.rate, arm = 0.4, fast = 1.14, fence = true },
	-- The game's crawl on hands and feet, turned a quarter up: measured, all four are then on the wall, 0.88 m in front of
	-- you, and step by turns. It goes 2.6 m/s, so that is the speed up.
	{ "gameplay@locomotion@female_type@ghost@crawl@walk", "move", fast = 2.6, arm = 0.88, loop = true, lean = math.pi / 2 },
	{ T .. "ledge_grab@wall@normal@stand@run@overhead", "low_approach_lf", fast = 6.5, arm = 0.8, game = true, over = CATCH }, -- a leap, both arms out to the edge
	{ T .. "climb_up@wall@normal@stand@high_a@enter@idle@260", "enter_fwd_0", fast = 3.2 }, -- one clip from the ground to the top
}
local SPRINT = { "gameplay@locomotion@male_generic@normal@standing@sprint@stance_neutral", "move" }
-- The only clips here that turn you over are the tricks of a dive (measured): the turn itself is from 1.35 to 2.15 s.
local DOWN = { T .. "land@normal@stand@sprint@high", "move", from = 0.1, rate = 1.3, blend = 0.06 } -- the legs give, hands to the ground
-- The turn itself, slowed where the clip whips round and where it springs up (its own pace: 180 degrees in 0.18 s, from the
-- back to standing in 0.1 s). at: where in the clip, in seconds.
local TRICK = T .. "jump@swim@normal@climb_over@safety_a@trick@front_flip@medium"
local function turn_part(at: number, rate: number, blend: number): any
	return { TRICK, "jump", from = at / 3.167, rate = rate, blend = blend, at = at }
end
-- How high the chest is above the ground in it, so that neck, back, hips and feet touch down in turn (measured, flesh added).
local TURN_H = { { 1.16, 0.62 }, { 1.3, 0.48 }, { 1.44, 0.36 }, { 1.5, 0.30 }, { 1.58, 0.25 }, { 1.67, 0.17 }, { 1.78, 0.22 }, { 1.85, 0.44 }, { 1.92, 0.68 }, { 2.0, 0.88 }, { 2.09, 1.0 } }
-- A foot on the wall beside you (measured, ref/measure8_step.txt): the knee is up at 0.5 s, the foot down at 0.69, the leg
-- stretched behind at 0.93; the sprint jump has the same legs at 0.54. [1] wall on the left, [2] on the right.
local STEP_RATE = 1.5
local STEP_ON, STEP_OFF = 0.14, 0.3 -- seconds after the start: foot on the wall, foot off
local STEPS = {
	{ T .. "climb_up@wall@normal@stand@step_up_l_a@enter@run@25_75@75", "enter_near", from = 0.48 / 1.167, rate = STEP_RATE, blend = 0.12 },
	{ T .. "climb_up@wall@normal@stand@step_up_r_a@enter@run@25_75@75", "enter_near", from = 0.48 / 1.167, rate = STEP_RATE, blend = 0.12 },
}
local STEP_AIR = {
	{ T .. "jump@ground@normal@stand@sprint@flat@casual@long@var_a", "jump_lf_mid", from = 0.5 / 3.167, rate = 0.9, blend = 0.14 },
	{ T .. "jump@ground@normal@stand@sprint@flat@casual@long@var_a", "jump_rf_mid", from = 0.5 / 3.167, rate = 0.9, blend = 0.14 },
}
local FLIP = { T .. "jump@swim@normal@climb_over@safety_a@trick@front_flip@medium", "jump", from = 1.25 / 3.167, rate = 1.5 }
-- A long way down. Up to 5 m the roll takes it all, from there on it costs health, and from 8 m on you do not run on.
local Fall: any = { heavy = 0, wait = 0,
	AIR = T .. "fall@ground@normal@feet_first" }
local ROLLS = { -- the last number: seconds until you have your legs back
	{ FLIP[1], FLIP[2], 0.62, over = true, parts = { -- clip, seconds, how high the chest is at its lowest
		{ DOWN, 0.17, 0.92 }, { turn_part(1.16, 1.15, 0.16), 0.66 / 1.15, 0.4 }, { { DOWN[1], DOWN[2], from = 0.5 / 2.1, rate = 1.2, blend = 0.4 }, 0.56, 0.97 } } }, -- like the landing roll of the older games
	{ T .. "land@normal@stand@sprint@very_high", "move", 1.7 }, -- low, hands on the ground
	{ T .. "land@normal@stand@sprint@high", "move", 1.5 }, -- the same, up again sooner
}
local SOFT = { DOWN[1], DOWN[2], 0.8, from = 0.1, rate = 1.3, blend = 0.14 } -- knees and hands take it, where there is no room to roll
-- Flips from standing: the game's own low dive tricks. How far the body has turned is read from the bones, so you come down
-- when you are upright again, whoever it is and however fast the clip goes.
local TRICK = T .. "jump@swim@normal@stand@trick@"
local FRONT, BACK, TRICK_LONG = TRICK .. "front_flip@walk@low", TRICK .. "back_flip@walk@low", 2.667
local function fetch()
	for _, a in { UPS[1], UPS[2], UPS[3], UPS[4], UPS[4].over, { RUN_LOW.clip }, { RUN_HIGH.clip }, CATCH, SPRINT, ROLLS[1], ROLLS[2], ROLLS[3], { Fall.CHUTE.clip }, { FRONT }, { BACK }, { Fall.AIR }, { Fall.LAND }, { Fall.LEAP.clip }, { T .. "climb_up@wall@normal@stand@high_a@exit@run" }, { T .. "climb_up@wall@normal@stand@high_a@exit@idle" }, { T .. "jump@swim@normal@climb_over@safety_a@trick@back_flip@medium" }, STEPS[1], STEPS[2], STEP_AIR[1] } do pcall(vise.anim.request_dict, a[1]) end
end
-- In the air the game's own jump goes on and lets no other animation through, so it is ended first. Whether a clip
-- really plays is looked at shortly after, and it is asked for once more if it does not.
local playing: any = nil -- { me, clip, time left, ... }
local deaf = {} -- clips the game says "not playing" about even so: not asked twice again
local function start_clip(p: any): string
	if p.clear then N("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", p.me, false, false) end
	if p.a.from ~= nil then -- the game's own call: only that one can begin in the middle (0x10 where, 0x14 how fast)
		local d, c = vise.joaat(p.a[1]), vise.joaat(p.a[2])
		if N("STREAMING::HAS_ANIM_DICT_LOADED", "u32->b", d) ~= true then
			pcall(vise.anim.request_dict, p.a[1])
			return "not loaded"
		end
		local b = buffer.create(0x200)
		buffer.writeu32(b, 0x08, d)
		buffer.writeu32(b, 0x0C, c)
		buffer.writef32(b, 0x10, p.a.from)
		buffer.writef32(b, 0x14, p.a.rate or 1)
		buffer.writef32(b, 0x18, 1)
		buffer.writef32(b, 0x20, p.a.blend or 0.14)
		buffer.writef32(b, 0x24, 0.28)
		buffer.writei32(b, 0x28, -1)
		buffer.writeu32(b, 0x38, 2)
		buffer.writef32(b, 0x50, 0.25)
		N("TASK::PLAY_ENTITY_SCRIPTED_ANIM", "h,buf->", p.me, b)
		return "asked from the middle"
	end
	if N("STREAMING::HAS_ANIM_DICT_LOADED", "u32->b", vise.joaat(p.a[1])) ~= true then
		pcall(vise.anim.request_dict, p.a[1]) -- a clip asked for now would begin later, when the move is over, and nobody would end it
		return "not loaded"
	end
	local ok, a, b = pcall(vise.anim.play, p.me, p.a[1], p.a[2], { loop = p.loop, rate = 1, blend_in = 0.14, blend_out = 0.28, auto_request = true })
	local said = if type(a) == "table" then a.status or a.error or "table" else a
	return tostring(ok) .. " " .. tostring(said) .. (if b ~= nil then " " .. tostring(b) else "")
end
local function play(me: any, a: any, seconds: number, loop: boolean?, clear: boolean?)
	if playing ~= nil and playing.angles ~= nil then log("the turn, degrees every 0.06 s:" .. playing.angles) end
	playing = { me = me, a = a, t = seconds, loop = loop == true, clear = clear == true, age = 0, tries = 1 }
	playing.said = start_clip(playing)
end
-- A clip that goes on after its move carries you through the air: the game lets nothing fall that plays one. So every stop is
-- looked at for a while, and said again until the game has heard it.
local ended: { any } = {} -- { me, a, t, next, tries }
local function stop_clip(me: any, a: any)
	pcall(vise.anim.stop, me, 0.28)
	N("TASK::STOP_ANIM_TASK", "h,u32,u32,f32->", me, vise.joaat(a[1]), vise.joaat(a[2]), 0.28)
end
local function look_after(me: any, a: any, wait: number)
	table.insert(ended, { me = me, a = a, t = 0, next = wait, tries = 0 })
	if #ended > 6 then table.remove(ended, 1) end
end
local function stop_playing()
	if playing ~= nil then
		local p = playing
		playing = nil
		stop_clip(p.me, p.a)
		look_after(p.me, p.a, 0.4)
	end
end
local function step_ended(dt: number)
	for i = #ended, 1, -1 do
		local e = ended[i]
		e.t += dt
		if e.t > 5 or not vise.native.handle_valid(e.me) then
			table.remove(ended, i)
		elseif e.t >= e.next then
			e.next = e.t + 0.25
			local again = playing ~= nil and playing.a[1] == e.a[1] and playing.a[2] == e.a[2]
			local ok, on = pcall(vise.anim.is_playing, e.me, e.a[1], e.a[2])
			if again then
				table.remove(ended, i)
			elseif ok and on == true then
				e.tries += 1
				log(string.format("a clip went on after its move: stopped again, %d", e.tries), true)
				if e.tries >= 3 and playing == nil and not game_climbs(e.me) then N("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", e.me, false, false) else stop_clip(e.me, e.a) end
			end
		end
	end
end
local function step_playing(dt: number)
	local p = playing
	p.t -= dt
	p.age += dt
	if p.t <= 0 then
		if p.angles ~= nil then log("the turn, degrees every 0.06 s:" .. p.angles) end
		return stop_playing()
	end
	if p.a.watch then
		p.all = (p.all or 0) + dt
		local a = Fall.angle(p.me)
		if a ~= nil and p.all >= (p.note or 0) then
			p.note = p.all + 0.06
			p.angles = (p.angles or "") .. string.format(" %.0f", a)
		end
	end
	if p.age < 0.15 or p.seen then return end
	p.seen = true
	local ok, on = pcall(vise.anim.is_playing, p.me, p.a[1], p.a[2])
	local name = string.match(p.a[1], "generic@(.*)") or p.a[1]
	if not (p.a.quiet and ok and on == true) then log(string.format("clip %s/%s: play said %s, playing %s, try %d", name, p.a[2], p.said, tostring(ok and on), p.tries)) end
	if ok and on ~= true and not deaf[p.a[1]] and not p.a.legs then
		if p.tries == 1 then
			p.tries, p.age, p.seen, p.clear = 2, 0, false, true
			p.said = start_clip(p)
		else
			deaf[p.a[1]] = true
		end
	end
end

-- Held in place on a wall: nothing pushes you, and the clip has you to itself.
local pulled: number? = nil -- seconds the game climbs because we asked for it
local frozen: any = nil
local frozen_t = 0 -- seconds; no move takes longer than HELD_MAX
local HELD_MAX = 9
local function hold_still(me: any)
	if frozen == nil then
		frozen, frozen_t = me, 0
		owed.place = nil
		N("ENTITY::SET_ENTITY_COLLISION", "h,b,b->", me, false, false)
		N("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", me, true)
	end
end
-- Leaning back from upright, in radians (a quarter turn: belly to the wall).
local leaning: any = nil
local turning: any = nil -- { me, to, t }
local function lean(me: any, a: number, x: number, y: number, roll: number?)
	local yaw = math.atan2(-x, y)
	owed.lean = nil
	leaning = if a ~= 0 or (roll or 0) ~= 0 then { me = me, yaw = yaw } else nil
	turning = nil -- this turns you as well
	N("ENTITY::SET_ENTITY_ROTATION", "h,v3,i32,b->", me, a, roll or 0, yaw, 2, true)
end
local function let_move()
	if leaning ~= nil then
		local l = leaning
		leaning = nil
		local function again() N("ENTITY::SET_ENTITY_ROTATION", "h,v3,i32,b->", l.me, 0, 0, l.yaw, 2, true) end
		if vise.native.handle_valid(l.me) then again() end
		local x, y = N("ENTITY::GET_ENTITY_ROTATION", "h,i32->v3", l.me, 2)
		if not (finite(x, y) and math.abs(x) < 0.05 and math.abs(y) < 0.05) then owe("lean", l.me, again) end -- only if it did not take: it would turn you back
	end
	if frozen ~= nil then
		local me = frozen
		frozen = nil
		local function again()
			N("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", me, false)
			N("ENTITY::SET_ENTITY_COLLISION", "h,b,b->", me, true, true)
		end
		if vise.native.handle_valid(me) then again() end
		owe("place", me, again)
	end
end
local function step_owed(dt: number)
	for what, o in owed do
		o.t -= dt
		if o.t <= 0 then
			o.left -= 1
			o.t = if o.left > 8 then 0.25 else 1
			if vise.native.handle_valid(o.me) then o.again() end
			if o.left <= 0 then owed[what] = nil end
		end
	end
end

-- While a climbing animation plays the game ignores a push (seen in the log: stuck four times out of four), so you are
-- moved by place here. The way up and the spot on top were found free before.
local function put(me: any, x: number, y: number, z: number)
	placed = { me, x, y, z }
	N("ENTITY::_SET_ENTITY_COORDS_NO_OFFSET_DEFERRED", "h,v3,b,b,b,f32->", me, x, y, z, true, false, false, 0.0) -- the second one runs a step before the move that is meant for bringing you to a new place: not every frame -- keep the task and its pose: without that every move wipes the clip
	push(me, 0, 0, 0)
end

-- Where a bone is: height above and way out from the chest. nil: the game does not say.
local tags: { [string]: number } = {}
local function bone(me: any, name: string): (number?, number, number)
	local tag = tags[name]
	if tag == nil then
		tag = vise.joaat(name)
		if tag >= 2147483648 then tag -= 4294967296 end
		tags[name] = tag
	end
	local x, y, z = N("PED::GET_PED_BONE_COORDS", "h,i32,v3->v3", me, tag, 0, 0, 0)
	if finite(x, y, z) and (x ~= 0 or y ~= 0) then return x, y, z end
	return nil, 0, 0
end
-- How far the lowest part of the body is below the chest, flesh included.
local FLESH = { SKEL_Head = 0.14, SKEL_Spine3 = 0.15, SKEL_Pelvis = 0.16, SKEL_L_Hand = 0.05, SKEL_R_Hand = 0.05, SKEL_L_Foot = 0.09, SKEL_R_Foot = 0.09 }
local function lowest(me: any): number?
	local _, _, z = position(me)
	local low: number? = nil
	for name, thick in FLESH do
		local x, _, bz = bone(me, name)
		if x ~= nil and math.abs(bz - z) < 1.6 then low = math.max(low or -2, z - bz + thick) end
	end
	return low
end

-- The moves -----------------------------------------------------------------------------------------------------------
local run: any = nil -- a jump that has just been asked for: the way and the speed of the run
local climb: any = nil
local side: any = nil -- a run along a wall
local hands: any = nil -- watched for the log
local kicks, air_t, ground_t = 0, 0, 0
local fall: any = nil -- since you left the ground: the highest point, your health, and whether a move of ours was in it

-- The game's own jump takes a single push back within a tenth of a second (seen in the log), so a move is flown: its
-- speed is given again every frame, along the curve of a throw, until near the end of it.
local fly: any = nil
local trip: any = nil -- from take-off to landing, for the log
local function ours() if fall ~= nil then fall.ours = true end end
local GATHER = 0.16 -- seconds from the speed you had to the speed of the jump
local function ease(k: number): number k = math.clamp(k, 0, 1) return k * k * (3 - 2 * k) end
-- While a clip plays, or fades out, the game swallows every speed given to the body (measured: each weak wall kick came
-- right after a clip). Then the body is carried by coordinates along the same arc, looking ahead for walls and ground.
local function key_down(k: string): boolean
	local ok, yes = pcall(vise.input.is_down, k)
	return ok and yes == true
end
local function stick(): boolean
	local okx, x = pcall(vise.input.pad_axis, "LX")
	local oky, y = pcall(vise.input.pad_axis, "LY")
	if okx and oky and type(x) == "number" and type(y) == "number" and x * x + y * y > 0.1 then return true end
	return key_down("W") or key_down("A") or key_down("D")
end
local start_runout: any
-- After a move the game would let you go on from standing. It is told that you are running already.
local gait: any = nil
local function end_gait()
	if gait ~= nil then
		local me = gait.me
		gait = nil
		if vise.native.handle_valid(me) then N("PED::_CLEAR_PED_MIN_MOVE_BLEND_RATIO", "h->", me) end
	end
end
local function keep_pace(me: any, v: number)
	gait = { me = me, t = 0, v = v, ratio = if v > 4.6 then 3 else 2, said = {}, next = 0 }
	N("PED::FORCE_PED_MOTION_STATE", "h,u32,b,i32,b->b", me, vise.joaat(if v > 4.6 then "motionstate_sprint" else "motionstate_run"), false, 0, false)
	N("PED::SET_PED_MIN_MOVE_BLEND_RATIO", "h,f32->", me, gait.ratio)
end
local runout: any = nil -- { me, x, y, v, t }: on at a run after a flip
local function with_cars(f: any, ...: any): any
	kinds = BODY
	local a = f(...)
	kinds = SOLID
	return a
end
-- What becomes of the nearest car when we move past it: told in the log, for a fault seen in the game.
local Cars: any = {}
do
local function around(x: number, y: number, z: number, r: number, kind: number): { any } -- 1 people, 2 vehicles
	local out = {}
	local set = N("ITEMSETS::CREATE_ITEMSET", "b->i32", true)
	if type(set) ~= "number" or set == 0 or set == -1 then return out end
	N("ENTITY::_GET_ENTITIES_NEAR_POINT", "v3,f32,i32,i32->i32", x, y, z, r, set, kind)
	local n = N("ITEMSETS::GET_ITEMSET_SIZE", "i32->i32", set)
	if type(n) == "number" then
		for i = 0, math.min(n, 14) - 1 do
			local item = N("ITEMSETS::GET_INDEXED_ITEM_IN_ITEMSET", "i32,i32->i32", i, set)
			if type(item) == "number" and item ~= 0 and item ~= -1 then
				local h = N(if kind == 2 then "MISC::_GET_VEHICLE_FROM_INDEXED_ITEM" else "MISC::_GET_PED_FROM_INDEXED_ITEM", "i32->h", item)
				if h ~= nil and vise.native.handle_valid(h) then table.insert(out, h) end
			end
		end
	end
	N("ITEMSETS::DESTROY_ITEMSET", "i32->", set)
	return out
end
Cars.around = around
end
local function drop_carry()
	if moving ~= nil then
		moving = nil
		let_move()
	end
end
local function carry_on(f: any)
	local x, y, z = position(f.me)
	if x == nil then return end
	f.carry = { x = x, y = y, z = z, t = 0 }
	moving = { f.wx, f.wy, f.z }
	hold_still(f.me)
	if playing == nil and not f.clip then Fall.fly(f, 1, x, y, z) end
end
local reach_for: any
local step_run_up: any
Fall.LAND = T .. "land@normal@stand@sprint@very_low@flat_jump@casual@long@var_a@lf"
function Fall.legs(v: number, touch: boolean): any -- touch: from the moment the foot comes down, else running already
	return { Fall.LAND, "move", from = (if touch then 0.04 else 0.3) / 1.9, rate = math.clamp(v / 6.7, 0.75, 1.15), blend = if touch then 0.13 else 0.2, legs = true }
end
-- A clip shows 0.13 s after it was asked for (measured): it is asked for that much earlier, and heights wait for it.
Fall.LATE = 0.13
Fall.CHUTE = { clip = "gameplay@vehicles@parachute@deployed@default@normal@base", name = "land_roll", long = 2.667, from = 0.04, rate = 1.2, stop = 2.45 }
-- The game's own clip for a wall of 3.25 m: a leap, one hand, the other, hanging, the pull. Times in the clip; rise: the
-- chest above the edge, so that the hand stays on it.
Fall.LEAP = { clip = T .. "climb_up@wall@normal@stand@high_l_a@enter@idle@325", name = "enter_fwd_0", long = 4.5, from = 1.22, stop = 4.2, rate = 1.2, pre = 0.5, leap = true,
	rise = { { 1.22, -0.88 }, { 1.3, -0.87 }, { 1.38, -0.83 }, { 1.48, -0.77 }, { 1.59, -0.71 }, { 1.68, -0.67 }, { 1.83, -0.65 }, { 2.0, -0.62 }, { 2.19, -0.62 }, { 2.34, -0.60 }, { 2.55, -0.53 }, { 2.69, -0.44 }, { 2.87, -0.30 }, { 3.07, -0.11 }, { 3.2, 0.13 }, { 3.28, 0.28 }, { 3.39, 0.48 }, { 3.48, 0.74 }, { 3.55, 0.93 }, { 3.67, 1.0 }, { 4.2, 1.0 } },
	on = { { 3.57, 0 }, { 3.67, 0.1 }, { 3.73, 0.3 }, { 3.79, 0.46 }, { 3.89, 0.68 }, { 3.98, 0.84 }, { 4.1, 0.94 }, { 4.2, 1 } } }
function Fall.clip(down: number): any
	return { Fall.AIR, if down > 12 then "fall_extreme" elseif down > 7 then "fall_intense" else "fall_casual", from = 0.06, rate = 1, blend = 0.25 }
end
function Fall.hurt(me: any, drop: number)
	if drop <= 5 then return end
	local now, most = N("ENTITY::GET_ENTITY_HEALTH", "h->i32", me), N("ENTITY::GET_ENTITY_MAX_HEALTH", "h,b->i32", me, false)
	if type(now) ~= "number" or type(most) ~= "number" or now <= 0 or most <= 0 then return end
	local base = if most > 5000 then most - 200 else 0
	local span = if most > 5000 then 200 elseif most == 200 and now <= 100 then 100 else most
	local part = math.clamp((drop - 5) / 10, 0, 1) ^ 1.2 -- 8 m: a quarter, 10 m: two fifths, 15 m: all of it
	local left = math.floor(now - part * span)
	if drop < 13 then left = math.max(left, math.min(now, base + math.floor(span * 0.06))) end -- it does not kill below that
	left = if left <= base then 0 else left
	N("ENTITY::SET_ENTITY_HEALTH", "h,i32,u64,u64->", me, left, "0x0", "0x0")
	log(string.format("a fall of %.1f m: health %d -> %d of %d", drop, now, left, most))
	return left
end
-- hit, and the way it faces. The game may answer a frame or two later: ask every frame.
function Fall.fly(f: any, foot: number, x: number, y: number, z: number)
	local time, down = Fall.time(f.me, x, y, z, f.x, f.y, math.max(f.z - GRAVITY * f.t, -20))
	local a = STEP_AIR[foot]
	play(f.me, { a[1], a[2], from = a.from, rate = math.clamp(0.65 / time, 0.55, 1.1), blend = a.blend }, math.min(time + 0.1, 1.3))
	f.clip, f.lands, f.down, f.max = true, time < 2.4, down, f.t + time + 0.5
end
-- A high edge. The game has its own leap and climb for walls up to 3.25 m, but it takes them from the ground only and
-- refused every time in the air (seen in a player's recording): so it is asked first, with your feet still on the ground.
-- If it does not want to, the same kind of move is played at once, and nobody ever stands in the air.
Fall.ASK, Fall.OWN = 0.13, 2.75
-- A higher wall: a foot on it, a push, and only then the hands. STEP: metres from the chest to the edge. The game's own run up
-- a wall of 2.6 m has that step (ref/measure7_runclimb.txt): the foot is on the wall 0.08 m under the chest at 1.1 s, the
-- leg is stretched with the foot 0.7 m under it at 1.25 s, both hands up.
Fall.STEP = 3.5
Fall.noes = {}
Fall.SHOVE, Fall.NEAR = 0.5, 0.09 -- metres: how far the leg pushes you up, how much nearer to the wall you are for it
function Fall.refuses(x: number, y: number, top: number, ix: number, iy: number): boolean
	for _, w in Fall.noes do
		local dx, dy = x - w.x, y - w.y
		if math.abs(top - w.top) < 0.1 and ix * w.ix + iy * w.iy > 0.97 and math.abs(dx * w.ix + dy * w.iy) < 0.3 and dx * dx + dy * dy < 9 then return true end
	end
	return false
end
function Fall.sole(me: any, x: number, y: number, z: number, fx: number, fy: number): any -- a wall for the foot, straight ahead
	local first: any = nil
	for _, up in { 0.1, 0.45 } do
		local w = ray(me, x, y, z + up, x + fx * 1.35, y + fy * 1.35, z + up)
		if w == nil or w.blind or math.abs(w.nz) > 0.3 or w.nx * fx + w.ny * fy > -0.5 then return nil end
		first = first or w
	end
	return first
end
local function glide(a: number, b: number, va: number, vb: number, time: number, t: number): number -- from a to b, with the speed it has at both ends
	local k = math.clamp(t / time, 0, 1)
	local k2, k3 = k * k, k * k * k
	return (2 * k3 - 3 * k2 + 1) * a + (k3 - 2 * k2 + k) * time * va + (3 * k2 - 2 * k3) * b + (k3 - k2) * time * vb
end
function Fall.tread(c: any): boolean -- is there a wall step to make?
	local up = c.top + Fall.LEAP.rise[1][2] - c.z
	if up <= 1.35 or not cfg.quick or Fall.sole(c.me, c.gx, c.gy, c.z, c.ix, c.iy) == nil then return false end
	local gain, first = if c.jumped then 0.24 else 0.43, if c.jumped then 0.18 else 0.25
	local left = up - gain - Fall.SHOVE
	if left < 0.1 then return false end
	local _, _, vz = velocity(c.me)
	local off = math.sqrt(2 * GRAVITY * left) -- just enough to come to rest with the hands on the edge
	local push_time = math.clamp(2 * Fall.SHOVE / (1.8 + off), 0.15, 0.3)
	local rate = 0.21 / push_time
	local far = math.sqrt((c.gx + c.ix * Fall.NEAR - c.x) ^ 2 + (c.gy + c.iy * Fall.NEAR - c.y) ^ 2)
	c.tread = { t = 0, first = first, last = push_time, off = off, left = left, x = c.x, y = c.y, z = c.z, z1 = c.z + gain, z2 = c.z + gain + Fall.SHOVE, gx = c.gx + c.ix * Fall.NEAR, gy = c.gy + c.iy * Fall.NEAR,
		vz = if c.jumped then math.clamp(vz, -1, 3.5) else 0.9, far = far, came = math.min(c.came or 0, 2.6 * far / first) }
	play(c.me, { RUN_HIGH.clip, RUN_HIGH.name, from = (1.1 - rate * math.max(0.03, first - Fall.LATE)) / RUN_HIGH.long, rate = rate, blend = 0.12 }, 4, false, c.jumped == true)
	if playing ~= nil and playing.said == "not loaded" then c.tread = nil return false end
	return true
end
function Fall.treading(c: any, dt: number)
	local o = c.tread
	o.t += dt
	local k = if o.far > 0.01 then glide(0, o.far, o.came, 0, o.first, o.t) / o.far else 1
	c.x, c.y = o.x + (o.gx - o.x) * k, o.y + (o.gy - o.y) * k
	c.z = if o.t < o.first then glide(o.z, o.z1, o.vz, 1.8, o.first, o.t) else glide(o.z1, o.z2, 1.8, o.off, o.last, o.t - o.first)
	local on = o.t - o.first
	if on > 0 and on < o.last then -- does the foot stay where it is? for the log
		local fx, fy, fz = bone(c.me, "SKEL_R_Foot")
		if fx ~= nil then
			o.low, o.high = math.min(o.low or fz, fz), math.max(o.high or fz, fz)
			o.feet = (o.feet or "") .. string.format(" %.2f", fz - o.z)
			o.gap = (o.gx - fx) * c.ix + (c.gy - fy) * c.iy
		end
	end
	if on >= o.last then
		log(string.format("wall step up: %.2f m above the ground you left, %.1f m/s off it, %.2f m more to the edge; the foot slid %.2f m, %.2f m ahead of the chest; its height:%s",
			o.z1 - o.z, o.off, o.left, (o.high or 0) - (o.low or 0), -(o.gap or 0), o.feet or ""))
		c.tread, c.t = nil, on - o.last
		c.x, c.y, c.z = o.gx, o.gy, o.z2
		local time = 2 * o.left / o.off
		local rate = math.max(0.25, 0.106 / time)
		play(c.me, { Fall.LEAP.clip, Fall.LEAP.name, from = (1.376 - rate * time) / Fall.LEAP.long, rate = rate, blend = math.min(0.2, time * 0.5) }, 9)
		c.run = { r = Fall.LEAP, reach = time, at = Fall.LEAP.from, hx = c.ix, hy = c.iy, x0 = o.gx, y0 = o.gy, z0 = o.z2, came = c.came, trod = true }
		return step_run_up(c, 0)
	end
	put(c.me, c.x, c.y, c.z)
end
function Fall.leap(c: any)
	local x, y, z = position(c.me)
	c.x, c.y, c.z = x or c.x, y, z
	c.t = 0
	c.jumped = in_air(c.me) -- only the game's own jump has to be ended for a clip; ended without need, the body snaps into it
	hold_still(c.me)
	local room = c.d + 0.1 -- how far onto the top there is room for the body: what is behind the edge may be a wall again
	for _, up in { 0.4, 1, 1.6 } do for _, side in { 0, 0.25, -0.25 } do
		local sx, sy, h = c.gx - c.iy * side, c.gy + c.ix * side, c.top + up
		local w = ray(c.me, sx, sy, h, sx + c.ix * (c.d + 0.5), sy + c.iy * (c.d + 0.5), h)
		if w ~= nil then room = math.min(room, if w.blind then 0 else w.d - 0.3) end
	end end
	local r = Fall.LEAP
	c.d = math.min(c.d, math.max(0.36, room - 0.1))
	if Fall.tread(c) then return end
	do
		local up = math.max(0.05, c.top + r.rise[1][2] - c.z)
		local reach = math.clamp(math.sqrt(2 * up / GRAVITY) * 1.15, 0.24, 0.8)
		local _, _, vz = velocity(c.me)
		c.run = { r = r, reach = reach, at = r.from, hx = c.hx, hy = c.hy, x0 = c.x, y0 = c.y, z0 = c.z, came = c.came, vz = if c.jumped then math.clamp(vz, 0, 4) else 0.8 }
		play(c.me, { r.clip, r.name, from = (r.from - math.max(0.1, reach - Fall.LATE) * r.pre) / r.long, rate = r.pre, blend = 0.16 }, 9, false, c.jumped == true)
		if playing ~= nil and playing.said == "not loaded" then c.run = nil end
	end
	if c.run == nil then play(c.me, c.way, 6, c.way.loop, true) end
end
-- It took the edge every time from 0.5 m and square to it, and refused from 0.9 and 1.2 m (log, 2026-12-31).
function Fall.ask(c: any, dt: number)
	c.nat += dt
	if game_climbs(c.me) then
		log(string.format("climb: the game's own leap and climb, after %.2f s, asked %d times", c.nat, c.asks or 0))
		pulled = 0
		climb = nil
		return
	end
	local air = in_air(c.me)
	if c.sent == nil and not air then
		local x, y = position(c.me)
		local fx, fy = N("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", c.me)
		local dx, dy = c.gx - (x or c.gx), c.gy - y
		if x == nil then dy = 0 end
		local d = math.sqrt(dx * dx + dy * dy)
		if c.nat < 0.45 and (d > 0.15 or finite(fx, fy) and fx * c.ix + fy * c.iy < 0.96) then
			if d > 0.02 then
				local v = math.min(4, d * 12)
				push(c.me, dx / d * v, dy / d * v, 0)
			end
			return
		end
		c.sent, c.asks = 0, (c.asks or 0) + 1
		N("TASK::TASK_CLIMB", "h,b->", c.me, true)
		return
	end
	c.sent = (c.sent or 0) + dt
	if c.sent < Fall.ASK and not (air and c.asks == nil) then return end
	c.nat = nil
	local no = Fall.noes -- a wall it does not take: not asked there again
	table.insert(no, { x = c.gx, y = c.gy, top = c.top, ix = c.ix, iy = c.iy })
	if #no > 16 then table.remove(no, 1) end
	log("climb: the game does not want this one, our leap then")
	Fall.leap(c)
end
function Fall.look(me: any, x: number, y: number, z: number, ux: number, uy: number, far: number): any
	local w = Fall.wide
	if w == nil or w.me ~= me then w = { me = me } Fall.wide = w end
	w.slant = nil
	local function answer(): (boolean, any)
		for _, b in { b_hit, b_at, b_way, b_what } do buffer.fill(b, 0, 0) end
		local status = N("SHAPETEST::GET_SHAPE_TEST_RESULT", "i32,buf,buf,buf,buf,b->u32", w.id, b_hit, b_at, b_way, b_what, false)
		if status == 1 then return false end
		w.id = nil
		if status ~= 2 or buffer.readu8(b_hit, 0) == 0 or step == 0 then return true, nil end
		local hx, hy = buffer.readf32(b_at, 0), buffer.readf32(b_at, step)
		local nx, ny, nz = buffer.readf32(b_way, 0), buffer.readf32(b_way, step), buffer.readf32(b_way, step * 2)
		if not finite(hx, hy, nx, ny, nz) or math.abs(nz) > 0.6 then return true, nil end
		return true, { d = (hx - x) * ux + (hy - y) * uy, nx = nx, ny = ny }
	end
	local got: any = nil
	if w.id ~= nil then
		local ready, hit = answer()
		if ready then got = hit end
	end
	if w.id == nil then
		local id = N("SHAPETEST::START_SHAPE_TEST_SWEPT_SPHERE", "v3,v3,f32,i32,h,i32->i32", x, y, z, x + ux * far, y + uy * far, z, 0.27, BODY, me, 7)
		if type(id) == "number" and id ~= 0 then w.id = id end
	end
	if got ~= nil and got.nx * ux + got.ny * uy < -0.4 then return got end -- head on, not along it
	if got ~= nil and got.nx * ux + got.ny * uy < -0.03 and got.d < far then w.slant = got end
	return nil
end
-- The body is the game's own from here on: limp, with its own blow and its own sound of it. The scream comes on the way.
function Fall.ragdoll(me: any, ms: number): any
	let_go()
	N("PED::SET_PED_CAN_RAGDOLL", "h,b->", me, true)
	local b = buffer.create(128)
	buffer.writeu32(b, 0, 0x1D381118) -- the one the game's scripts use for falls
	buffer.writei32(b, 4, ms)
	buffer.writei32(b, 8, ms + 1000)
	return N("PED::_REQUEST_RAGDOLL_FOR_PED", "h,buf->b", me, b)
end
function Fall.cry(me: any, names: { string }, pain: number)
	for _, name in names do
		local tag = vise.joaat(name)
		if N("AUDIO::DOES_CONTEXT_EXIST_FOR_THIS_PED", "h,u32,b->b", me, tag, false) == true then
			local b = buffer.create(0x60)
			buffer.writeu32(b, 0x10, tag)
			buffer.writeu32(b, 0x18, 0xFFFFFFFF)
			buffer.writeu32(b, 0x1C, vise.joaat("SPEECH_PARAMS_FORCE_SHOUTED"))
			buffer.writeu32(b, 0x24, 4)
			buffer.writeu32(b, 0x28, 2)
			buffer.writeu32(b, 0x40, 2)
			buffer.writeu8(b, 0x44, 1)
			buffer.writeu8(b, 0x46, 1)
			log("voice " .. name .. ": " .. tostring(N("AUDIO::PLAY_PED_AMBIENT_SPEECH_NATIVE", "h,buf->b", me, b)))
			return
		end
	end
	N("AUDIO::PLAY_PAIN", "h,i32,f32,b,b->", me, pain, 0, false, false)
	log("voice: pain " .. pain)
end
function Fall.limp(me: any, vx: number, vy: number, vz: number, top: number, time: number)
	fly, trip, fall, runout = nil, nil, nil, nil
	stop_playing()
	drop_carry()
	let_move()
	N("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", me, false, false)
	local ok = Fall.ragdoll(me, math.floor(time * 1000 + 2200))
	push(me, vx, vy, vz)
	Fall.body = { me = me, vx = vx, vy = vy, vz = vz, top = top, t = 0, fast = vz, health = N("ENTITY::GET_ENTITY_HEALTH", "h->i32", me) }
	Fall.heavy = time + 1.5
	if time > 0.25 then Fall.cry(me, { "HIGH_FALL", "HIGH_FALL_NEW", "SCREAM_FALL", "FALL_SCREAM", "SCREAM_TERROR", "SCREAM_PANIC", "SCREAM_SCARED", "SCREAM" }, 8) end
	log(string.format("limp from here: %.1f m/s on, %.1f down, ground in %.2f s, ragdoll %s", math.sqrt(vx * vx + vy * vy), -vz, time, tostring(ok)))
end
function Fall.step(dt: number)
	local o = Fall.body
	if o == nil then return end
	o.t += dt
	if not vise.native.handle_valid(o.me) then Fall.body = nil return end
	local _, _, z = position(o.me)
	local _, _, vz = velocity(o.me)
	if o.hit == nil then
		if o.t < 0.14 then -- the ragdoll begins a few frames later: until then the speed is kept
			o.vz -= GRAVITY * dt
			push(o.me, o.vx, o.vy, o.vz)
			return
		end
		o.fast = math.min(o.fast, vz)
		if (o.fast < -4 and vz > o.fast * 0.4) or o.t > 6 then
			o.hit, o.z = o.t, z
			Fall.cry(o.me, { "PAIN_HIGH", "PAIN_HEAVY", "PAIN_LARGE", "GENERIC_PAIN" }, 6)
		end
		return
	end
	if o.t - o.hit < 0.3 then return end
	Fall.body = nil
	local drop = o.top - o.z
	local now = N("ENTITY::GET_ENTITY_HEALTH", "h->i32", o.me)
	log(string.format("hit the ground at %.1f m/s, %.1f m down, ragdoll %s, the game took %s", -o.fast, drop, tostring(N("PED::IS_PED_RAGDOLL", "h->b", o.me)), tostring((o.health or 0) - (now or 0))))
	if type(now) == "number" and type(o.health) == "number" and now >= o.health - 2 then Fall.hurt(o.me, drop) end -- the game did not
end
-- Into a wall in a flip: it knocks you down, by the game's own ragdoll.
function Fall.crash(me: any, nx: number, ny: number, speed: number, vz: number)
	fly, trip, fall, runout = nil, nil, nil, nil
	stop_playing()
	drop_carry()
	let_move() -- from a flip along the ground as well
	N("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", me, false, false)
	local ms = math.floor(math.clamp(900 + speed * 170, 1200, 2600))
	local ok = Fall.ragdoll(me, ms)
	push(me, nx * math.min(2.2, 0.8 + speed * 0.18), ny * math.min(2.2, 0.8 + speed * 0.18), math.min(vz, 0.5))
	Fall.heavy = ms / 1000
	Fall.cry(me, { "PAIN_MEDIUM", "PAIN_HIGH", "GENERIC_PAIN" }, 6)
	if speed > 4 then Fall.blow(me, math.clamp((speed - 3) * 0.022, 0.03, 0.14)) end
	log(string.format("into the wall at %.1f m/s: down for %.1f s, ragdoll %s", speed, ms / 1000, tostring(ok)))
end
function Fall.blow(me: any, part: number) -- never deadly
	local now, most = N("ENTITY::GET_ENTITY_HEALTH", "h->i32", me), N("ENTITY::GET_ENTITY_MAX_HEALTH", "h,b->i32", me, false)
	if type(now) ~= "number" or type(most) ~= "number" or now <= 12 then return end
	local span = if most > 5000 then 200 elseif most == 200 and now <= 100 then 100 else most
	N("ENTITY::SET_ENTITY_HEALTH", "h,i32,u64,u64->", me, math.max(10, math.floor(now - part * span)), "0x0", "0x0")
end
-- The turn as it is in the clips: front 40 degrees at 1.0 s, 110 at 1.16, 226 at 1.44, 316 at 1.8, upright at 2.0; back upright
-- at 0.92, 281 at 1.21, 200 at 1.46, 102 at 1.69, upright at 2.0. Even by itself, so it is only stretched to the time there is.
function Fall.turn(back: boolean, whole: number): any
	local from, to, long = if back then 0.9 else 1.0, if back then 1.98 else 2.03, if back then 2.7 else 3.167
	return { T .. "jump@swim@normal@climb_over@safety_a@trick@" .. (if back then "back_flip@medium" else "front_flip@medium"), "jump",
		from = from / long, rate = math.clamp((to - from) / math.max(0.2, whole - Fall.LATE), 0.8, 2.2), blend = 0.16, watch = true }
end
local function flight_time(me: any, x: number, y: number, z: number, vx: number, vy: number, vz: number): (number, number)
	local time, down = 2.4, 0
	local px, py, pz = x, y, z
	for i = 1, 48 do
		local s = i * 0.05
		local nx, ny, nz = x + vx * s, y + vy * s, z + vz * s - 0.5 * GRAVITY * s * s
		if nz < pz then
			local g = ray(me, nx, ny, pz + 0.2, nx, ny, nz - 1)
			if g ~= nil then
				time = s
				down = if g.blind then 0 else z - (g.z + 1)
				break
			end
		end
		px, py, pz = nx, ny, nz
	end
	return time, down
end
Fall.time = flight_time
local function step_carry(dt: number)
	local f = fly
	local c = f.carry
	c.t += dt
	local k = ease(f.t / f.soft)
	local vx, vy, vz = f.wx + (f.x - f.wx) * k, f.wy + (f.y - f.wy) * k, f.z - GRAVITY * f.t
	local flat = math.sqrt(vx * vx + vy * vy)
	local held, stuck, bump = false, false, nil :: any
	local ox, oy = vx, vy
	if flat > 1 and f.clip then
		local w = Fall.look(f.me, c.x, c.y, c.z, vx / flat, vy / flat, flat * 0.12 + 0.35)
		if w ~= nil and w.d < flat * dt * 2 + 0.45 then bump, stuck = w, true end
		local side = Fall.wide.slant
		if w == nil and side ~= nil then
			local l = math.sqrt(side.nx * side.nx + side.ny * side.ny)
			local nx, ny = side.nx / l, side.ny / l
			local into = vx * nx + vy * ny
			if into < 0 then
				vx, vy = vx - nx * into, vy - ny * into
				local to = f.x * nx + f.y * ny
				if to < 0 then f.x, f.y = f.x - nx * to, f.y - ny * to end
				to = f.wx * nx + f.wy * ny
				if to < 0 then f.wx, f.wy = f.wx - nx * to, f.wy - ny * to end
				ox, oy, flat = vx, vy, math.sqrt(vx * vx + vy * vy)
				if not f.along then
					f.along = true
					log("a fence or a wall at an angle: along it")
				end
			end
		end
	end
	if flat > 0.1 then
		local ux, uy = vx / flat, vy / flat
		local far = flat * dt + 0.4
		for _, up in { 0.6, 0, -0.7 } do
			local w = ray(f.me, c.x, c.y, c.z + up, c.x + ux * far, c.y + uy * far, c.z + up)
			if w ~= nil then
				local g = if up < 0 and vz < 1 then ray(f.me, c.x + ux * 0.55, c.y + uy * 0.55, c.z + 0.5, c.x + ux * 0.55, c.y + uy * 0.55, c.z - 1) else nil
				if g ~= nil and not g.blind and g.nz > 0.7 and g.z + 1 - c.z < 0.5 then -- a foot short of the top: up onto it
					c.z = math.max(c.z, g.z + 1)
					break
				end
				if up >= 0 then bump = w end
				vx, vy = 0, 0
				held = up > 0.5 or held
				stuck = true
				break
			end
		end
	end
	-- a wall with an edge in reach: hands on it and up, by itself. In a flip only once you are over.
	if cfg.climb and c.t > 0.12 and (not f.flip or f.turned or f.next == nil and f.lands ~= true) then
		c.reach = (c.reach or 0) - dt
		local ahead = stuck
		if not ahead and c.reach <= 0 and (f.x ~= 0 or f.y ~= 0) then
			local l = math.sqrt(f.x * f.x + f.y * f.y)
			ahead = ray(f.me, c.x, c.y, c.z, c.x + f.x / l * 1.1, c.y + f.y / l * 1.1, c.z) ~= nil
		end
		if ahead and c.reach <= 0 then
			c.reach = 0.12
			kinds = SOLID
			local got = reach_for(f.me)
			kinds = BODY
			if got then
				log("an edge in the flight: taken")
				return
			end
		end
	end
	if bump ~= nil and f.flip then
		local nx, ny = bump.nx, bump.ny
		if nx == nil then nx, ny = -ox / flat, -oy / flat end
		if (ox * nx + oy * ny) / flat < -0.4 then return Fall.crash(f.me, nx, ny, flat, vz) end
	end
	if bump ~= nil and bump.d ~= nil and vx ~= 0 then vx, vy = 0, 0 end -- the wall step at a fence: down in front of it
	if vz > 0 and ray(f.me, c.x, c.y, c.z, c.x, c.y, c.z + 1 + vz * dt) ~= nil then
		f.z -= vz
		vz = 0
	end
	local nx, ny, nz = c.x + vx * dt, c.y + vy * dt, c.z + vz * dt
	local g = if vz <= 0 then ray(f.me, nx, ny, c.z, nx, ny, nz - 1) else nil
	f.top = math.max(f.top or c.z, c.z)
	c.x, c.y, c.z = nx, ny, if g ~= nil and not g.blind then g.z + 1 else nz
	put(f.me, c.x, c.y, c.z)
	moving = { vx, vy, vz }
	if f.clip and c.t >= (c.note or 0) then
		c.note = c.t + 0.2
		c.trace = (c.trace or "") .. string.format(" %.1f/%.1f", math.sqrt(vx * vx + vy * vy), vz)
	end
	if f.roll ~= nil then
		f.roll = if math.abs(f.roll) < 0.02 then 0 else f.roll * math.exp(-9 * dt)
		lean(f.me, 0, f.x, f.y, f.roll)
		if f.roll == 0 then f.roll = nil end
	end
	if f.next ~= nil and playing ~= nil and playing.t <= 0.07 then
		if f.far then
			local top = math.max(f.top or c.z, if fall ~= nil then fall.top else c.z)
			return Fall.limp(f.me, vx, vy, vz, top, math.max(0.3, f.max - 0.5 - f.t))
		end
		play(f.me, f.next, f.next_t)
		f.next, f.turned = nil, true
	end
	if f.lands and not f.far and f.down < 0.8 and flat > 2 and f.max - 0.5 - f.t <= 0.1 and (playing == nil or not playing.a.legs) and stick() then
		play(f.me, Fall.legs(flat, true), 1.2)
		f.next = nil
	end
	local over = playing == nil and f.clip == true -- the clip is over, the fall is not: the game's again
	if over and ray(f.me, c.x, c.y, c.z, c.x, c.y, c.z - 1.8) ~= nil then over = false end -- nearly down: to the ground like this
	if f.lands and f.t < f.max then over = false end -- the ground is known: one arc down to it
	c.over = if over then (c.over or 0) + dt else 0
	over = c.over > 0.32
	c.held = if held then (c.held or 0) + dt else 0
	if c.held > 0.15 and playing == nil and g == nil then -- a high wall: you slide off it, the game's again
		log("carried against a wall: let go")
		drop_carry()
		f.carry, fly = nil, nil
		push(f.me, 0, 0, vz)
		return
	end
	if g == nil and not over and f.t <= f.max then return end
	if c.trace ~= nil then log("the flight, on/up every 0.2 s:" .. c.trace .. (if g ~= nil then ", down" else ", let go in the air")) end
	drop_carry()
	f.carry = nil
	if g ~= nil then
		fly = nil
		local drop = math.max(if fall ~= nil then fall.top else c.z, f.top or c.z) - c.z
		if drop > 7 then return Fall.limp(f.me, vx, vy, vz, c.z + drop, 0) end
		local left = Fall.hurt(f.me, drop)
		if fall ~= nil and left ~= nil then fall.health = left end -- the roll does not give it back
		if cfg.roll and flat > 2.5 and f.flip and fall ~= nil and fall.from - c.z >= 0.9 and ROLLS[cfg.style].over then -- straight into the roll, out of the pose of the flight
			local from = fall
			fall = nil
			if Fall.roll(f.me, vx, vy, flat) then
				log(string.format("roll %d: fell %.1f m, going %.1f m/s", cfg.style, drop, flat))
				return
			end
			fall = from
		end
		if flat < 2 or not start_runout(f.me, vx / flat, vy / flat, math.min(flat, 7), true) then
			stop_playing()
			play(f.me, SOFT, 0.45)
		end
		return
	end
	N("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", f.me, false, false)
	push(f.me, vx, vy, vz)
	f.clip = false
	if f.t > f.max then fly = nil end
end
local function launch(me: any, what: string, vx: number, vy: number, vz: number)
	local wx, wy = velocity(me)
	fly = { me = me, wx = wx, wy = wy, soft = if what == "wall kick" then 0.09 else GATHER, x = vx, y = vy, z = vz, t = 0, slow = 0, max = 1.7 * vz / GRAVITY }
	local x, y, z = position(me)
	trip = { what = what, x = x or 0, y = y, z = z, top = z, t = 0, lost = 0 }
	if playing == nil then
		for _, e in ended do
			if e.t < 0.6 then -- still fading: gone at once, or the jump is swallowed
				N("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", me, false, false)
				break
			end
		end
	end
	push(me, wx, wy, vz)
	ours()
	if fall ~= nil then fall.jump = what == "long jump" or what == "wall step" end
end
local function step_fly(dt: number, air: boolean)
	local f = fly
	f.t += dt
	if f.carry ~= nil then return with_cars(step_carry, dt) end
	if f.t > f.max or game_climbs(f.me) or (not air and f.t > 0.25) then
		fly = nil
		return
	end
	local vx, vy, vz = velocity(f.me)
	local want = f.z - GRAVITY * f.t
	if want > 0 then
		local x, y, z = position(f.me)
		if x ~= nil and ray(f.me, x, y, z, x, y, z + 1.15) ~= nil then -- a roof over you: held against it the game throws you through
			f.z -= want
			want = 0
		end
	end
	if trip ~= nil then trip.lost = math.max(trip.lost, want - vz) end
	f.eaten = if want - vz > 3.8 and f.t < 0.4 then (f.eaten or 0) + 1 else 0
	if f.eaten >= 2 then
		log(string.format("%s: the push was swallowed (%.1f m/s), carried on instead", if trip ~= nil then trip.what else "jump", want - vz))
		carry_on(f)
		return
	end
	local asked = f.x * f.x + f.y * f.y
	f.slow = if f.t > f.soft + 0.06 and vx * f.x + vy * f.y < asked * 0.25 then f.slow + dt else 0
	if f.slow > 0.12 then -- against a wall
		fly = nil
		return
	end
	local k = ease(f.t / f.soft)
	push(f.me, f.wx + (f.x - f.wx) * k, f.wy + (f.y - f.wy) * k, want)
end
local function step_trip(me: any, dt: number, air: boolean)
	local t = trip
	t.t += dt
	local x, y, z = position(me)
	if x == nil then return end
	t.top = math.max(t.top, z)
	if (not air and t.t > 0.3 and fly == nil) or t.t > 6 then
		log(string.format("%s: %.1f m far, %.1f m up, %.1f s; the game pulled %.1f m/s down between frames", t.what,
			math.sqrt((x - t.x) ^ 2 + (y - t.y) ^ 2), t.top - t.z, t.t, t.lost))
		trip = nil
	end
end

-- An edge in front of you, looked for from above: whatever you can stand on counts, a roof as much as an air
-- conditioner. The highest within reach that has a free way up to it and room on top.
local function find_edge(me: any, x: number, y: number, z: number, fx: number, fy: number, low: boolean?): (any, string, number)
	local tall = not low and cfg.quick and UPS[cfg.up].fence == true -- a foot on the wall brings you higher, but not out of a flight
	local most = if tall then math.max(cfg.reach + FENCE_MORE, Fall.STEP) else cfg.reach + FENCE_MORE
	local head = ray(me, x, y, z, x, y, z + most + 1.2)
	local free_up = if head == nil then most + 1.2 elseif head.blind then 0 else head.d
	local function top_at(px: number, py: number, from: number, to: number): any
		local t = ray(me, px, py, from, px, py, to)
		return if t ~= nil and not t.blind and t.nz > 0.7 then t else nil
	end
	local why, seen = "nothing to stand on within reach", -math.huge -- of the highest one looked at, for the log
	local looks, i, more = { 0.45, 0.7, 0.95, 1.2 }, 0, 0
	while i < #looks do -- the nearest one: you do not reach past an air conditioner
		i += 1
		local d = looks[i]
		local px, py = x + fx * d, y + fy * d
		local from = z + math.min(most, free_up) + 0.1
		local best: any = nil
		for _ = 1, 5 do
			if from <= z - 0.05 then break end
			local top = ray(me, px, py, from, px, py, z - 0.1)
			if top == nil or top.blind then break end
			local h = top.z - z
			local good = top.nz > 0.7 and h + 0.9 <= free_up
				and ray(me, x, y, top.z + 0.15, px, py, top.z + 0.15) == nil
				and ray(me, px, py, top.z + 0.1, px, py, top.z + 1.1) == nil
			local no: string? = nil
			local foot, over = false, 0
			if not good and h > 0.4 and h > seen then
				no = if top.nz <= 0.7 then "its top is too steep"
					elseif h + 0.9 > free_up then string.format("you are under something, %.1f m free above your chest", free_up)
					elseif ray(me, x, y, top.z + 0.15, px, py, top.z + 0.15) ~= nil then "something is in the way to it"
					else "no room to stand on it"
				if no == "something is in the way to it" and more < 3 then -- a parapet or a rail in front of the roof, thinner than the steps of the search: its own top is looked at
					local w = ray(me, x, y, top.z + 0.15, px, py, top.z + 0.15)
					if w ~= nil and not w.blind and w.d > 0.25 and w.d + 0.035 < d - 0.02 then
						more += 1
						table.insert(looks, i + 1, w.d + 0.035)
					end
				end
			end
			if good and h > cfg.reach then -- higher only over something thin
				good = h <= cfg.reach + FENCE_MORE and top_at(px + fx * 0.9, py + fy * 0.9, top.z + 0.3, top.z - 0.8) == nil
				if not good and tall and h <= Fall.STEP and Fall.sole(me, x, y, z, fx, fy) ~= nil then good, foot = true, true end
				if not good then no = "too high" end
			end
			if good and h > 0.4 then -- room for two hands
				local function at(w: number): boolean return top_at(px - fy * w, py + fx * w, top.z + 0.2, top.z - 0.2) ~= nil end
				local l, r = at(0.2), at(-0.2)
				if not (l and r) then -- the end of a wall or of a ledge: a little to the side there is room for both
					over = if l and at(0.4) then 0.2 elseif r and at(-0.4) then -0.2 else 0
					local sx, sy = -fy * over, fx * over
					if over == 0 or ray(me, x, y, z, x + sx * 2.2, y + sy * 2.2, z) ~= nil
						or ray(me, x + sx, y + sy, z, x + sx, y + sy, top.z + 0.9) ~= nil
						or ray(me, x + sx, y + sy, top.z + 0.15, px + sx, py + sy, top.z + 0.15) ~= nil
						or ray(me, px + sx, py + sy, top.z + 0.1, px + sx, py + sy, top.z + 1.1) ~= nil then
						good, no = false, "too narrow for two hands"
					end
				end
			end
			if no ~= nil and h > seen then why, seen = string.format("an edge %.1f m above the chest, %.1f m ahead: %s", h, d, no), h end
			if good then
				best = { top = top.z, d = d, foot = foot, over = over }
				break
			end
			from = top.z - 0.25
		end
		if best ~= nil then return best, "", free_up end
	end
	return nil, why, free_up
end

local function wall_at(me: any, x: number, y: number, z: number, dx: number, dy: number, far: number): any
	for _, up in { 0.2, -0.5, 0.6 } do
		local r = ray(me, x, y, z + up, x + dx * far, y + dy * far, z + up)
		if r ~= nil and not r.blind and math.abs(r.nz) < 0.35 then
			local flat = math.sqrt(r.nx * r.nx + r.ny * r.ny)
			r.nx, r.ny = r.nx / flat, r.ny / flat
			return r
		end
	end
	return nil
end
local function facing(me: any): (number?, number)
	local fx, fy = N("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", me)
	if not finite(fx, fy) then return nil, 0 end
	local flat = math.sqrt(fx * fx + fy * fy)
	if flat < 0.01 then return nil, 0 end
	return fx / flat, fy / flat
end
-- Nobody turns in no time: the way to face is a goal, and the body comes round to it within about 0.2 s.
local function face(me: any, x: number, y: number) turning = { me = me, to = math.atan2(-x, y), t = 0 } end
local function step_turning(dt: number)
	local o = turning
	o.t += dt
	local fx, fy = facing(o.me)
	if fx == nil or o.t > 0.45 then turning = nil return end
	local now = math.atan2(-fx, fy)
	local left = (o.to - now + math.pi) % (2 * math.pi) - math.pi
	if math.abs(left) < 0.02 then
		N("ENTITY::SET_ENTITY_HEADING", "h,f32->", o.me, o.to)
		turning = nil
		return
	end
	local turn = math.clamp(left * (1 - math.exp(-16 * dt)), -11 * dt, 11 * dt)
	local h = now + turn
	N("ENTITY::SET_ENTITY_HEADING", "h,f32->", o.me, (h + math.pi) % (2 * math.pi) - math.pi)
end

-- Right under something that sticks out (an air conditioner, a balcony) there is no way up: is there one from a step back?
local STEP_BACK = 0.22 -- seconds
local function step_out(me: any, x: number, y: number, z: number, fx: number, fy: number, free_up: number): boolean
	if free_up >= cfg.reach + FENCE_MORE then return false end -- nothing overhead
	for _, b in { 0.4, 0.65, 0.9, 1.15 } do
		for _, up in { 0.5, 0, -0.6 } do -- the way back is free
			if ray(me, x, y, z + up, x - fx * (b + 0.3), y - fy * (b + 0.3), z + up) ~= nil then return false end
		end
		local e = find_edge(me, x - fx * b, y - fy * b, z, fx, fy)
		if e ~= nil and e.top > z + free_up then -- it is the top of what is over your head
			fly, side = nil, nil
			climb = { me = me, step = "back", t = 0, x = x, y = y, z = z, bx = x - fx * b, by = y - fy * b, ix = fx, iy = fy }
			hold_steady(me)
			face(me, fx, fy)
			hold_still(me)
			log(string.format("climb: under it, %.1f m free above the chest: %.1f m back first", free_up, b))
			return true
		end
	end
	return false
end
local now_t = 0 -- seconds; VISE has no os.clock
local told, told_at = "", -9 -- the last refusal in the log
local function refused(me: any, x: number, y: number, z: number, fx: number, fy: number, why: string)
	if why == told and now_t - told_at < 3 then return end
	local w = ray(me, x, y, z + 0.2, x + fx * 1.4, y + fy * 1.4, z + 0.2)
	if w == nil and why == "nothing to stand on within reach" then return end -- open air: nothing to climb
	told, told_at = why, now_t
	log("no climb: " .. why .. (if w ~= nil and not w.blind then string.format(" (wall %.1f m ahead)", w.d) else ""))
end
local function grab(me: any, again: boolean?): boolean
	if not cfg.climb then return false end
	local x, y, z = position(me)
	local fx, fy = facing(me)
	if x == nil or fx == nil then return false end
	local e, why, free_up = find_edge(me, x, y, z, fx, fy)
	if e == nil then
		if not again and step_out(me, x, y, z, fx, fy, free_up) then return true end
		refused(me, x, y, z, fx, fy, why)
		return false
	end
	drop_carry()
	fly, side = nil, nil
	local rise, d = e.top - z, e.d
	local hx, hy = fx, fy
	local high = rise > 1.2
	local ox, oy = x - fy * (e.over or 0), y + fx * (e.over or 0)
	local gx, gy, near = ox, oy, nil
	if high then -- square to the wall and at arm's length from it, if the edge is still there from that spot
		for _, at in { e.top - 0.12, z + 0.2, z - 0.5 } do
			local w = ray(me, ox, oy, at, ox + fx * 1.5, oy + fy * 1.5, at)
			if w ~= nil and not w.blind and math.abs(w.nz) < 0.35 and (near == nil or w.d < near.d) then near = w end
		end
		if near ~= nil then
			local flat = math.sqrt(near.nx * near.nx + near.ny * near.ny)
			local nx, ny = near.nx / flat, near.ny / flat
			local arm = UPS[cfg.up].arm or ARM
			local sx, sy = near.x + nx * arm, near.y + ny * arm
			for _, deep in if UPS[cfg.up].lean ~= nil then { arm + 0.6, arm + 0.3, arm + 0.15 } else { arm + 0.3, arm + 0.15, arm + 0.55 } do
				local px, py = sx - nx * deep, sy - ny * deep
				local top = ray(me, px, py, e.top + 0.3, px, py, e.top - 0.3)
				if top ~= nil and not top.blind and math.abs(top.z - e.top) < 0.15
					and ray(me, px + nx * 0.1, py + ny * 0.1, e.top + 0.5, px - nx * 0.38, py - ny * 0.38, e.top + 0.5) == nil then -- and room for the body in front of what is behind
					gx, gy, fx, fy, d = sx, sy, -nx, -ny, deep
					break
				end
			end
		end
	end
	climb = { me = me, top = e.top, d = d, ix = fx, iy = fy, t = 0, x = x, y = y, gx = gx, gy = gy, z = z, step = "up", high = high, way = UPS[cfg.up], hx = hx, hy = hy }
	local cvx, cvy = velocity(me)
	climb.came = math.max(0, cvx * fx + cvy * fy)
	local own = high and cfg.quick and climb.way.fence and rise <= Fall.OWN and not in_air(me) and not Fall.refuses(gx, gy, e.top, fx, fy)
	hold_steady(me)
	face(me, fx, fy)
	if high and not own and (climb.way.lean ~= nil or climb.way.fence or not climb.way.game) then hold_still(me) end -- the game will not climb for somebody who is held
	if high then hands = { me = me, top = e.top, wx = gx + fx * (UPS[cfg.up].arm or ARM), wy = gy + fy * (UPS[cfg.up].arm or ARM), ix = fx, iy = fy, t = 0, next = 0.1, stop = 2.6, said = {} } end
	if own then
		let_move() -- the game does not climb for somebody who is held
		climb.nat = 0
	elseif high and cfg.quick and climb.way.fence then
		Fall.leap(climb)
	elseif high then play(me, UPS[cfg.up], 6, UPS[cfg.up].loop, true) else stop_playing() end
	log(string.format("climb: the edge is %.1f m above the chest, %.1f m ahead", rise, e.d))
	return true
end
function reach_for(me: any): boolean
	local x, y, z = position(me)
	local fx, fy = facing(me)
	if x == nil or fx == nil or find_edge(me, x, y, z, fx, fy, true) == nil then return false end
	return grab(me)
end

-- Jump pressed right in front of a high wall: not the short hop first, but the leap and climb at once
function Fall.near(me: any): boolean
	if not (cfg.climb and cfg.quick) then return false end
	local x, y, z = position(me)
	local fx, fy = facing(me)
	if x == nil or fx == nil or not UPS[cfg.up].fence then return false end
	local e = find_edge(me, x, y, z, fx, fy)
	if e == nil or e.top - z <= 1.2 or (e.top - z > Fall.OWN and Fall.dash_was ~= true and not e.foot) or not grab(me) or climb == nil then return false end
	climb.tap = true
	return true
end
local kick_t = 0 -- seconds: pressed a little before the wall is within reach
local function kick_off(me: any, wall: any)
	local vx, vy = velocity(me)
	local into = vx * wall.nx + vy * wall.ny
	local ax, ay = (vx - wall.nx * into) * 0.8, (vy - wall.ny * into) * 0.8
	local along = math.sqrt(ax * ax + ay * ay)
	if along > 6 then ax, ay = ax * 6 / along, ay * 6 / along end
	local ux, uy = wall.nx * 5 + ax, wall.ny * 5 + ay
	kicks += 1
	hold_steady(me)
	stop_playing()
	face(me, ux, uy)
	log(string.format("wall kick %d, wall at %.1f m", kicks, wall.d))
	drop_carry()
	launch(me, "wall kick", ux, uy, 6.0)
	fly.wx, fly.wy = ax, ay -- not on into the wall first
	carry_on(fly)
	kick_t = 0
end
local function kick(me: any): boolean
	if not cfg.kick or kicks >= MAX_KICKS then return false end
	local x, y, z = position(me)
	local fx, fy = facing(me)
	if x == nil or fx == nil then return false end
	local vx, vy = velocity(me)
	local quick = math.sqrt(vx * vx + vy * vy)
	local best: any = nil
	for i = 0, 7 do
		local a = i * math.pi / 4
		local dx, dy = fx * math.cos(a) - fy * math.sin(a), fx * math.sin(a) + fy * math.cos(a)
		local r = wall_at(me, x, y, z, dx, dy, 1.4)
		if r ~= nil and quick > 3 and -(vx * r.nx + vy * r.ny) / quick < 0.5 then r = nil end -- beside or behind you, and you are on your way: no turning round for that
		if r ~= nil and (best == nil or r.d < best.d) then best = r end
	end
	if best == nil then return false end
	kick_off(me, best)
	return true
end

-- Pressed, and no wall: which kinds of things are there that we do not count as one?
local function why_no_kick(me: any)
	if not cfg.kick or kicks >= MAX_KICKS then return end
	local x, y, z = position(me)
	local fx, fy = facing(me)
	if x == nil or fx == nil then return end
	local seen = {}
	for _, m in { 17, 2, 32, 64, 128, 256, 511 } do
		for i = 0, 3 do
			local a = i * math.pi / 2
			local dx, dy = fx * math.cos(a) - fy * math.sin(a), fx * math.sin(a) + fy * math.cos(a)
			local r = ray(me, x, y, z, x + dx * 1.6, y + dy * 1.6, z, m)
			if r ~= nil then table.insert(seen, string.format("kind %d at %s m, slope %s", m, if r.blind then "?" else string.format("%.1f", r.d), if r.blind then "?" else string.format("%.1f", r.nz))) break end
		end
	end
	log("no wall kick: no wall within 1.4 m" .. (if #seen > 0 then "; " .. table.concat(seen, ", ") else ", nothing at all"))
end
local stepped = false -- one step for one press
local function run_wall(me: any): boolean
	if not (cfg.run or cfg.along) or (fall ~= nil and fall.sides >= 2) or (not cfg.along and stepped) then return false end
	local x, y, z = position(me)
	if x == nil then return false end
	local vx, vy = velocity(me)
	local speed = math.sqrt(vx * vx + vy * vy)
	if speed < (if cfg.along then 4 else 3) then return false end
	for _, s in { 1, -1 } do
		local w = wall_at(me, x, y, z, -vy / speed * s, vx / speed * s, 1.3)
		if w ~= nil then
			local into = vx * w.nx + vy * w.ny
			local tx, ty = vx - w.nx * into, vy - w.ny * into
			local flat = math.sqrt(tx * tx + ty * ty)
			if flat > speed * 0.75 then
				tx, ty = tx / flat, ty / flat
				fly = nil
				side = { me = me, wall = w, x = tx, y = ty, speed = math.clamp(speed, 6, 8.5), t = 0, slow = 0, from = { x, y }, wx = vx, wy = vy, wz = select(3, velocity(me)), px = x, py = y, pz = z }
				if fall ~= nil then fall.sides += 1 end
				hold_steady(me)
				if not cfg.along then
					side.foot = if s == 1 then 1 else 2 -- left, right
					side.speed = math.clamp(speed, 5, 8)
					side.fast = math.clamp(math.max(speed, 5.5) * 1.3, 7.5, 10.5)
					stepped = true
					face(me, tx, ty)
					play(me, STEPS[side.foot], 1.5, false, true)
					hold_still(me)
					moving = { vx, vy, side.wz }
					ours()
					return true
				end
				face(me, tx, ty)
				play(me, SPRINT, 1.6, true)
				hold_still(me)
				moving = { vx, vy, side.wz }
				ours()
				return true
			end
		end
	end
	return false
end
local function step_step(dt: number, down: boolean) -- a foot on the wall, and on ahead
	local s = side
	s.t += dt
	local x, y, z = s.px, s.py, s.pz
	local w = wall_at(s.me, x, y, z, -s.wall.nx, -s.wall.ny, 1.8)
	local function leave(why: string)
		side = nil
		local vx, vy, vz = velocity(s.me)
		stop_playing()
		drop_carry()
		N("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", s.me, false, false)
		push(s.me, vx, vy, vz)
		log("wall step: " .. why)
	end
	if w == nil and s.t < STEP_ON then return leave("the wall ends") end
	if w ~= nil then s.wall = w end
	w = s.wall
	local ahead = s.speed * dt + 0.5
	for _, up in { -0.6, 0, 0.6 } do
		if ray(s.me, x, y, z + up, x + s.x * ahead, y + s.y * ahead, z + up) ~= nil then
			leave("a wall ahead")
			face(s.me, s.x, s.y)
			kinds = SOLID
			if down then grab(s.me) end
			return
		end
	end
	-- the body is brought to where the foot is on the wall
	local fx, fy, fz = bone(s.me, if s.foot == 1 then "SKEL_L_Foot" else "SKEL_R_Foot")
	local gap = if fx ~= nil then (fx - w.x) * w.nx + (fy - w.y) * w.ny else w.d - 0.35
	if s.t >= STEP_ON and s.said == nil then
		local hx, hy = bone(s.me, "SKEL_Head")
		s.said = string.format("foot %.2f m off the wall and %.2f m under the hips, head %.2f m off", gap, z - (fz or z), if hx ~= nil then (hx - w.x) * w.nx + (hy - w.y) * w.ny else -1)
	end
	local body = (x - w.x) * w.nx + (y - w.y) * w.ny
	local closer = math.clamp((gap - 0.1) * 12, -3.5, 3.5)
	if closer > 0 and dt > 0 then closer = math.min(closer, math.max(0, (body - 0.32) / dt)) end -- never into it
	local k = ease(s.t / 0.12)
	local tilt = 0.38 * ease(s.t / STEP_ON) * (if s.foot == 1 then 1 else -1) -- the head away from the wall
	local pace = s.speed * (if s.t > STEP_ON then 0.92 else 1)
	local vx = s.wx + (s.x * pace - w.nx * closer - s.wx) * k
	local vy = s.wy + (s.y * pace - w.ny * closer - s.wy) * k
	local vz = s.wz + (0.7 - s.wz) * k
	if vz > 0 and ray(s.me, x, y, z, x, y, z + 1.1) ~= nil then vz = 0 end
	local nz = z + vz * dt
	local g = ray(s.me, x, y, z, x, y, nz - 1)
	if g ~= nil and not g.blind then nz = g.z + 1 end
	s.px, s.py, s.pz = x + vx * dt, y + vy * dt, nz
	moving = { vx, vy, vz }
	put(s.me, s.px, s.py, s.pz)
	lean(s.me, 0, s.x, s.y, tilt)
	if s.t < STEP_OFF then return end
	side = nil
	kicks += 1
	launch(s.me, "wall step", s.x * s.fast + w.nx * 1.5, s.y * s.fast + w.ny * 1.5, 5.2)
	fly.soft, fly.clip, fly.roll = 0.08, true, tilt
	Fall.fly(fly, s.foot, x, y, z)
	carry_on(fly)
	log(string.format("wall step: %s foot, on ahead at %.1f m/s; %s", if s.foot == 1 then "left" else "right", s.fast, s.said or ""))
end
local function step_side(dt: number, down: boolean, pressed: boolean)
	if side.foot ~= nil then return step_step(dt, down) end
	local s = side
	s.t += dt
	local x, y, z = s.px, s.py, s.pz
	local function done(why: string)
		side = nil
		local vx, vy, vz = velocity(s.me)
		stop_playing()
		drop_carry()
		N("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", s.me, false, false)
		push(s.me, vx, vy, vz)
		log(string.format("wall run: %.1f m, %.1f s, %s", math.sqrt((x - s.from[1]) ^ 2 + (y - s.from[2]) ^ 2), s.t, why))
	end
	if game_climbs(s.me) then return done("the game climbs") end
	if pressed and s.t > 0.12 then
		done("jumped off")
		if cfg.kick then kick_off(s.me, s.wall) end
		return
	end
	if s.t > 1.4 then return done("over") end
	local w = wall_at(s.me, x, y, z, -s.wall.nx, -s.wall.ny, 1.5)
	if w == nil then return done("the wall ends") end
	s.wall = w
	local k = ease(s.t / GATHER)
	local closer = math.clamp((w.d - 0.45) * 5, -2, 2)
	local tx, ty, tz = s.x * s.speed - w.nx * closer, s.y * s.speed - w.ny * closer, 1.8 - 2.4 * s.t
	local vx, vy, vz = s.wx + (tx - s.wx) * k, s.wy + (ty - s.wy) * k, s.wz + (tz - s.wz) * k
	local ahead = s.speed * dt + 0.5
	for _, up in { -0.6, 0, 0.6 } do
		if ray(s.me, x, y, z + up, x + s.x * ahead, y + s.y * ahead, z + up) ~= nil then -- a wall in front: up that one
			done("a wall ahead")
			face(s.me, s.x, s.y)
			kinds = SOLID
			if down then grab(s.me) end
			return
		end
	end
	if vz > 0 and ray(s.me, x, y, z, x, y, z + 1.1) ~= nil then vz = 0 end
	local nz = z + vz * dt
	local g = ray(s.me, x, y, z, x, y, nz - 1)
	if g ~= nil and not g.blind and vz <= 0 then
		if s.t > 0.3 then return done("on the ground") end
		nz = g.z + 1
	end
	s.px, s.py, s.pz = x + vx * dt, y + vy * dt, nz
	moving = { vx, vy, vz }
	put(s.me, s.px, s.py, s.pz)
end

-- Where the hands are, for the log: metres above the edge, and from the wall (minus: inside it).
local function step_hands(dt: number)
	local h = hands
	h.t += dt
	if h.t < h.next then return end
	h.next += 0.15
	local out = {}
	for _, name in { "SKEL_L_Hand", "SKEL_R_Hand" } do
		local x, y, z = bone(h.me, name)
		if x ~= nil then table.insert(out, string.format("%+.2f/%.2f", z - h.top, (h.wx - x) * h.ix + (h.wy - y) * h.iy)) end
	end
	local _, _, z = position(h.me)
	table.insert(h.said, string.format("%.2fs %s chest %+.2f %s", h.t, if climb ~= nil then climb.step else "after", z - h.top, table.concat(out, " ")))
	if #h.said >= 3 or h.t > h.stop then
		log("hands: " .. table.concat(h.said, " | "))
		h.said = {}
	end
	if h.t > h.stop then hands = nil end
end

local UPX = T .. "climb_up@wall@normal@stand@high_a@exit@"
-- On top without the stick: up onto the feet, as the game does it. The stick or a button and you are off.
function Fall.rise(dt: number, pressed: boolean): boolean
	local o = Fall.up
	if o == nil then return false end
	o.t += dt
	local low = lowest(o.me)
	local want = if low ~= nil and o.t < 0.95 then math.clamp(low, 0.5, 1.05) else 1
	o.h += (want - o.h) * math.min(0.3, dt * 10)
	if o.t > 0.15 and stick() and ray(o.me, o.x, o.y, o.g + 1, o.x + o.ix * 1.2, o.y + o.iy * 1.2, o.g + 1) == nil and start_runout(o.me, o.ix, o.iy, 4, false) then
		Fall.up = nil
		return true
	end
	if o.t > 1.25 or pressed or not free(o.me) then
		Fall.up = nil
		stop_playing()
		put(o.me, o.x, o.y, o.g + 1)
		moving = nil
		let_move()
		return true
	end
	put(o.me, o.x, o.y, o.g + o.h)
	return true
end
function step_run_up(c: any, dt: number)
	local u = c.run
	local r = u.r
	if r.leap and not u.square and c.t >= u.reach - (if u.trod then 0 else Fall.LATE) then
		u.square = true
		play(c.me, run_part(r, r.from + (if u.trod then Fall.LATE * r.rate else 0), 0.1), 9)
	end
	if c.t < u.reach then -- off the ground, a foot on the wall, both hands up to the edge
		local k = c.t / u.reach
		local near = k * k * (3 - 2 * k)
		local up = 1 - (1 - k) ^ (if r.leap then 2 else 1.6)
		face(c.me, u.hx + (c.ix - u.hx) * near, u.hy + (c.iy - u.hy) * near)
		c.x, c.y = u.x0 + (c.gx - u.x0) * near, u.y0 + (c.gy - u.y0) * near
		c.z = if u.vz ~= nil then glide(u.z0, c.top + r.rise[1][2], u.vz, 0, u.reach, c.t) else u.z0 + (c.top + r.rise[1][2] - u.z0) * up
		put(c.me, c.x, c.y, c.z)
		return
	end
	if not u.square then
		u.square = true
		face(c.me, c.ix, c.iy)
	end
	u.at += dt * r.rate
	if u.at >= r.stop and r.tail ~= nil then -- over the edge with the chest: the end of the lower one goes on from there
		u.r, u.at = RUN_LOW, r.tail
		r = u.r
		play(c.me, run_part(r, u.at, 0.16), 6)
	end
	local far = (c.d + 0.1) * along(r.on, u.at)
	local up = along(r.rise, u.at)
	if r.leap and u.at < 3.3 then -- the hands say how it fits: other arms, other heights
		local _, _, a = bone(c.me, "SKEL_L_Hand")
		local rx, _, b = bone(c.me, "SKEL_R_Hand")
		if rx ~= nil then
			local off = c.top + 0.03 - (math.max(a, b) - c.z) - (c.top + up)
			if math.abs(off) < 0.3 then u.fit = (u.fit or 0) + (off - (u.fit or 0)) * math.min(0.15, dt * 8) end
		end
	elseif u.fit ~= nil then
		u.fit *= math.exp(-6 * dt)
	end
	up += u.fit or 0
	if r.leap and u.at > 3.95 then -- a foot is on top: from here on the feet say how high you are
		u.feet = (u.feet or up) + (math.clamp(lowest(c.me) or 1, 0.6, 1.05) - (u.feet or up)) * math.min(0.3, dt * 10)
		up = u.feet
	end
	c.z = c.top + up
	put(c.me, c.gx + c.ix * far, c.gy + c.iy * far, c.z)
	if u.at >= r.stop then
		log(string.format("climb: up and running, after %.1f s", c.t))
		climb = nil
		local ax, ay = c.gx + c.ix * far, c.gy + c.iy * far
		if stick() and ray(c.me, ax, ay, c.top + 1, ax + c.ix * 1.2, ay + c.iy * 1.2, c.top + 1) == nil and start_runout(c.me, c.ix, c.iy, math.clamp(u.came, 3.8, 5.6), false, { UPX .. "run", "move", from = 0.02, rate = 1.2, blend = 0.16, legs = true }) then return end
		local ex, ey = c.gx + c.ix * far, c.gy + c.iy * far
		if ray(c.me, ex, ey, c.top + 0.4, ex, ey, c.top - 0.35) == nil then -- past the rim: down onto the roof
			stop_playing()
			let_move()
			push(c.me, c.ix * 1.8, c.iy * 1.8, 0)
			return
		end
		play(c.me, { UPX .. "idle", "exit_fwd_0", from = 0.015, rate = 1.35, blend = 0.16 }, 1.6)
		moving = { 0, 0, 0 }
		Fall.up = { me = c.me, x = c.gx + c.ix * far, y = c.gy + c.iy * far, g = c.top, h = c.z - c.top, t = 0, ix = c.ix, iy = c.iy }
	end
end
local function step_climb(dt: number)
	local c = climb
	c.t += dt
	local x = position(c.me)
	if x == nil or c.t > 9 or N("PED::IS_PED_RAGDOLL", "h->b", c.me) == true or N("ENTITY::IS_ENTITY_DEAD", "h->b", c.me) ~= false then
		log(string.format("climb given up after %.1f s", c.t))
		stop_playing()
		let_move()
		climb = nil
		return
	end
	if c.step == "back" then
		local k = math.min(1, c.t / STEP_BACK)
		k = k * k * (3 - 2 * k)
		put(c.me, c.x + (c.bx - c.x) * k, c.y + (c.by - c.y) * k, c.z)
		if c.t >= STEP_BACK then
			climb = nil
			if not grab(c.me, true) then
				let_move()
				log("climb: not from there either")
			end
		end
		return
	end
	local way = c.way
	if c.nat ~= nil then return Fall.ask(c, dt) end
	if c.tread ~= nil then return Fall.treading(c, dt) end
	if c.run ~= nil then return step_run_up(c, dt) end
	local game = not c.high or way.game
	if c.high and way.fence then
		c.x0, c.y0 = c.x0 or c.x, c.y0 or c.y
		local k = ease(c.t / 0.24) -- in front of the wall, in a moment
		c.x, c.y = c.x0 + (c.gx - c.x0) * k, c.y0 + (c.gy - c.y0) * k
		c.ft = (c.ft or 0) + dt
		local edge = c.top + F_TOP[1][2]
		if c.step == "up" then -- the leap
			c.z = math.min(edge, c.z + 2.25 * ease(c.t / 0.12) * dt)
			if c.ft >= 0.435 or c.z >= edge then
				local left = edge - c.z
				c.step, c.ft = "climb", 0
				c.next = 1.25 / F_LEAP.rate -- the leap runs on into the climb by itself: only then round again
				if left > 0.95 and left < 1.75 then -- the clip runs on by itself from the leap to the top: no cut in it
					c.whole = left / (1.35 / F_LEAP.rate)
				end
			end
			put(c.me, c.x, c.y, c.z)
		elseif c.step == "climb" then
			if c.z >= edge - 0.001 then
				if c.whole == nil then play(c.me, F_OVER, 3) elseif playing ~= nil then playing.t = 3 end
				c.step, c.ft = "top", 0
			else
				if c.whole == nil and c.ft >= c.next then
					play(c.me, F_CLIMB, 3)
					c.next = 1.0 / F_CLIMB.rate
					c.ft = 0
				end
				c.z = math.min(edge, c.z + (c.whole or way.fast) * dt)
			end
			put(c.me, c.x, c.y, c.z)
		else -- over the top, the chest where the clip has it
			local at = 2.35 + c.ft * F_OVER.rate
			local up = F_TOP[#F_TOP][2]
			for i = 2, #F_TOP do
				local a, b = F_TOP[i - 1], F_TOP[i]
				if at < b[1] then
					up = a[2] + (b[2] - a[2]) * (at - a[1]) / (b[1] - a[1])
					break
				end
			end
			local on = math.clamp((at - 2.9) / 0.6, 0, 1)
			on = on * on * (3 - 2 * on)
			put(c.me, c.x + c.ix * c.d * on, c.y + c.iy * c.d * on, c.top + up)
			if at >= 3.5 then
				log(string.format("climb: over like a fence, after %.1f s%s", c.t, if c.whole ~= nil then ", in one go" else ""))
				stop_playing()
				let_move()
				climb = nil
				if not start_runout(c.me, c.ix, c.iy, 3.4) then push(c.me, c.ix * 1.2, c.iy * 1.2, 0) end
			end
		end
		return
	end
	if c.step == "up" then
		local goal = c.top - (if c.high and way.lean ~= nil then 0.45 elseif c.again then 0.75 else 0.9)
		local speed = if not c.high then 2.8 elseif way.fast > 4 then math.max(3, way.fast - 6 * c.t) else way.fast
		c.z = math.min(c.z + speed * dt, math.max(goal, c.z))
		local k = math.min(1, dt * 10) -- over to the spot in front of the wall, in a moment
		if way.arm ~= nil and c.high and goal - c.z < 0.8 and way.lean == nil and not c.near then
			c.near = true
			c.gx += c.ix * (way.arm - ARM)
			c.gy += c.iy * (way.arm - ARM)
			c.d -= way.arm - ARM
		end
		c.x += (c.gx - c.x) * k
		c.y += (c.gy - c.y) * k
		put(c.me, c.x, c.y, c.z)
		if way.lean ~= nil and c.high and not c.upright then
			if c.z < goal - 0.001 then
				lean(c.me, way.lean * math.min(1, c.t / 0.18), c.ix, c.iy)
				return
			end
			c.step = "round"
			c.up_t = 0
			return
		end
		if c.z < goal - 0.001 then return end
		if not game then -- on in one go: over the edge
			if way.over ~= nil then play(c.me, way.over, 3) end
			c.step = "over"
			return
		end
		let_move()
		push(c.me, c.ix * 0.5, c.iy * 0.5, 0.6)
		N("TASK::TASK_CLIMB", "h,b->", c.me, true) -- your hands reach the edge: the game's own climb, if it takes it
		c.step, c.asked = "ask", 0
	elseif c.step == "round" then -- crawling on, round the edge and onto the top: belly to it all the way
		c.up_t += dt
		local k = math.min(1, c.up_t / 0.75)
		local a = k * math.pi / 2
		local out, z = c.d * (1 - math.cos(a)), c.top - 0.45 + 1.47 * math.sin(a)
		put(c.me, c.x + c.ix * out, c.y + c.iy * out, z)
		lean(c.me, way.lean * (1 - k), c.ix, c.iy)
		if k >= 1 then
			log(string.format("climb: crawled over the edge, after %.1f s", c.t))
			stop_playing()
			let_move()
			push(c.me, c.ix * 1.5, c.iy * 1.5, 0)
			climb = nil
		end
	elseif c.step == "ask" then
		c.asked += dt
		if game_climbs(c.me) then
			log(string.format("climb: the game pulled you up, after %.1f s%s", c.t, if c.again then ", second try" else ""))
			if playing ~= nil then look_after(playing.me, playing.a, 1.5) end -- stopping it now could stop the climb
			playing = nil
			pulled = 0
			climb = nil
		elseif c.asked > 0.2 then
			local _, _, z = position(c.me)
			c.z = z
			if c.high and not c.again then -- a little higher, once more
				c.again, c.step = true, "up"
				return
			end
			hold_still(c.me)
			play(c.me, way.over or CATCH, 3, false, true)
			c.step = "over"
		else
			push(c.me, c.ix * 0.5, c.iy * 0.5, 0.6)
		end
	elseif c.z < c.top + 1.02 then
		c.z += 1.9 * dt
		put(c.me, c.x, c.y, c.z)
	else
		c.along = math.min((c.along or 0) + 2.0 * dt, c.d)
		put(c.me, c.x + c.ix * c.along, c.y + c.iy * c.along, c.top + 1.02)
		if c.along >= c.d then
			log(string.format("climb: on top, after %.1f s, way %d", c.t, cfg.up))
			stop_playing()
			let_move()
			climb = nil
		end
	end
end

-- Landing: a roll out of a move, or out of a fall. Up to SAFE metres it does no harm.
local SAFE = 8
local LEVEL = 0.9 -- metres lower than the take-off: until then a long jump ends in the game's own landing, on at a run
local function left_ground(me: any, z: number)
	fall = { top = z, from = z, health = N("ENTITY::GET_ENTITY_HEALTH", "h->i32", me), ours = false, sides = 0, t = 0 }
end
local healing: any = nil
-- Head over heels along the ground: the clip turns you over at chest height, so you are taken down for it and on ahead.
local rolling: any = nil
local moved = false -- a move of ours since you last stood on the ground
local function start_roll(me: any, vx: number, vy: number, speed: number): boolean
	local x, y, z = position(me)
	if x == nil then return false end
	local g = ray(me, x, y, z, x, y, z - 1.6)
	if g == nil or g.blind or g.nz < 0.8 then return false end -- not on a slope
	if not cfg.oldroll then
		local c = Fall.CHUTE
		local was = playing
		play(me, { c.clip, c.name, from = c.from / c.long, rate = c.rate, blend = 0.12 }, 3, false, was == nil)
		if playing.said ~= "not loaded" then
			runout, moving = nil, nil
			let_move() -- on the ground with your whole body: the clip itself carries you on
			if z - g.z < 0.9 or z - g.z > 1.12 then put(me, x, y, g.z + 1) end
			hold_steady(me)
			rolling = { me = me, chute = true, x0 = x, y0 = y, g = g.z, ux = vx / speed, uy = vy / speed, came = math.clamp(speed, 3, 6.5), all = 0, next = 0, said = {} }
			face(me, rolling.ux, rolling.uy)
			return true
		end
		playing = was
	end
	if playing ~= nil then play(me, { DOWN[1], DOWN[2], from = DOWN.from, rate = DOWN.rate, blend = 0.14 }, 3) else play(me, DOWN, 3, false, true) end
	if playing.said == "not loaded" then
		playing = nil
		return false
	end
	rolling = { me = me, x = x, y = y, x0 = x, y0 = y, g = g.z, ux = vx / speed, uy = vy / speed, speed = math.clamp(speed, 2.4, 3.4), came = math.clamp(speed, 2.6, 7), t = 0, part = 1, h = math.clamp(z - g.z, 0.6, 1.05), least = 2, way = if math.random() < 0.5 then 1 else -1, said = {}, next = 0 }
	face(me, rolling.ux, rolling.uy)
	runout, moving = nil, nil
	hold_steady(me)
	hold_still(me)
	return true
end
-- Anything ahead, from the shin to the head (you get up again after it), and as wide as the shoulders.
local function in_the_way(o: any, nx: number, ny: number): boolean
	for _, p in { { 0, 0.25 }, { 0, 0.5 }, { 0, 0.95 }, { 0, 1.6 }, { 0.32, 0.3 }, { -0.32, 0.3 }, { 0.32, 0.8 }, { -0.32, 0.8 } } do
		local sx, sy, z = -o.uy * p[1], o.ux * p[1], o.g + p[2]
		if ray(o.me, o.x + sx, o.y + sy, z, nx + sx + o.ux * 0.6, ny + sy + o.uy * 0.6, z) ~= nil then return true end
	end
	return false
end
Fall.roll = start_roll
function Fall.tumbling(o: any, dt: number)
	local c = Fall.CHUTE
	o.all += dt
	local x, y, z = position(o.me)
	if x == nil then return end
	local at = c.from + o.all * c.rate
	local a = Fall.angle(o.me)
	local _, _, hips = bone(o.me, "SKEL_Pelvis")
	if o.all >= o.next then
		o.next += 0.1
		local low = lowest(o.me)
		table.insert(o.said, string.format("%.2f:%.0f/%.2f/%+.2f/%.2f", at, a or -1, (hips or 0) - o.g, z - o.g - (low or 0), math.sqrt((x - o.x0) ^ 2 + (y - o.y0) ^ 2)))
	end
	local g = ray(o.me, x, y, z + 0.2, x, y, z - 1.8)
	local over = g == nil -- rolled off an edge: nothing falls while a clip plays
	if g ~= nil and not g.blind then o.g = g.z end
	local up = at > 1.1 and a ~= nil and (a < 30 or a > 330) and hips ~= nil and hips - o.g > 0.75
	local on = up and stick()
	local hurt = N("PED::IS_PED_RAGDOLL", "h->b", o.me) == true
	if not (over or on or hurt or at >= c.stop or (playing == nil and o.all > 0.3)) then return end
	rolling = nil
	ground_t = 0
	log(string.format("the game's roll: %.1f s, %.1f m, %s; clip s:trunk angle/hips above ground/lowest above ground/m on: %s", o.all, math.sqrt((x - o.x0) ^ 2 + (y - o.y0) ^ 2),
		if over then "over an edge" elseif hurt then "knocked over" elseif on then "on at a run" else "to the end", table.concat(o.said, " ")))
	if on and start_runout(o.me, o.ux, o.uy, o.came) then return end
	stop_playing()
end
local function step_roll(dt: number)
	local o = rolling
	if o.chute then return Fall.tumbling(o, dt) end
	local parts = ROLLS[1].parts
	o.t += dt
	if o.t >= parts[o.part][2] and o.part < #parts then
		o.t -= parts[o.part][2]
		o.part += 1
		play(o.me, parts[o.part][1], 3)
	end
	local p = parts[o.part]
	local k = math.min(1, o.t / p[2])
	-- the ground takes some of the speed, and running off gives it back
	local over = 0 -- how far through the turn, 0 to 1
	if p[1].at ~= nil then over = math.clamp((p[1].at + o.t * p[1].rate - 1.16) / 0.64, 0, 1) end
	local pace = o.speed * (if p[1].at ~= nil then 0.92 - 0.42 * math.sin(math.pi * math.min(1, over * 1.2) / 1.2) elseif o.part == 1 then 1 else 0.85)
	if o.speed > 0 then pace += (o.came - o.speed) * (1 - ease((o.all or 0) / 0.3)) end
	local nx, ny = o.x + o.ux * pace * dt, o.y + o.uy * pace * dt
	if not in_the_way(o, nx, ny) then
		o.x, o.y = nx, ny
	else
		o.speed = 0 -- a wall: over on the spot
	end
	-- over one shoulder, not straight over the head: turned a little out of the way of travel in the middle of it
	local turn = 0.4 * math.sin(math.pi * over) * o.way
	face(o.me, o.ux * math.cos(turn) - o.uy * math.sin(turn), o.ux * math.sin(turn) + o.uy * math.cos(turn))
	o.all = (o.all or 0) + dt
	if o.all >= o.next then
		o.next += 0.09
		local sx, sy, sz = bone(o.me, "SKEL_Spine3")
		local px, py, pz = bone(o.me, "SKEL_Pelvis")
		if sx ~= nil and px ~= nil then
			local a = math.deg(math.atan2((sx - px) * o.ux + (sy - py) * o.uy, sz - pz)) % 360
			table.insert(o.said, string.format("%d:%.0f/%.2f", o.part, a, pz - o.g))
		end
	end
	local g = ray(o.me, o.x, o.y, o.g + 0.9, o.x, o.y, o.g - 0.8)
	if g ~= nil and not g.blind then o.g = g.z end
	local low = lowest(o.me)
	-- the bones are a picture or two behind the place: followed at once, it swings up and down when there are few pictures a second
	if low ~= nil then
		o.low = if o.low ~= nil then o.low + (low - o.low) * math.min(0.24, dt * 16) else low
		if p[1].at ~= nil then low = o.low end
	end
	local want = if low ~= nil then math.clamp(low, 0.12, 1.05) else 1 - (1 - p[3]) * math.sin(math.pi * k)
	local quick = math.min(20, 0.24 / dt)
	if p[1].at ~= nil then
		local at = p[1].at + math.max(0, o.t - Fall.LATE) * p[1].rate
		want = TURN_H[#TURN_H][2]
		for n = 2, #TURN_H do
			local a, b = TURN_H[n - 1], TURN_H[n]
			if at < b[1] then
				want = a[2] + (b[2] - a[2]) * math.max(0, at - a[1]) / (b[1] - a[1])
				break
			end
		end
		-- from wherever the hands-down left the chest, over into the measured curve
		if o.from == nil then o.from, o.glide = o.h, 0 end
		if low ~= nil then want = math.max(want, math.min(low - (if at > 1.7 then 0 else 0.04), 1.05, want + (if at > 1.7 then 0.2 else 0.08))) end -- the legs stretch: not into the floor
		o.glide = math.min(1, o.glide + dt / 0.22)
		local ease = o.glide * o.glide * (3 - 2 * o.glide)
		want = o.from + (want - o.from) * ease
		quick = 1e9
	end
	o.h += math.clamp((want - o.h) * math.min(1, dt * quick), -9 * dt, 4 * dt) -- up again, but nobody shoots up
	o.least = math.min(o.least, o.h)
	put(o.me, o.x, o.y, o.g + o.h)
	if g == nil or (k >= 1 and o.part == #parts) then -- done, or over an edge
		local on = g ~= nil and o.speed > 0 and stick()
		if o.h < 0.98 and not on then put(o.me, o.x, o.y, o.g + 1) end -- never let go of someone who is still down in the floor
		if g == nil then stop_playing() elseif playing ~= nil then playing.t = 0.25 end
		if not on then let_move() end
		rolling = nil
		if not (on and start_runout(o.me, o.ux, o.uy, math.clamp(o.came, 3, 6.5))) then push(o.me, o.ux * o.speed, o.uy * o.speed, 0) end
		log(string.format("roll: %.1f s, %.1f m;", o.all, math.sqrt((o.x - o.x0) ^ 2 + (o.y - o.y0) ^ 2)) .. string.format("  chest down to %.2f m; part:trunk angle/hips above ground %s", o.least, table.concat(o.said, " ")))
		rolling = nil
		ground_t = 0
	end
end
local trick: any = nil
local trick_t = 0 -- seconds until the next one
local function wrap(a: number): number return (a + math.pi) % (2 * math.pi) - math.pi end
local function trunk(me: any, fx: number, fy: number): number? -- 0 upright, along the way you face
	local sx, sy, sz = bone(me, "SKEL_Spine3")
	local px, py, pz = bone(me, "SKEL_Pelvis")
	if sx == nil or px == nil then return nil end
	return math.atan2((sx - px) * fx + (sy - py) * fy, sz - pz)
end
local air_flip: any
function Fall.angle(me: any): number?
	local fx, fy = N("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", me)
	if not finite(fx, fy) then return nil end
	local a = trunk(me, fx, fy)
	return if a ~= nil then math.deg(a) % 360 else nil
end
local function start_trick(me: any, back: boolean): boolean
	local x, y, z = position(me)
	local fx, fy = facing(me)
	if x == nil or fx == nil then return false end
	local g = ray(me, x, y, z, x, y, z - 1.6)
	if g == nil or g.blind or g.nz < 0.6 then log("no flip: no ground under you") return false end
	local ux, uy = if back then -fx else fx, if back then -fy else fy
	if ray(me, x, y, z, x, y, z + 1.7) ~= nil then log("no flip: no room above") return false end
	local reach = if back then 2.1 else 1.3
	for _, up in { -0.6, 0.1, 0.7 } do
		local w = ray(me, x, y, z + up, x + ux * 2.6, y + uy * 2.6, z + up)
		if w ~= nil then
			if up < 0.5 and ray(me, x, y, z + 1.1, x + ux * 4, y + uy * 4, z + 1.1) == nil
				and ray(me, x - uy * 0.35, y + ux * 0.35, z + 0.9, x - uy * 0.35 + ux * 3, y + ux * 0.35 + uy * 3, z + 0.9) == nil
				and ray(me, x + uy * 0.35, y - ux * 0.35, z + 0.9, x + uy * 0.35 + ux * 3, y - ux * 0.35 + uy * 3, z + 0.9) == nil then
				return air_flip(me, ux * 3.8, uy * 3.8, 6.6, back, "flip over it") -- a car, a wall, a table: over it or on top
			end
			local room = if w.blind then 0 else w.d
			if room < 0.9 then log("no flip: something is in the way") return false end
			reach = math.min(reach, room - 0.7)
		end
	end
	local there = ray(me, x + ux * reach, y + uy * reach, z, x + ux * reach, y + uy * reach, z - 1.9)
	if there == nil or there.blind or math.abs(there.z - g.z) > 0.35 then
		return air_flip(me, ux * 3.6, uy * 3.6, 5, back, "flip off the edge")
	end
	local first = trunk(me, fx, fy)
	if first == nil or lowest(me) == nil then log("no flip: the game does not show the bones") return false end
	-- where the turn begins in the clip is learned from the last time
	local key = if back then "turn_back" else "turn_front"
	local at = math.clamp((tonumber(vise.storage.get(key) or "") or 0.75) - 0.4, 0.03, 1.6)
	play(me, { if back then BACK else FRONT, "jump_lf", from = at / TRICK_LONG, rate = 1.25, blend = 0.14 }, 4, false, true)
	if playing.said == "not loaded" then
		playing = nil
		log("no flip: the clip is not loaded yet")
		return false
	end
	trick = { me = me, back = back, key = key, x = x, y = y, z0 = z, gx = g.z, g = there.z, fx = fx, fy = fy, ux = ux, uy = uy, t = 0, clip = at, turned = 0, last = first, h = math.clamp(z - g.z, 0.6, 1.1), began = nil, way = 0, reach = math.max(0.1, reach) }
	runout, moving = nil, nil
	hold_steady(me)
	hold_still(me)
	return true
end
local function pad_down(b: string): boolean
	local ok, yes = pcall(vise.input.pad_is_down, b)
	return ok and yes == true
end
-- At a run: over in the air and on ahead, at the speed you have. Nothing stops, and you run on after it.
local RUN_FLIP_TIME, RUN_FLIP_UP = 0.86, 1.0 -- seconds, metres
local RUN_FLIP = { FLIP[1], FLIP[2], from = 1.25 / 3.167, rate = 1.08, blend = 0.12 } -- upright again at 2.15 s
local flip_up = 0 -- m/s: over a car or a rim it goes higher
-- The game lets you go on from standing. So the legs are given a clip that ends in a run, and the speed is kept for as long.
-- The clip swallows a push, so until it has faded you are carried along the ground with the legs running already, and then
-- let go at full speed. down: from a height, so the knees take it first.
function start_runout(me: any, ux: number, uy: number, v: number, down: boolean?, legs: any?): boolean
	local x, y, z = position(me)
	if x == nil or v < 2 or not stick() then return false end
	local g = ray(me, x, y, z, x, y, z - 1.7)
	runout = { me = me, x = ux, y = uy, v = v, t = 0, px = x, py = y, pz = z, way = 0, all = 0.62, h = if g ~= nil and not g.blind then math.clamp(z - g.z, 0.5, 1.3) else 1 }
	moving = { ux * v, uy * v, 0 }
	if playing ~= nil and playing.a.legs then playing.t = 0.34 else play(me, legs or Fall.legs(v, down == true), 0.34) end
	hold_still(me)
	keep_pace(me, v)
	return true
end
local function step_gait(dt: number)
	local o = gait
	if runout ~= nil then return end
	o.t += dt
	if o.t < 0.3 and stick() and N("ENTITY::IS_ENTITY_IN_AIR", "h->b", o.me) ~= true then
		local vx, vy, vz = N("ENTITY::GET_ENTITY_VELOCITY", "h,i32->v3", o.me, -1)
		local fx, fy = N("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", o.me)
		if finite(vx, vy, vz, fx, fy) and math.sqrt(vx * vx + vy * vy) < o.v * 0.8 then
			if not o.again then
				o.again = true
				N("PED::FORCE_PED_MOTION_STATE", "h,u32,b,i32,b->b", o.me, vise.joaat(if o.v > 4.6 then "motionstate_sprint" else "motionstate_run"), false, 0, false)
			end
			push(o.me, fx * o.v * 0.95, fy * o.v * 0.95, math.min(vz, 0))
		end
	end
	if o.t >= o.next then
		o.next += 0.2
		local vx, vy = N("ENTITY::GET_ENTITY_VELOCITY", "h,i32->v3", o.me, -1)
		if finite(vx, vy) then table.insert(o.said, string.format("%.1f", math.sqrt(vx * vx + vy * vy))) end
	end
	if o.t > 0.8 or not stick() or fly ~= nil or climb ~= nil or side ~= nil or trick ~= nil or rolling ~= nil then
		log(string.format("pace after it: %s m/s, before %.1f", table.concat(o.said, " "), o.v))
		end_gait()
	end
end
local function step_runout(dt: number, pressed: boolean)
	local o = runout
	o.t += dt
	local fx, fy = facing(o.me)
	if fx ~= nil and o.t > 0.2 then -- you steer
		local n = math.min(1, dt * 8)
		local x, y = o.x + (fx - o.x) * n, o.y + (fy - o.y) * n
		local l = math.sqrt(x * x + y * y)
		if l > 0.1 then o.x, o.y = x / l, y / l end
	end
	local why: string? = if pressed then "jump" elseif not stick() then "stick let go" elseif not free(o.me) then "something else" elseif o.t > o.all then "done" else nil
	local far = o.v * dt
	for _, up in { -0.6, 0, 0.6 } do
		if why == nil and ray(o.me, o.px, o.py, o.pz + up, o.px + o.x * (far + 0.45), o.py + o.y * (far + 0.45), o.pz + up) ~= nil then why = "a wall" end
	end
	if why == nil and (Fall.look(o.me, o.px, o.py, o.pz, o.x, o.y, far * 2 + 0.4) ~= nil or Fall.wide.slant ~= nil) then why = "a wall" end -- bars and mesh as well
	local nx, ny = o.px + o.x * far, o.py + o.y * far
	local g = ray(o.me, nx, ny, o.pz, nx, ny, o.pz - 1.5)
	if why == nil and (g == nil or g.blind) then why = "an edge" end
	if why ~= nil then
		runout = nil
		drop_carry()
		if why == "a wall" or why == "stick let go" then end_gait() else
			push(o.me, o.x * o.v, o.y * o.v, 0)
			if gait ~= nil then gait.t, gait.v = 0, o.v else keep_pace(o.me, o.v) end -- told once: twice begins the run anew
		end
		log(string.format("ran on: %.1f m in %.2f s at %.1f m/s, %s", o.way, o.t, o.v, why))
		return
	end
	local want = if o.t < 0.4 then math.clamp(lowest(o.me) or 1, 0.8, 1.06) else 1 -- the feet on the ground, not the hips on a line
	o.h += (want - o.h) * math.min(0.3, dt * 14)
	o.px, o.py, o.pz, o.way = nx, ny, g.z + o.h, o.way + far
	moving = { o.x * o.v, o.y * o.v, 0 }
	put(o.me, o.px, o.py, o.pz)
end
-- A flip in the air: off an edge, over a car, from roof to roof, or in any jump. It is looked up first how long you will be
-- in the air, and the turn is done a little before the ground.
local BACK_AIR = { T .. "jump@swim@normal@climb_over@safety_a@trick@back_flip@medium", "jump" }
-- The jump that suits the gap: the smallest that comes down on the other side, close to the speed you run at.
local function gap_arc(me: any, ux: number, uy: number, speed: number, least: number): (number, number, string)
	local x, y, z = position(me)
	if x == nil then return speed, 4.6, "?" end
	for _, up in { math.max(4.2, least), math.max(5.2, least), math.max(6, least) } do
		for _, m in { 1.05, 1.2, 1.35, 1.5, 1.7 } do
			local v = math.clamp(speed * m, 4.5, 10.5)
			local time, down = flight_time(me, x, y, z, ux * v, uy * v, up)
			local reach = v * time - (v - speed) * 0.08 -- the push takes a moment
			local x1, y1, top = x + ux * (reach - 1.1), y + uy * (reach - 1.1), z - down
			local inner = if time < 2.4 and time > 0.5 and down < 1.6 then ray(me, x1, y1, top + 0.8, x1, y1, top - 1.4) else nil
			if inner ~= nil and not inner.blind and math.abs(inner.z + 1 - top) < 0.4 then -- a good metre in from the edge
				for d = 0.8, reach - 1, 0.5 do -- is there a gap in between at all?
					if ray(me, x + ux * d, y + uy * d, z, x + ux * d, y + uy * d, z - 3) == nil then return v, up, "to the other side" end
				end
			end
		end
	end
	return math.clamp(speed * 1.12, 4.5, 8), math.max(4.4, least), "down"
end
function air_flip(me: any, vx: number, vy: number, vz: number, back: boolean, what: string): boolean
	local x, y, z = position(me)
	if x == nil then return false end
	local time, down = flight_time(me, x, y, z, vx, vy, vz)
	if time < 0.5 then log(string.format("no flip: the ground is only %.2f s away", time)) return false end
	local rate = math.clamp(0.93 / (time * 0.9), 0.82, 1.9)
	local clip = Fall.turn(back, 0.93 / rate)
	if N("STREAMING::HAS_ANIM_DICT_LOADED", "u32->b", vise.joaat(clip[1])) ~= true then
		pcall(vise.anim.request_dict, clip[1])
		log("no flip: the clip is not loaded yet")
		return false
	end
	end_gait()
	local jumped = in_air(me)
	run, trip, runout = nil, nil, nil
	hold_steady(me)
	if fall == nil then left_ground(me, z) end
	launch(me, "long jump", vx, vy, vz)
	trip.what = what
	play(me, clip, 0.93 / rate + Fall.LATE, false, jumped)
	fly.clip, fly.max, fly.lands, fly.flip = true, time + 0.5, time < 2.4, true
	fly.down = down
	local rest = time - 0.93 / rate
	if rest > 0.12 then -- the turn is over and there is air left: the legs of a jump that comes down
		fly.next, fly.next_t = { STEP_AIR[1][1], STEP_AIR[1][2], from = 0.9 / 3.167, rate = math.clamp(0.4 / rest, 0.51, 1), blend = 0.22 }, rest + 0.12
		fly.far = down + vz * math.max(vz, 0) / (2 * GRAVITY) > 7.2 or time >= 2.4
		if rest > 0.3 and down > 2 or time >= 2.4 then fly.next, fly.next_t = Fall.clip(if time >= 2.4 then 20 else down), rest + 0.12 end
	end
	carry_on(fly)
	if not back and vx * vx + vy * vy > 1 then face(me, vx, vy) end
	log(string.format("%s: %.1f m/s on, %.1f up, %.2f s in the air, %.1f m down, clip x%.2f", what, math.sqrt(vx * vx + vy * vy), vz, time, down, rate))
	trick_t = 0.35
	return true
end
-- true: over it goes. false: no. "gap": no level ground ahead, so let it be a long jump with the flip in it.
local function start_run_flip(me: any, vx: number, vy: number, speed: number): any
	local x, y, z = position(me)
	if x == nil then return false end
	local ux, uy = vx / speed, vy / speed
	local v = math.clamp(speed, 4, 7.5)
	local far = v * RUN_FLIP_TIME
	local high = false
	local g = ray(me, x, y, z, x, y, z - 2.4)
	if g == nil then return "gap" end
	if g.blind or g.nz < 0.8 then return "gap" end
	for _, up in { -0.3, 0.4, 1.2 } do
		local w = ray(me, x, y, g.z + 1 + up, x + ux * (far + 0.7), y + uy * (far + 0.7), g.z + 1 + up)
		if w ~= nil then
			if up < 1 and not w.blind and w.d > 1.2 and ray(me, x, y, g.z + 2.1, x + ux * 5, y + uy * 5, g.z + 2.1) == nil then flip_up = 6.8 return "gap" end -- a car or a low rim: over it
			if w.blind or w.d < 0.8 then
				log("no running flip: something is in the way")
				return false
			end
			high = true -- a wall: into it, then
		end
	end
	local mx, my = x + ux * far * 0.5, y + uy * far * 0.5
	if not high and ray(me, mx, my, g.z + 1.2, mx, my, g.z + 2.9) ~= nil then log("no running flip: no room above") return false end
	local tx, ty = x + ux * far, y + uy * far
	local there = if high then g else ray(me, tx, ty, g.z + 1.2, tx, ty, g.z - 1.6)
	if there == nil then return "gap" end
	if there.blind or there.nz < 0.8 or there.z > g.z + 0.35 then return "gap" end
	v = far / RUN_FLIP_TIME
	local first = trunk(me, ux, uy)
	if first == nil or lowest(me) == nil then log("no running flip: the game does not show the bones") return false end
	play(me, Fall.turn(false, RUN_FLIP_TIME), 3, false, false)
	if playing.said == "not loaded" then
		playing = nil
		log("no running flip: the clip is not loaded yet")
		return false
	end
	trick = { me = me, run = true, x = x, y = y, gx = g.z, g = there.z, fx = ux, fy = uy, ux = ux, uy = uy, v = v, came = speed, far = far, t = 0, turned = 0, last = first, h = math.clamp(z - g.z, 0.6, 2), way = 0, top = 0 }
	face(me, ux, uy)
	hold_steady(me)
	hold_still(me)
	return true
end
local function step_run_flip(dt: number)
	local o = trick
	N("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, JUMP, true)
	o.t += dt
	local a = trunk(o.me, o.fx, o.fy)
	if a ~= nil then
		local d = wrap(a - o.last)
		if math.abs(d) < 1.6 then o.turned += d end
		o.last = a
	end
	local k = math.min(1, o.t / RUN_FLIP_TIME)
	local step = o.v * dt
	if o.way < o.far + 0.6 and not o.wall then -- no waiting for the last frames of the clip
		local nx, ny = o.x + o.ux * step, o.y + o.uy * step
		local z = o.gx + o.h
		local w = ray(o.me, o.x, o.y, z, nx + o.ux * 0.4, ny + o.uy * 0.4, z)
		if w ~= nil and w.blind then w = { nx = -o.ux, ny = -o.uy } end
		if w == nil then
			w = Fall.look(o.me, o.x, o.y, z, o.ux, o.uy, o.v * 0.12 + 0.35)
			local side = Fall.wide.slant
			if w == nil and side ~= nil then
				local l = math.sqrt(side.nx * side.nx + side.ny * side.ny)
				local snx, sny = side.nx / l, side.ny / l
				local into = o.ux * snx + o.uy * sny
				local ux, uy = o.ux - snx * into, o.uy - sny * into
				local m = math.sqrt(ux * ux + uy * uy)
				if into < 0 and m > 0.3 then
					o.ux, o.uy, o.v = ux / m, uy / m, o.v * m
					face(o.me, o.ux, o.uy)
					nx, ny = o.x, o.y
				end
			end
			if w ~= nil and w.d > o.v * dt * 2 + 0.45 then w = nil end
		end
		if w ~= nil and w.nx * o.ux + w.ny * o.uy < -0.4 then
			trick, trick_t = nil, 0.6
			return Fall.crash(o.me, w.nx, w.ny, o.v, 0)
		elseif w ~= nil then
			o.wall = true -- along something: down on the spot
		else
			o.x, o.y, o.way = nx, ny, o.way + step
		end
	end
	local ground = o.gx + (o.g - o.gx) * math.min(1, o.way / o.far)
	if o.wall then
		local under = ray(o.me, o.x, o.y, ground + 1.2, o.x, o.y, ground - 1.6)
		if under ~= nil and not under.blind then ground = under.z end
	end
	local hop = RUN_FLIP_UP * 4 * k * (1 - k) -- known by itself; only the body is read from the bones
	o.body = (o.body or o.h) + (math.clamp(lowest(o.me) or 1, 0.15, 1.15) - (o.body or o.h)) * math.min(0.35, dt * 18)
	o.h = o.body + hop
	o.top = math.max(o.top, o.h)
	put(o.me, o.x, o.y, ground + math.max(0.15, o.h))
	-- the clip is over when its time is: the turn is too quick at one spot to be counted from the bones
	if k >= 0.9 and not o.landing and not o.wall and stick() then -- the foot comes down out of the flip, and the run is in it
		o.landing = true
		play(o.me, Fall.legs(o.v, true), 1.2)
	end
	local why = if k >= 1 and (o.landing or a ~= nil and math.abs(a) < 0.7) then "done" elseif o.t > RUN_FLIP_TIME + 0.08 then "not quite upright" else nil
	if why == nil then return end
	log(string.format("running flip: %s, leaning %.0f degrees, %.2f s, %.1f m on at %.1f m/s, %.1f m high%s", why, math.deg(a or 0), o.t, o.way, o.v, o.top - 1, if o.wall then ", something came in the way" else ""))
	trick, trick_t, moved = nil, 0.3, true
	if o.landing and not o.wall and stick() then
		moving = { o.ux * o.v, o.uy * o.v, 0 }
		start_runout(o.me, o.ux, o.uy, math.clamp(o.came, 3, 7.5), true)
		return
	end
	stop_playing()
	put(o.me, o.x, o.y, ground + 1)
	let_move()
	if not o.wall then
		push(o.me, o.ux * o.v, o.uy * o.v, 0)
		start_runout(o.me, o.ux, o.uy, math.clamp(o.came, 3, 7.5))
	end
end
local function step_trick(dt: number)
	if trick.run then return step_run_flip(dt) end
	local o = trick
	N("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, JUMP, true) -- the same press is no jump as well
	o.t += dt
	o.clip += dt * 1.25
	local a = trunk(o.me, o.fx, o.fy)
	if a ~= nil then
		local d = wrap(a - o.last)
		if math.abs(d) < 1.6 then o.turned += d end
		o.last = a
	end
	local done = math.abs(o.turned) / (2 * math.pi)
	if o.began == nil and done > 0.09 then o.began, o.at = o.t, o.clip end
	local p = if o.began == nil then 0 else math.clamp((done - 0.09) / 0.81, 0, 1)
	o.high = math.max(o.high or 0, p) -- never back
	local hop = (if o.back then 0.8 else 0.7) * math.sin(math.pi * o.high)
	local low = lowest(o.me) or 1
	o.body = (o.body or o.h) + (math.clamp(low, 0.15, 1.15) - (o.body or o.h)) * math.min(0.35, dt * 16)
	o.hop = (o.hop or 0) + (hop - (o.hop or 0)) * math.min(1, dt * 16)
	o.h = o.body + o.hop
	local bars = Fall.look(o.me, o.x, o.y, o.gx + 1, o.ux, o.uy, 0.9)
	if bars ~= nil and bars.d < 0.8 then o.reach = math.max(0.05, o.way) end
	if o.began ~= nil and o.high < 1 and o.way < o.reach then
		local step = math.min((if o.back then 4.5 else 3) * dt, math.max(0, o.reach * math.min(1, o.high * 1.2) - o.way)) -- a backflip throws you back
		o.way += step
		o.x, o.y = o.x + o.ux * step, o.y + o.uy * step
	end
	local ground = o.gx + (o.g - o.gx) * math.min(1, o.way / o.reach)
	put(o.me, o.x, o.y, ground + math.max(0.15, o.h))
	if o.high < 1 and done > 0.8 and a ~= nil and math.abs(a) < 0.35 then o.high = 1 end -- upright already
	local why = if o.high >= 1 then "done" elseif o.began == nil and o.t > 1.6 then "the clip did not turn" elseif o.t > 1.9 then "it took too long" else nil
	if why == nil then return end
	log(string.format("flip %s: %s, %.0f degrees in %.2f s, the turn began %.2f s into the clip, %.1f m", if o.back then "back" else "front", why, math.deg(o.turned), o.t, o.at or -1, o.way))
	if why == "done" and o.at ~= nil then keep(o.key, string.format("%.2f", o.at)) end
	trick, trick_t, moved = nil, 0.35, true
	stop_playing()
	put(o.me, o.x, o.y, ground + 1)
	let_move()
	push(o.me, o.ux * 0.8, o.uy * 0.8, 0)
	if why == "done" then play(o.me, SOFT, 0.45) end
end
-- Hold R2 / RT or Alt and press jump. With it held the game may keep its jump to itself, so the button is read from the pad
-- as well: which one it is, is learned from your ordinary jumps.
local trick_down, trick_held, since_jump = false, false, 9
local raw_jump: string? = vise.storage.get("jump_button")
local function learn_jump()
	local one: string? = nil
	for _, b in { "A", "B", "X", "Y" } do
		if pad_down(b) then
			if one ~= nil then return end
			one = b
		end
	end
	if one ~= nil and one ~= raw_jump then
		raw_jump = one
		keep("jump_button", one)
		log("the jump button is " .. one)
	end
end
-- With a high wall ahead, jump does not start the short hop: you run on to the wall, and there the climb begins. The button
-- is read from the pad then, as for the flips; not known yet (a keyboard): everything as before.
function Fall.dash(me: any, dt: number): boolean
	local now = raw_jump ~= nil and pad_down(raw_jump)
	local hit = now and not Fall.dash_was
	Fall.dash_was = now
	local o = Fall.run_in
	if o ~= nil then
		o.t += dt
		N("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, JUMP, true)
		if game_climbs(me) then
			log(string.format("run up to the wall: the game climbs out of the run, after %.2f s, asked %.1f m before it", o.t, o.asked_at or -1))
			Fall.run_in, pulled = nil, 0
			return true
		end
		local x, y = position(me)
		if x == nil or o.t > 1 or in_air(me) or not free(me) then
			Fall.run_in = nil
			log(string.format("run up to the wall: given up after %.2f s", o.t))
			return false
		end
		local d = (x - o.x) * o.nx + (y - o.y) * o.ny
		if d < 0.95 then
			Fall.run_in = nil
			local fx, fy = facing(me)
			if fx ~= nil and (fx * o.nx + fy * o.ny) > -0.9 then N("ENTITY::SET_ENTITY_HEADING", "h,f32->", me, math.atan2(o.nx, -o.ny)) end
			local got = Fall.near(me)
			log(string.format("run up to the wall: there after %.2f s%s", o.t, if got then "" else ", no edge to take"))
			if got then climb.tap = false end
			return got
		end
		local vx, vy, vz = velocity(me)
		o.wait = (o.wait or 0) - dt
		if d < 2.3 and o.wait <= 0 and not o.high then
			local fx, fy = facing(me)
			if fx ~= nil and fx * o.nx + fy * o.ny < -0.93 then
				o.wait, o.asked_at = 0.14, d
				N("TASK::TASK_CLIMB", "h,b->", me, true)
			end
		end
		if -(vx * o.nx + vy * o.ny) < 3.5 then push(me, -o.nx * 4.5, -o.ny * 4.5, math.min(vz, 0)) end
		return true
	end
	if raw_jump == nil or trick_held or not (cfg.climb and cfg.quick and UPS[cfg.up].fence) then return false end
	Fall.dash_t = (Fall.dash_t or 0) - dt
	if Fall.dash_t <= 0 then
		Fall.dash_t, Fall.ahead = 0.08, nil
		local vx, vy = velocity(me)
		local v = math.sqrt(vx * vx + vy * vy)
		local x, y, z = position(me)
		if x ~= nil and v > 2.5 and v < 12 then
			local ux, uy = vx / v, vy / v
			local w = ray(me, x, y, z, x + ux * 3.9, y + uy * 3.9, z)
			if w ~= nil and not w.blind and w.d > 0.9 and math.abs(w.nz) < 0.3 and ux * w.nx + uy * w.ny < -0.75 then
				local l = math.sqrt(w.nx * w.nx + w.ny * w.ny)
				local nx, ny = w.nx / l, w.ny / l
				local e = find_edge(me, w.x + nx * 0.6, w.y + ny * 0.6, z, -nx, -ny)
				if e ~= nil and e.top - z > 1.2 then Fall.ahead = { x = w.x, y = w.y, nx = nx, ny = ny, t = 0, high = e.top - z > Fall.OWN } end
			end
		end
	end
	if Fall.ahead == nil then return false end
	N("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, JUMP, true)
	if hit and free(me) then
		Fall.run_in, Fall.ahead = Fall.ahead, nil
		face(me, -Fall.run_in.nx, -Fall.run_in.ny)
		return true
	end
	return false
end
local function step_tricks(me: any, dt: number, air: boolean, jump: boolean, pressed: boolean): boolean
	trick_t = math.max(0, trick_t - dt)
	local pull = select(2, pcall(vise.input.pad_axis, "RT"))
	local held = (type(pull) == "number" and pull > 0.25) or pad_down("RT") or key_down("ALT")
	local touched = held or (type(pull) == "number" and pull > 0.02)
	if touched and not trigger.on then -- is there anybody to hit?
		local x, y, z = position(me)
		trigger.fight = N("WEAPON::IS_PED_ARMED", "h,i32->b", me, 7) == true or N("PED::IS_PED_IN_MELEE_COMBAT", "h->b", me) == true
		if not trigger.fight and x ~= nil then
			for _, h in Cars.around(x, y, z, 2.6, 1) do
				if h ~= me then trigger.fight = true break end
			end
		end
	end
	trigger.on = touched
	if touched and cfg.tricks and not trigger.fight then
		for _, c in PUNCH do N("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, c, true) end
		if held and (raw_jump ~= nil or key_down("ALT")) then N("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, JUMP, true) end -- or the game vaults
	end
	local late = held and not trick_held and since_jump < 0.3 -- jump first and L2 a moment after: a flip all the same
	trick_held = held
	since_jump = if pressed then 0 else since_jump + dt
	if not held then
		if pressed then learn_jump() end
		trick_down = jump
		return false
	end
	local now = jump or (raw_jump ~= nil and pad_down(raw_jump)) or key_down("SPACE")
	Fall.want = math.max(0, (Fall.want or 0) - dt)
	local hit = late or (now and not trick_down)
	if not hit and Fall.want > 0 and not game_climbs(me) then hit = true end
	if hit then Fall.want = 0 end
	trick_down = now
	if not hit or not cfg.tricks then return false end
	local why = if Fall.heavy > 0 then "still taking the fall" elseif trick_t > 0 then "too soon after the last one"
		elseif N("WEAPON::IS_PED_ARMED", "h,i32->b", me, 7) == true then "something in your hands"
		elseif N("PED::IS_PED_IN_MELEE_COMBAT", "h->b", me) == true then "in a fight"
		elseif game_climbs(me) then "the game climbs"
		elseif N("PED::IS_PED_RAGDOLL", "h->b", me) == true then "you are down"
		elseif not free(me) then "something else has hold of you" else nil
	if why == "the game climbs" then Fall.want = 0.8 end
	if why ~= nil then log("no flip: " .. why .. (if Fall.want > 0 then ", right after it" else "")) return false end
	local ok, y = pcall(vise.input.pad_axis, "LY")
	local vx, vy, vz = velocity(me)
	local speed = math.sqrt(vx * vx + vy * vy)
	if not finite(speed, vz) then return false end
	local back = (ok and type(y) == "number" and y < -0.4) or key_down("S")
	local fx, fy = facing(me)
	if air or fly ~= nil then -- in a jump or a fall
		if fly ~= nil and fly.clip then return false end
		back = back and fx ~= nil and vx * fx + vy * fy < 3
		return air_flip(me, vx, vy, if since_jump < 0.45 then math.max(vz, 4.6) else vz, back, "flip in the air")
	end
	if speed > 2.5 then
		flip_up = 0
		local how = start_run_flip(me, vx, vy, speed)
		if how == "gap" then
			local v, up, where = gap_arc(me, vx / speed, vy / speed, speed, flip_up)
			return air_flip(me, vx / speed * v, vy / speed * v, up, false, if flip_up > 0 then "running flip over it" else "running flip over the gap, " .. where)
		end
		if not how then return false end -- the ordinary jump then
		run, fly, trip, fall, moving, runout = nil, nil, nil, nil, nil, nil
		end_gait()
		return true
	end
	return start_trick(me, back)
end
function Fall.plain(me: any, dt: number): boolean
	local f = fall
	if fly ~= nil or side ~= nil or run ~= nil or Fall.body ~= nil then return false end
	local vx, vy, vz = velocity(me)
	if not finite(vx, vy, vz) then return false end
	if f.t < 0.3 or vx * vx + vy * vy > 1 then f.vx, f.vy = vx, vy end -- the way you went, for the landing: the ground takes it at once
	f.look = (f.look or 0) - dt
	if vz > -8 or f.look > 0 or not free(me) then return false end
	f.look = 0.05
	local x, y, z = position(me)
	if x == nil then return false end
	local time, deep = Fall.time(me, x, y, z, vx, vy, vz)
	if time > 0.5 or f.top - z + deep <= 7.2 then return false end
	log(string.format("a plain fall of %.1f m", f.top - z + deep))
	Fall.limp(me, vx, vy, vz, f.top, time)
	return true
end
local function landed(me: any, z: number)
	local f = fall
	fall = nil
	local drop = f.top - z
	if not cfg.roll or drop > SAFE or f.t < 0.2 then return end
	if f.jump and f.from - z < LEVEL then
		log(string.format("landing: level ground (%.1f m lower), no roll", f.from - z))
		local lx, ly = velocity(me)
		local v = math.sqrt(lx * lx + ly * ly)
		if runout == nil and gait == nil and v > 3 and stick() then keep_pace(me, v) end
		return
	end
	if drop < 0.5 then return end
	local ragdoll = N("PED::IS_PED_RAGDOLL", "h->b", me) == true
	if f.ours and ragdoll then log("no roll: something knocked you over") end
	if drop > 2 and type(f.health) == "number" and f.health > 0 then healing = { me = me, health = f.health, t = 0.4 } end
	local vx, vy = velocity(me)
	local speed = math.sqrt(vx * vx + vy * vy)
	if not f.ours and drop > 3.5 and not ragdoll and speed <= 2.5 then -- slow off an edge: over if there is any way at all in it, else knees and hands
		if f.vx ~= nil and f.vx * f.vx + f.vy * f.vy > speed * speed then vx, vy = f.vx, f.vy end
		speed = math.sqrt(vx * vx + vy * vy)
		if not (speed > 1 and ROLLS[cfg.style].over and start_roll(me, vx, vy, speed)) then play(me, SOFT, SOFT[3], false, true) end
		log(string.format("down from %.1f m, %.1f m/s on: %s", drop, speed, if rolling ~= nil then "a roll" else "knees and hands"))
		return
	end
	if (f.ours or drop > 2.2) and speed > 2.5 and not ragdoll then
		local a = ROLLS[cfg.style]
		if not (a.over and start_roll(me, vx, vy, speed)) then
			if a.over then a = SOFT end
			runout = nil
			drop_carry()
			play(me, a, a[3], false, true)
		end
		log(string.format("roll %d: fell %.1f m, going %.1f m/s", cfg.style, drop, speed))
	elseif f.ours and not ragdoll then
		log(string.format("no roll: only %.1f m/s left", speed))
	end
end
local function step_healing(dt: number)
	local h = healing
	h.t -= dt
	local now = N("ENTITY::GET_ENTITY_HEALTH", "h->i32", h.me)
	if type(now) == "number" and now > 0 and now < h.health then N("ENTITY::SET_ENTITY_HEALTH", "h,i32,u64,u64->", h.me, h.health, ZERO, ZERO) end
	if h.t <= 0 then healing = nil end
end

-- On and off ----------------------------------------------------------------------------------------------------------
local function say(text: string)
	pcall(vise.gameui.notice, "tip", "", text, nil, 3)
end
local function reset()
	turning, runout, moving, kick_t = nil, nil, nil, 0
	end_gait()
	Fall.heavy, Fall.wide, Fall.body, Fall.up = 0, nil, nil, nil
	Fall.run_in, Fall.ahead = nil, nil
	flip_up, kinds = 0, SOLID
	run, climb, fly, trip, side, fall, healing, hands, rolling, trick, kicks, air_t, ground_t = nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, 0, 0, 0
	stop_playing()
	let_move()
	let_go()
end
local function switch(on: boolean)
	cfg.on = on
	keep("on", on)
	reset()
	say(if on then "Parkour ON" else "Parkour OFF")
	log(if on then "on" else "off", true)
end
local hold, held = 0, false
local key_held = false
local function chord(dt: number)
	local keys = vise.input.is_down("CTRL") == true and vise.input.is_down("SHIFT") == true and vise.input.is_down("J") == true
	if keys and not key_held then switch(not cfg.on) end
	key_held = keys
	local down = vise.input.pad_is_down("RB") == true and vise.input.pad_is_down("DPAD_DOWN") == true
	if not down then
		hold, held = 0, false
	elseif not held then
		hold += dt
		if hold >= 0.6 then
			held = true
			switch(not cfg.on)
		end
	end
end

-- The last safety: after a move of ours nobody hangs in the air. Falling is looked at, not trusted.
local loose_t, loose_z = 0, 0
local function set_down(me: any, why: string)
	local vx, vy = velocity(me)
	log("set down: " .. why, true)
	reset()
	N("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", me, false, false)
	N("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", me, false)
	N("ENTITY::SET_ENTITY_COLLISION", "h,b,b->", me, true, true)
	push(me, math.clamp(vx, -3, 3), math.clamp(vy, -3, 3), -4)
	moved, loose_t, pulled = false, 0, nil
end
local function step_safety(me: any, dt: number, air: boolean): boolean
	if pulled ~= nil then -- the game's own climb, asked for by us: it takes 3 s at most
		if game_climbs(me) then
			pulled += dt
			local _, _, pz = position(me)
			if math.abs(pz - (Fall.pulled_z or -999)) > 0.05 then Fall.pulled_z, Fall.pulled_t = pz, pulled end
			if pulled > 12 or pulled - (Fall.pulled_t or 0) > 4 then
				set_down(me, "the game's climb did not end")
				return true
			end
		else
			pulled, Fall.pulled_z, Fall.pulled_t = nil, nil, nil
		end
	end
	if fly ~= nil or side ~= nil or climb ~= nil then moved = true end
	if not air or not moved or fly ~= nil or side ~= nil or not free(me) then
		if not air and ground_t > 0.25 then moved = false end
		loose_t = 0
		return false
	end
	local x, _, z = position(me)
	if x == nil then return false end
	if loose_t == 0 then loose_z = z end
	loose_t += dt
	if loose_t >= 0.8 then -- by now a fall is three metres deep
		if loose_z - z < 0.8 then
			set_down(me, string.format("hanging in the air, %.1f m in %.1f s", loose_z - z, loose_t))
			return true
		end
		loose_t = 0
	end
	return false
end

local HOLD = 0.2 -- seconds the jump button is held for a wall move
local was_down, who, down_t, look = false, nil, 0, 0
local kicked = false -- one kick for one press
fetch()
local function step(dt: number)
	now_t += dt
	step_owed(dt)
	if frozen ~= nil then
		frozen_t += dt
		if frozen_t > HELD_MAX or N("ENTITY::IS_ENTITY_DEAD", "h->b", frozen) == true then
			log("let go: held for " .. string.format("%.1f s", frozen_t))
			reset()
			return
		end
	end
	chord(dt)
	if not cfg.on then return end
	local me = N("PLAYER::PLAYER_PED_ID", "->h")
	if me == nil or not vise.native.handle_valid(me) then
		reset()
		return
	end
	if me ~= who then -- the other character
		who = me
		reset()
		fetch()
	end
	kinds, placed = SOLID, nil
	Fall.step(dt)
	local down = N("PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, JUMP) == true
	if Fall.heavy > 0 then
		Fall.heavy -= dt
		N("PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, JUMP, true)
		down = false
	end
	local pressed = down and not was_down
	was_down = down
	down_t = if down and not pressed then down_t + dt else 0
	if pressed then kicked, stepped, look = false, false, 0 end

	if turning ~= nil then step_turning(dt) end
	if playing ~= nil then step_playing(dt) end
	if #ended > 0 then step_ended(dt) end
	if healing ~= nil then step_healing(dt) end
	if hands ~= nil then step_hands(dt) end
	if rolling ~= nil then
		with_cars(step_roll, dt)
		return
	end
	if Fall.rise(dt, pressed) then return end
	if trick ~= nil then
		with_cars(step_trick, dt)
		return
	end
	if climb ~= nil then
		moved, loose_t = true, 0
		step_climb(dt)
		if climb == nil then fall = nil end
		return
	end
	local air = in_air(me) or (fly ~= nil and fly.carry ~= nil)
	if step_safety(me, dt, air) then return end
	if runout ~= nil and (playing == nil or playing.a.legs) and climb == nil and side == nil and fly == nil then with_cars(step_runout, dt, pressed) elseif runout ~= nil then runout, moving = nil, nil end
	if gait ~= nil then step_gait(dt) end
	if climb == nil and side == nil and with_cars(step_tricks, me, dt, air, down, pressed) then return end
	if not air and climb == nil and side == nil and fly == nil and runout == nil and run == nil then
		if Fall.dash(me, dt) then return end
	else
		Fall.run_in, Fall.ahead = nil, nil
	end
	if not air and not down and run == nil and steady == nil and kicks == 0 and fly == nil and trip == nil and side == nil and fall == nil then
		return -- on the ground, nothing going on
	end

	if air then
		air_t += dt
		ground_t = 0
		local x, _, z = position(me)
		if x ~= nil then
			if fall == nil and Fall.heavy <= 0 and free(me) then left_ground(me, z) end
			if fall ~= nil then
				fall.t += dt
				if game_climbs(me) then fall = nil else fall.top = math.max(fall.top, z) end
			end
			if fall ~= nil and cfg.roll then
				if fall.top - z <= SAFE then hold_steady(me) else let_go() end
				if Fall.plain(me, dt) then return end
			end
		end
	else
		ground_t += dt
		air_t = 0
		if fall ~= nil and fly == nil and side == nil then
			local x, _, z = position(me)
			if x ~= nil then landed(me, z) end
		end
		if ground_t > 0.25 and run == nil and fly == nil and side == nil then
			kicks = 0
			let_go()
		end
	end
	if fly ~= nil then step_fly(dt, air) end
	if trip ~= nil then step_trip(me, dt, air) end
	if side ~= nil then
		with_cars(step_side, dt, down, pressed)
		return
	end

	if kick_t > 0 and not pressed then
		local before = kick_t
		kick_t -= dt
		if not air or climb ~= nil then
			kick_t = 0
		elseif math.floor(before / 0.05) ~= math.floor(kick_t / 0.05) and free(me) then
			if kick(me) then
				kicked = true
			elseif kick_t <= 0 then
				why_no_kick(me)
			end
		end
	end
	if pressed then
		if air then
			if free(me) and not grab(me) and not run_wall(me) then kicked = kick(me) end
			if not kicked and climb == nil and side == nil then kick_t = 0.25 end
			run = nil
		elseif free(me) and Fall.near(me) then
			run = nil
			return
		elseif cfg.long and free(me) then
			local vx, vy = velocity(me)
			local speed = math.sqrt(vx * vx + vy * vy)
			if speed > 4.5 then run = { x = vx / speed, y = vy / speed, speed = speed, t = 0 } end
		end
	elseif down and down_t >= HOLD then -- held: whatever comes within reach on the way
		look -= dt
		if look <= 0 and (air or down_t < HOLD + 0.15) then
			look = 0.1
			if free(me) and not grab(me) and air and not run_wall(me) and not kicked and down_t < HOLD + 0.15 then kicked = kick(me) end
			if climb ~= nil or side ~= nil then run = nil return end
		end
	end
	if run ~= nil and not pressed then
		run.t += dt
		if run.t > 0.8 or game_climbs(me) then
			run = nil
		elseif air then
			local _, _, vz = velocity(me)
			local v = math.clamp(run.speed * cfg.jump, 6, 14)
			local up = math.clamp(math.max(vz, 0) + 1.5, 4.8, 5.8)
			hold_steady(me)
			log(string.format("long jump: ran %.1f m/s, about %.0f m", run.speed, v * 2 * up / GRAVITY))
			launch(me, "long jump", run.x * v, run.y * v, up)
			if cfg.flip then
				play(me, FLIP, 0.62, false, true)
				fly.clip = true
				carry_on(fly)
			end
			run, ground_t = nil, 0
		end
	end
end

-- VISE stops a tick for good at its first error, and you would stay as the move had you. So an error ends the move instead.
local errors, rest = 0, 0
vise.on_tick(function(dt: number)
	if not vise.native.available() then return end
	dt = math.clamp(if dt > 0 then dt else 1 / 60, 0.001, 0.1)
	if rest > 0 then
		rest -= dt
		step_owed(dt)
		return
	end
	local ok, why = pcall(step, dt)
	if ok then return end
	errors += 1
	log("ERROR " .. errors .. ": " .. tostring(why), true)
	pcall(reset)
	rest = if errors >= 5 then 1e9 else 1 -- five times: off until it is loaded again
end)
vise.on_unload(function()
	pcall(reset)
	for _, o in owed do pcall(o.again) end
end)

local show = false
vise.on_tick(function()
	if not show then return end
	show = false
	cfg.style = cfg.style % #ROLLS + 1
	keep("style10", cfg.style)
	if who ~= nil and vise.native.handle_valid(who) and free(who) and not in_air(who) then
		local fx, fy = facing(who)
		if not (ROLLS[cfg.style].over and fx ~= nil and start_roll(who, fx * 4, fy * 4, 4)) then play(who, ROLLS[cfg.style], ROLLS[cfg.style][3]) end
	end
end)

local SWITCHES = { { "long", "Long jump: jump while sprinting" }, { "climb", "Climb: hold jump near any edge" }, { "run", "Wall step: jump beside a wall, foot on it and on ahead" }, { "along", "Run along the wall instead" }, { "kick", "Wall kick: hold jump at a high wall" }, { "roll", "Roll when landing" }, { "tricks", "Flips: hold R2 (or Alt) and press jump, stick back: backflip" }, { "flip", "Front flip in the long jump" }, { "quick", "High walls: the leap and climb" }, { "details", "Details in vise.log (for a bug report)" } }

-- The page in VISE menu > Extensions & Custom Menus. It has rows to switch and to select, no sliders: those step.
local function next_climb()
	cfg.up = cfg.up % #UPS + 1
	keep("up13", cfg.up)
end
local function stepped(now: number, by: number, low: number, high: number): number
	local to = math.floor((now + by) / by + 0.01) * by
	return if to > high + 0.001 then low else to
end
local bridge: any, page: any, page_t = nil, nil, 0
local okB, whyB = pcall(function()
	if type((vise :: any).menu) ~= "table" then error("this VISE has no page for scripts") end
	bridge = (require("menu_bridge") :: any).new()
	page = bridge:add_menu("parkour", "Parkour", "Climb, flips, wall step, wall kick, long jump and roll")
	page:add_toggle("on", "Parkour on", "Also: Ctrl+Shift+J, or hold R1 / RB + d-pad down.", cfg.on, switch)
	for _, m in SWITCHES do
		page:add_toggle(m[1], m[2], "", cfg[m[1]] == true, function(v: boolean)
			cfg[m[1]] = v
			keep(m[1], v)
		end)
	end
	page:add_action("style", "Roll style", "Select for the next one. Close the menu to see it.", function() show = true end)
	page:add_action("up", "Climb style", "Select for the next one. Seen on your next climb.", next_climb)
	page:add_action("jump", "Long jump strength", "Select to change, 1.0 to 2.5.", function()
		cfg.jump = stepped(cfg.jump, 0.1, 1, 2.5)
		keep("jump2", cfg.jump)
	end)
	page:add_action("reach", "Climb height", "Above the chest. Select to change, 1 to 6 m.", function()
		cfg.reach = stepped(cfg.reach, 0.5, 1, 6)
		keep("reach14", cfg.reach)
	end)
end)
if not okB then bridge = nil end
local function pages(dt: number)
	bridge:poll()
	page_t -= dt
	if page_t > 0 then return end
	page_t = 0.5
	page:set_toggle("on", cfg.on)
	for _, m in SWITCHES do page:set_toggle(m[1], cfg[m[1]] == true) end
	page:set_label("style", string.format("Roll style: %d of %d", cfg.style, #ROLLS))
	page:set_label("up", string.format("Climb style: %d of %d", cfg.up, #UPS))
	page:set_label("jump", string.format("Long jump strength: %.1f", cfg.jump))
	page:set_label("reach", string.format("Climb height: %.1f m", cfg.reach))
	bridge:sync()
end
vise.on_tick(function(dt: number)
	if bridge ~= nil and not pcall(pages, dt) then bridge = nil end
end)

vise.ui.on_menu(function()
	vise.ui.window("Parkour", function()
		local v, changed = vise.ui.checkbox("Parkour on (Ctrl+Shift+J, or hold R1 / RB + d-pad down)", cfg.on)
		if changed then switch(v) end
		for _, m in SWITCHES do
			v, changed = vise.ui.checkbox(m[2], cfg[m[1]])
			if changed then
				cfg[m[1]] = v
				keep(m[1], v)
			end
		end
		if vise.ui.button(string.format("Roll style %d of %d: next, and show it", cfg.style, #ROLLS)) then show = true end
		if vise.ui.button(string.format("Climb style %d of %d: next (seen on your next climb)", cfg.up, #UPS)) then next_climb() end
		for _, m in { { "jump", "Long jump strength", 1.0, 2.5 }, { "reach", "Climb height above the chest (m)", 1.0, 6.0 } } do
			v, changed = vise.ui.slider_float(m[2], cfg[m[1]], m[3], m[4])
			if changed then
				cfg[m[1]] = v
				keep(if m[1] == "reach" then "reach14" else "jump2", v)
			end
		end
	end)
end)

vise.log("[parkour] 1.2.1 ready, " .. (if bridge ~= nil then "in the VISE page, " else "no VISE page (" .. string.sub(tostring(whyB), 1, 90) .. "), ") .. (if cfg.on then "on" else "off"))
