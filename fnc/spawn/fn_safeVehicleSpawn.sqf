// ONE-STOP SAFE VEHICLE SPAWN -------------------------------------------------------------
// EVERY vehicle-creating path funnels its createVehicle through this single helper so that,
// RIGHT BEFORE the spawn, all of the following happen in one call:
//   1. wrecked vehicles inside the immediate landing footprint are DELETED - a fresh vehicle
//      must never materialize on / beside a burned-out hull from an earlier fight,
//   2. the spot is verified clear of ANY land vehicle - CREWED OR EMPTY, DEAD OR ALIVE (a burned
//      hull counts) - plus dry-ground, no-flagged-spawn-kill and no-hard-geometry checks; when
//      blocked and re-roll is allowed, a clean spot is re-rolled nearby via safeVehicleSpawnPos /
//      findVehiclePos, and if NO clean spot exists the spawn is REFUSED (returns objNull) so the
//      caller can wait and retry - it is never force-spawned onto an occupied spot,
//   3. the world's accumulated dead bodies/wrecks are purged (permanent vehicle-spawn rule -
//      liftSpawn, which every createVehicle here routes through, runs the global sweep).
// then the vehicle is created at a lifted ground position and aligned along the road.
//   [_class, _pos, _reRoll, _heading] call MISSION_CORE_fnc_safeVehicleSpawn;
//   _reRoll  (default true)  = re-roll a clean spot nearby when _pos fails the safe check;
//                              pass false to pin the exact spot (player-requested spawns).
//   _heading (default 0)     = 0 faces the vehicle along the road under it; any other compass
//                              bearing applies that exact heading.
//   _watchHealth (def true)  = arm the fast spawn-health probe (fn_checkSpawnHealth) which rebuilds
//                              a hull that is already dead 0.75s after creation. Pass false only
//                              for a rebuild-of-a-rebuild so the probe cannot recurse.
// Returns the created vehicle, or objNull when arguments are invalid OR no clean spot could be
// found (the caller should then wait and retry - never assume a vehicle exists).
MISSION_CORE_fnc_safeVehicleSpawn = {
    params ["_cls", "_pos", ["_reRoll", true], ["_heading", 0], ["_watchHealth", true]];
    if (isNil "_cls" || { typeName _cls != "STRING" } || { _cls == "" }) exitWith { objNull };
    if (isNil "_pos" || { !(_pos isEqualType []) } || { count _pos < 2 }) exitWith { objNull };
    // (1) Right-before-spawn wreck sweep inside the landing footprint.
    [_pos, 45] call MISSION_CORE_fnc_clearNearbyWrecks;
    // (2) Living-vehicle (crewed OR empty) + dry + geometry + spawn-kill verification.
    private _vehPos = _pos;
    if (count _vehPos == 2) then {
        _vehPos = [_vehPos] call MISSION_CORE_fnc_ensureLandPos;
        if (count _vehPos == 2) then { _vehPos pushBack 0; };
    };
    if (!([_vehPos] call MISSION_CORE_fnc_isSafeVehicleSpawnPos)) then {
        if (_reRoll) then {
            // ONE bounded re-roll inside the marker box. findVehiclePos floors the box and never
            // searches past it, so this can no longer chase a clear spot kilometres out of town
            // (the old escalating 200m -> 400m boxes did exactly that). If it still fails the
            // spawn is REFUSED below and the caller queues.
            private _retry = [_pos, _pos, [200, 200]] call MISSION_CORE_fnc_safeVehicleSpawnPos;
            if (count _retry >= 2 && { [_retry] call MISSION_CORE_fnc_isSafeVehicleSpawnPos }) then { _vehPos = _retry; };
        };
    };
    // NO force-spawn fallback. If the spot (and every re-roll) is still occupied, refuse: return
    // objNull so the caller WAITS and retries, rather than materialising the vehicle on top of
    // another. The old behaviour dropped it on the blocked spot as a "last resort" - that is what
    // produced stacked armor.
    if (!([_vehPos] call MISSION_CORE_fnc_isSafeVehicleSpawnPos)) exitWith { objNull };
    // (3) Global dead-body purge runs inside liftSpawn on the way to createVehicle.
    private _veh = createVehicle [_cls, [_vehPos] call MISSION_CORE_fnc_liftSpawn, [], 5, "CAN_COLLIDE"];
    if (isNull _veh) exitWith { objNull };
    // Timestamp the spot we just filled so the safe-spawn list holds it out of rotation for the
    // temp-ban window (it re-enters automatically after 30s).
    [_vehPos] call MISSION_CORE_fnc_markSafeSpotUsed;
    if (_heading == 0) then { [_veh] call MISSION_CORE_fnc_alignVehicleToRoad; } else { _veh setDir _heading; };
    // CREW GET-OUT watcher. Attached here because this is the single funnel every ground vehicle
    // is created through (depot stock, materialized convoys, garrison rebuilds, HQ deploys, foot
    // transports, supply convoys, defense vehicles). It REPLACES the previous Dammaged-based
    // abandoned-wreck reaper: GetOut fires on the actual trigger - the crew leaving the vehicle -
    // rather than on damage plus a ten-minute wait, and it can tell a genuinely shot-up hull from
    // one that is merely stuck or flipped and worth recovering.
    if (!isNil "MISSION_CORE_fnc_attachGetOut") then { [_veh] call MISSION_CORE_fnc_attachGetOut; };
    // CLEANUP TAG + FAST HEALTH PROBE. Tag so a killed hull is queued for the dead-cleanup sweep,
    // then arm the 0.75s check that rebuilds a hull which was dead on arrival (no unsafe-marking).
    [_veh] call MISSION_CORE_fnc_tagSpawned;
    if (_watchHealth && { !isNil "MISSION_CORE_fnc_checkSpawnHealth" }) then { [_veh] call MISSION_CORE_fnc_checkSpawnHealth; };
    _veh
};
