
// Commit every already-spawned group of the defending side that is within reach of a contested
// marker - IMMEDIATELY, the moment the battle starts. Standing patrols are never held back as if
// queued; each one fast-moves to the marker edge and then search-and-destroys the center. This is
// the same behavior as the HQ alert (all groups converge at once), routed through sendCounterAttack
// so foot squads ride trucks and vehicle crews keep fighting from their mounts.
MISSION_CORE_fnc_commitToBattle = {
    params ["_side", "_targetPos", "_targetSize", ["_radius", 4000]];
    private _sideVar = "";
    if (_side == WEST) then { _sideVar = "MISSION_CORE_BLUFOR"; } else { _sideVar = "MISSION_CORE_REDFOR"; };
    private _players = allPlayers select { alive _x };
    if (count _players == 0) exitWith { 0 };
    // Contested markers = the side's markers a player is actively attacking. A player can attack
    // several markers at once. Every eligible group is committed to a contested marker so that
    // far-out foot patrols board trucks and ride to the fight too - not just groups already
    // inside the contested area. Markers within 1500m of the group are preferred, and among the
    // preferred ones the marker closest to a player wins.
    // TWO SEPARATE QUESTIONS, TWO SEPARATE VARS.
    // (1) which markers are contested - MISSION_CORE_CONTESTED only, written solely by
    //     fn_isMarkerContested.
    private _cNames = if (isNil "MISSION_CORE_CONTESTED") then { [] } else { keys MISSION_CORE_CONTESTED };
    if (count _cNames == 0) exitWith { 0 };
    // (2) where those markers are - MISSION_CORE_CACHED_POSITIONS, for the closest-to-a-player pick.
    private _contested = [];
    if (!isNil "MISSION_CORE_CACHED_POSITIONS") then {
        {
            private _n = _x;
            private _i = MISSION_CORE_CACHED_POSITIONS findIf { (_x select 0) == _n };
            if (_i >= 0) then { _contested pushBack (MISSION_CORE_CACHED_POSITIONS select _i); };
        } forEach _cNames;
    };
    if (count _contested == 0) exitWith { 0 };
    private _bestGlobal = _contested select 0;
    private _globalPDist = 1e10;
    {
        private _mPos = _x select 1;
        private _pd = 1e10;
        { private _d = _x distance _mPos; if (_d < _pd) then { _pd = _d; }; } forEach _players;
        if (_pd < _globalPDist) then { _globalPDist = _pd; _bestGlobal = _x; };
    } forEach _contested;
    private _count = 0;
    private _footCount = 0;
    {
        private _grp = _x;
        if (!isNull _grp &&
            { count units _grp > 0 } &&
            { _grp getVariable [_sideVar, false] } &&
            { !(_grp getVariable ["MISSION_CORE_AA_DEFENSE", false]) } &&
            { !(_grp getVariable ["MISSION_CORE_DEFENSE_GROUP", false]) } &&
            { (_grp getVariable ["MISSION_CORE_ORDER", ""]) in ["", "defend", "engage", "attack", "counterattack", "reinforce"] }) then {
            // A squad the player-hunt director committed stays on its hunt - the commander never
            // yanks a hunting squad to a different contested marker mid-sweep.
            if ((_grp getVariable ["MISSION_CORE_HUNT_KEY", ""]) != "") then { continue; };
            // A squad STAGED but not yet released for a quadrant is owned by the quadrant loop -
            // committing it here would empty the staging queue and stall the quadrant response.
            if ([_grp] call MISSION_CORE_fnc_isQuadrantStaged) then { continue; };
            // A squad already RELEASED onto a quadrant patrol is owned by the quadrant loop too -
            // its sweep must never collapse onto the marker center (sendCounterAttack has the same
            // choke-point guard).
            if ((_grp getVariable ["MISSION_CORE_ORDER", ""]) == "engage" && { (_grp getVariable ["MISSION_CORE_QUAD_MARKER", ""]) != "" }) then { continue; };
            private _gPos = getPos leader _grp;
            // PERMANENT RULE: a group that spawned from a contested zone defends ITS OWN fight -
            // never march a zone's garrison to a DIFFERENT contested zone. If this group's origin
            // marker is itself a contested zone, that zone is its target.
            private _ownZone = [];
            private _ownName = _grp getVariable ["MISSION_CORE_ORIGIN_MARKER", ""];
            if (_ownName != "") then {
                _ownZone = _contested select { (_x select 0) == _ownName } param [0, []];
            };
            // PERMANENT RULE (HOME GARRISONS): a group in defensive posture (order "defend") is its
            // marker's garrison - it defends ONLY its own marker and is NEVER committed to a
            // different / "best-global" contested zone. Its own-marker fight is served by the
            // own-zone path below; if its own marker is not contested it stays home and guards it.
            if ((_grp getVariable ["MISSION_CORE_ORDER", ""]) == "defend" && { count _ownZone == 0 }) then { continue; };
            // Preferred: the contested marker closest to a player among those within 1500m of the
            // group. Fallback: the overall contested marker closest to a player (far patrols).
            private _bestMkr = if (count _ownZone > 0) then { _ownZone } else { _bestGlobal };
            private _bestPDist = if (count _ownZone > 0) then { -1 } else { _globalPDist };
            // Own-zone groups never get re-assigned to a different contested marker - they defend
            // their own fight.
            if (count _ownZone == 0) then {
                {
                    private _mPos = _x select 1;
                    if (_gPos distance _mPos <= 1500) then {
                        private _pDist = 1e10;
                        { private _pd = _x distance _mPos; if (_pd < _pDist) then { _pDist = _pd; }; } forEach _players;
                        if (_pDist < _bestPDist) then { _bestPDist = _pDist; _bestMkr = _x; };
                    };
                } forEach _contested;
            };
            if (count _bestMkr > 0) then {
                // Already dispatched to this exact contested marker: leave it alone. Without this
                // guard the battle loop / defense watchdog re-issue the assault every couple of
                // minutes, flipping the group's ORDER and yanking its waypoints back and forth, so
                // the fight never settles. A group that has already been sent here (via footArrival,
                // quadrant engage, or a previous commit) is owned by the quadrant/patrol handling and
                // must NOT be re-routed to the marker center. This check is ORDER-independent because
                // the defense watchdog can flip the group to "defend"/"attack".
                if ((_grp getVariable ["MISSION_CORE_DISPATCH_MARKER", ""]) == (_bestMkr select 0)) then { continue; };
                // Fix 1 (cross-marker ping-pong). The latch above only matches the SPECIFIC best
                // marker; with two contested markers at once the "best" oscillates as players move,
                // so the same squad was re-committed every sweep - clearGroupWaypoints + a fresh
                // truck mount + new MOVE/GETOUT/SAD - the "spam move / spam SAD" and the 97-line
                // "committed ... to contested" flood. Instead: a group already engaged with ANY
                // live contested marker is left alone. "Engaged" is ORDER attack/counterattack/
                // reinforce (dismounted foot squads carry "attack", the armor loop "counterattack")
                // with its ATTACK_TARGET within ~300m of a contested marker. This subsumes the old
                // counterattack-only 200m test and is independent of WHICH marker it was sent to.
                private _cur = _grp getVariable ["MISSION_CORE_ORDER", ""];
                private _at = _grp getVariable ["MISSION_CORE_ATTACK_TARGET", []];
                if ((_cur in ["attack", "counterattack", "reinforce"]) && { count _at >= 2 }) then {
                    if ((_contested findIf { ((_x select 1) distance _at) < 300 }) != -1) then { continue; };
                };
                // SNATCH FILTER: a group being pulled into a battle is only eligible when the
                // defender pickup rules pass (> surface-skips a far away / self-assaulting / already-
                // there group, and asks the commander before rerouting a player assault squad).
                // Only non-own-zone commits are "snatches" - a zone's own garrison always defends
                // its own fight regardless of the filter.
                if (count _ownZone == 0 && { !([_grp, _bestMkr select 0, _bestMkr select 1] call MISSION_CORE_fnc_canSnatchGroup) }) then { continue; };
                if ({ vehicle _x == _x } count units _grp == count units _grp) then { _footCount = _footCount + 1; };
                // _bestMkr is a MISSION_CORE_CACHED_POSITIONS row: [name, pos, typeName, ...,
                // owner, ..., importance, size]. Size is index 8, NOT index 2 (that is typeName,
                // and handing that to sendCounterAttack as _targetSize crashed it on `select 0`).
                private _bmSize = if (count _bestMkr > 8 && { ((_bestMkr select 8) isEqualType []) }) then { _bestMkr select 8 } else { [200, 200, 0] };
                [_grp, _bestMkr select 1, _bmSize] call MISSION_CORE_fnc_sendCounterAttack;
                _grp setVariable ["MISSION_CORE_DISPATCH_MARKER", _bestMkr select 0];
                diag_log format ["AI COMMANDER: committed %1 to contested %2", groupId _grp, _bestMkr select 0];
                _count = _count + 1;
            };
        };
    } forEach allGroups;
    if (_count > 0) then {
        diag_log format ["AI COMMANDER: committed %1 existing groups (%2 foot) to battle", _count, _footCount];
    };
    _count
};
