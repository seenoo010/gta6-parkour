--!nonstrict
-- Parkour 1.0.1 by seenoo, for GTA VI (game build 1.0.2.1) under VISE. Story mode only.
-- One file: scripts\parkour.luau. Delete it to remove the mod. MIT licence, see LICENSE.txt.
-- Made with the help of Claude (Anthropic).
-- Moves, all on the game's own jump button:
--   Long jump   jump while sprinting.
--   Climb       keep jump held near any edge: a wall, a roof, a balcony, an air conditioner. High ones are run up first.
--   Wall run    keep jump held in the air along a wall. Jump again: off it.
--   Wall kick   keep jump held in the air at a wall with no edge in reach. Three at most before landing.
--   Roll        when you land out of a move or a fall, still moving. Falls up to 8 m do no harm then.
-- On / off: hold R1 / RB and d-pad down, or Ctrl+Shift+J, or VISE menu > Extensions & Custom Menus > Parkour.
-- The animations are the game's own (gameplay@traversal@generic). Angles are radians in this game.

local JUMP = 0xD9D0E1C0 -- INPUT_JUMP
local SOLID = 17 -- walls and ground, objects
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
	run = vise.storage.get("run") ~= "0",
	roll = vise.storage.get("roll") ~= "0",
	flip = vise.storage.get("flip") == "1", -- a front flip in the long jump
	style = num("style10", 1, 1, 3), -- which landing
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
local function ray(me: any, ax: number, ay: number, az: number, bx: number, by: number, bz: number): any
	local lx, ly, lz = bx - ax, by - ay, bz - az
	local len = math.sqrt(lx * lx + ly * ly + lz * lz)
	if not finite(len) or len < 0.01 then return nil end
	local id = N("SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE", "v3,v3,i32,h,i32->i32", ax, ay, az, bx, by, bz, SOLID, me, 7)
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
local function position(me: any): (number?, number, number)
	local x, y, z = N("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, true)
	if finite(x, y, z) then return x, y, z end
	return nil, 0, 0
end
local function velocity(me: any): (number, number, number)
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
local OVER_1, OVER_2, OVER_3 = turn_part(1.44, 0.72, 0.13), turn_part(1.56, 0.95, 0.05), turn_part(1.8, 0.75, 0.05)
-- How high the chest is above the ground in it, so that neck, back, hips and feet touch down in turn (measured, flesh added).
local TURN_H = { { 1.44, 0.36 }, { 1.5, 0.30 }, { 1.58, 0.25 }, { 1.67, 0.17 }, { 1.78, 0.22 }, { 1.85, 0.44 }, { 1.92, 0.68 }, { 2.0, 0.88 }, { 2.09, 1.0 } }
local UP_AGAIN = { T .. "land@normal@stand@sprint@high", "move", from = 1.0 / 2.1, rate = 1.1, blend = 0.16 } -- off at a run
local FLIP = { T .. "jump@swim@normal@climb_over@safety_a@trick@front_flip@medium", "jump", from = 1.25 / 3.167, rate = 1.5 }
local ROLLS = { -- the last number: seconds until you have your legs back
	{ FLIP[1], FLIP[2], 0.62, over = true, parts = { -- clip, seconds, how high the chest is at its lowest
		{ DOWN, 0.17, 0.92 }, { OVER_1, 0.12 / 0.72, 0.4 }, { OVER_2, 0.24 / 0.95, 0.4 }, { OVER_3, 0.29 / 0.75, 0.4 }, { UP_AGAIN, 0.28, 0.97 } } }, -- like the landing roll of the older games
	{ T .. "land@normal@stand@sprint@very_high", "move", 1.7 }, -- low, hands on the ground
	{ T .. "land@normal@stand@sprint@high", "move", 1.5 }, -- the same, up again sooner
}
local SOFT = { DOWN[1], DOWN[2], 0.8, from = 0.1, rate = 1.3, blend = 0.08 } -- knees and hands take it, where there is no room to roll
local function fetch()
	for _, a in { UPS[1], UPS[2], UPS[3], UPS[4], UPS[4].over, { RUN_LOW.clip }, { RUN_HIGH.clip }, CATCH, SPRINT, ROLLS[1], ROLLS[2], ROLLS[3] } do pcall(vise.anim.request_dict, a[1]) end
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
		buffer.writef32(b, 0x20, p.a.blend or 0.08)
		buffer.writef32(b, 0x24, 0.2)
		buffer.writei32(b, 0x28, -1)
		buffer.writeu32(b, 0x38, 2)
		buffer.writef32(b, 0x50, 0.25)
		N("TASK::PLAY_ENTITY_SCRIPTED_ANIM", "h,buf->", p.me, b)
		return "asked from the middle"
	end
	local ok, a, b = pcall(vise.anim.play, p.me, p.a[1], p.a[2], { loop = p.loop, rate = 1, blend_in = 0.08, blend_out = 0.2, auto_request = true })
	local said = if type(a) == "table" then a.status or a.error or "table" else a
	return tostring(ok) .. " " .. tostring(said) .. (if b ~= nil then " " .. tostring(b) else "")
end
local function play(me: any, a: any, seconds: number, loop: boolean?, clear: boolean?)
	playing = { me = me, a = a, t = seconds, loop = loop == true, clear = clear == true, age = 0, tries = 1 }
	playing.said = start_clip(playing)
end
local function stop_playing()
	if playing ~= nil then
		pcall(vise.anim.stop, playing.me, 0.2)
		if playing.a.from ~= nil then N("TASK::STOP_ANIM_TASK", "h,u32,u32,f32->", playing.me, vise.joaat(playing.a[1]), vise.joaat(playing.a[2]), 0.2) end
		playing = nil
	end
end
local function step_playing(dt: number)
	local p = playing
	p.t -= dt
	p.age += dt
	if p.t <= 0 then return stop_playing() end
	if p.age < 0.15 or p.seen then return end
	p.seen = true
	local ok, on = pcall(vise.anim.is_playing, p.me, p.a[1], p.a[2])
	local name = string.match(p.a[1], "generic@(.*)") or p.a[1]
	if not (p.a.quiet and ok and on == true) then log(string.format("clip %s/%s: play said %s, playing %s, try %d", name, p.a[2], p.said, tostring(ok and on), p.tries)) end
	if ok and on ~= true and not deaf[p.a[1]] then
		if p.tries == 1 then
			p.tries, p.age, p.seen, p.clear = 2, 0, false, true
			p.said = start_clip(p)
		else
			deaf[p.a[1]] = true
		end
	end
end

-- Held in place on a wall: nothing pushes you, and the clip has you to itself.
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
local function lean(me: any, a: number, x: number, y: number)
	local yaw = math.atan2(-x, y)
	owed.lean = nil
	leaning = if a ~= 0 then { me = me, yaw = yaw } else nil
	N("ENTITY::SET_ENTITY_ROTATION", "h,v3,i32,b->", me, a, 0, yaw, 2, true)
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
	N("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", me, x, y, z, true, true, false, 0.0) -- keep the task and its pose: without that every move wipes the clip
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
local function launch(me: any, what: string, vx: number, vy: number, vz: number)
	fly = { me = me, x = vx, y = vy, z = vz, t = 0, slow = 0, max = 1.7 * vz / GRAVITY }
	local x, y, z = position(me)
	trip = { what = what, x = x or 0, y = y, z = z, top = z, t = 0, lost = 0 }
	push(me, vx, vy, vz)
	ours()
	if fall ~= nil then fall.jump = what == "long jump" end
end
local function step_fly(dt: number, air: boolean)
	local f = fly
	f.t += dt
	if f.t > f.max or game_climbs(f.me) or (not air and f.t > 0.25) then
		fly = nil
		return
	end
	local vx, vy, vz = velocity(f.me)
	local want = f.z - GRAVITY * f.t
	if trip ~= nil then trip.lost = math.max(trip.lost, want - vz) end
	local asked = f.x * f.x + f.y * f.y
	f.slow = if f.t > 0.1 and vx * f.x + vy * f.y < asked * 0.25 then f.slow + dt else 0
	if f.slow > 0.12 then -- against a wall
		fly = nil
		return
	end
	push(f.me, f.x, f.y, want)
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
local function find_edge(me: any, x: number, y: number, z: number, fx: number, fy: number): (any, string, number)
	local most = cfg.reach + FENCE_MORE
	local head = ray(me, x, y, z, x, y, z + most + 1.2)
	local free_up = if head == nil then most + 1.2 elseif head.blind then 0 else head.d
	local function top_at(px: number, py: number, from: number, to: number): any
		local t = ray(me, px, py, from, px, py, to)
		return if t ~= nil and not t.blind and t.nz > 0.7 then t else nil
	end
	local why, seen = "nothing to stand on within reach", -math.huge -- of the highest one looked at, for the log
	for _, d in { 0.45, 0.7, 0.95, 1.2 } do -- the nearest one: you do not reach past an air conditioner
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
			if not good and h > 0.4 and h > seen then
				no = if top.nz <= 0.7 then "its top is too steep"
					elseif h + 0.9 > free_up then string.format("you are under something, %.1f m free above your chest", free_up)
					elseif ray(me, x, y, top.z + 0.15, px, py, top.z + 0.15) ~= nil then "something is in the way to it"
					else "no room to stand on it"
			end
			if good and h > cfg.reach then -- higher only over something thin
				good = h <= most and top_at(px + fx * 0.9, py + fy * 0.9, top.z + 0.3, top.z - 0.8) == nil
				if not good then no = "too high" end
			end
			if good and h > 0.4 then -- room for two hands
				for _, w in { 0.2, -0.2 } do
					if top_at(px - fy * w, py + fx * w, top.z + 0.2, top.z - 0.2) == nil then good, no = false, "too narrow for two hands" end
				end
			end
			if no ~= nil and h > seen then why, seen = string.format("an edge %.1f m above the chest, %.1f m ahead: %s", h, d, no), h end
			if good then
				best = { top = top.z, d = d }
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
local function face(me: any, x: number, y: number)
	N("ENTITY::SET_ENTITY_HEADING", "h,f32->", me, math.atan2(-x, y))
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
	fly, side = nil, nil
	local rise, d = e.top - z, e.d
	local hx, hy = fx, fy
	local high = rise > 1.2
	local gx, gy, near = x, y, nil
	if high then -- square to the wall and at arm's length from it, if the edge is still there from that spot
		for _, at in { e.top - 0.12, z + 0.2, z - 0.5 } do
			local w = ray(me, x, y, at, x + fx * 1.5, y + fy * 1.5, at)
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
	climb = { me = me, top = e.top, d = d, ix = fx, iy = fy, t = 0, x = x, y = y, gx = gx, gy = gy, z = z, step = "up", high = high, way = UPS[cfg.up] }
	hold_steady(me)
	face(me, fx, fy)
	if high and (climb.way.lean ~= nil or climb.way.fence or not climb.way.game) then hold_still(me) end -- the game will not climb for somebody who is held
	if high then hands = { me = me, top = e.top, wx = gx + fx * (UPS[cfg.up].arm or ARM), wy = gy + fy * (UPS[cfg.up].arm or ARM), ix = fx, iy = fy, t = 0, next = 0.1, stop = 2.6, said = {} } end
	if high and cfg.quick and UPS[cfg.up].fence then -- a wall with a roof behind it, not a fence
		local far = d + 0.3
		local roof = ray(me, gx + fx * far, gy + fy * far, e.top + 0.4, gx + fx * far, gy + fy * far, e.top - 0.4)
		if roof ~= nil and not roof.blind and math.abs(roof.z - e.top) < 0.25 then
			local r = if rise > 1.65 then RUN_HIGH else RUN_LOW
			local vx, vy = velocity(me)
			local reach = math.clamp((e.top + r.rise[1][2] - z) / 4.2, 0.14, 0.4) -- seconds until the hands are on the edge
			climb.run = { r = r, reach = reach, at = r.from, hx = hx, hy = hy, x0 = x, y0 = y, z0 = z, came = math.max(0, vx * fx + vy * fy) }
			play(me, run_part(r, math.max(0.01, r.from - reach * r.rate), 0.1), 6, false, true)
			if playing ~= nil and playing.said == "not loaded" then climb.run = nil end
		end
	end
	if climb.run ~= nil then
		-- playing already
	elseif high then play(me, UPS[cfg.up], 6, UPS[cfg.up].loop, true) else stop_playing() end
	log(string.format("climb: the edge is %.1f m above the chest, %.1f m ahead", rise, e.d))
	return true
end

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
	launch(me, "wall kick", ux, uy, 6.0)
end
local function kick(me: any): boolean
	if not cfg.kick or kicks >= MAX_KICKS then return false end
	local x, y, z = position(me)
	local fx, fy = facing(me)
	if x == nil or fx == nil then return false end
	local best: any = nil
	for i = 0, 7 do
		local a = i * math.pi / 4
		local dx, dy = fx * math.cos(a) - fy * math.sin(a), fx * math.sin(a) + fy * math.cos(a)
		local r = wall_at(me, x, y, z, dx, dy, 1.1)
		if r ~= nil and (best == nil or r.d < best.d) then best = r end
	end
	if best == nil then return false end
	kick_off(me, best)
	return true
end

local function run_wall(me: any): boolean
	if not cfg.run or (fall ~= nil and fall.sides >= 2) then return false end
	local x, y, z = position(me)
	if x == nil then return false end
	local vx, vy = velocity(me)
	local speed = math.sqrt(vx * vx + vy * vy)
	if speed < 4 then return false end
	for _, s in { 1, -1 } do
		local w = wall_at(me, x, y, z, -vy / speed * s, vx / speed * s, 1.1)
		if w ~= nil then
			local into = vx * w.nx + vy * w.ny
			local tx, ty = vx - w.nx * into, vy - w.ny * into
			local flat = math.sqrt(tx * tx + ty * ty)
			if flat > speed * 0.75 then
				tx, ty = tx / flat, ty / flat
				fly = nil
				side = { me = me, wall = w, x = tx, y = ty, speed = math.clamp(speed, 6, 8.5), t = 0, slow = 0, from = { x, y } }
				if fall ~= nil then fall.sides += 1 end
				hold_steady(me)
				face(me, tx, ty)
				play(me, SPRINT, 1.6, true)
				ours()
				return true
			end
		end
	end
	return false
end
local function step_side(dt: number, air: boolean, down: boolean, pressed: boolean)
	local s = side
	s.t += dt
	local x, y, z = position(s.me)
	local function done(why: string)
		side = nil
		stop_playing()
		log(string.format("wall run: %.1f m, %.1f s, %s", if x ~= nil then math.sqrt((x - s.from[1]) ^ 2 + (y - s.from[2]) ^ 2) else 0, s.t, why))
	end
	if x == nil then return done("lost you") end
	if game_climbs(s.me) then return done("the game climbs") end
	if pressed and s.t > 0.2 then
		done("jumped off")
		if cfg.kick then kick_off(s.me, s.wall) end
		return
	end
	if s.t > 1.4 then return done("over") end
	if not air and s.t > 0.3 then return done("on the ground") end
	local w = wall_at(s.me, x, y, z, -s.wall.nx, -s.wall.ny, 1.4)
	if w == nil then return done("the wall ends") end
	s.wall = w
	local vx, vy = velocity(s.me)
	s.slow = if s.t > 0.1 and vx * s.x + vy * s.y < s.speed * 0.3 then s.slow + dt else 0
	if s.slow > 0.1 then -- a wall in front: up that one
		done("a wall ahead")
		if down then grab(s.me) end
		return
	end
	local press = if w.d > 0.6 then 1.0 else 0.2
	push(s.me, s.x * s.speed - w.nx * press, s.y * s.speed - w.ny * press, 1.8 - 2.4 * s.t)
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

local function step_run_up(c: any, dt: number)
	local u = c.run
	local r = u.r
	if c.t < u.reach then -- off the ground, a foot on the wall, both hands up to the edge
		local k = c.t / u.reach
		local near = k * k * (3 - 2 * k)
		local up = 1 - (1 - k) ^ 1.6
		face(c.me, u.hx + (c.ix - u.hx) * near, u.hy + (c.iy - u.hy) * near)
		c.x, c.y = u.x0 + (c.gx - u.x0) * near, u.y0 + (c.gy - u.y0) * near
		c.z = u.z0 + (c.top + r.rise[1][2] - u.z0) * up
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
	c.z = c.top + along(r.rise, u.at)
	put(c.me, c.gx + c.ix * far, c.gy + c.iy * far, c.z)
	if u.at >= r.stop then
		log(string.format("climb: up and running, after %.1f s", c.t))
		stop_playing()
		let_move()
		local on = math.clamp(u.came, 1.5, 4) -- on with what is left of the run
		push(c.me, c.ix * on, c.iy * on, 0)
		climb = nil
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
	if c.run ~= nil then return step_run_up(c, dt) end
	local game = not c.high or way.game
	if c.high and way.fence then
		local k = math.min(1, dt * 10) -- in front of the wall, in a moment
		c.x += (c.gx - c.x) * k
		c.y += (c.gy - c.y) * k
		c.ft = (c.ft or 0) + dt
		local edge = c.top + F_TOP[1][2]
		if c.step == "up" then -- the leap
			c.z = math.min(edge, c.z + 2.1 * dt)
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
				push(c.me, c.ix * 1.2, c.iy * 1.2, 0)
				climb = nil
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
			playing = nil -- the clip is over by itself: stopping it could stop the climb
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
local function start_roll(me: any, vx: number, vy: number, speed: number): boolean
	local x, y, z = position(me)
	if x == nil then return false end
	local g = ray(me, x, y, z, x, y, z - 1.6)
	if g == nil or g.blind or g.nz < 0.8 then return false end -- not on a slope
	play(me, DOWN, 3, false, true)
	if playing.said == "not loaded" then
		playing = nil
		return false
	end
	rolling = { me = me, x = x, y = y, x0 = x, y0 = y, g = g.z, ux = vx / speed, uy = vy / speed, speed = math.clamp(speed, 2.6, 3.9), t = 0, part = 1, h = math.clamp(z - g.z, 0.6, 1.05), least = 2, way = if math.random() < 0.5 then 1 else -1, said = {}, next = 0 }
	face(me, rolling.ux, rolling.uy)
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
local function step_roll(dt: number)
	local o = rolling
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
	if p[1].at ~= nil then over = math.clamp((p[1].at + o.t * p[1].rate - 1.44) / 0.65, 0, 1) end
	local pace = o.speed * (if p[1].at ~= nil then 1 - 0.4 * math.sin(math.pi * math.min(1, over * 1.2) / 1.2) elseif o.part == 1 then 1 else 0.85)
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
	local want = if low ~= nil then math.clamp(low, 0.12, 1.05) else 1 - (1 - p[3]) * math.sin(math.pi * k)
	local quick = 22
	if p[1].at ~= nil then
		local at = p[1].at + o.t * p[1].rate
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
		o.glide = math.min(1, o.glide + dt / 0.22)
		local ease = o.glide * o.glide * (3 - 2 * o.glide)
		want = o.from + (want - o.from) * ease
		quick = 1e9
	end
	o.h += (want - o.h) * math.min(1, dt * quick)
	o.least = math.min(o.least, o.h)
	put(o.me, o.x, o.y, o.g + o.h)
	if g == nil or (k >= 1 and o.part == #parts) then -- done, or over an edge
		if o.h < 0.98 then put(o.me, o.x, o.y, o.g + 1) end -- never let go of someone who is still down in the floor
		if g == nil then stop_playing() elseif playing ~= nil then playing.t = 0.25 end
		let_move()
		push(o.me, o.ux * o.speed, o.uy * o.speed, 0)
		log(string.format("roll: %.1f s, %.1f m;", o.all, math.sqrt((o.x - o.x0) ^ 2 + (o.y - o.y0) ^ 2)) .. string.format("  chest down to %.2f m; part:trunk angle/hips above ground %s", o.least, table.concat(o.said, " ")))
		rolling = nil
		ground_t = 0
	end
end
local function landed(me: any, z: number)
	local f = fall
	fall = nil
	local drop = f.top - z
	if not cfg.roll or drop > SAFE or f.t < 0.2 then return end
	if f.jump and f.from - z < LEVEL then
		log(string.format("landing: level ground (%.1f m lower), no roll", f.from - z))
		return
	end
	local ragdoll = N("PED::IS_PED_RAGDOLL", "h->b", me) == true
	if f.ours and ragdoll then log("no roll: something knocked you over") end
	if drop > 2 and type(f.health) == "number" and f.health > 0 then healing = { me = me, health = f.health, t = 0.4 } end
	local vx, vy = velocity(me)
	local speed = math.sqrt(vx * vx + vy * vy)
	if (f.ours or drop > 2.2) and speed > 2.5 and not ragdoll then
		local a = ROLLS[cfg.style]
		if not (a.over and start_roll(me, vx, vy, speed)) then
			if a.over then a = SOFT end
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
	run, climb, fly, trip, side, fall, healing, hands, rolling, kicks, air_t, ground_t = nil, nil, nil, nil, nil, nil, nil, nil, nil, 0, 0, 0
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
	local down = N("PAD::IS_CONTROL_PRESSED", "i32,u32->b", 0, JUMP) == true
	local pressed = down and not was_down
	was_down = down
	down_t = if down and not pressed then down_t + dt else 0
	if pressed then kicked, look = false, 0 end

	if playing ~= nil then step_playing(dt) end
	if healing ~= nil then step_healing(dt) end
	if hands ~= nil then step_hands(dt) end
	if rolling ~= nil then
		step_roll(dt)
		return
	end
	if climb ~= nil then
		step_climb(dt)
		if climb == nil then fall = nil end
		return
	end
	local air = in_air(me)
	if not air and not down and run == nil and steady == nil and kicks == 0 and fly == nil and trip == nil and side == nil and fall == nil then
		return -- on the ground, nothing going on
	end

	if air then
		air_t += dt
		ground_t = 0
		local x, _, z = position(me)
		if x ~= nil then
			if fall == nil and free(me) then left_ground(me, z) end
			if fall ~= nil then
				fall.t += dt
				if game_climbs(me) then fall = nil else fall.top = math.max(fall.top, z) end
			end
			if fall ~= nil and cfg.roll then
				if fall.top - z <= SAFE then hold_steady(me) else let_go() end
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
		step_side(dt, air, down, pressed)
		return
	end

	if pressed then
		if air then
			if free(me) and not grab(me) and not run_wall(me) then kicked = kick(me) end
			run = nil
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
			if cfg.flip then play(me, FLIP, 0.62, false, true) end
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

local SWITCHES = { { "long", "Long jump: jump while sprinting" }, { "climb", "Climb: hold jump near any edge" }, { "run", "Wall run: hold jump along a wall" }, { "kick", "Wall kick: hold jump at a high wall" }, { "roll", "Roll when landing" }, { "flip", "Front flip in the long jump" }, { "quick", "Quick climb: a foot on the wall and up" }, { "details", "Details in vise.log (for a bug report)" } }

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
	page = bridge:add_menu("parkour", "Parkour", "Climb, wall run, wall kick, long jump and roll")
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

vise.log("[parkour] 1.0.1 ready, " .. (if bridge ~= nil then "in the VISE page, " else "no VISE page (" .. string.sub(tostring(whyB), 1, 90) .. "), ") .. (if cfg.on then "on" else "off"))
