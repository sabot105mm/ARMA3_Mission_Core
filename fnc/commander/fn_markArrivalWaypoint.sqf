// Tag a committed group's ADVANCE waypoint as its ARRIVAL waypoint. The ring is arrivedRadiusFactor
// (1.5) x the contested marker's larger half-axis, measured around the advance point; crossing it
// fires fnc\commander\fn_arrivalTasking.sqf, which hands the group its arrival duty in one shot
// (armor -> SAD; foot -> local hunt / SAD / quadrant). The marker name is stamped on the GROUP
// (waypoint-local variables do not survive re-tasks) so the waypoint script can resolve it.
MISSION_CORE_fnc_markArrivalWaypoint = {
    params ["_grp", "_wp", "_markerName"];
    // A waypoint is an ARRAY ([group, index]) in SQF, NOT an object type - `isNull _wp` raises
    // "Type Array, expected Object,...". Guard on arity instead, after the isNull-legal checks.
    if (isNull _grp || { _markerName == "" }) exitWith {};
    if (!(_wp isEqualType [])) exitWith {};
    if ((count _wp) < 2) exitWith {};
    private _rad = 250;
    if (!isNil "MISSION_CORE_CACHED_POSITIONS") then {
        private _i = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _markerName };
        if (_i >= 0) then {
            private _sz = (MISSION_CORE_CACHED_POSITIONS select _i) select 8;
            if (count _sz > 1) then { _rad = (((_sz select 0) max 1) max ((_sz select 1) max 1)); };
        };
    };
    _grp setVariable ["MISSION_CORE_ARRIVAL_MARKER", _markerName];
    _grp setVariable ["MISSION_CORE_ARRIVAL_DONE", false];
    _wp setWaypointCompletionRadius (_rad * (["arrivedRadiusFactor", 1.5] call MISSION_CORE_fnc_tune));
    _wp setWaypointScript "fnc\commander\fn_arrivalTasking.sqf";
};
