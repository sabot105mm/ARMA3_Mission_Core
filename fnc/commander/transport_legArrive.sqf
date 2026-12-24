// transport_legArrive.sqf
// Fired by setWaypointScript on the first patrol waypoint laid by fn_restartPatrol for a
// LEG-SPAWNED squad (MISSION_CORE_LEG_SPAWNED): the squad has walked back to its anchor marker
// and is despawned on arrival instead of settling into a patrol cycle there.
//
// _this = [groupLeader, waypointPos, targetObject]
// The first element may be the GROUP or its leader, per the engine waypointScript contract.
params ["_leader", "_wpPos", "_target"];

private _grp = if (typeName _leader == "GROUP") then { _leader } else { group _leader };
if (isNull _grp || { { !isNull _x && { alive _x } } count units _grp == 0 }) exitWith {};

diag_log format ["LEG RETURN: %1 reached home %2 - despawning", groupId _grp, _wpPos];
[_grp] call MISSION_CORE_fnc_deleteGroupCompletely;
