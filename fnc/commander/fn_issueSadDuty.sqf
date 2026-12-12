// Put a committed group on SAD duty for a contested marker. It seeks-and-destroys the closest enemy
// its leader can ACTUALLY see right now (_tgt from fn_nearestVisibleTarget); with nothing visible it
// anchors on the marker centre so it still presses the objective. This is the ACTION only: the task
// authority (fn_assignFootTask) has ALREADY claimed the duty and owns the expiry - after
// retaskTimeoutMinutes it renews the lock while the squad is in contact and releases it (back to
// patrol) once nobody is close. There is no per-duty monitor any more - fn_taskAuthorityLoop is the
// single releaser.
MISSION_CORE_fnc_issueSadDuty = {
    params ["_grp", "_markerName", "_pos", ["_tgt", objNull]];
    if (isNull _grp || { _markerName == "" }) exitWith {};
    private _ldr = leader _grp;
    if (isNull _ldr) exitWith {};
    private _anchor = if (!isNull _tgt) then { getPos _tgt } else { _pos };
    _grp setVariable ["MISSION_CORE_ORDER", "sad"];
    _grp setVariable ["MISSION_CORE_DISPATCH_MARKER", _markerName];
    _grp setVariable ["MISSION_CORE_ATTACK_TARGET", _anchor];
    _grp setVariable ["MISSION_CORE_IDLE", false];
    _grp setVariable ["MISSION_CORE_PATROLLING", false];
    // The task authority has ALREADY claimed this SAD duty before calling us; this is the action.
    [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
    private _wp = _grp addWaypoint [_anchor, 50];
    _wp setWaypointType "SAD";
    _wp setWaypointSpeed "FULL";
    _wp setWaypointBehaviour "COMBAT";
    _grp setCurrentWaypoint _wp;
    _grp setBehaviour "COMBAT";
    _grp setCombatMode "RED";
    diag_log format ["AI COMMANDER: %1 on SAD duty for %2 (anchor %3, seeing %4)", groupId _grp, _markerName, _anchor, if (isNull _tgt) then { "nothing" } else { typeOf _tgt }];
};
