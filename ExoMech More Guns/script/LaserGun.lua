#version 2

-- ExoMech More Guns：激光炮
-- ExoMech More Guns: Laser Gun
-- ExoMech 本体负责抓握、持枪姿态和瞄准；本脚本随 LaserGun prefab 实例化。
-- ExoMech handles grabbing, holding pose and aiming; this script is instantiated with the LaserGun prefab.
-- 激光为瞬时直线光束（无飞行时间），持续照射可像激光切割一样烧穿墙体与物体。
-- The laser is an instant straight beam (no travel time); continuous fire cuts through walls and objects like a laser cutter.

local CFG = {
	maxRange = 120.0,       -- 光束最大射程，米 / maximum beam range in meters
	aimDelay = 0.18,        -- 刚扣扳机时等待机甲抬枪的时间，秒 / delay after pulling the trigger while the mech raises the gun, in seconds
	cutInterval = 0.045,    -- 烧蚀结算间隔，秒（约 22 次/秒） / cutting tick interval in seconds (about 22 times/sec)
	cutSoft = 0.16,         -- 软材质烧蚀半径 / cutting radius for soft materials
	cutMedium = 0.12,       -- 中硬材质烧蚀半径 / cutting radius for medium-hard materials
	cutHard = 0.07,         -- 硬材质烧蚀半径 / cutting radius for hard materials
	recoilPerSecond = 0.0,  -- 持续后坐冲量/秒（无后坐力） / continuous recoil impulse per second (no recoil)
	pushPerSecond = 12000.0,   -- 光束对命中动态物体的推力冲量/秒 / push impulse per second applied to dynamic objects hit by the beam
	ignite = true,          -- 切割点偶发点火 / occasional ignition at the cutting point
}

local LEFT = -1
local RIGHT = 1

-- ------------------------------------------------------------
-- 服务端 / Server
-- ------------------------------------------------------------

local PG = {
	gunState = {},
	stickyBoth = {},
	playerVehicle = {}, -- 上帧玩家所在载具，用于检测退出机甲 / player vehicle on the previous frame, used to detect exiting the mech
	held = {},          -- 激光枪上帧是否被机甲持有（无 free 标签） / whether the laser gun was held by the mech on the previous frame (no free tag)
	droopRisk = {},     -- 曾在持枪时退出机甲：ExoMech 重建 AllBodies 后可能残留旧枪句柄 / exited the mech while holding the gun: ExoMech may keep a stale gun handle after rebuilding AllBodies
	riskVehicle = {},   -- 记录该风险对应的机甲载具句柄，供重新进入后回收旧枪体 / records the mech vehicle handle for that risk so the old gun body can be cleaned up after re-entry
	hiddenBodies = {},  -- 已替换的隐藏旧枪体 { body, vehicle, cleanupTimer } / replaced hidden old gun bodies { body, vehicle, cleanupTimer }
	beamActive = false,
	cutTimer = 0,
}

local HIDDEN_CLEANUP_DELAY = 60 -- 重新进入机甲后等待约 1 秒，确保 ExoMech FindComponents 已重建 AllBodies / wait about 1 second after re-entering the mech to ensure ExoMech FindComponents has rebuilt AllBodies
local GUN = 0                  -- 本脚本实例所挂载 prefab 自己的激光枪 body / the laser gun body of the prefab this script instance is attached to

-- 与粒子枪相同的 ExoMech 旧枪回收逻辑：持枪下上机甲后放下，ExoMech 的
-- AllBodies 可能残留旧枪句柄并被 QueryRejectSelf 拒绝，导致无法再次拾取；
-- 这里在放下时用同位置的新枪体替换旧枪体，旧枪体移到场景外保留有效句柄，
-- 等玩家重新进入对应机甲、ExoMech 重建 AllBodies 后再延迟回收。
-- Same ExoMech old-gun cleanup logic as ParticleGun: after exiting and re-entering
-- the mech while holding the gun, ExoMech's AllBodies may keep a stale gun handle
-- that QueryRejectSelf rejects, making the gun impossible to pick up again.
-- Here, when the gun is dropped, it is replaced by a new gun body at the same
-- position; the old body is moved off-scene to keep its handle valid, then cleaned
-- up after a delay once the player re-enters the matching mech and ExoMech rebuilds
-- AllBodies.
-- 我知道这修复方案很垃圾，但我没有精力做更好的修复了。
-- I know this fix is garbage, but I don't have the energy to make a better fix.
local function replaceDroopRiskGun(old, vehicle)
	local tr = GetBodyTransform(old)
	local vel = GetBodyVelocity(old)
	local angVel = GetBodyAngularVelocity(old)
	local before = {}
	local existing = FindBodies("lasergun", true) or {}
	for i = 1, #existing do
		before[existing[i]] = true
	end
	local ok, ents = pcall(Spawn, "MOD/prefab/LaserGun.xml", tr, false, false)
	local newBody = nil
	if ok and ents then
		for i = 1, #ents do
			local e = ents[i]
			if GetEntityType(e) == "body" and HasTag(e, "lasergun") then
				newBody = e
				break
			end
		end
	end
	if not newBody then
		local after = FindBodies("lasergun", true) or {}
		for i = 1, #after do
			if not before[after[i]] then
				newBody = after[i]
				break
			end
		end
	end
	if not newBody then
		return false
	end

	SetBodyTransform(newBody, tr)
	SetBodyVelocity(newBody, vel)
	SetBodyAngularVelocity(newBody, angVel)

	SetBodyDynamic(old, false)
	SetBodyTransform(old, Transform(Vec(tr.pos[1], -500, tr.pos[3]), tr.rot))
	RemoveTag(old, "lasergun")
	PG.hiddenBodies[#PG.hiddenBodies + 1] = {
		body = old,
		vehicle = vehicle or 0,
		cleanupTimer = 0,
	}
	return true
end

local function updateGunLifecycle(players)
	local playerExited = false
	local exitedVehicle = 0
	local enteredVehicles = {}
	for i = 1, #players do
		local pid = players[i]
		local vehicle = GetPlayerVehicle(pid)
		local prev = PG.playerVehicle[pid]
		if prev and prev ~= 0 and vehicle == 0 then
			playerExited = true
			exitedVehicle = prev
		elseif prev == 0 and vehicle ~= 0 then
			enteredVehicles[vehicle] = true
		end
		PG.playerVehicle[pid] = vehicle
	end

	if #PG.hiddenBodies > 0 then
		for i = 1, #PG.hiddenBodies do
			local entry = PG.hiddenBodies[i]
			if entry.cleanupTimer == 0 and entry.vehicle ~= 0 and enteredVehicles[entry.vehicle] then
				entry.cleanupTimer = HIDDEN_CLEANUP_DELAY
			end
		end
		for i = #PG.hiddenBodies, 1, -1 do
			local entry = PG.hiddenBodies[i]
			if entry.cleanupTimer > 0 then
				entry.cleanupTimer = entry.cleanupTimer - 1
				if entry.cleanupTimer == 0 then
					if IsHandleValid(entry.body) then
						Delete(entry.body)
					end
					table.remove(PG.hiddenBodies, i)
				end
			end
		end
	end

	local weapon = GUN
	if weapon == 0 or not IsHandleValid(weapon) then
		return
	end
	local free = HasTag(weapon, "free")
	if not free and playerExited then
		PG.droopRisk[weapon] = true
		if exitedVehicle ~= 0 then
			PG.riskVehicle[weapon] = exitedVehicle
		end
	end
	if free and PG.droopRisk[weapon] then
		if replaceDroopRiskGun(weapon, PG.riskVehicle[weapon]) then
			GUN = 0
		end
		PG.held[weapon] = nil
		PG.droopRisk[weapon] = nil
		PG.riskVehicle[weapon] = nil
	else
		PG.held[weapon] = not free
	end
end

local function barrelOffset(body)
	local x = tonumber(GetTagValue(body, "barrelx")) or 0
	local y = tonumber(GetTagValue(body, "barrely")) or 0
	local z = tonumber(GetTagValue(body, "barrelz")) or 0
	return Vec(x * 0.1, y * 0.1, z * 0.1)
end

local function findMechArmBodies(vehicle)
	local vehicleBodies = GetVehicleBodies(vehicle)
	local owned = {}
	local hasOwned = false
	if vehicleBodies then
		for i = 1, #vehicleBodies do
			owned[vehicleBodies[i]] = true
			hasOwned = true
		end
	end

	local function pick(tag)
		local list = FindBodies(tag, true)
		if not list then
			return 0
		end
		local fallback = 0
		for i = 1, #list do
			local b = list[i]
			if fallback == 0 then
				fallback = b
			end
			if hasOwned and owned[b] then
				return b
			end
		end
		return fallback
	end

	return pick("arm2l"), pick("arm2r")
end

local function gunJointedToArm(gunBody, armBody)
	if armBody == 0 then
		return false
	end
	local shapes = GetBodyShapes(gunBody)
	if not shapes then
		return false
	end
	for i = 1, #shapes do
		local shape = shapes[i]
		local joints = GetShapeJoints(shape)
		if joints then
			for j = 1, #joints do
				local joint = joints[j]
				if not IsJointBroken(joint) then
					local other = GetJointOtherShape(joint, shape)
					if other and other ~= 0 and GetShapeBody(other) == armBody then
						return true
					end
				end
			end
		end
	end
	return false
end

local function handSideForGun(gunBody, leftBody, rightBody)
	if gunJointedToArm(gunBody, leftBody) then
		return LEFT
	end
	if gunJointedToArm(gunBody, rightBody) then
		return RIGHT
	end
	return 0
end

local function stopBeam()
	if PG.beamActive then
		PG.beamActive = false
		ClientCall(0, "client.beamState", 0, 0, 0, 0, 0, 0, 0, 0)
	end
	PG.cutTimer = 0
end

local function fireLaserBeam(playerId, weapon, vehicle, dt)
	local tr = GetBodyTransform(weapon)
	local muzzle = TransformToParentPoint(tr, barrelOffset(weapon))
	local dir = QuatRotateVec(tr.rot, Vec(0, 0, -1))

	QueryRequire("physical")
	QueryCollisionMask(255)
	QueryRejectBody(weapon)
	if vehicle ~= 0 then
		QueryRejectVehicle(vehicle)
	end
	QueryRejectPlayer(playerId)
	local hit, dist, normal, shape = QueryRaycast(muzzle, dir, CFG.maxRange, 0)

	local hitPos
	if hit then
		hitPos = VecAdd(muzzle, VecScale(dir, dist))
	else
		hitPos = VecAdd(muzzle, VecScale(dir, CFG.maxRange))
	end

	if CFG.recoilPerSecond > 0 then
		ApplyBodyImpulse(weapon, muzzle, VecScale(dir, -CFG.recoilPerSecond * dt))
	end

	local cuttable = false
	if hit and shape and shape ~= 0 then
		local hitBody = GetShapeBody(shape)
		if hitBody and hitBody ~= 0 and IsBodyDynamic(hitBody) then
			ApplyBodyImpulse(hitBody, hitPos, VecScale(dir, CFG.pushPerSecond * dt))
		end
		cuttable = not HasTag(shape, "unbreakable")
	end

	if cuttable then
		PG.cutTimer = PG.cutTimer + dt
		if PG.cutTimer >= CFG.cutInterval then
			PG.cutTimer = 0
			MakeHole(hitPos, CFG.cutSoft, CFG.cutMedium, CFG.cutHard, true)
			if CFG.ignite and math.random() < 0.35 then
				SpawnFire(hitPos)
			end
		end
	else
		PG.cutTimer = 0
	end

	PG.beamActive = true
	ClientCall(0, "client.beamState", 1,
		muzzle[1], muzzle[2], muzzle[3],
		hitPos[1], hitPos[2], hitPos[3],
		hit and 1 or 0)
end

local function updateGunStateForPlayer(playerId, weapon, dt)
	local vehicle = GetPlayerVehicle(playerId)
	if vehicle == 0 or GetPlayerHealth(playerId) <= 0 then
		PG.stickyBoth[playerId] = false
		stopBeam()
		return
	end

	local lmb = InputDown("lmb", playerId)
	local rmb = InputDown("rmb", playerId)
	local sticky = PG.stickyBoth[playerId]
	if lmb and rmb then
		sticky = true
	elseif not lmb and not rmb then
		sticky = false
	end
	PG.stickyBoth[playerId] = sticky

	local suppressed = InputDown("crouch", playerId) or InputDown("shift", playerId)
	local leftBody, rightBody = findMechArmBodies(vehicle)
	if leftBody == 0 and rightBody == 0 then
		stopBeam()
		return
	end

	local playerState = PG.gunState[weapon]
	if not playerState then
		playerState = { warmup = 0, trigger = false }
		PG.gunState[weapon] = playerState
	end

	if not HasTag(weapon, "MechTool") or HasTag(weapon, "free") then
		playerState.trigger = false
		playerState.warmup = 0
		stopBeam()
		return
	end

	local side = handSideForGun(weapon, leftBody, rightBody)
	if side == 0 then
		playerState.trigger = false
		playerState.warmup = 0
		stopBeam()
		return
	end

	local wantFire = sticky or (lmb and side == LEFT) or (rmb and side == RIGHT)
	if suppressed or not wantFire then
		playerState.trigger = false
		playerState.warmup = 0
		stopBeam()
		return
	end

	if not playerState.trigger then
		playerState.trigger = true
		playerState.warmup = CFG.aimDelay
	end
	if playerState.warmup > 0 then
		playerState.warmup = playerState.warmup - dt
		stopBeam()
		return
	end

	fireLaserBeam(playerId, weapon, vehicle, dt)
end

function server.init()
	GUN = FindBody("lasergun") or 0
	PG.gunState = {}
	PG.stickyBoth = {}
	PG.playerVehicle = {}
	PG.held = {}
	PG.droopRisk = {}
	PG.riskVehicle = {}
	PG.hiddenBodies = {}
	PG.beamActive = false
	PG.cutTimer = 0
end

function server.update(dt)
	dt = math.min(dt or (1 / 60), 0.05)

	if GUN == 0 and #PG.hiddenBodies == 0 then
		return
	end

	local players = GetAllPlayers() or {}
	updateGunLifecycle(players)
	if GUN ~= 0 and IsHandleValid(GUN) then
		for i = 1, #players do
			updateGunStateForPlayer(players[i], GUN, dt)
		end
	else
		stopBeam()
	end
end

-- ------------------------------------------------------------
-- 客户端（光束、音效与切割火花） / Client (beam, sound effects and cutting sparks)
-- ------------------------------------------------------------

local C = {
	beam = {
		active = false,
		from = Vec(0, 0, 0),
		to = Vec(0, 0, 0),
		hit = false,
		ttl = 0,
	},
	beamLoop = 0,
	hitLoop = 0,
	sparkSounds = {},
}

local function rnd(a, b)
	return a + math.random() * (b - a)
end

local function addRandomVelocity(base, amount)
	return VecAdd(base, Vec(
		(math.random() * 2 - 1) * amount,
		(math.random() * 2 - 1) * amount,
		(math.random() * 2 - 1) * amount
	))
end

local function pickSound(list)
	if #list == 0 then
		return nil
	end
	return list[math.random(1, #list)]
end

local function beamHitFx(pos)
	for _ = 1, 2 do
		ParticleReset()
		ParticleType("plain")
		ParticleColor(1.0, 0.55, 0.95, 1.0, 0.85, 1.0)
		ParticleAlpha(1.0, 0.0)
		ParticleGravity(-5, -10)
		ParticleRadius(0.035, 0.0, "easeout")
		ParticleEmissive(13, 0)
		ParticleDrag(0.5)
		ParticleCollide(0, 1, "easeout")
		SpawnParticle(pos, addRandomVelocity(Vec(0, 0, 0), 3.5), rnd(0.14, 0.32))
	end

	if math.random() < 0.25 then
		ParticleReset()
		ParticleType("smoke")
		ParticleColor(0.45, 0.2, 0.55, 0.15, 0.25, 0.4)
		ParticleAlpha(0.3, 0.0)
		ParticleGravity(-1)
		ParticleDrag(1.2)
		ParticleCollide(0, 1, "easeout")
		ParticleRadius(0.08, 0.4)
		SpawnParticle(pos, addRandomVelocity(Vec(0, 0, 0), 0.6), rnd(0.25, 0.45))
	end

	ParticleReset()
	ParticleType("fire")
	ParticleColor(1.0, 0.35, 0.9, 1.0, 0.85, 1.0)
	ParticleAlpha(0.85, 0.0)
	ParticleGravity(0)
	ParticleCollide(0)
	ParticleEmissive(12, 0)
	ParticleRadius(0.06, 0.18)
	SpawnParticle(pos, addRandomVelocity(Vec(0, 0, 0), 1.0), rnd(0.08, 0.14))
end

function client.init()
	C.beam = {
		active = false,
		from = Vec(0, 0, 0),
		to = Vec(0, 0, 0),
		hit = false,
		ttl = 0,
	}
	C.beamLoop = LoadLoop("tools/blowtorch-loop.ogg", 18)
	C.hitLoop = LoadLoop("tools/blowtorch-hit-loop.ogg", 12)
	C.sparkSounds = {}
	for i = 0, 2 do
		C.sparkSounds[#C.sparkSounds + 1] = LoadSound("light/spark" .. i .. ".ogg", 16)
	end
end

function client.beamState(active, x0, y0, z0, x1, y1, z1, hitFlag)
	local wasActive = C.beam.active and C.beam.ttl > 0
	if active ~= 0 then
		local from = Vec(x0, y0, z0)
		C.beam.active = true
		C.beam.from = from
		C.beam.to = Vec(x1, y1, z1)
		C.beam.hit = hitFlag == 1
		C.beam.ttl = 0.15
		if not wasActive then
			local snd = pickSound(C.sparkSounds)
			if snd then
				PlaySound(snd, from, 0.75, false, rnd(1.2, 1.5))
			end
		end
	else
		C.beam.active = false
		C.beam.ttl = 0
	end
end

function client.tick(dt)
	dt = math.min(dt or (1 / 60), 0.05)
	if C.beam.active then
		C.beam.ttl = C.beam.ttl - dt
		if C.beam.ttl <= 0 then
			C.beam.active = false
		end
	end
	if not C.beam.active then
		return
	end

	local from = C.beam.from
	local to = C.beam.to
	local delta = VecSub(to, from)
	local len = VecLength(delta)
	if len < 0.001 then
		return
	end
	local dir = VecScale(delta, 1 / len)
	local up = Vec(0, 1, 0)
	if math.abs(VecDot(dir, up)) > 0.98 then
		up = Vec(1, 0, 0)
	end
	local right = VecNormalize(VecCross(dir, up))
	local up2 = VecCross(right, dir)
	local glow = 0.022
	local offsets = {
		VecScale(right, glow),
		VecScale(right, -glow),
		VecScale(up2, glow),
		VecScale(up2, -glow),
	}
	for i = 1, #offsets do
		DrawLine(VecAdd(from, offsets[i]), VecAdd(to, offsets[i]), 1.0, 0.30, 0.90, 0.5)
	end
	DrawLine(from, to, 1.0, 0.95, 1.0, 1.0)
	PointLight(from, 1.0, 0.55, 0.95, 3.0)

	if C.beamLoop ~= 0 then
		PlayLoop(C.beamLoop, from, 0.55)
	end
	if C.beam.hit then
		PointLight(to, 1.0, 0.25, 0.85, rnd(4.0, 6.0))
		beamHitFx(to)
		if C.hitLoop ~= 0 then
			PlayLoop(C.hitLoop, to, 0.65)
		end
	end
end
