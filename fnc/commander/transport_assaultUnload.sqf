// transport_assaultUnload.sqf
// Fired by setWaypointScript on a troop-transport's UNLOAD/GETOUT waypoint (AI assault waves,
// counter-attack transports, and player-hunt trucks). It simply hands the truck to the unified,
// idempotent dismount routine (fn_unloadTransport) with the DRIVER kept seated - he keeps the
// truck and drives it away. Everything else (stop-first, eject, relock cargo, combat re-enable)
// lives in that one routine, so the arrival poller and this waypoint script can never unload the
// same truck twice.
//
// _this = [groupOrLeader, waypointPos, targetObject] per the waypointScript contract.
params ["_leader", "_wpPos", "_target"];
private _grp = if (typeName _leader == "GROUP") then { _leader } else { group _leader };
if (isNull _grp || { count units _grp == 0 }) exitWith {};
// The leader may be the driver (driver-group attachment) or a rider (passenger-group attachment).
// Fall back to whichever vehicle any living unit of the group is riding.
private _veh = vehicle (leader _grp);
if (isNull _veh) then {
    {
        if (!isNull _x && { alive _x } && { vehicle _x != _x }) exitWith { _veh = vehicle _x; };
    } forEach units _grp;
};
if (isNull _veh) exitWith {};
[_veh, [driver _veh]] call MISSION_CORE_fnc_unloadTransport;
diag_log format ["DYNOPS TRANSPORT UNLOAD: %1 unloaded via waypoint script (drv kept)", groupId _grp];
