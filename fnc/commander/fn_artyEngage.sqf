// =====================================================================
// ARTY ACTION - the ACTION tier of the artillery domain.
//
// These helpers execute ONE artillery fire mission and ONE standoff
// relocation. They receive a target/aim already chosen by fn_artyLoop (the
// LOGIC) and only pick the round, command the shot, pull an out-of-range
// aim back into reach, and lay the retreat waypoints. They do not decide
// WHICH piece fires, at WHAT, or whether a piece is alive/rearming.
// =====================================================================

// FIRE MISSION (action): given a target position already selected, tier the
// round (LGB/GPS/plain), command the shot from a crewmember actually in the
// piece, drag an out-of-range aim back to a reachable point, and fire.
MISSION_CORE_fnc_artyFireMission = {
    params ["_veh", "_grp", "_target", "_targetSource", "_bracketPos", "_preferLaser"];
                    // Round tiering for a laser-designated coord: 1) laser-guided round (LGB,
                    // weaponLockSystem flag 4) hits the exact dot; 2) a GPS/precision self-homing
                    // round ("guided" magazine) also hits the exact coord; 3) any other live shell
                    // drops a bracketed barrage onto the coord instead of a single precise hit.
                    private _roundTier = "other";
                    private _mag = [];
                    if (_preferLaser) then {
                        private _shells = (magazinesAmmo _veh) select { (_x select 1) > 0 && { (_x select 0) find "Smoke" == -1 } };
                        if (count _shells > 0) then {
                            private _laserSet = [_veh] call MISSION_CORE_fnc_artilleryLaserMags;
                            private _gpsSet = [_veh] call MISSION_CORE_fnc_artilleryGpsMags;
                            diag_log format ["ARTY CTRL DIAG: %1 loaded=%2 laserSet=%3 gpsSet=%4", typeOf _veh, ((magazinesAmmo _veh) apply { _x select 0 }), _laserSet, _gpsSet];
                            private _liveLaser = _shells select { (_x select 0) in _laserSet };
                            if (count _liveLaser > 0) then {
                                _roundTier = "laser";
                                _mag = _liveLaser select 0;
                            } else {
                                private _liveGps = _shells select { (_x select 0) in _gpsSet && { !((_x select 0) in _laserSet) } };
                                if (count _liveGps > 0) then {
                                    _roundTier = "gps";
                                    _mag = _liveGps select 0;
                                } else {
                                    _roundTier = "other";
                                    _mag = _shells select 0;
                                };
                            };
                        };
                    } else {
                        _mag = [_veh, false] call MISSION_CORE_fnc_pickArtilleryMag;
                    };
                    if (count _mag > 0) then {
                        // Command the shot from a crewmember actually IN the piece. doArtilleryFire
                        // silently does nothing when the caller is a foot soldier (e.g. a CfgGroups
                        // recruit template whose group leader walks outside the tank), so prefer the
                        // vehicle's commander, then the gunner - never blindly the group leader.
                        private _cmdr = commander _veh;
                        if (isNull _cmdr || { !(alive _cmdr) }) then { _cmdr = gunner _veh; };
                        if (isNull _cmdr || { !(alive _cmdr) }) then { _cmdr = leader _grp; };
                        if (!(isNull _cmdr) && { alive _cmdr }) then {
                            // LGB and GPS rounds land on the painted coord (single precision shot);
                            // a plain shell scatters a 3-round bracket over the coord.
                            private _exact = _roundTier != "other";
                            private _salvo = if (_exact) then { 1 } else { 3 };
                            private _magClass = _mag select 0;
                            // Standoff barrage is delivered to a scattered point so each volley lands
                            // near the marker rather than on the head of a single soldier/vehicle.
                            // A bracket-rake volley aims ALL pieces of the group at the same shared step position; any
                            // other area shot keeps the scattered-point behavior.
                            private _firePos = if (_exact) then { _target } else { if (count _bracketPos > 0) then { _bracketPos } else { [_veh, _target, false] call MISSION_CORE_fnc_scatterArtilleryPoint; }; };
                            // A fire mission outside the round's reach makes the crew radio "Invalid
                            // coordinates. Cease fire." and nothing flies. Pull the aim back along the
                            // bearing to the target (90%..30% of distance) until the point is verifiably
                            // in range, so the piece still delivers a reachable suppression near the
                            // intended marker instead of a dead radio line.
                            private _tp = _firePos;
                            if (_exact) then {
                                private _dotRange = _tp inRangeOfArtillery [[_veh], _magClass];
                                if (!_dotRange) then {
                                    diag_log format ["ARTY CTRL: %1 (%2) laser coord %3 out of range for %4", _veh, typeOf _veh, _tp, _magClass];
                                };
                            } else {
                                // _firePos is the intended impact dot (a random scatter disc around the
                                // target, or the group's shared bracket step). When that dot is out of
                                // reach, the correction depends on WHICH limit was hit: a target beyond
                                // the piece's reach is dragged back IN along the bearing; a target inside
                                // the piece's minimum ballistic arc can never be engaged from here, so
                                // pulling closer only digs in - the aim instead extends OUTWARD past the
                                // marker. Either way the fallback re-scatters RANDOMLY around the first
                                // reachable point - a true pattern, never a deterministic snap to a single
                                // bearing coordinate.
                                if (!(_tp inRangeOfArtillery [[_veh], _magClass])) then {
                                    private _bearing = _veh getDir _firePos;
                                    private _dist = _veh distance2D _firePos;
                                    private _minR = _veh call MISSION_CORE_fnc_serverArtyMinRange;
                                    private _close = _veh distance2D _target < _minR;
                                    private _shifts = if (_close) then { [1.2, 1.35, 1.5, 1.65, 1.8, 2.0] } else { [0.9, 0.8, 0.7, 0.6, 0.5, 0.4, 0.3] };
                                    private _anchor = [];
                                    {
                                        private _cand = _veh getPos [_dist * _x, _bearing];
                                        if (_cand inRangeOfArtillery [[_veh], _magClass]) exitWith { _anchor = _cand; };
                                    } forEach _shifts;
                                    if (count _anchor > 0) then {
                                        private _spread = (_minR * 0.35) min 80;
                                        private _rdir = random 360;
                                        private _rr = sqrt (random 1) * _spread;
                                        _tp = [_anchor select 0, _anchor select 1, 0] vectorAdd [(sin _rdir) * _rr, (cos _rdir) * _rr, 0];
                                        if (!(_tp inRangeOfArtillery [[_veh], _magClass])) then { _tp = _anchor; };
                                    } else {
                                        if (_close) then { _veh setVariable ["MISSION_CORE_ARTY_WANT_MOVE", true]; };
                                        diag_log format ["ARTY CTRL: %1 (%2) mission %3 invalid - no in-range aim point for %4", _veh, typeOf _veh, _target, _magClass];
                                    };
                                };
                            };
                            if ((_tp inRangeOfArtillery [[_veh], _magClass])) then {
                                _cmdr doArtilleryFire [_tp, _magClass, _salvo];
                                _veh setVariable ["MISSION_CORE_ARTY_LAST_FIRE", time];
                                private _srcLabel = if (_roundTier == "laser") then { "laser-LGB" } else { if (_roundTier == "gps") then { "laser-GPS" } else { _targetSource } };
                                diag_log format ["ARTY CTRL: %1 (%2) fired %3x %4 at %5 -> %6m via %7 (%8)", _veh, typeOf _veh, _salvo, _magClass, _tp, round (_veh distance2D _tp), _cmdr, _srcLabel];
                            } else {
                                diag_log format ["ARTY CTRL: %1 (%2) skipped fire mission %3 - out of range / invalid coords", _veh, typeOf _veh, _target];
                            };
                        };
                    };
};

// RELOCATE (action): an assault piece that has fired (or is stuck inside its
// min ballistic range) lays MOVE/HOLD waypoints to a safe friendly standoff
// point. Takes the caller's shared _relocatedGroups array by reference and
// records the group once it moves. Garrison pieces never call this.
MISSION_CORE_fnc_artyRelocatePiece = {
    params ["_veh", "_grp", "_aimAt", "_lastFire", "_relocatedGroups"];
                private _lastMove = _veh getVariable ["MISSION_CORE_ARTY_LAST_MOVE", 0];
                if (time - _lastMove > 45 && { (_lastFire + 30 < time) || { _veh getVariable ["MISSION_CORE_ARTY_WANT_MOVE", false] } }) then {
                    // Run to a DIFFERENT BLUFOR marker (>= 800m away) so the shot-down position is
                    // abandoned, mirroring the REDFOR artillery driver's retreat. The new standoff
                    // must also keep this piece's minimum ballistic range from its aim target, or
                    // the next salvo would be "Invalid coordinates / cease fire" again. When every
                    // friendly marker is too close to the target, stay where it is.
                    private _minR = _veh call MISSION_CORE_fnc_serverArtyMinRange;
                    private _standoff = [getPosATL _veh, 800, _aimAt, _minR] call MISSION_CORE_fnc_serverArtyStandoff;
                    if (_standoff distance [0, 0, 0] > 1) then {
                        _relocatedGroups pushBack _grp;
                        _veh setVariable ["MISSION_CORE_ARTY_LAST_MOVE", time];
                        _veh setVariable ["MISSION_CORE_ARTY_WANT_MOVE", false];
                        _grp setBehaviour "SAFE";
                        _grp setSpeedMode "LIMITED";
                        [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
                        private _wp = _grp addWaypoint [_standoff, 50];
                        _wp setWaypointType "MOVE";
                        _wp setWaypointBehaviour "SAFE";
                        _wp setWaypointCombatMode "YELLOW";
                        _wp setWaypointSpeed "LIMITED";
                        private _hwp = _grp addWaypoint [_standoff, 0];
                        _hwp setWaypointType "HOLD";
                        _hwp setWaypointBehaviour "SAFE";
                        _hwp setWaypointCombatMode "YELLOW";
                        _hwp setWaypointSpeed "LIMITED";
                        _grp setCurrentWaypoint _wp;
                        diag_log format ["ARTY CTRL: assault piece %1 relocated to BLUFOR marker %2", _veh, _standoff];
                    };
                };
};
