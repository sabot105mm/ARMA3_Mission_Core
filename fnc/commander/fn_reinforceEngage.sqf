// =====================================================================
// REINFORCE / RETREAT ACTION - the ACTION tier of the reinforce, replenish
// and retreat domains.
//
// A released reinforcement / replenish squad and a retreating garrison both
// end in the same two things: a SAD move onto the marker, or a MOVE +
// despawn-script run to the nearest friendly marker. These helpers lay those
// waypoints and set the movement modes ONLY - the decision to reinforce,
// replenish or retreat (and the manpower / ORDER bookkeeping around it) stays
// in fn_queuedReinforce / fn_queuedReplenish / fn_replenishMarker /
// fn_retreatGarrison.
// =====================================================================

// SAD MOVE (action): clear the group's route and send it SAD onto _pos with
// the given completion radius, weapons hot. Used by the three reinforce /
// replenish releases (queuedReinforce radius 100, the two replenish paths 60).
MISSION_CORE_fnc_reinforceSADMove = {
    params ["_grp", "_pos", ["_radius", 60]];
    [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
    private _wp = _grp addWaypoint [_pos, _radius];
    _wp setWaypointType "SAD";
    _wp setWaypointSpeed "NORMAL";
    _wp setWaypointBehaviour "COMBAT";
    _grp setCurrentWaypoint _wp;
    _grp setCombatMode "RED";
};

// RETREAT MOVE (action): set a withdrawing squad to hold-fire AWARE WEDGE at
// FULL speed, stand the men up, clear the route and MOVE to _dest with the
// despawn-on-arrival script. The caller has already stamped the retreat order
// and deadline (fn_beginRetreat) and chosen _dest (fn_safeWaypointPos).
MISSION_CORE_fnc_retreatMoveGroup = {
    params ["_grp", "_dest"];
    _grp setCombatMode "GREEN";
    _grp setBehaviour "AWARE";
    _grp setFormation "WEDGE";
    _grp setSpeedMode "FULL";
    { _x setUnitPos "UP"; } forEach units _grp;
    [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
    private _wp = _grp addWaypoint [_dest, 100];
    _wp setWaypointType "MOVE";
    _wp setWaypointSpeed "FULL";
    _wp setWaypointBehaviour "AWARE";
    _wp setWaypointScript "fnc\commander\transport_retreatArrive.sqf";
    _grp setCurrentWaypoint _wp;
};
