// Scoped dead-vehicle scan: delete wrecked vehicles ONLY inside the given safe spawn footprint
// (center + radius) so a fresh vehicle never materializes on a burned-out hull from an earlier
// fight. Never deletes dead vehicles elsewhere on the map. Shared by every vehicle spawn path
// (findVehiclePos, tank depot parks, armor reinforcement fallbacks, HQ forces, recruit parking).
// Pass [_center, _radius] to scope the sweep, or [] for a single-position sweep (80m).
// NOTE: this stays an `allDead` proximity scan on purpose - it answers "is THIS specific footprint
// clear right now", which a death-time tag list cannot answer for a spot a kill never registered.
MISSION_CORE_fnc_clearNearbyWrecks = {
    params ["_center", "_radius"];
    if (isNil "_radius") then { _radius = 80; };
    if (count _center < 2) exitWith {};
    {
        // allDead holds both wrecked vehicles and dead soldiers; filter to vehicles only.
        // "LandVehicle" is the umbrella for Car/Tank/Motorcycle (all the classes that spawn in a
        // ground footprint); CAManBase soldiers are NOT included.
        if (_x isKindOf "LandVehicle") then {
            private _dist = (getPosATL _x) distance2D _center;
            if (_dist <= _radius) then {
                deleteVehicle _x;
            };
        };
    } forEach allDead;
};

// Spawned-dead drain at vehicle-spawn time: the shared vehicle-spawn choke point (fn_liftSpawn)
// runs this the MOMENT any vehicle spawns, so a fresh vehicle never materialises over a
// just-killed wreck/corpse. It drains ONLY the mission-spawned kill registry
// (MISSION_CORE_SPAWNED_DEAD, filled by the single server EntityKilled handler) - it no longer
// sweeps the literal `allDead` list, which was the expensive area/whole-world scan. The periodic
// fn_deadCleanupLoop does the same drain on its own cadence; this is the opportunistic extra so
// the spot handed to createVehicle is clean right now.
MISSION_CORE_fnc_purgeDeadBodies = {
    params ["_spawnPos"];
    if (isNil "MISSION_CORE_SPAWNED_DEAD" || { count MISSION_CORE_SPAWNED_DEAD == 0 }) exitWith {};
    private _list = MISSION_CORE_SPAWNED_DEAD;
    MISSION_CORE_SPAWNED_DEAD = [];
    private _n = 0;
    {
        if ((typename _x) != "OBJECT") then { continue; };
        if (isNull _x) then { continue; };
        if (alive _x && { !(_x getVariable ["MISSION_CORE_CONDEMNED", false]) }) then { continue; };
        deleteVehicle _x;
        _n = _n + 1;
    } forEach _list;
    if (_n > 0) then { diag_log format ["PURGE DEAD: reaped %1 spawned dead on vehicle spawn at %2", _n, _spawnPos]; };
};