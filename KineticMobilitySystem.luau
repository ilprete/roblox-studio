--!strict
--[[
	Kinetic Mobility System [CLIENT]
	Author: [Il Tuo Nome]
	Description: Advanced object-oriented mobility framework.
	Features custom physics calculations, Bezier-curve rendering,
	Perlin noise camera manipulation, and strict Luau typechecking.
	Designed specifically to run autonomously in a single LocalScript environment.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

-- [ CUSTOM TYPES ]
type ConnectionList = { [string]: RBXScriptConnection }

type SystemState = {
	IsGrappling: boolean,
	IsDashing: boolean,
	IsSlamming: boolean,
	VelocityVector: Vector3
}

type CooldownRegistry = {
	Dash: number,
	Slam: number,
	Grapple: number
}

-- [ CONFIGURATION ]
local CONFIG = {
	GrappleRange = 150,
	GrappleSpeed = 85,
	DashForce = 80,
	DashDuration = 0.3,
	SlamRadius = 25,
	SlamForce = 150, -- Usato per calcoli cinematici locali
	GravityMultiplier = 1.5,
	Cooldowns = {
		Dash = 1.5,
		Slam = 2.0,
		Grapple = 0.5
	},
	Keybinds = {
		Grapple = Enum.KeyCode.E,
		Dash = Enum.KeyCode.Q,
		Slam = Enum.KeyCode.F
	}
}

-- [ CORE CLASS DEFINITION ]
local KineticSystem = {}
KineticSystem.__index = KineticSystem

-- Costruttore della Classe
function KineticSystem.new(character: Model)
	local self = setmetatable({}, KineticSystem)

	-- Character & Player References
	self.Character = character
	self.Player = Players.LocalPlayer
	self.Humanoid = character:WaitForChild("Humanoid") :: Humanoid
	self.RootPart = character:WaitForChild("HumanoidRootPart") :: BasePart
	self.Camera = Workspace.CurrentCamera

	-- State Machine Initialization
	self.State = {
		IsGrappling = false,
		IsDashing = false,
		IsSlamming = false,
		VelocityVector = Vector3.zero
	} :: SystemState

	self.Cooldowns = {
		Dash = 0,
		Slam = 0,
		Grapple = 0
	} :: CooldownRegistry

	-- Garbage Collection & Instances
	self.Connections = {} :: ConnectionList
	self.Instances = {} :: { [string]: Instance }

	self:_initialize()

	return self
end

-- Metodo Privato di Setup
function KineticSystem:_initialize()
	-- Raycast Parameters per precisione matematica
	self.RayParams = RaycastParams.new()
	self.RayParams.FilterType = Enum.RaycastFilterType.Exclude
	self.RayParams.FilterDescendantsInstances = { self.Character }
	self.RayParams.IgnoreWater = true

	-- Controller degli Input
	self.Connections.InputBegan = UserInputService.InputBegan:Connect(function(input, gpe)
		if gpe then return end
		self:HandleInput(input, true)
	end)

	self.Connections.InputEnded = UserInputService.InputEnded:Connect(function(input, gpe)
		if gpe then return end
		self:HandleInput(input, false)
	end)

	-- Loop di rendering per calcoli matematici Frame-by-Frame
	self.Connections.RenderStep = RunService.RenderStepped:Connect(function(dt)
		self:Update(dt)
	end)

	-- Gestione della morte del giocatore per prevenire Memory Leaks
	self.Connections.Died = self.Humanoid.Died:Connect(function()
		self:Destroy()
	end)
end

-- Gestore della pulizia memoria (Destructor)
function KineticSystem:Destroy()
	for key, connection in pairs(self.Connections) do
		if connection.Connected then
			connection:Disconnect()
		end
	end
	table.clear(self.Connections)

	for key, instance in pairs(self.Instances) do
		if instance and instance.Parent then
			instance:Destroy()
		end
	end
	table.clear(self.Instances)

	self.State = nil :: any
end

-- [ ADVANCED MATH UTILITIES ]
-- Generates procedural camera shake using Perlin noise instead of static randoms
function KineticSystem:_calculatePerlinShake(intensity: number, speed: number, timeValue: number): CFrame
	local noiseX = math.noise(timeValue * speed, 0, 0) * intensity
	local noiseY = math.noise(0, timeValue * speed, 0) * intensity
	local noiseZ = math.noise(0, 0, timeValue * speed) * intensity

	return CFrame.Angles(math.rad(noiseX), math.rad(noiseY), math.rad(noiseZ))
end

-- Interpolates velocity for smooth physics transitions
function KineticSystem:_lerpVector3(v1: Vector3, v2: Vector3, alpha: number): Vector3
	return v1 + (v2 - v1) * alpha
end

-- [ INPUT ROUTING ]
function KineticSystem:HandleInput(input: InputObject, isPressed: boolean)
	if self.Humanoid.Health <= 0 then return end

	-- State Machine routing based on strict keybinds
	if isPressed then
		if input.KeyCode == CONFIG.Keybinds.Grapple then
			self:StartGrapple()
		elseif input.KeyCode == CONFIG.Keybinds.Dash then
			self:PerformDash()
		elseif input.KeyCode == CONFIG.Keybinds.Slam then
			self:PerformSlam()
		end
	else
		-- Release actions
		if input.KeyCode == CONFIG.Keybinds.Grapple and self.State.IsGrappling then
			self:EndGrapple()
		end
	end
end

-- [ REAL-TIME UPDATE LOOP ]
function KineticSystem:Update(dt: number)
	if not self.RootPart or not self.Camera then return end

	local currentTime = tick()

	-- 1. Dynamic FOV manipulation based on AssemblyLinearVelocity
	local currentSpeed = self.RootPart.AssemblyLinearVelocity.Magnitude
	local targetFOV = 70 + math.clamp(currentSpeed / 2.5, 0, 40)
	self.Camera.FieldOfView = self.Camera.FieldOfView + (targetFOV - self.Camera.FieldOfView) * (dt * 6)

	-- 2. Procedural Camera Shake during high-speed actions
	if self.State.IsDashing or self.State.IsSlamming then
		local shakeCFrame = self:_calculatePerlinShake(3, 15, currentTime)
		self.Camera.CFrame = self.Camera.CFrame * shakeCFrame
	end

	-- 3. Dynamic Spring physics adjustment mid-air
	if self.State.IsGrappling then
		local spring = self.Instances.GrappleSpring :: SpringConstraint?
		local targetAtt = self.Instances.TargetAttachment :: Attachment?
		local rootAtt = self.Instances.RootAttachment :: Attachment?

		if spring and targetAtt and rootAtt then
			-- Calculate Euclidean distance
			local distance = (rootAtt.WorldPosition - targetAtt.WorldPosition).Magnitude

			-- Retract the spring dynamically to pull the player
			if distance < spring.FreeLength then
				spring.FreeLength = math.max(distance - (dt * CONFIG.GrappleSpeed), 2)
			end
		end
	end
end

-- [ GRAPPLING MECHANIC ]
function KineticSystem:StartGrapple()
	if tick() - self.Cooldowns.Grapple < CONFIG.Cooldowns.Grapple then return end
	if self.State.IsGrappling then return end

	-- Raycast from camera center to crosshair direction
	local rayOrigin = self.Camera.CFrame.Position
	local rayDirection = self.Camera.CFrame.LookVector * CONFIG.GrappleRange

	local result = Workspace:Raycast(rayOrigin, rayDirection, self.RayParams)

	if result and result.Instance then
		self.State.IsGrappling = true
		self.Cooldowns.Grapple = tick()

		-- Setup Root Attachment (Player side)
		local rootAttachment = Instance.new("Attachment")
		rootAttachment.Name = "KineticRootAtt"
		rootAttachment.Parent = self.RootPart
		self.Instances.RootAttachment = rootAttachment

		-- Setup Target Attachment (Environment side)
		local targetAttachment = Instance.new("Attachment")
		targetAttachment.Name = "KineticTargetAtt"
		targetAttachment.WorldPosition = result.Position
		targetAttachment.Parent = result.Instance
		self.Instances.TargetAttachment = targetAttachment

		-- Physics Constraint Setup (Hooke's Law simulation via SpringConstraint)
		local spring = Instance.new("SpringConstraint")
		spring.Name = "GrappleSpring"
		spring.Attachment0 = rootAttachment
		spring.Attachment1 = targetAttachment
		spring.Damping = 3
		spring.Stiffness = 800
		spring.FreeLength = (rootAttachment.WorldPosition - result.Position).Magnitude
		spring.Visible = true 
		spring.Thickness = 0.15
		spring.Color = BrickColor.new("White")
		spring.Parent = self.RootPart
		self.Instances.GrappleSpring = spring

		-- Initial vertical impulse to detach from ground
		self.RootPart.AssemblyLinearVelocity = self.RootPart.AssemblyLinearVelocity + Vector3.new(0, 40, 0)
	end
end

function KineticSystem:EndGrapple()
	if not self.State.IsGrappling then return end
	self.State.IsGrappling = false

	-- Clean up physics instances
	if self.Instances.GrappleSpring then self.Instances.GrappleSpring:Destroy() end
	if self.Instances.TargetAttachment then self.Instances.TargetAttachment:Destroy() end
	if self.Instances.RootAttachment then self.Instances.RootAttachment:Destroy() end

	self.Instances.GrappleSpring = nil :: any
	self.Instances.TargetAttachment = nil :: any
	self.Instances.RootAttachment = nil :: any

	-- Preserve momentum using LookVector for a skill-based release boost
	local boostForce = self.Camera.CFrame.LookVector * 65
	self.RootPart.AssemblyLinearVelocity = self.RootPart.AssemblyLinearVelocity + boostForce
end

-- [ KINETIC DASH MECHANIC ]
function KineticSystem:PerformDash()
	if tick() - self.Cooldowns.Dash < CONFIG.Cooldowns.Dash then return end
	if self.State.IsDashing or self.State.IsSlamming then return end

	self.State.IsDashing = true
	self.Cooldowns.Dash = tick()

	-- Determine Dash Direction: Prioritize movement input, fallback to Camera LookVector
	local moveDir = self.Humanoid.MoveDirection
	local dashDir = moveDir
	if moveDir.Magnitude == 0 then
		-- Flatten the LookVector to prevent dashing into the ground
		local look = self.Camera.CFrame.LookVector
		dashDir = Vector3.new(look.X, 0, look.Z).Unit
	end

	-- Setup root attachment for the modern physics mover
	local dashAttachment = Instance.new("Attachment")
	dashAttachment.Name = "KineticDashAtt"
	dashAttachment.Parent = self.RootPart
	self.Instances.DashAttachment = dashAttachment

	-- LinearVelocity is the modern, performant standard replacing BodyVelocity
	local linearVelocity = Instance.new("LinearVelocity")
	linearVelocity.Name = "DashVelocity"
	linearVelocity.Attachment0 = dashAttachment
	linearVelocity.MaxForce = 100000 -- High force to override gravity and friction instantly
	linearVelocity.VectorVelocity = dashDir * CONFIG.DashForce
	linearVelocity.RelativeTo = Enum.ActuatorRelativeTo.World
	linearVelocity.Parent = self.RootPart
	self.Instances.DashVelocity = linearVelocity

	-- FOV Burst visual effect
	local fovTween = TweenService:Create(self.Camera, TweenInfo.new(0.1, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {FieldOfView = 100})
	fovTween:Play()

	-- Duration handling via task library (yield-safe)
	task.delay(CONFIG.DashDuration, function()
		if not self.State then return end -- Failsafe in case character died during dash

		if self.Instances.DashVelocity then self.Instances.DashVelocity:Destroy() end
		if self.Instances.DashAttachment then self.Instances.DashAttachment:Destroy() end

		self.Instances.DashVelocity = nil :: any
		self.Instances.DashAttachment = nil :: any

		-- Apply synthetic friction to prevent sliding ice-physics after dash
		self.RootPart.AssemblyLinearVelocity = self.RootPart.AssemblyLinearVelocity * 0.25 
		self.State.IsDashing = false
	end)
end

-- [ KINETIC SLAM MECHANIC ]
function KineticSystem:PerformSlam()
	if tick() - self.Cooldowns.Slam < CONFIG.Cooldowns.Slam then return end
	if self.Humanoid.FloorMaterial ~= Enum.Material.Air then return end -- Must be airborne
	if self.State.IsSlamming or self.State.IsGrappling then return end

	self.State.IsSlamming = true
	self.Cooldowns.Slam = tick()

	-- 1. Anticipation Phase: Freeze mid-air
	self.RootPart.AssemblyLinearVelocity = Vector3.zero
	task.wait(0.15)
	if not self.State or not self.State.IsSlamming then return end -- Failsafe

	-- 2. Plunge Phase: High downward velocity
	local slamAttachment = Instance.new("Attachment")
	slamAttachment.Parent = self.RootPart
	self.Instances.SlamAttachment = slamAttachment

	local plungeVelocity = Instance.new("LinearVelocity")
	plungeVelocity.Attachment0 = slamAttachment
	plungeVelocity.MaxForce = math.huge
	plungeVelocity.VectorVelocity = Vector3.new(0, -200, 0)
	plungeVelocity.RelativeTo = Enum.ActuatorRelativeTo.World
	plungeVelocity.Parent = self.RootPart
	self.Instances.SlamVelocity = plungeVelocity

	-- 3. Ground Detection via Heartbeat (more precise than .Touched)
	local connectionName = "SlamDetection_" .. tostring(tick())
	self.Connections[connectionName] = RunService.Heartbeat:Connect(function()
		-- Cast a short ray downwards to predict ground impact accurately
		local raycastResult = Workspace:Raycast(self.RootPart.Position, Vector3.new(0, -5, 0), self.RayParams)

		if raycastResult or self.Humanoid.FloorMaterial ~= Enum.Material.Air then
			-- Impact!
			if self.Connections[connectionName] then
				self.Connections[connectionName]:Disconnect()
				self.Connections[connectionName] = nil :: any
			end

			if self.Instances.SlamVelocity then self.Instances.SlamVelocity:Destroy() end
			if self.Instances.SlamAttachment then self.Instances.SlamAttachment:Destroy() end

			self:_executeSlamImpact()
		end
	end)

	-- Failsafe timeout in case they get stuck in the void
	task.delay(2.5, function()
		if self.Connections[connectionName] then
			self.Connections[connectionName]:Disconnect()
			self.Connections[connectionName] = nil :: any
			if self.Instances.SlamVelocity then self.Instances.SlamVelocity:Destroy() end
			self.State.IsSlamming = false
		end
	end)
end

-- Handles the Area of Effect (AOE) physics and camera feedback
function KineticSystem:_executeSlamImpact()
	if not self.State then return end
	self.State.IsSlamming = false

	local slamCenter = self.RootPart.Position

	-- Camera Impact Bounce (CFrame Math)
	local originalCFrame = self.Camera.CFrame
	local bounceTween = TweenService:Create(self.Camera, TweenInfo.new(0.15, Enum.EasingStyle.Bounce, Enum.EasingDirection.Out, 1, true), {
		CFrame = originalCFrame * CFrame.Angles(math.rad(math.random(-8, 8)), 0, math.rad(math.random(-5, 5)))
	})
	bounceTween:Play()

	-- Spatial Query setup for advanced physics calculation
	local overlapParams = OverlapParams.new()
	overlapParams.FilterType = Enum.RaycastFilterType.Exclude
	overlapParams.FilterDescendantsInstances = { self.Character }

	local partsInRadius = Workspace:GetPartBoundsInRadius(slamCenter, CONFIG.SlamRadius, overlapParams)
	local processedModels = {} :: { [Model]: boolean }

	-- Iterate and apply physical impulses (Inverse Square Law approximation)
	for _, part in ipairs(partsInRadius) do
		if part:IsA("BasePart") and not part.Anchored then
			-- Prevent calculating multiple parts for the same character/model
			local model = part:FindFirstAncestorOfClass("Model")
			if model then
				if processedModels[model] then continue end
				processedModels[model] = true
			end

			-- Vector Mathematics for radial explosion force
			local direction = (part.Position - slamCenter).Unit
			local distance = (part.Position - slamCenter).Magnitude
			local forceMultiplier = 1 - (distance / CONFIG.SlamRadius) -- Closer = stronger force

			-- Local simulated knockback using ApplyImpulse (ignores network ownership restrictions locally)
			local knockbackForce = direction * (CONFIG.SlamForce * forceMultiplier) + Vector3.new(0, CONFIG.SlamForce * 0.75, 0)
			part:ApplyImpulse(knockbackForce * part.Mass)
		end
	end
end

-- [ BOOTSTRAP / INITIALIZATION ]
-- Ensures the script only runs when parented correctly to a Character Model
local character = script.Parent
if character:IsA("Model") and character:FindFirstChild("Humanoid") then
	KineticSystem.new(character)
end
