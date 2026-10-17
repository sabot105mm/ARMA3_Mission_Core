// ============================================================================
// SPAWN HEALTH PROBE (vehicles)
// ----------------------------------------------------------------------------
// A vehicle that spawns clipped into geometry / on a bad spot can be dead or a
// wreck within the first frame, before any player or AI has even seen it. This
// probe checks ONE time, a fraction of a second after creation (0.75s), that the
// hull is still alive; if it is not (and nothing hostile was close enough to have
// shot it), the hull is rebuilt at a clear spot and re-crewed.
//
// Deliberately does NOT call markUnsafeVehicleSpawn - the unsafe-spot system is
// its own thing (fn_guardSpawnKill still owns that 15s window). This is only the
// fast first-line catch so a bad spawn is recovered immediately instead of
// sitting as a wreck for 15 seconds.
//
// fn_checkSpawnHealth arms the watcher and returns the vehicle unchanged so it can
// wrap inline from the safeVehicleSpawn funnel; fn_rebuildUnhealthyVehicle does the
// work in function scope (no nested exitWith).
// ============================================================================
MISSION_CORE_fnc_checkSpawnHealth = {
    params ["_veh", ["_delay", 0.75]];
    if (isNull _veh) exitWith { _veh };
    [_veh, _delay] spawn {
        params ["_veh", "_delay"];
        sleep _delay;
        if (isNull _veh) exitWith {};
        if (alive _veh) exitWith {};   // spawned healthy - the normal case
        [_veh] call MISSION_CORE_fnc_rebuildUnhealthyVehicle;
    };
    _veh
};

MISSION_CORE_fnc_rebuildUnhealthyVehicle = {
    params ["_veh"];
    if (isNull _veh) exitWith {};
    if (alive _veh) exitWith {};
    private _spawnPos = getPos _veh;
    private _vehClass = typeOf _veh;
    private _side = side _veh;
    private _crewNow = crew _veh;
    private _grp = grpNull;
    if (count _crewNow > 0) then { _grp = group (_crewNow select 0); };
    // Only a genuine spawn-kill is rebuilt: if something hostile is already within 300m the hull
    // was shot the instant it appeared, which is a combat loss, not a bad spawn.
    private _enemyNear = false;
    if (_side != sideUnknown) then {
        _enemyNear = ({ side _x != _side && { alive _x } && { _x distance _veh < 300 } } count allUnits) > 0;
    };
    if (_enemyNear) exitWith {
        diag_log format ["SPAWN HEALTH: %1 dead on spawn but enemy near - combat loss, not rebuilt", _vehClass];
    };
    diag_log format ["SPAWN HEALTH: %1 spawned unhealthy at %2 - rebuilding at a clear spot", _vehClass, mapGridPosition _spawnPos];
    // Surviving crew (a hull can die without killing everyone aboard) before the wreck goes.
    private _survivors = _crewNow select { alive _x };
    private _hadCrew = count _crewNow > 0;
    deleteVehicle _veh;
    // Lax finder (_lax = true) so a dense/wrecked area still yields a best-effort spot instead of
    // nothing; ensureLandPos is the dry-ground backstop.
    private _newPos = [_spawnPos, [100, 100], 10, 0, true] call MISSION_CORE_fnc_findVehiclePos;
    if (count _newPos < 2) then { _newPos = [_spawnPos] call MISSION_CORE_fnc_ensureLandPos; };
    if (count _newPos == 2) then { _newPos pushBack 0; };
    // _reRoll false (keep the chosen spot) + no nested health watch on the rebuild.
    private _newVeh = [_vehClass, _newPos, false, 0, false] call MISSION_CORE_fnc_safeVehicleSpawn;
    if (isNull _newVeh) exitWith {
        diag_log format ["SPAWN HEALTH: %1 rebuild found no safe spot - not rebuilt (waiting)", _vehClass];
    };
    if (!isNull _grp) then { _grp addVehicle _newVeh; };
    // Only re-crew a hull that was crewed to begin with; empty stock/delivery hulls stay empty.
    if (_hadCrew) then {
        private _crewClass = if (_side == WEST) then { "B_crew_F" } else { "O_crew_F" };
        private _pool = +_survivors;
        if (!isNull _grp) then {
            for "_c" from 1 to 3 do {
                private _u = _grp createUnit [_crewClass, _newPos, [], 0, "NONE"];
                [_u] call MISSION_CORE_fnc_tagSpawned;
                _pool pushBack _u;
            };
        };
        private _i = 0;
        if (isNull (driver _newVeh) && { count _pool > _i }) then { (_pool select _i) moveInDriver _newVeh; _i = _i + 1; };
        if (isNull (gunner _newVeh) && { count _pool > _i }) then { (_pool select _i) moveInGunner _newVeh; _i = _i + 1; };
        if (isNull (commander _newVeh) && { count _pool > _i }) then { (_pool select _i) moveInCommander _newVeh; _i = _i + 1; };
    };
    diag_log format ["SPAWN HEALTH: %1 rebuilt at %2", _vehClass, mapGridPosition _newPos];
};
