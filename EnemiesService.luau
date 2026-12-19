local Main = {}
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HTTPService = game:GetService("HttpService")

local ServerServices = script.Parent.Parent.ServerServices

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Utilities = Shared:WaitForChild("Utilities")

local NetworkService = require(ServerServices:WaitForChild("NetworkService"))
local SharedUtilities = require(Utilities:WaitForChild("SharedUtilities"))
local BaseHealthService = require(script.Parent:WaitForChild("BaseHealthService"))

local EnemyEnums = SharedUtilities.GetEnemyEnums()

type EnemyData = {
    EnemyType: string,
    Waypoint: number,
    Effect: string,
    State: string,
    Health: number,
    Speed: number,
    SpawnTime: number,
    Reward: number
}

local SavedEnemies = {} :: {[string]: EnemyData}
local AliveCount = 0

-- Exact same path as the clients position
local PathPositions = {} :: {Vector3}
local Cumulative = {} :: {number} 
local TotalLength = 0
local PathReady = false

local function BuildPath() : ()
    if PathReady then return end

    local MapModel = SharedUtilities.GetMapModel()
    assert(MapModel, "Map model not found in workspace for map: " .. SharedUtilities.GetMapName())

    local WaypointsFolder = MapModel:WaitForChild("Waypoints", 7)
    assert(WaypointsFolder, "Waypoints folder not found in map: " .. SharedUtilities.GetMapName())

    local MapConfiguration = require(SharedUtilities.GetMapConfiguration() :: ModuleScript)
    local Offset = Vector3.new(0, MapConfiguration.PATH_Y_OFFSET, 0)

    table.clear(PathPositions)
    table.clear(Cumulative)

    local Index = 1
    while true do
        local Waypoint = WaypointsFolder:FindFirstChild(tostring(Index))
        if not Waypoint then break end

        PathPositions[Index] = (Waypoint :: BasePart).Position + Offset
        Cumulative[Index] = if Index == 1 then 0 else Cumulative[Index - 1] + (PathPositions[Index] - PathPositions[Index - 1]).Magnitude

        Index += 1
    end

    TotalLength = Cumulative[#Cumulative] or 0
    PathReady = true
end

-- Where a point `Distance` studs along the path is. nil once past the end.
local function SamplePath(Distance: number) : Vector3?
    local Count = #PathPositions
    if Count < 2 or Distance >= TotalLength then return nil end

    Distance = math.max(Distance, 0)

    -- binary search for the last waypoint that is at or before Distance
    local Low, High = 1, Count - 1
    while Low < High do
        local Mid = (Low + High + 1) // 2
        if Cumulative[Mid] <= Distance then
            Low = Mid
        else
            High = Mid - 1
        end
    end

    local SegmentLength = Cumulative[Low + 1] - Cumulative[Low]
    local Alpha = if SegmentLength > 0 then (Distance - Cumulative[Low]) / SegmentLength else 0

    return PathPositions[Low]:Lerp(PathPositions[Low + 1], Alpha)
end

function Main.GetEnemies() : {[string]: EnemyData}
    return SavedEnemies
end

function Main.GetAliveCount() : number
    return AliveCount
end

function Main.GetEnemyDistance(Enemy: EnemyData, Now: number) : number
    return (Now - Enemy.SpawnTime) * Enemy.Speed
end

function Main.GetEnemyPosition(Enemy: EnemyData, Now: number) : Vector3?
    return SamplePath(Main.GetEnemyDistance(Enemy, Now))
end

function Main.RemoveEnemy(Identifier: string) : ()
    if not SavedEnemies[Identifier] then return end

    SavedEnemies[Identifier] = nil
    AliveCount -= 1
end

-- Returns whether the enemy died and the reward for killing it.
function Main.DamageEnemy(Identifier: string, Damage: number) : (boolean, number)
    local Enemy = SavedEnemies[Identifier]
    if not Enemy then return false, 0 end

    Enemy.Health -= Damage
    if Enemy.Health > 0 then return false, 0 end

    Main.RemoveEnemy(Identifier)
    return true, Enemy.Reward
end

function Main.SpawnEnemy(
    EnemyType: string,
    EnemySpeed: number,
    EnemyPosition: CFrame,
    EnemyHealth: number,
    EnemyState: string?,
    EnemyEffect: string?,
    EnemyWaypoint: (string | number)?,
    ScheduledSpawnTime: number? 
) : string?
    BuildPath()

    local WaypointIndex = tonumber(EnemyWaypoint) or 1

    local MapModel = SharedUtilities.GetMapModel()
    if not MapModel then
        assert(false, "Map model not found in workspace for map: " .. SharedUtilities.GetMapName())
        return nil
    end

    local WaypointsFolder = MapModel:WaitForChild("Waypoints", 7)
    if not WaypointsFolder then
        assert(false, "Waypoints folder not found in map: " .. SharedUtilities.GetMapName())
        return nil
    end

    local FinalCFrame = EnemyPosition
    if EnemyPosition == CFrame.new(0, 0, 0) then
        local Waypoint = WaypointsFolder:FindFirstChild(tostring(WaypointIndex))
        if not Waypoint then
            assert(false, "Waypoint " .. WaypointIndex .. " not found in map: " .. SharedUtilities.GetMapName())
            return nil
        end

        FinalCFrame = (Waypoint :: BasePart).CFrame
    end

    local EnemyConfigurationModule = SharedUtilities.GetEnemyConfiguration(EnemyType)
    local EnemyConfiguration = if EnemyConfigurationModule then require(EnemyConfigurationModule) else {}

    local Identifier = HTTPService:GenerateGUID(false)
    local FinalState = EnemyState or EnemyEnums.EnemyStates.Moving
    local FinalEffect = EnemyEffect or EnemyEnums.EnemyEffects.None
    local SpawnTime = ScheduledSpawnTime or workspace:GetServerTimeNow()

    SavedEnemies[Identifier] = {
        EnemyType = EnemyType,
        Waypoint = WaypointIndex,
        Effect = FinalEffect,
        State = FinalState,
        Health = EnemyHealth
        Speed = EnemySpeed,
        SpawnTime = SpawnTime
        Reward = EnemyConfiguration.REWARD or 0,
    }

    AliveCount += 1

    NetworkService.EnemySpawn.FireAll({
        Identifier = Identifier,
        SpawnTime = SpawnTime,
        EnemyType = EnemyType,
        EnemySpeed = EnemySpeed,
        EnemyPosition = FinalCFrame,
        EnemyState = FinalState,
        EnemyEffect = FinalEffect,
        EnemyWaypoint = WaypointIndex,
        EnemyHealth = EnemyHealth
    })

    local TimeUntilArrival = TotalLength / EnemySpeed - (workspace:GetServerTimeNow() - SpawnTime)
    task.delay(math.max(TimeUntilArrival, 0), function()
        local Enemy = SavedEnemies[Identifier]
        if not Enemy then return end -- it was probably killed on the way

        Main.RemoveEnemy(Identifier)
        BaseHealthService.Damage(Enemy.Health)
    end)

    return Identifier
end

return Main
