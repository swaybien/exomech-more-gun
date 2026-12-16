#version 2

-- ExoMech More Guns：单发火箭发射器
-- ExoMech More Guns: Single-shot Rocket Launcher
-- ExoMech 本体负责抓握、持枪姿态和瞄准；本脚本随 RocketGun prefab 实例化。
-- ExoMech handles grabbing, holding pose and aiming; this script is instantiated with the RocketGun prefab.
-- 每次扣动扳机只发射一枚高速火箭，在命中或达到射程时引爆，产生大范围爆炸和高后坐力。
-- Each trigger pull fires a single high-speed rocket that detonates on hit or at max range, producing a large explosion and heavy recoil.

local CFG = {
	rocketSpeed = 220.0,   -- 火箭速度，米/秒 / rocket speed, meters per second
	maxRange = 200.0,      -- 最大射程，米 / maximum range in meters
	rocketRadius = 0.12,   -- 火箭射线碰撞半径，米 / rocket ray collision radius in meters
	explosionSize = 4.0,   -- 爆炸范围（引擎上限 4.0） / explosion size (engine limit 4.0)
	recoilImpulse = 50000.0, -- 对机甲的后坐冲量 / recoil impulse applied to the mech
	aimDelay = 0.18,       -- 刚扣扳机时等待机甲抬枪的时间，秒 / delay after pulling the trigger while the mech raises the gun, in seconds
	fireInterval = 2.0,    -- 两次发射的最小间隔，秒 / minimum interval between shots in seconds
	ammo = 5,              -- 可发射的火箭总数 / total rockets available to fire
}

local LEFT = -1
local RIGHT = 1

-- ------------------------------------------------------------
-- 服务端 / Server
-- ------------------------------------------------------------

local PG = {
	nextRocketId = 1,
	rockets = {},
	gunState = {},
	ammo = 0,
	stickyBoth = {},
	playerVehicle = {}, -- 上帧玩家所在载具，用于检测退出机甲 / player vehicle on the previous frame, used to detect exiting the mech
	held = {},          -- 火箭发射器上帧是否被机甲持有（无 free 标签） / whether the rocket launcher was held by the mech on the previous frame (no free tag)
	droopRisk = {},     -- 曾在持枪时退出机甲：ExoMech 重建 AllBodies 后可能残留旧枪句柄 / exited the mech while holding the gun: ExoMech may keep a stale gun handle after rebuilding AllBodies
	riskVehicle = {},   -- 记录该风险对应的机甲载具句柄，供重新进入后回收旧枪体 / records the mech vehicle handle for that risk so the old gun body can be cleaned up after re-entry
	hiddenBodies = {},  -- 已替换的隐藏旧枪体 { body, vehicle, cleanupTimer } / replaced hidden old gun bodies { body, vehicle, cleanupTimer }
}

local HIDDEN_CLEANUP_DELAY = 60 -- 重新进入机甲后等待约 1 秒，确保 ExoMech FindComponents 已重建 AllBodies / wait about 1 second after re-entering the mech to ensure ExoMech FindComponents has rebuilt AllBodies
local GUN = 0                  -- 本脚本实例所挂载 prefab 自己的火箭发射器 body / the rocket launcher body of the prefab this script instance is attached to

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
	local existing = FindBodies("rocketgun", true) or {}
	for i = 1, #existing do
		before[existing[i]] = true
	end
	local ok, ents = pcall(Spawn, "MOD/prefab/RocketGun.xml", tr, false, false)
	local newBody = nil
	if ok and ents then
		for i = 1, #ents do
			local e = ents[i]
			if GetEntityType(e) == "body" and HasTag(e, "rocketgun") then
				newBody = e
				break
			end
		end
	end
	if not newBody then
		local after = FindBodies("rocketgun", true) or {}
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
	RemoveTag(old, "rocketgun")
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

local function applyRecoilToVehicle(vehicle, dir)
	if CFG.recoilImpulse <= 0 then
		return
	end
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
	for i = 1, #masses do
		local item = masses[i]
		local b = item.body
		local com = TransformToParentPoint(GetBodyTransform(b), GetBodyCenterOfMass(b))
		ApplyBodyImpulse(b, com, VecScale(dir, -CFG.recoilImpulse * (item.mass / totalMass)))
	end
end

local function detonateRocket(rocket, pos)
	Explosion(pos, CFG.explosionSize, rocket.owner)
	SpawnFire(pos)
	ClientCall(0, "client.rocketHit", rocket.id, pos[1], pos[2], pos[3])
end

local function updateRockets(dt)
	for i = #PG.rockets, 1, -1 do
		local r = PG.rockets[i]
		local step = math.min(CFG.rocketSpeed * dt, r.remaining)
		if step <= 0 then
			local endPos = r.pos
			table.remove(PG.rockets, i)
			detonateRocket(r, endPos)
		else
			QueryRequire("physical")
			QueryCollisionMask(255)
			QueryRejectBody(r.gun)
			if r.vehicle ~= 0 then
				QueryRejectVehicle(r.vehicle)
			end
			QueryRejectPlayer(r.owner)
			local hit, dist = QueryRaycast(r.pos, r.dir, step, CFG.rocketRadius)
			if hit then
				local hitPos = VecAdd(r.pos, VecScale(r.dir, dist))
				table.remove(PG.rockets, i)
				detonateRocket(r, hitPos)
			else
				r.pos = VecAdd(r.pos, VecScale(r.dir, step))
				r.remaining = r.remaining - step
				if r.remaining <= 0.0001 then
					local endPos = r.pos
					table.remove(PG.rockets, i)
					detonateRocket(r, endPos)
				end
			end
		end
	end
end

local function fireRocket(playerId, weapon, vehicle)
	local tr = GetBodyTransform(weapon)
	local muzzle = TransformToParentPoint(tr, barrelOffset(weapon))
	local dir = QuatRotateVec(tr.rot, Vec(0, 0, -1))

	local id = PG.nextRocketId
	PG.nextRocketId = id + 1
	PG.rockets[#PG.rockets + 1] = {
		id = id,
		pos = muzzle,
		dir = dir,
		remaining = CFG.maxRange,
		owner = playerId,
		gun = weapon,
		vehicle = vehicle,
	}

	applyRecoilToVehicle(vehicle, dir)
	ClientCall(0, "client.rocketShot", id,
		muzzle[1], muzzle[2], muzzle[3],
		dir[1], dir[2], dir[3],
		CFG.rocketSpeed, CFG.maxRange)
end

local function updateGunStateForPlayer(playerId, weapon, dt)
	local vehicle = GetPlayerVehicle(playerId)
	if vehicle == 0 or GetPlayerHealth(playerId) <= 0 then
		PG.stickyBoth[playerId] = false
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
		return
	end

	local playerState = PG.gunState[weapon]
	if not playerState then
		playerState = { cooldown = 0, warmup = 0, trigger = false, fired = false }
		PG.gunState[weapon] = playerState
	end

	if not HasTag(weapon, "MechTool") or HasTag(weapon, "free") then
		playerState.trigger = false
		playerState.warmup = 0
		playerState.fired = false
		return
	end

	local side = handSideForGun(weapon, leftBody, rightBody)
	if side == 0 then
		playerState.trigger = false
		playerState.warmup = 0
		playerState.fired = false
		return
	end

	local wantFire = sticky or (lmb and side == LEFT) or (rmb and side == RIGHT)
	if suppressed or not wantFire then
		playerState.trigger = false
		playerState.warmup = 0
		playerState.fired = false
		return
	end

	if not playerState.trigger then
		playerState.trigger = true
		playerState.warmup = CFG.aimDelay
	end
	if playerState.warmup > 0 then
		playerState.warmup = playerState.warmup - dt
		return
	end
	if playerState.fired then
		return
	end
	playerState.fired = true
	if playerState.cooldown <= 0 then
		if PG.ammo > 0 then
			fireRocket(playerId, weapon, vehicle)
			PG.ammo = PG.ammo - 1
			playerState.cooldown = CFG.fireInterval
		else
			local tr = GetBodyTransform(weapon)
			local muzzle = TransformToParentPoint(tr, barrelOffset(weapon))
			ClientCall(0, "client.rocketEmpty", muzzle[1], muzzle[2], muzzle[3])
		end
	end
end

function server.init()
	GUN = FindBody("rocketgun") or 0
	PG.nextRocketId = 1
	PG.rockets = {}
	PG.ammo = CFG.ammo
	PG.gunState = {}
	PG.stickyBoth = {}
	PG.playerVehicle = {}
	PG.held = {}
	PG.droopRisk = {}
	PG.riskVehicle = {}
	PG.hiddenBodies = {}
end

function server.update(dt)
	dt = math.min(dt or (1 / 60), 0.05)

	if GUN == 0 and #PG.hiddenBodies == 0 and #PG.rockets == 0 then
		return
	end

	for _, state in pairs(PG.gunState) do
		if state.cooldown > 0 then
			state.cooldown = math.max(0, state.cooldown - dt)
		end
	end

	updateRockets(dt)

	local players = GetAllPlayers() or {}
	updateGunLifecycle(players)
	if GUN ~= 0 and IsHandleValid(GUN) then
		for i = 1, #players do
			updateGunStateForPlayer(players[i], GUN, dt)
		end
	end
end

-- ------------------------------------------------------------
-- 客户端（火箭尾焰、烟雾与发射音效） / Client (rocket exhaust, smoke and firing sound)
-- ------------------------------------------------------------

local C = {
	rockets = {},
	shotSounds = {},
	emptySound = 0,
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

local function muzzleFx(pos, dir)
	for _ = 1, 6 do
		ParticleReset()
		ParticleType("fire")
		ParticleColor(1.0, 0.72, 0.32, 1.0, 0.32, 0.1)
		ParticleAlpha(1.0, 0.0)
		ParticleGravity(0)
		ParticleCollide(0)
		ParticleEmissive(13, 0)
		ParticleRadius(0.10, 0.38)
		SpawnParticle(pos, addRandomVelocity(VecScale(dir, rnd(4, 10)), 1.8), rnd(0.10, 0.22))
	end

	ParticleReset()
	ParticleType("smoke")
	ParticleColor(0.5, 0.48, 0.45, 0.22, 0.2, 0.18)
	ParticleAlpha(0.4, 0.0)
	ParticleGravity(0.5)
	ParticleDrag(1.2)
	ParticleCollide(0)
	ParticleRadius(0.12, 0.55)
	for _ = 1, 4 do
		SpawnParticle(pos, addRandomVelocity(VecScale(dir, rnd(2, 5)), 0.8), rnd(0.25, 0.45))
	end
	PointLight(pos, 1.0, 0.55, 0.25, 8.0)
end

local function trailFx(pos, dir)
	ParticleReset()
	ParticleType("fire")
	ParticleColor(1.0, 0.65, 0.28, 1.0, 0.25, 0.08)
	ParticleAlpha(0.9, 0.0)
	ParticleGravity(0)
	ParticleDrag(1.0)
	ParticleCollide(0)
	ParticleEmissive(11, 0)
	ParticleRadius(0.09, 0.32)
	SpawnParticle(pos, addRandomVelocity(VecScale(dir, -rnd(1, 4)), 1.2), rnd(0.12, 0.28))

	if math.random() < 0.7 then
		ParticleReset()
		ParticleType("smoke")
		ParticleColor(0.55, 0.55, 0.58, 0.28, 0.28, 0.32)
		ParticleAlpha(0.45, 0.0)
		ParticleGravity(0.3)
		ParticleDrag(1.4)
		ParticleCollide(0)
		ParticleRadius(0.10, 0.50)
		SpawnParticle(pos, addRandomVelocity(VecScale(dir, -rnd(0.5, 2)), 0.5), rnd(0.30, 0.55))
	end
end

local function headGlow(pos)
	ParticleReset()
	ParticleType("plain")
	ParticleColor(1.0, 0.85, 0.55, 1.0, 0.9, 0.7)
	ParticleAlpha(1.0, 0.0)
	ParticleGravity(0)
	ParticleDrag(0)
	ParticleCollide(0)
	ParticleEmissive(14, 0)
	ParticleRadius(0.16, 0.04, "easeout")
	SpawnParticle(pos, Vec(0, 0, 0), 0.05)
end

function client.init()
	C.rockets = {}
	C.shotSounds = {}
	for i = 0, 5 do
		C.shotSounds[#C.shotSounds + 1] = LoadSound("tools/launcher" .. i .. ".ogg", 20)
	end
	C.emptySound = LoadSound("tools/dryfire0.ogg", 16)
end

function client.rocketShot(id, x, y, z, dx, dy, dz, speed, maxDist)
	local pos = Vec(x, y, z)
	local dir = Vec(dx, dy, dz)
	local snd = pickSound(C.shotSounds)
	if snd then
		PlaySound(snd, pos, 1.0, true, rnd(0.9, 1.1))
	end
	muzzleFx(pos, dir)
	C.rockets[id] = {
		pos = pos,
		dir = dir,
		speed = speed,
		traveled = 0,
		maxDist = maxDist,
	}
end

function client.rocketHit(id, x, y, z)
	C.rockets[id] = nil
	local pos = Vec(x, y, z)
	PointLight(pos, 1.0, 0.55, 0.25, 12.0)
	for _ = 1, 8 do
		ParticleReset()
		ParticleType("plain")
		ParticleColor(1.0, 0.65, 0.3, 0.9, 0.4, 0.15)
		ParticleAlpha(1.0, 0.0)
		ParticleGravity(-6, -12)
		ParticleRadius(0.05, 0.0, "easeout")
		ParticleEmissive(9, 0)
		ParticleDrag(0.5)
		ParticleCollide(0)
		SpawnParticle(pos, addRandomVelocity(Vec(0, 1, 0), 7.0), rnd(0.25, 0.55))
	end
end

function client.rocketExpire(id)
	C.rockets[id] = nil
end

function client.rocketEmpty(x, y, z)
	if C.emptySound ~= 0 then
		PlaySound(C.emptySound, Vec(x, y, z), 0.7, false, rnd(0.95, 1.05))
	end
end

function client.tick(dt)
	dt = math.min(dt or (1 / 60), 0.05)
	local expired = {}
	for id, b in pairs(C.rockets) do
		local step = math.min(b.speed * dt, b.maxDist - b.traveled)
		if step <= 0 then
			expired[#expired + 1] = id
		else
			local from = b.pos
			local to = VecAdd(from, VecScale(b.dir, step))
			DrawLine(from, to, 1.0, 0.7, 0.3, 0.75)
			local count = math.max(1, math.ceil(step / 0.45))
			for i = 1, count do
				local t = (i - 0.5) / count
				trailFx(VecAdd(from, VecScale(b.dir, step * t)), b.dir)
			end
			headGlow(to)
			PointLight(to, 1.0, 0.55, 0.25, rnd(6.0, 9.0))
			b.pos = to
			b.traveled = b.traveled + step
			if b.traveled >= b.maxDist - 0.0001 then
				expired[#expired + 1] = id
			end
		end
	end
	for i = 1, #expired do
		C.rockets[expired[i]] = nil
	end
end
