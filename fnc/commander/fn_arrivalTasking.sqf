// fn_arrivalTasking.sqf
// Fired by setWaypointScript on a committed group's ADVANCE waypoint, attached by
// fn_markArrivalWaypoint. Runs once when the group CROSSES the arrival ring (arrivedRadiusFactor x
// the contested marker's larger half-axis) and hands the group its arrival task through the ONE
// task decision, MISSION_CORE_fnc_assignFootTask.
//
// _this = [groupOrLeader, waypointPos, targetObject] per the engine waypointScript contract.
params ["_leader", "_wpPos", "_target"];
private _grp = if (typeName _leader == "GROUP") then { _leader } else { group _leader };
if (isNull _grp) exitWith {};
private _mkr = _grp getVariable ["MISSION_CORE_ARRIVAL_MARKER", ""];
if (_mkr == "") exitWith {};
[_grp, _mkr] call MISSION_CORE_fnc_assignFootTask;
