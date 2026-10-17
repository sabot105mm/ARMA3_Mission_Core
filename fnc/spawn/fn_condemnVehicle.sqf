// ============================================================================
// CONDEMN A MISSION-SPAWNED HULL
// ----------------------------------------------------------------------------
// Marks a mission-spawned vehicle as beyond saving and hands it to the deferred
// deletion path: MISSION_CORE_CONDEMNED is stamped (so the dead-cleanup sweepers
// delete it even though it is still `alive`), and the hull is pushed into the
// shared kill registry MISSION_CORE_SPAWNED_DEAD. The registry is drained by
// fn_deadCleanupLoop / fn_purgeDeadBodies, and deleting a VEHICLE fires the
// mission EntityKilled handler, so the hull's loss is accounted exactly once,
// the same way a shot-up hull is. Nothing here re-implements any ledger.
//
// This exists for the case the crew-exit handler cannot see: a crew KILLED in
// its seats never fires GetOut, so the hull is left alive but empty on the map
// with nothing owning it. The abandoned-hull sweeper detects exactly that shape
// and condemns it.
//
// Reason is stored for the log only; it never affects behavior.
// ============================================================================
MISSION_CORE_fnc_condemnVehicle = {
    params [["_veh", objNull], ["_reason", "abandoned"]];
    if (isNull _veh) exitWith { false };
    if (!alive _veh) exitWith { false };
    if (_veh getVariable ["MISSION_CORE_CONDEMNED", false]) exitWith { false };
    _veh setVariable ["MISSION_CORE_CONDEMNED", true];
    _veh setVariable ["MISSION_CORE_CONDEMNED_REASON", _reason];
    if (isNil "MISSION_CORE_SPAWNED_DEAD") then { MISSION_CORE_SPAWNED_DEAD = []; };
    if !(_veh in MISSION_CORE_SPAWNED_DEAD) then { MISSION_CORE_SPAWNED_DEAD pushBack _veh; };
    diag_log format ["ABANDONED VEHICLE CLEANUP: condemned %1 at %2 (%3)", typeOf _veh, mapGridPosition (getPos _veh), _reason];
    true
};
