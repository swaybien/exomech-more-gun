#version 2

-- ExoMech More Guns：手持推进器
-- ExoMech More Guns: Hand Thruster
-- ExoMech 本体负责抓握、持枪姿态和瞄准；本脚本随 ThrusterGun prefab 实例化。
-- ExoMech handles grabbing, holding pose and aiming; this script is instantiated with the ThrusterGun prefab.
-- 扣住扳机时，尾部喷口持续喷射，沿枪管指向方向对机甲施加推力，可单手持握飞行。
-- Holding the trigger continuously fires the rear nozzle, applying thrust to the mech along the barrel direction so it can fly one-handed.

local CFG = {
	thrust = 160000.0, -- 推力，N（每秒冲量）；调大后会飞得更快 / thrust in newtons (impulse per second); larger values fly faster
	aimDelay = 0.12,   -- 刚扣扳机时等待机甲抬枪的时间，秒 / delay after pulling the trigger while the mech raises the gun, in seconds
}

local TAG = GetStringParam("tag", "thrustergun")
local PREFAB = GetStringParam("prefab", "MOD/prefab/ThrusterGun.xml")
local LIFT_MODE = GetStringParam("mode", "forward") == "lift"

local LEFT = -1
local RIGHT = 1

-- ------------------------------------------------------------
-- 服务端 / Server
-- ------------------------------------------------------------

local PG = {
	gunState = {},
	stickyBoth = {},
	playerVehicle = {}, -- 上帧玩家所在载具，用于检测退出机甲 / player vehicle on the previous frame, used to detect exiting the mech
	held = {},          -- 推进器上帧是否被机甲持有（无 free 标签） / whether the thruster was held by the mech on the previous frame (no free tag)
	droopRisk = {},     -- 曾在持枪时退出机甲：ExoMech 重建 AllBodies 后可能残留旧枪句柄 / exited the mech while holding the gun: ExoMech may keep a stale gun handle after rebuilding AllBodies
	riskVehicle = {},   -- 记录该风险对应的机甲载具句柄，供重新进入后回收旧枪体 / records the mech vehicle handle for that risk so the old gun body can be cleaned up after re-entry
	hiddenBodies = {},  -- 已替换的隐藏旧枪体 { body, vehicle, cleanupTimer } / replaced hidden old gun bodies { body, vehicle, cleanupTimer }
	active = false,
}

local HIDDEN_CLEANUP_DELAY = 60 -- 重新进入机甲后等待约 1 秒，确保 ExoMech FindComponents 已重建 AllBodies / wait about 1 second after re-entering the mech to ensure ExoMech FindComponents has rebuilt AllBodies
local GUN = 0                  -- 本脚本实例所挂载 prefab 自己的推进器 body / the thruster body of the prefab this script instance is attached to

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
	local existing = FindBodies(TAG, true) or {}
	for i = 1, #existing do
		before[existing[i]] = true
	end
	local ok, ents = pcall(Spawn, PREFAB, tr, false, false)
	local newBody = nil
	if ok and ents then
		for i = 1, #ents do
			local e = ents[i]
			if GetEntityType(e) == "body" and HasTag(e, TAG) then
				newBody = e
				break
			end
		end
	end
	if not newBody then
		local after = FindBodies(TAG, true) or {}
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
	RemoveTag(old, TAG)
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

local function stopThrust()
	if PG.active then
		PG.active = false
		ClientCall(0, "client.thrusterState", 0, 0, 0, 0, 0, 0, 0)
	end
end

local function applyThrustToVehicle(vehicle, dir, dt)
	local bodies = GetVehicleBodies(vehicle)
	if not bodies then
		return
	end
	local totalMass = 0
	local masses = {}
	for i = 1, #bodies do
		local b = bodies[i]
		if IsHandleValid(b) and IsBodyDynamic(b) then
			local m = GetBodyMass(b)
			if m > 0 then
				masses[#masses + 1] = { body = b, mass = m }
				totalMass = totalMass + m
			end
		end
	end
	if totalMass <= 0 then
		return
	end
	local totalImpulse = CFG.thrust * dt
	for i = 1, #masses do
		local item = masses[i]
		local b = item.body
		local com = TransformToParentPoint(GetBodyTransform(b), GetBodyCenterOfMass(b))
		ApplyBodyImpulse(b, com, VecScale(dir, totalImpulse * (item.mass / totalMass)))
	end
end

local function fireThruster(playerId, weapon, vehicle, dt)
	local tr = GetBodyTransform(weapon)
	local dir
	if LIFT_MODE then
		-- 喷口朝下：推力沿枪体局部 +y 向上 / nozzle faces down: thrust points up along the body's local +y
		dir = QuatRotateVec(tr.rot, Vec(0, 1, 0))
	else
		-- 喷口朝后：推力沿枪体前方（-z） / nozzle faces back: thrust points forward along the gun body (-z)
		dir = QuatRotateVec(tr.rot, Vec(0, 0, -1))
	end
	applyThrustToVehicle(vehicle, dir, dt)

	local exhaust = TransformToParentPoint(tr, barrelOffset(weapon))
	PG.active = true
	ClientCall(0, "client.thrusterState", 1,
		exhaust[1], exhaust[2], exhaust[3],
		dir[1], dir[2], dir[3])
end

local function updateGunStateForPlayer(playerId, weapon, dt)
	local vehicle = GetPlayerVehicle(playerId)
	if vehicle == 0 or GetPlayerHealth(playerId) <= 0 then
		PG.stickyBoth[playerId] = false
		stopThrust()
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
		stopThrust()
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
		stopThrust()
		return
	end

	local side = handSideForGun(weapon, leftBody, rightBody)
	if side == 0 then
		playerState.trigger = false
		playerState.warmup = 0
		stopThrust()
		return
	end

	local wantFire = sticky or (lmb and side == LEFT) or (rmb and side == RIGHT)
	if suppressed or not wantFire then
		playerState.trigger = false
		playerState.warmup = 0
		stopThrust()
		return
	end

	if not playerState.trigger then
		playerState.trigger = true
		playerState.warmup = CFG.aimDelay
	end
	if playerState.warmup > 0 then
		playerState.warmup = playerState.warmup - dt
		stopThrust()
		return
	end

	fireThruster(playerId, weapon, vehicle, dt)
end

function server.init()
	GUN = FindBody(TAG) or 0
	PG.gunState = {}
	PG.stickyBoth = {}
	PG.playerVehicle = {}
	PG.held = {}
	PG.droopRisk = {}
	PG.riskVehicle = {}
	PG.hiddenBodies = {}
	PG.active = false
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
		stopThrust()
	end
end

-- ------------------------------------------------------------
-- 客户端（尾焰、灯光与音效） / Client (exhaust, light and sound)
-- ------------------------------------------------------------

local C = {
	active = false,
	pos = Vec(0, 0, 0),
	dir = Vec(0, 0, -1),
	ttl = 0,
	loop = 0,
	ignition = 0,
}

local function rnd(a, b)
	return a + math.random() * (b - a)
end

function client.init()
	C.active = false
	C.pos = Vec(0, 0, 0)
	C.dir = Vec(0, 0, -1)
	C.ttl = 0
	C.loop = LoadLoop("tools/booster-loop.ogg", 20)
	C.ignition = LoadSound("tools/booster-ignition.ogg", 16)
end

function client.thrusterState(active, x, y, z, dx, dy, dz)
	local wasActive = C.active and C.ttl > 0
	if active ~= 0 then
		local pos = Vec(x, y, z)
		C.active = true
		C.pos = pos
		C.dir = Vec(dx, dy, dz)
		C.ttl = 0.12
		if not wasActive and C.ignition ~= 0 then
			PlaySound(C.ignition, pos, 0.7, false, rnd(0.9, 1.1))
		end
	else
		C.active = false
		C.ttl = 0
	end
end

function client.tick(dt)
	dt = math.min(dt or (1 / 60), 0.05)
	if C.active then
		C.ttl = C.ttl - dt
		if C.ttl <= 0 then
			C.active = false
		end
	end
	if not C.active then
		return
	end

	local pos = C.pos
	local exhaustDir = VecScale(C.dir, -1)
	if C.loop ~= 0 then
		PlayLoop(C.loop, pos, 0.85)
	end
	PointLight(pos, 1.0, 0.55, 0.25, rnd(4.0, 7.0))

	for _ = 1, 4 do
		ParticleReset()
		ParticleType("fire")
		ParticleColor(1.0, 0.75, 0.35, 1.0, 0.3, 0.1)
		ParticleAlpha(0.95, 0.0)
		ParticleGravity(0)
		ParticleCollide(0)
		ParticleEmissive(12, 0)
		ParticleRadius(rnd(0.10, 0.18), rnd(0.32, 0.55))
		local vel = VecAdd(VecScale(exhaustDir, rnd(10, 22)), Vec(
			rnd(-2.5, 2.5), rnd(-2.5, 2.5), rnd(-2.5, 2.5)
		))
		SpawnParticle(pos, vel, rnd(0.10, 0.20))
	end

	ParticleReset()
	ParticleType("fire")
	ParticleColor(1.0, 0.95, 0.85, 1.0, 0.85, 0.7)
	ParticleAlpha(1.0, 0.0)
	ParticleGravity(0)
	ParticleCollide(0)
	ParticleEmissive(16, 0)
	ParticleRadius(0.06, 0.25)
	SpawnParticle(pos, VecScale(exhaustDir, rnd(14, 20)), rnd(0.06, 0.10))

	if math.random() < 0.5 then
		ParticleReset()
		ParticleType("smoke")
		ParticleColor(0.45, 0.45, 0.5, 0.15, 0.15, 0.2)
		ParticleAlpha(0.35, 0.0)
		ParticleGravity(0.5)
		ParticleDrag(1.0)
		ParticleCollide(0)
		ParticleRadius(0.12, 0.55)
		local vel = VecAdd(VecScale(exhaustDir, rnd(6, 12)), Vec(
			rnd(-2, 2), rnd(-2, 2), rnd(-2, 2)
		))
		SpawnParticle(pos, vel, rnd(0.30, 0.55))
	end
end
