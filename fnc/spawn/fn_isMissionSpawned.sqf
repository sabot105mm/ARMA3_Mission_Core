// ============================================================================
// IS-MISSION-SPAWNED PREDICATE
// ----------------------------------------------------------------------------
// The cleanup system must reap ONLY things this mission created - never ambient
// map objects or civilian traffic. Two signals mark an object as ours:
//
//   1. The explicit cleanup tag MISSION_CORE_MISSION_SPAWNED (fn_tagSpawned). Set
//      on every vehicle/static that passes the safeVehicleSpawn funnel and on the
//      men of the fn_spawnGroup / BIS_fnc_spawnGroup squads.
//   2. Membership of the object's GROUP in MISSION_CORE_SPAWNED_GROUPS - the
//      mission's own registry of every AI squad it manages. This catches a raw
//      `createUnit` whose squad is registered but was never individually tagged,
//      so the many low-level spawn sites need no per-unit tag. When a group is
//      found registered its tag is stamped on the GROUP so later calls are O(1).
//
// Men inherit their group's tag; standalone hulls/statics carry their own.
// Returns a BOOL. Used by the kill registry (fn_init.sqf EntityKilled) and the
// fallback sweep (fn_sweepMarkerSpawned).
// ============================================================================
MISSION_CORE_fnc_isMissionSpawned = {
    params [["_obj", objNull]];
    if (isNull _obj) exitWith { false };
    if (_obj getVariable ["MISSION_CORE_MISSION_SPAWNED", false]) exitWith { true };
    private _g = group _obj;
    if (isNull _g) exitWith { false };
    if (_g getVariable ["MISSION_CORE_MISSION_SPAWNED", false]) exitWith { true };
    // Fall back to the mission's spawned-group registry. Cache a positive hit on the group so
    // subsequent kills of that squad are O(1) instead of an O(n) list scan.
    if (isNil "MISSION_CORE_SPAWNED_GROUPS") exitWith { false };
    private _isReg = _g in MISSION_CORE_SPAWNED_GROUPS;
    if (_isReg) then { _g setVariable ["MISSION_CORE_MISSION_SPAWNED", true]; };
    _isReg
};
