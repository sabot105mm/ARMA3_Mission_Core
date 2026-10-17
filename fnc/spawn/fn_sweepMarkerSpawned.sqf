// ============================================================================
// MARKER SPAWNED-DEAD FALLBACK SWEEP
// ----------------------------------------------------------------------------
// The routine cleanup is the tagged kill registry (MISSION_CORE_SPAWNED_DEAD,
// reaped by fn_deadCleanupLoop). This is the FALLBACK: when a marker leaves the
// battle because the player moved away (or the marker "gave up" - its
// reinforcement pool was exhausted), the area behind the player is swept for any
// mission-spawned men or vehicles that are dead, and they are deleted.
//
// It iterates the live lists (allUnits + vehicles) filtered by the
// MISSION_CORE_MISSION_SPAWNED tag, NOT the world `allDead` list, and only within
// a radius of the abandoned marker - so the cost is bounded and it only ever
// touches things this mission created. It exists to catch stragglers the
// death-time registry could not see (an object deleted without a Killed, a hull
// whose tag was set after the kill, a corpse from a group despawned mid-route).
//
// Called from fn_proximitySpawner when the despawn threshold is crossed.
// ============================================================================
MISSION_CORE_fnc_sweepMarkerSpawned = {
    params ["_locName", "_locPos", ["_radius", 2500]];
    if (isNil "_locPos" || { count _locPos < 2 }) exitWith { 0 };
    private _r = _radius max 200;
    private _dead = [];
    {
        if ((typename _x) != "OBJECT") then { continue; };
        if (isNull _x) then { continue; };
        if (!([_x] call MISSION_CORE_fnc_isMissionSpawned)) then { continue; };
        // Only truly-dead things are reaped; `alive` is true for living OR unconscious. A condemned
        // hull is alive-but-queued for removal (fn_condemnVehicle), so honour the tag and reap it too.
        if (alive _x && { !(_x getVariable ["MISSION_CORE_CONDEMNED", false]) }) then { continue; };
        if ((getPosATL _x) distance2D _locPos > _r) then { continue; };
        _dead pushBack _x;
    } forEach (allUnits + vehicles);
    private _n = 0;
    {
        private _grp = group _x;
        deleteVehicle _x;
        _n = _n + 1;
        if (!isNull _grp && { count units _grp == 0 }) then {
            if (!isNil "MISSION_CORE_SPAWNED_GROUPS") then { MISSION_CORE_SPAWNED_GROUPS = MISSION_CORE_SPAWNED_GROUPS - [_grp]; };
            deleteGroup _grp;
        };
    } forEach _dead;
    if (_n > 0) then { diag_log format ["DEAD CLEANUP: fallback-swept %1 spawned dead near %2", _n, _locName]; };
    _n
};
