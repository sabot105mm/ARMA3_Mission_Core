// ============================================================================
// SPAWN CLEANUP TAGGING
// ----------------------------------------------------------------------------
// Every object the mission creates at runtime (AI men AND vehicles) is stamped
// with MISSION_CORE_MISSION_SPAWNED. The single server-side EntityKilled handler
// (fn_init.sqf) then pushes the few that DIE into MISSION_CORE_SPAWNED_DEAD, and
// the periodic cleanup loop (fn_deadCleanupLoop.sqf) reaps exactly those instead
// of scanning the whole `allDead` list on every vehicle spawn.
//
// This is a TAG ONLY, not an event handler. No per-object Killed EH is attached:
// the one mission-level EntityKilled handler does the bookkeeping for men and
// wrecks alike, so a hundred squads cost one handler rather than a hundred.
//
// Accepts an object, an array of objects, or a group (expanded to its units),
// so call sites need not each know how to enumerate. Returns whatever it was
// handed, so it can wrap inline:  _u = [_u] call MISSION_CORE_fnc_tagSpawned;
// ============================================================================
MISSION_CORE_fnc_tagSpawned = {
    params [["_what", objNull]];
    private _tn = typename _what;
    if (_tn == "OBJECT") exitWith {
        if (!isNull _what) then { _what setVariable ["MISSION_CORE_MISSION_SPAWNED", true]; };
        _what
    };
    if (_tn == "ARRAY") exitWith {
        {
            if ((typename _x) == "OBJECT" && { !isNull _x }) then {
                _x setVariable ["MISSION_CORE_MISSION_SPAWNED", true];
            };
        } forEach _what;
        _what
    };
    if (_tn == "GROUP") exitWith {
        {
            if (!isNull _x) then { _x setVariable ["MISSION_CORE_MISSION_SPAWNED", true]; };
        } forEach (units _what);
        _what
    };
    _what
};
