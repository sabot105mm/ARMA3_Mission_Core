// Put a committed group on SAD duty for a contested marker. It seeks-and-destroys the closest enemy
// its leader can ACTUALLY see right now (_tgt from fn_nearestVisibleTarget); with nothing visible it
// anchors on the marker centre so it still presses the objective. Stamps ORDER "sad" and arms a
// one-shot expiry (arrivalDutyMinutes) that releases the order so a later battle can re-task the
// squad cleanly.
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
    private _token = time;
    _grp setVariable ["MISSION_CORE_SAD_TOKEN", _token];
    [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
    private _wp = _grp addWaypoint [_anchor, 50];
    _wp setWaypointType "SAD";
    _wp setWaypointSpeed "FULL";
    _wp setWaypointBehaviour "COMBAT";
    _grp setCurrentWaypoint _wp;
    _grp setBehaviour "COMBAT";
    _grp setCombatMode "RED";
    // One-shot expiry. token-guarded so a newer SAD duty on the same group is never cleared by an
    // older monitor. On expiry the order is released so the commander may re-task for a new fight.
    [_grp, _markerName, _token] spawn {
        params ["_g", "_m", "_tok"];
        sleep (((["arrivalDutyMinutes", 10] call MISSION_CORE_fnc_tune) * 60) max 30);
        if (isNull _g) exitWith {};
        if ((_g getVariable ["MISSION_CORE_SAD_TOKEN", -1]) != _tok) exitWith {};
        _g setVariable ["MISSION_CORE_ORDER", ""];
        _g setVariable ["MISSION_CORE_DISPATCH_MARKER", ""];
        _g setVariable ["MISSION_CORE_ARRIVAL_DONE", false];
    };
    diag_log format ["AI COMMANDER: %1 on SAD duty for %2 (anchor %3, seeing %4)", groupId _grp, _markerName, _anchor, if (isNull _tgt) then { "nothing" } else { typeOf _tgt }];
};
