--services
local UserInputService = game:GetService("UserInputService")
local ContextActionService = game:GetService("ContextActionService")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")
local GuiService = game:GetService("GuiService")
local WINDOWS_ROOT = workspace:FindFirstChild("Apoc Rising kin (testing grounds, removing upon full release)")

-- treat anything named "Window" (or with an ancestor named "Window") as a blocker
local function isWindowPart(inst)
	if not inst or not inst.IsA or not inst:IsA("BasePart") then return false end
	-- direct name match
	if string.find(string.lower(inst.Name), "window", 1, true) then
		return true
	end
	-- ancestor name match (e.g., a MeshPart inside a "Window" Model)
	local p = inst.Parent
	while p and p ~= workspace do
		if string.find(string.lower(p.Name), "window", 1, true) then
			return true
		end
		p = p.Parent
	end
	return false
end


-- variables (declare first; we bind them on spawn/respawn)
local player = game.Players.LocalPlayer
local character
local camera = workspace.CurrentCamera
local humanoid
local rootPart
local head

-- input state for W/A/S/D while hanging
local keysDown = {W=false, A=false, S=false, D=false}

-- modules
local cameraShaker = require(game.ReplicatedStorage:WaitForChild("Modules").CameraShaker)

-- camera shake hook
local function ShakeCamera(shakeCf) camera.CFrame = camera.CFrame * shakeCf end
local renderPriority = Enum.RenderPriority.Camera.Value + 1
local camShake = cameraShaker.new(renderPriority, ShakeCamera)

-- vaulting config/state
local raycastParams = RaycastParams.new()
raycastParams.FilterType = Enum.RaycastFilterType.Exclude

local vaultMoveNumber = 10
local canVault = true
local canMove = true
local vaultConnection = nil
local ledgePart = nil
local isClimbingUp = false

local CLIMB_UP = 3.75   
local CLIMB_IN = -3.25  


-- animations (assigned per-character)
local grabAnim, grabRightAnim, grabLeftAnim, climbUpAnim
local grabSounds

-- sounds
local function playSound()
	if not rootPart or not grabSounds or #grabSounds == 0 then return end
	local sound = grabSounds[math.random(1, #grabSounds)]:Clone()
	sound.Parent = rootPart
	sound.Volume = 0.15
	sound:Play()
	sound.Ended:Connect(function() if sound then sound:Destroy() end end)
end

--Checks if player was holding a tool before
-- remember what the player had equipped when the ledge grab started
local prevEquippedTool = nil

local function getEquippedTool()
	if not character then return nil end
	for _, child in ipairs(character:GetChildren()) do
		if child:IsA("Tool") then
			return child
		end
	end
	return nil
end

local function stashCurrentTool()
	-- store currently equipped tool (if any) and unequip so ledge anims can play cleanly
	local tool = getEquippedTool()
	if tool then
		prevEquippedTool = tool
		if humanoid then
			humanoid:UnequipTools()  -- moves it to Backpack and stops tool anims
		end
	end
end

local function reEquipStashedTool()
	-- put the tool back if it still exists and player is alive
	if prevEquippedTool
		and prevEquippedTool.Parent == player.Backpack
		and humanoid
		and humanoid.Health > 0 then
		humanoid:EquipTool(prevEquippedTool)
	end
	prevEquippedTool = nil
end


-- animation stop utility
local function stopAllLedgeAnims()
	if grabAnim and grabAnim.IsPlaying then grabAnim:Stop() end
	if grabRightAnim and grabRightAnim.IsPlaying then grabRightAnim:Stop() end
	if grabLeftAnim and grabLeftAnim.IsPlaying then grabLeftAnim:Stop() end
	if climbUpAnim and climbUpAnim.IsPlaying then climbUpAnim:Stop() end
end

-- check clearance above target ledge CFrame
local function partCheck(ledgeCFrame: CFrame)
	local hit = workspace:Raycast(
		ledgeCFrame.Position + Vector3.new(0,-1,0) + ledgeCFrame.LookVector * 1,
		ledgeCFrame.UpVector * 3,
		raycastParams
	)
	return hit == nil
end

-- helper to move along ledge to ray hit
local function vaultMoveCheck(ray: RaycastResult, anim: string)
	if not ledgePart then return end
	local inst = ray.Instance
	if not inst then return end

	local localPos = inst.CFrame:PointToObjectSpace(ray.Position)
	local localLedgePos = Vector3.new(localPos.X, inst.Size.Y/2, localPos.Z)
	local ledgePos = inst.CFrame:PointToWorldSpace(localLedgePos)
	local ledgeOffset = CFrame.lookAt(ledgePos, ledgePos - ray.Normal)

	if partCheck(ledgeOffset) and (ledgePos - head.Position).Magnitude < 3 then
		local tween = TweenService:Create(
			ledgePart,
			TweenInfo.new(0.15, Enum.EasingStyle.Sine, Enum.EasingDirection.Out),
			{ CFrame = ledgeOffset + Vector3.new(0,-2,0) + ledgeOffset.LookVector * -1 }
		)
		tween:Play()
		canMove = false
		playSound()

		-- shake
		camShake:Start()
		local dashShake = camShake:ShakeOnce(0.2, 13, 0, 0.5)
		dashShake:StartFadeOut(0.5)

		-- anims
		if anim == "Right" then
			if grabLeftAnim and grabLeftAnim.IsPlaying then grabLeftAnim:Stop() end
			if grabRightAnim then grabRightAnim:Play() end
		elseif anim == "Left" then
			if grabRightAnim and grabRightAnim.IsPlaying then grabRightAnim:Stop() end
			if grabLeftAnim then grabLeftAnim:Play() end
		elseif anim == "Up" or anim == "Down" then
			-- keep base grab pose; no side anim
		end

		task.delay(0.75, function() canMove = true end)
	end
end

-- move L/R
local function vaultMove(direction, anim)
	if not head then return end
	local moveRay = workspace:Raycast(
		head.CFrame.Position,
		head.CFrame.RightVector * direction + head.CFrame.LookVector * 8,
		raycastParams
	)
	if moveRay and moveRay.Instance then
		vaultMoveCheck(moveRay, anim)
	else
		local turnRay = workspace:Raycast(
			head.CFrame.Position + Vector3.new(0,-1,0) + head.CFrame.RightVector * direction,
			head.CFrame.RightVector * -direction + head.CFrame.LookVector * 2,
			raycastParams
		)
		if turnRay and turnRay.Instance then
			vaultMoveCheck(turnRay, anim)
		end
	end
end

-- move U/D
local function vaultClimb(direction, anim)
	if not head then return end
	local moveRay = workspace:Raycast(
		head.CFrame.Position,
		head.CFrame.UpVector * direction + head.CFrame.LookVector * 3,
		raycastParams
	)
	if moveRay then
		vaultMoveCheck(moveRay, anim)
	else
		local turnRay = workspace:Raycast(
			head.CFrame.Position,
			head.CFrame.UpVector * direction * 4,
			raycastParams
		)
		if turnRay and turnRay.Instance then
			vaultMoveCheck(turnRay, anim)
		end
	end
end

-- reset back to free control
local function resetVaultState(reEquip)
	canVault = true
	canMove = true
	isClimbingUp = false

	if vaultConnection then
		vaultConnection:Disconnect()
		vaultConnection = nil
	end

	if ledgePart then
		ledgePart:Destroy()
		ledgePart = nil
	end

	stopAllLedgeAnims()

	if rootPart then rootPart.Anchored = false end
	if humanoid then
		humanoid.AutoRotate = true
		humanoid:ChangeState(Enum.HumanoidStateType.Freefall)
	end

	if reEquip then
		task.defer(reEquipStashedTool)
	end
end


-- detect initial ledge grab
local function detectLedge()
	if not canVault or not rootPart or not head or not humanoid then return end

	-- permissive airborne check: either not on ground or Jumping
	if humanoid.FloorMaterial ~= Enum.Material.Air
		and humanoid:GetState() ~= Enum.HumanoidStateType.Jumping then
		return
	end

	local vaultCheck = workspace:Raycast(rootPart.CFrame.Position, rootPart.CFrame.LookVector * 5, raycastParams)
	if not vaultCheck or not vaultCheck.Instance then return end

	if isWindowPart(vaultCheck.Instance) then
		return
	end

	local inst = vaultCheck.Instance
	local localPos = inst.CFrame:PointToObjectSpace(vaultCheck.Position)
	local localLedgePos = Vector3.new(localPos.X, inst.Size.Y/2, localPos.Z)
	local ledgePos = inst.CFrame:PointToWorldSpace(localLedgePos)
	local ledgeOffset = CFrame.lookAt(ledgePos, ledgePos - vaultCheck.Normal)

	if (ledgePos - head.Position).Magnitude >= 4 then return end
	if not partCheck(ledgeOffset) then return end

	canVault = false

	stashCurrentTool()

	-- shake
	camShake:Start()
	local dashShake = camShake:ShakeOnce(0.36, 12, 0, 0.5)
	dashShake:StartFadeOut(0.5)

	-- anchor part we tween towards
	ledgePart = Instance.new("Part")
	ledgePart.Parent = workspace
	ledgePart.Anchored = true
	ledgePart.Size = Vector3.one
	ledgePart.CFrame = ledgeOffset + Vector3.new(0,-2,0) + ledgeOffset.LookVector * -1
	ledgePart.CanQuery = false
	ledgePart.CanCollide = false
	ledgePart.CanTouch = false
	ledgePart.Transparency = 1

	-- start base grab pose + sound
	if grabAnim then grabAnim:Play() end
	playSound()

	-- keep player aligned while hanging; also react to W/A/S/D here
	vaultConnection = RunService.RenderStepped:Connect(function()
		if not rootPart or not ledgePart or not humanoid then return end
		if isClimbingUp then return end
		rootPart.Anchored = true
		humanoid.AutoRotate = false
		rootPart.CFrame = rootPart.CFrame:Lerp(
			CFrame.lookAt(ledgePart.Position, (ledgePart.CFrame * CFrame.new(0, 0, -1)).Position),
			0.25
		)
		humanoid:ChangeState(Enum.HumanoidStateType.Seated)

		-- read keys while hanging
		if canMove then
			if keysDown.W then
				isClimbingUp = true

				-- keep animation tidy
				if grabRightAnim and grabRightAnim.IsPlaying then grabRightAnim:Stop() end
				if grabLeftAnim  and grabLeftAnim.IsPlaying  then grabLeftAnim:Stop()  end
				if climbUpAnim then climbUpAnim:Play() end
				playSound()

				-- anchor during the climb so physics/align can’t pull you back
				rootPart.Anchored = true
				humanoid.AutoRotate = false

				-- climb higher and further in
				local target = ledgePart.CFrame * CFrame.new(0, CLIMB_UP, CLIMB_IN)

				local tween = TweenService:Create(
					rootPart,
					TweenInfo.new(0.6, Enum.EasingStyle.Sine, Enum.EasingDirection.Out),
					{ CFrame = target }
				)
				tween:Play()

				tween.Completed:Connect(function()
					resetVaultState(true)  -- re-equip after finishing the climb
				end)

			elseif keysDown.A then
				vaultMove(-vaultMoveNumber, "Left")
			elseif keysDown.D then
				vaultMove(vaultMoveNumber, "Right")
			elseif keysDown.S then
				vaultClimb(-1, "Down")
			end
		end
	end)
end

-- INPUT BINDINGS

-- Use Jump to grab if free; drop if hanging
UserInputService.JumpRequest:Connect(function()
	-- If we're already hanging, Space should DROP
	if not canVault then
		resetVaultState(true)  -- re-equip after drop
		return
	end

	-- Otherwise: try to grab a ledge while airborne
	RunService.Heartbeat:Wait()
	detectLedge()
end)


-- Track W/A/S/D pressed while hanging
UserInputService.InputBegan:Connect(function(input, gp)
	if gp then return end
	if input.KeyCode == Enum.KeyCode.W then keysDown.W = true end
	if input.KeyCode == Enum.KeyCode.A then keysDown.A = true end
	if input.KeyCode == Enum.KeyCode.S then keysDown.S = true end
	if input.KeyCode == Enum.KeyCode.D then keysDown.D = true end

	-- Controller A acts like jump (grab), not climb
	if input.KeyCode == Enum.KeyCode.ButtonA and canVault then
		RunService.Heartbeat:Wait()
		detectLedge()
	end
end)

UserInputService.InputEnded:Connect(function(input, gp)
	if input.KeyCode == Enum.KeyCode.W then keysDown.W = false end
	if input.KeyCode == Enum.KeyCode.A then keysDown.A = false end
	if input.KeyCode == Enum.KeyCode.S then keysDown.S = false end
	if input.KeyCode == Enum.KeyCode.D then keysDown.D = false end
end)

-- Mobile: Jump button tries to grab; climb still requires W (you can add a mobile climb button if needed)
if UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled and not UserInputService.MouseEnabled and not UserInputService.GamepadEnabled and not GuiService:IsTenFootInterface() then
	task.spawn(function()
		local jumpButton = player.PlayerGui:WaitForChild("TouchGui"):WaitForChild("TouchControlFrame"):WaitForChild("JumpButton")
		jumpButton.Activated:Connect(function()
			if canVault then
				RunService.Heartbeat:Wait()
				detectLedge()
			end
		end)
	end)
end

-- Character (re)bind

local function bindCharacter(char: Model)
	character = char
	humanoid  = char:WaitForChild("Humanoid")
	rootPart  = char:WaitForChild("HumanoidRootPart")
	head      = char:WaitForChild("Head")

	-- raycast ignores the current character
	raycastParams.FilterDescendantsInstances = { character }

	-- sounds (once)
	if not grabSounds then
		grabSounds = script:WaitForChild("Sounds"):GetChildren()
	end

	-- load anims on current humanoid
	grabAnim      = humanoid:LoadAnimation(script:WaitForChild("Grab"))
	grabRightAnim = humanoid:LoadAnimation(script:WaitForChild("GrabRight"))
	grabLeftAnim  = humanoid:LoadAnimation(script:WaitForChild("GrabLeft"))
	climbUpAnim   = humanoid:LoadAnimation(script:WaitForChild("ClimbUp"))

	resetVaultState()
	keysDown = {W=false, A=false, S=false, D=false}
end

player.CharacterAdded:Connect(bindCharacter)
if player.Character then bindCharacter(player.Character) end
