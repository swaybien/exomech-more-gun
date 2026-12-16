#version 2

-- ExoMech More Guns：粒子炮
-- ExoMech More Guns: Particle Cannon
-- ExoMech 本体负责抓握、持枪姿态和瞄准；本脚本在武器被机甲握住后接管开火，
-- 自行模拟带飞行时间的重型粒子弹，并在命中时调用引擎 Shoot 与 Explosion
-- 造成高伤害与范围爆炸。
-- ExoMech handles grabbing, holding pose and aiming; this script takes over firing
-- once the weapon is held by the mech, simulates heavy particle rounds with travel
-- time, and calls engine Shoot and Explosion on hit to deal high damage and an area
-- blast.

local CFG = {
	fireRate = 1.5,        -- 发/秒（比粒子枪慢，强调单发重击） / shots per second (slower than Particle Gun to emphasize heavy single shots)
	strength = 0.90,       -- 伤害强度（粒子枪为 0.30） / damage strength (Particle Gun is 0.30)
	bulletSpeed = 100.0,   -- 弹速，米/秒 / bullet speed, meters per second
	maxRange = 150.0,      -- 最大射程，米 / maximum range in meters
	recoilImpulse = 9000.0,-- 后坐冲量（粒子枪为 3000） / recoil impulse (Particle Gun is 3000)
	spreadDegrees = 1.0,   -- 最大散射半角，度 / maximum spread half-angle in degrees
	aimDelay = 0.22,       -- 刚扣扳机时等待机甲抬枪的时间，秒 / delay after pulling the trigger while the mech raises the gun, in seconds
	bulletRadius = 0.05,   -- 弹丸射线半径，米 / projectile ray radius in meters
	ignite = true,         -- 命中时用原生 SpawnFire 点火 / ignite on hit with native SpawnFire
	explosionSize = 1.5,   -- 命中时的原生爆炸范围 / native explosion size on hit
}

local LEFT = -1
local RIGHT = 1

-- ------------------------------------------------------------
-- 服务端 / Server
-- ------------------------------------------------------------

local PG = {
	nextBulletId = 1,
	bullets = {},
	gunState = {},
	stickyBoth = {},
	playerVehicle = {}, -- 上帧玩家所在载具，用于检测退出机甲 / player vehicle on the previous frame, used to detect exiting the mech
	held = {},          -- 粒子炮上帧是否被机甲持有（无 free 标签） / whether the particle cannon was held by the mech on the previous frame (no free tag)
	droopRisk = {},     -- 曾在持枪时退出机甲：ExoMech 重建 AllBodies 后可能残留旧枪句柄 / exited the mech while holding the gun: ExoMech may keep a stale gun handle after rebuilding AllBodies
	riskVehicle = {},   -- 记录该风险对应的机甲载具句柄，供重新进入后回收旧枪体 / records the mech vehicle handle for that risk so the old gun body can be cleaned up after re-entry
	hiddenBodies = {},  -- 已替换的隐藏旧枪体 { body, vehicle, cleanupTimer } / replaced hidden old gun bodies { body, vehicle, cleanupTimer }
}

local HIDDEN_CLEANUP_DELAY = 60 -- 重新进入机甲后等待约 1 秒，确保 ExoMech FindComponents 已重建 AllBodies / wait about 1 second after re-entering the mech to ensure ExoMech FindComponents has rebuilt AllBodies
local GUN = 0                  -- 本脚本实例所挂载 prefab 自己的粒子炮 body / the particle cannon body of the prefab this script instance is attached to

-- ExoMech 本体在玩家持枪退出并重新进入机甲时，会通过 FindComponents 重建
-- shared.AllBodies；若此时枪仍被持有，枪会被加入列表，而 ExoMech 的 BodyNo
-- 下标可能因此错位，之后 DropTool 的 table.remove 会删错元素，使旧枪句柄
-- 留在 AllBodies 中。ExoMech 的 QueryRejectSelf 会拒绝 AllBodies 里所有 body，
-- 导致放下后的枪再也无法被机甲选中，直到再次下上机甲重建列表。
-- 这里在检测到“持枪退出机甲后又放下”时，用同位置的新枪体替换旧枪体：
-- 旧枪体移出场景并转为静态（保留句柄有效，避免 ExoMech 列表里的失效句柄告警）。
-- When the player exits and re-enters the mech while holding the gun, ExoMech
-- rebuilds shared.AllBodies via FindComponents; if the gun is still held it gets
-- added to the list, and ExoMech's BodyNo indices may become misaligned, so
-- DropTool's table.remove later deletes the wrong element and leaves the old gun
-- handle in AllBodies. ExoMech's QueryRejectSelf rejects every body in AllBodies,
-- so the dropped gun can never be selected by the mech again until the list is
-- rebuilt by exiting and re-entering the mech.
-- Here, when "exited the mech while holding the gun, then dropped it" is detected,
-- the old gun body is replaced with a new one at the same position:
-- the old body is moved off-scene and made static (keeping its handle valid to avoid
-- invalid-handle warnings in ExoMech's list).
-- 我知道这修复方案很垃圾，但我没有精力做更好的修复了。
-- I know this fix is garbage, but I don't have the energy to make a better fix.
local function replaceDroopRiskGun(old, vehicle)
	local tr = GetBodyTransform(old)
	local vel = GetBodyVelocity(old)
	local angVel = GetBodyAngularVelocity(old)
	local before = {}
	local existing = FindBodies("particlecannon", true) or {}
	for i = 1, #existing do
		before[existing[i]] = true
	end
	local ok, ents = pcall(Spawn, "MOD/prefab/ParticleCannon.xml", tr, false, false)
	local newBody = nil
	if ok and ents then
		for i = 1, #ents do
			local e = ents[i]
			if GetEntityType(e) == "body" and HasTag(e, "particlecannon") then
				newBody = e
				break
			end
		end
	end
	if not newBody then
		-- Spawn 未返回可用 body 时退回按场景查找新出现的粒子炮 / fallback to finding the newly appeared particle cannon in the scene when Spawn returns no usable body
		local after = FindBodies("particlecannon", true) or {}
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
	RemoveTag(old, "particlecannon")
	-- 保留有效句柄直到玩家再次进入该机甲、ExoMech 重建 AllBodies 后再回收 / keep the handle valid until the player re-enters that mech and ExoMech rebuilds AllBodies, then clean up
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

	-- 玩家重新进入对应机甲后，等待 ExoMech 完成 FindComponents，再回收隐藏的旧枪体 / after the player re-enters the matching mech, wait for ExoMech FindComponents to finish before cleaning up hidden old gun bodies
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
		return false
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
			GUN = 0 -- 旧枪体已隐藏，后续只保留旧枪体回收逻辑 / old gun body is hidden; only keep old-body cleanup logic from now on
		end
		PG.held[weapon] = nil
		PG.droopRisk[weapon] = nil
		PG.riskVehicle[weapon] = nil
	else
		PG.held[weapon] = not free
	end
end

local function randomDirection(amount)
	return Vec(
		(math.random() * 2 - 1) * amount,
		(math.random() * 2 - 1) * amount,
		(math.random() * 2 - 1) * amount
	)
end

local function spreadDirection(dir, spreadDegrees)
	if spreadDegrees <= 0 then
		return dir
	end
	local up = Vec(0, 1, 0)
	if math.abs(VecDot(dir, up)) > 0.98 then
		up = Vec(1, 0, 0)
	end
	local right = VecNormalize(VecCross(dir, up))
	local up2 = VecCross(right, dir)
	local maxTan = math.tan(math.rad(spreadDegrees))
	local radius = math.sqrt(math.random()) * maxTan
	local angle = math.random() * math.pi * 2
	local offset = VecAdd(
		VecScale(right, radius * math.cos(angle)),
		VecScale(up2, radius * math.sin(angle))
	)
	return VecNormalize(VecAdd(dir, offset))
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
	-- 用关节连接精确判定持枪手，避免双持或枪体靠近时按距离误判 / determine the holding hand precisely via joint connections to avoid distance misjudgment when dual-wielding or when gun bodies are close
	if gunJointedToArm(gunBody, leftBody) then
		return LEFT
	end
	if gunJointedToArm(gunBody, rightBody) then
		return RIGHT
	end
	return 0
end

local function spawnClientEvent(kind, id, pos, extra)
	if kind == "shot" then
		local dir = extra
		ClientCall(0, "client.cannonShot", id,
			pos[1], pos[2], pos[3],
			dir[1], dir[2], dir[3],
			CFG.bulletSpeed, CFG.maxRange)
	elseif kind == "hit" then
		local normal = extra
		ClientCall(0, "client.cannonHit", id,
			pos[1], pos[2], pos[3],
			normal[1], normal[2], normal[3])
	elseif kind == "expire" then
		ClientCall(0, "client.cannonExpire", id)
	end
end

local function fireParticleCannon(gun, playerId, vehicle, tr)
	local muzzle = TransformToParentPoint(tr, barrelOffset(gun))
	local aimDir = QuatRotateVec(tr.rot, Vec(0, 0, -1))
	local dir = spreadDirection(aimDir, CFG.spreadDegrees)

	local id = PG.nextBulletId
	PG.nextBulletId = id + 1
	PG.bullets[#PG.bullets + 1] = {
		id = id,
		pos = muzzle,
		dir = dir,
		remaining = CFG.maxRange,
		owner = playerId,
		gun = gun,
		vehicle = vehicle,
	}

	ApplyBodyImpulse(gun, muzzle, VecScale(aimDir, -CFG.recoilImpulse))
	spawnClientEvent("shot", id, muzzle, dir)
end

local function updateBullets(dt)
	for i = #PG.bullets, 1, -1 do
		local b = PG.bullets[i]
		local step = math.min(CFG.bulletSpeed * dt, b.remaining)
		if step <= 0 then
			spawnClientEvent("expire", b.id)
			table.remove(PG.bullets, i)
		else
			local from = b.pos
			local dir = b.dir
			QueryRequire("physical")
			QueryCollisionMask(255)
			QueryRejectBody(b.gun)
			if b.vehicle ~= 0 then
				QueryRejectVehicle(b.vehicle)
			end
			QueryRejectPlayer(b.owner)
			local hit, dist, normal = QueryRaycast(from, dir, step, CFG.bulletRadius)
			if hit then
				local hitPos = VecAdd(from, VecScale(dir, dist))
				Shoot(from, dir, "bullet", CFG.strength, dist + 0.05, b.owner)
				if CFG.explosionSize > 0 then
					Explosion(hitPos, CFG.explosionSize, b.owner)
				end
				if CFG.ignite then
					SpawnFire(hitPos)
				end
				spawnClientEvent("hit", b.id, hitPos, normal)
				table.remove(PG.bullets, i)
			else
				b.pos = VecAdd(from, VecScale(dir, step))
				b.remaining = b.remaining - step
				if b.remaining <= 0.0001 then
					spawnClientEvent("expire", b.id)
					table.remove(PG.bullets, i)
				end
			end
		end
	end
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
		playerState = { cooldown = 0, warmup = 0, trigger = false }
		PG.gunState[weapon] = playerState
	end

	if not HasTag(weapon, "MechTool") or HasTag(weapon, "free") then
		playerState.trigger = false
		playerState.warmup = 0
		return
	end

	local side = handSideForGun(weapon, leftBody, rightBody)
	if side == 0 then
		playerState.trigger = false
		playerState.warmup = 0
		return
	end

	local wantFire = sticky or (lmb and side == LEFT) or (rmb and side == RIGHT)
	if suppressed or not wantFire then
		playerState.trigger = false
		playerState.warmup = 0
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
	if playerState.cooldown <= 0 then
		local tr = GetBodyTransform(weapon)
		fireParticleCannon(weapon, playerId, vehicle, tr)
		playerState.cooldown = 1 / CFG.fireRate
	end
end

function server.init()
	GUN = FindBody("particlecannon") or 0
	PG.nextBulletId = 1
	PG.bullets = {}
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

	if GUN == 0 and #PG.hiddenBodies == 0 and #PG.bullets == 0 then
		return
	end

	for _, state in pairs(PG.gunState) do
		if state.cooldown > 0 then
			state.cooldown = math.max(0, state.cooldown - dt)
		end
	end

	updateBullets(dt)

	local players = GetAllPlayers() or {}
	updateGunLifecycle(players)
	if GUN ~= 0 and IsHandleValid(GUN) then
		for i = 1, #players do
			updateGunStateForPlayer(players[i], GUN, dt)
		end
	end
end

-- ------------------------------------------------------------
-- 客户端（音效与可见弹道） / Client (sound effects and visible projectile trail)
-- ------------------------------------------------------------

local C = {
	bullets = {},
	shotSounds = {},
	sparkSounds = {},
	hitSounds = {},
}

local function rnd(a, b)
	return a + math.random() * (b - a)
end

local function addRandomVelocity(base, amount)
	return VecAdd(base, randomDirection(amount))
end

local function muzzleFx(pos, dir)
	ParticleReset()
	ParticleType("fire")
	ParticleColor(0.35, 0.85, 1.0, 0.85, 0.98, 1.0)
	ParticleAlpha(1.0, 0.0)
	ParticleGravity(0)
	ParticleCollide(0)
	ParticleEmissive(10, 0)
	ParticleRadius(0.16, 0.42)
	for _ = 1, 6 do
		SpawnParticle(pos, addRandomVelocity(VecScale(dir, rnd(2, 6)), 0.8), rnd(0.06, 0.12))
	end

	ParticleReset()
	ParticleType("smoke")
	ParticleColor(0.25, 0.65, 0.9, 0.1, 0.35, 0.6)
	ParticleAlpha(0.45, 0.0)
	ParticleGravity(0)
	ParticleDrag(1.5)
	ParticleCollide(0)
	ParticleEmissive(4, 0)
	ParticleRadius(0.12, 0.40)
	for _ = 1, 4 do
		SpawnParticle(pos, addRandomVelocity(VecScale(dir, rnd(1, 3)), 0.4), rnd(0.18, 0.32))
	end

	PointLight(pos, 0.35, 0.85, 1.0, 6.0)
end

local function trailPoint(pos)
	ParticleReset()
	ParticleType("plain")
	ParticleColor(0.35, 0.85, 1.0, 0.8, 1.0, 1.0)
	ParticleAlpha(0.9, 0.0)
	ParticleGravity(0)
	ParticleDrag(0)
	ParticleCollide(0)
	ParticleEmissive(10, 0)
	ParticleRadius(0.075, 0.0, "easeout")
	SpawnParticle(pos, Vec(0, 0, 0), 0.06)
end

local function headGlow(pos)
	ParticleReset()
	ParticleType("plain")
	ParticleColor(0.7, 0.95, 1.0, 1.0, 1.0, 1.0)
	ParticleAlpha(1.0, 0.0)
	ParticleGravity(0)
	ParticleDrag(0)
	ParticleCollide(0)
	ParticleEmissive(12, 0)
	ParticleRadius(0.14, 0.03, "easeout")
	SpawnParticle(pos, Vec(0, 0, 0), 0.04)
end

local function impactFx(pos, normal)
	for _ = 1, 14 do
		ParticleReset()
		ParticleType("plain")
		ParticleColor(0.4, 0.9, 1.0, 0.95, 0.65, 0.3)
		ParticleAlpha(1.0, 0.0)
		ParticleGravity(-6, -10)
		ParticleRadius(0.045, 0.0, "easeout")
		ParticleEmissive(8, 0)
		ParticleDrag(0.5)
		ParticleCollide(0, 1, "easeout")
		SpawnParticle(pos, addRandomVelocity(VecScale(normal, rnd(2, 6)), 2.5), rnd(0.18, 0.4))
	end

	ParticleReset()
	ParticleType("smoke")
	ParticleColor(0.35, 0.65, 0.8, 0.15, 0.3, 0.4)
	ParticleAlpha(0.35, 0.0)
	ParticleGravity(-1)
	ParticleDrag(1.2)
	ParticleCollide(0, 1, "easeout")
	ParticleRadius(0.12, 0.5)
	for _ = 1, 2 do
		SpawnParticle(pos, addRandomVelocity(VecScale(normal, rnd(0.3, 0.8)), 0.35), rnd(0.25, 0.45))
	end
	PointLight(pos, 0.35, 0.8, 1.0, 5.0)
end

local function pickSound(list)
	if #list == 0 then
		return nil
	end
	return list[math.random(1, #list)]
end

function client.init()
	C.bullets = {}
	C.shotSounds = {}
	C.sparkSounds = {}
	C.hitSounds = {}
	for i = 0, 6 do
		C.shotSounds[#C.shotSounds + 1] = LoadSound("tools/shotgun" .. i .. ".ogg", 16)
	end
	for i = 0, 2 do
		C.sparkSounds[#C.sparkSounds + 1] = LoadSound("light/spark" .. i .. ".ogg", 8)
		C.hitSounds[#C.hitSounds + 1] = LoadSound("bullet-hit" .. i .. ".ogg", 12)
	end
end

function client.cannonShot(id, x, y, z, dx, dy, dz, speed, maxDist)
	local pos = Vec(x, y, z)
	local dir = Vec(dx, dy, dz)
	local shot = pickSound(C.shotSounds)
	if shot then
		PlaySound(shot, pos, 0.9, true, rnd(0.65, 0.85))
	end
	local spark = pickSound(C.sparkSounds)
	if spark then
		PlaySound(spark, pos, 0.85, false, rnd(1.0, 1.2))
	end
	muzzleFx(pos, dir)
	headGlow(pos)
	C.bullets[id] = {
		pos = pos,
		dir = dir,
		speed = speed,
		traveled = 0,
		maxDist = maxDist,
	}
end

function client.cannonHit(id, x, y, z, nx, ny, nz)
	C.bullets[id] = nil
	local pos = Vec(x, y, z)
	local normal = Vec(nx, ny, nz)
	if VecLength(normal) < 0.01 then
		normal = Vec(0, 1, 0)
	end
	local snd = pickSound(C.hitSounds)
	if snd then
		PlaySound(snd, pos, 0.7, true, rnd(0.85, 1.15))
	end
	impactFx(pos, normal)
end

function client.cannonExpire(id)
	C.bullets[id] = nil
end

function client.tick(dt)
	dt = math.min(dt or (1 / 60), 0.05)
	local expired = {}
	for id, b in pairs(C.bullets) do
		local step = math.min(b.speed * dt, b.maxDist - b.traveled)
		if step <= 0 then
			expired[#expired + 1] = id
		else
			local from = b.pos
			local count = math.max(1, math.ceil(step / 0.6))
			for i = 1, count do
				local t = (i - 0.5) / count
				trailPoint(VecAdd(from, VecScale(b.dir, step * t)))
			end
			b.pos = VecAdd(from, VecScale(b.dir, step))
			b.traveled = b.traveled + step
			headGlow(b.pos)
			PointLight(b.pos, 0.25, 0.75, 1.0, 2.5)
			if b.traveled >= b.maxDist - 0.0001 then
				expired[#expired + 1] = id
			end
		end
	end
	for i = 1, #expired do
		C.bullets[expired[i]] = nil
	end
end
