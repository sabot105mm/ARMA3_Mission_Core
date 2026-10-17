// transport_unload.sqf
// Fired by setWaypointScript when a recruited (or assault-wave) transport reaches its UNLOAD
// waypoint. The WHOLE squad dismounts - driver included - so the truck is handed to the unified,
// idempotent dismount routine (fn_unloadTransport) with nothing kept. It waits for the dismount to
// finish, then hands the squad over to its saved assault waypoint chain.
//
// _this = [groupOrLeader, waypointPos, targetObject] per the waypointScript contract.
params ["_leader", "_wpPos", "_target"];
private _grp = group _leader;
if (isNull _grp || { count units _grp == 0 }) exitWith {};
private _veh = vehicle _leader;
if (isNull _veh) exitWith {};

// One idempotent dismount - whole squad, driver included - then wait for it to finish before
// restoring the assault waypoints (the squad must be on the ground first).
private _h = [_veh, []] call MISSION_CORE_fnc_unloadTransport;
waitUntil { sleep 1; scriptDone _h };

// Hand the squad over to their saved assault waypoint chain (sets group-level speed / ROE /
// behaviour from the first waypoint's saved state).
private _wps = _grp getVariable ["MISSION_CORE_TRANSPORT_WPS", []];
private _targetPos = _grp getVariable ["MISSION_CORE_TRANSPORT_TARGET", _wpPos];
[netId _grp, _wps, _targetPos] call MISSION_CORE_fnc_applyAssaultWaypointsNet;

diag_log format ["DYNOPS TRANSPORT: %1 squad dismounted at UNLOAD waypoint", groupId _grp];
