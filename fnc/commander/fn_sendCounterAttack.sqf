
MISSION_CORE_fnc_sendCounterAttack = {
    params ["_group", "_targetPos", ["_targetSize", [50, 50]], ["_combatMode", "RED"], ["_order", "counterattack"]];
    // NEVER re-task a group already patrolling a quadrant: the quadrant approach/sweep/SAD is the
    // current owner of its waypoints. Every re-dispatch path (commitToBattle, assault loop, spawn
    // re-task, stuck watchdog...) funnels through here, so one choke-point guard keeps them from
    // collapsing the quadrant sweep back onto a single marker-center SAD after release.
    if ((_group getVariable ["MISSION_CORE_ORDER", ""]) == "engage" && { (_group getVariable ["MISSION_CORE_QUAD_MARKER", ""]) != "" }) exitWith { false };
    // ROLLING LEG OWNERSHIP: a squad materialised by an abstract leg is owned by that leg (its
    // arrival script retasks it at handoff). Refuse any other re-task while the stamp is set.
    private _legMarching = _group getVariable ["MISSION_CORE_LEG_MARCHING", -1];
    if (_legMarching >= 0) exitWith {
        diag_log format ["LEG MARCH: %1 not re-tasked - owned by abstract leg %2", groupId _group, _legMarching];
        false
    };
    // LIVE AUTHORITY DUTY LOCK: only its own executor call may proceed. dispatchDefend claims a
    // defend task for this marker immediately before calling here, so allow that one same-marker
    // defend case; refuse every other would-be takeover so the old lock cannot go stale.
    private _liveBlocked = false;
    if ([_group] call MISSION_CORE_fnc_hasLiveTaskLock) then {
        private _taskKind = _group getVariable ["MISSION_CORE_TASK_KIND", ""];
        private _taskMkr = _group getVariable ["MISSION_CORE_TASK_MARKER", ""];
        private _reqMkr = "";
        if (!isNil "MISSION_CORE_CACHED_POSITIONS") then {
            private _rIdx = MISSION_CORE_CACHED_POSITIONS findIf { ((_x select 1) distance2D _targetPos) < 50 };
            if (_rIdx >= 0) then { _reqMkr = (MISSION_CORE_CACHED_POSITIONS select _rIdx) select 0; };
        };
        if (!(_taskKind == "defend" && { (_taskMkr == _reqMkr) || { _reqMkr == "" } })) then {
            _liveBlocked = true;
            diag_log format ["SEND C/A: %1 refused - live task %2 (kind=%3 marker=%4, requested=%5)", groupId _group, _group getVariable ["MISSION_CORE_TASK_KEY", ""], _taskKind, _taskMkr, _reqMkr];
        };
    };
    if (_liveBlocked) exitWith { false };
    private _blocked = false;
    // PERMANENT RULE (BLUFOR GARRISONS): a player-recruited garrison (from the recruit menu) is a
    // fortification, not a maneuver unit. It defends and patrols ONLY its assigned marker and is
    // NEVER re-tasked by the AI commander to attack a different / contested marker. This keeps
    // the player's deployed squads and vehicles on the bases they were told to hold.
    // Config toggle "garrisonStaysHome" (default 1): set 0 in MISSION_CORE_TUNE to let AI pull
    // garrison tanks off-marker again (ally-defend / counter-attack / assault).
    private _staysHome = ["garrisonStaysHome", 1] call MISSION_CORE_fnc_tune;
    diag_log format ["SEND C/A: %1 order=%2 garrison=%3 blu=%4 staysHome=%5 target=%6", groupId _group, _group getVariable ["MISSION_CORE_ORDER", ""], _group getVariable ["MISSION_CORE_GARRISON", false], _group getVariable ["MISSION_CORE_BLUFOR", false], _staysHome, _targetPos];
    if (_staysHome > 0 && { _group getVariable ["MISSION_CORE_GARRISON", false] && { (_group getVariable ["MISSION_CORE_BLUFOR", false]) } }) then {
        private _home = _group getVariable ["MISSION_CORE_MARKER_CENTER", getPos (leader _group)];
        private _homeSize = _group getVariable ["MISSION_CORE_MARKER_SIZE", [200, 200]];
        private _r = ((_homeSize select 0) max (_homeSize select 1)) * 1.3;
        private _allow = (_targetPos distance2D _home) < (_r max 300);
        diag_log format ["SEND C/A: %1 garrison guard -> home=%2 allow=%3", groupId _group, _home, _allow];
        if (!_allow) then {
            _group setVariable ["MISSION_CORE_ORDER", "defend"];
            _group setVariable ["MISSION_CORE_IDLE", false];
            _group setVariable ["MISSION_CORE_PATROLLING", false];
            diag_log format ["GARRISON RULE: %1 stays defending its assigned marker (blocked off-marker re-task)", groupId _group];
            _blocked = true;
        };
    };
    // PERMANENT RULE (NON-COMBAT-EFFECTIVE MARKERS): a group that spawned from a Factory, Powerplant,
    // Solar or Depot holds in place and is NEVER re-tasked off its own marker. Same spirit as the
    // BLUFOR garrisonStaysHome rule above, widened from the old powerplant/solar-only set.
    //
    // This is the dispatch-layer backstop for the whole offensive family: reinforcement
    // (fn_requestReinforcement), neighbor counter-attack (fn_neighborCounterAttack), replenish
    // (fn_replenishMarker) and staged-assault release (fn_assaultStaging) all funnel through here,
    // as do re-tasks from fn_commitToBattle, fn_disengageToNextMarker, fn_attackStuckWatchdog and
    // fn_armorCommanderLoop. It is WIDENED, not removed - fn_aiCommanderLoop commits EVERY group of
    // the side with radius 1e10, so deleting this would let power/solar garrisons be dragged into any
    // fight. The hand-rolled cache lookup it replaces resolved a pruned origin row via findIf >= 0;
    // the shared helper returns false in that case instead.
    //
    // It is kept even though every spawn-side caller now filters these markers out first, because
    // fn_aiAssaultLoop wave groups and fn_armorCommanderLoop build their own waypoints and never
    // reach this function. Layer 1 avoids spending the manpower; this makes the rule true.
    private _nonCombatOrigin = [_group] call MISSION_CORE_fnc_groupIsNonCombatEffective;
    if (_nonCombatOrigin) then {
        private _home = _group getVariable ["MISSION_CORE_MARKER_CENTER", getPos (leader _group)];
        private _allow = (_targetPos distance2D _home) < 400;
        if (!_allow) then {
            _group setVariable ["MISSION_CORE_ORDER", "defend"];
            _group setVariable ["MISSION_CORE_IDLE", false];
            _group setVariable ["MISSION_CORE_PATROLLING", false];
            diag_log format ["NON-COMBAT-EFFECTIVE RULE: %1 stays defending its own marker (no off-marker re-task)", groupId _group];
            _blocked = true;
        };
    };
    // Never send the squad to the map origin [0,0,0] or into the sea.
    _targetPos = [_targetPos, getPos (leader _group)] call MISSION_CORE_fnc_safeWaypointPos;
    if (_blocked) exitWith { false };
    // WATER-BORNE SQUAD. A leg that materialised over open water rides in boats
    // (fn_boatApproach.sqf: MISSION_CORE_fnc_mountFootInBoats + fn_boatApproach). It is neither
    // foot nor truck:
    // the boat branch drives the boats to the approach point, disembarks them, then finishes
    // exactly like the "within 700m" foot branch below. Placed BEFORE the foot long-haul gate -
    // a riding squad is mounted (vehicle != self), so it would skip that gate anyway, but this
    // also guarantees no re-abstraction of a squad that has almost finished its ride.
    if (_group getVariable ["MISSION_CORE_BOAT_TRANSIT", false]) exitWith {
        diag_log format ["BOAT TRANSIT: %1 boat approach to %2 (%3 men riding)", groupId _group, _targetPos, count units _group];
        _group setVariable ["MISSION_CORE_IDLE", false];
        _group setVariable ["MISSION_CORE_PATROLLING", false];
        _group setVariable ["MISSION_CORE_ORDER", _order];
        [_group, _targetPos, _targetSize, side (leader _group)] spawn MISSION_CORE_fnc_boatApproach;
        true
    };
    // FOOT LONG-HAUL -> ABSTRACT LEG. A foot-only squad ordered into a fight reinforceAbstractMinDist
    // or farther is never marched (or trucked) across the map: it becomes an ABSTRACT LEG
    // (fn_abstractLeg) carrying THE SAME squad. The squad is parked out of the world while the abstract
    // position advances along the route, and is only dropped back onto the map once the leg is within
    // routeLegFinalRadius (1000m) of the target - or earlier if a player gets within
    // abstractLegPlayerRadius of the abstract position, so a passing player never walks through an
    // empty column. Vehicle/mounted squads are not foot-only and skip this entirely. Returns whether
    // the leg layer took the squad: a caller that gets false for a long haul must fall back (conjure)
    // rather than report a march that never happened.
    private _minHaul = ["reinforceAbstractMinDist", 2000] call MISSION_CORE_fnc_tune;
    if !(_minHaul isEqualType 1) then { _minHaul = 2000; };
    if (count units _group > 0 && { { vehicle _x == _x } count units _group == count units _group } && { ((getPos (leader _group)) distance2D _targetPos) >= _minHaul }) exitWith {
        private _abstracted = [_group, _targetPos, _targetSize, _combatMode, _order] call MISSION_CORE_fnc_abstractClaimedSquad;
        if (_abstracted) then {
            diag_log format ["FOOT LONG-HAUL: %1 abstracted - target %2 is %3m out (>= %4m threshold), squad marches as an abstract leg", groupId _group, _targetPos, round ((getPos (leader _group)) distance2D _targetPos), _minHaul];
        } else {
            diag_log format ["FOOT LONG-HAUL: %1 could not abstract target %2 (%3m out) - refused, caller must conjure", groupId _group, _targetPos, round ((getPos (leader _group)) distance2D _targetPos)];
        };
        _abstracted
    };
    _group setVariable ["MISSION_CORE_IDLE", false];
    _group setVariable ["MISSION_CORE_PATROLLING", false];
    _group setVariable ["MISSION_CORE_ORDER", _order];
    _group setVariable ["MISSION_CORE_ATTACK_TARGET", _targetPos];
    // MARKER IDENTITY. Resolve the name of the contested marker nearest _targetPos from the shared
    // cache so the arrival waypoint can carry it to fn_assignFootTask. Empty when the target is
    // not on a known marker (then the on-foot path falls back to the plain aware patrol).
    private _mkrName = "";
    if (!isNil "MISSION_CORE_CACHED_POSITIONS") then {
        private _mi = MISSION_CORE_CACHED_POSITIONS findIf { ((_x select 1) distance2D _targetPos) < 50 };
        if (_mi >= 0) then { _mkrName = (MISSION_CORE_CACHED_POSITIONS select _mi) select 0; };
    };
    // 1. Delete the entire waypoint list (patrol cycle included)
    [_group] call MISSION_CORE_fnc_clearGroupWaypoints;
    private _ldr = leader _group;
    private _side = side _ldr;

    // Confidence drives the advance: low confidence rushes at full speed and pushes 40% into the
    // marker; high confidence advances at full speed too and stops at the marker edge. All
    // committed groups move at FULL speed to the contested marker, keeping WEDGE formation.
    private _originName = _group getVariable ["MISSION_CORE_ORIGIN_MARKER", ""];
    private _conf = MISSION_CORE_AI_CONFIDENCE getOrDefault [_originName, 5];
    private _lowConf = _conf < 5;
    private _advSpeed = "FULL";
    private _depth = if (_lowConf) then { 0.6 } else { 1.0 };

    private _origin = [_group getVariable ["MISSION_CORE_MARKER_CENTER", getPos _ldr], getPos _ldr] call MISSION_CORE_fnc_safeWaypointPos;
    private _dirIn = ((_targetPos select 0) - (_origin select 0)) atan2 ((_targetPos select 1) - (_origin select 1));
    private _a = _targetSize select 0;
    private _b = if (count _targetSize > 1) then { _targetSize select 1 } else { _a };
    private _mRot = if (count _targetSize > 2) then { _targetSize select 2 } else { 0 };
    // Troops ALREADY inside the target marker need no edge/advance waypoint - they are on the
    // objective. Collapse the advance point to the marker center so only a single SAD sits on it
    // (the required first MOVE is also placed there), instead of marching them out to an edge
    // point first and then back to the center - a useless back-and-forth inside their own line.
    private _lPos = getPosATL _ldr;
    private _ldx = (_lPos select 0) - (_targetPos select 0);
    private _ldy = (_lPos select 1) - (_targetPos select 1);
    private _lrx = _ldx * cos _mRot - _ldy * sin _mRot;
    private _lry = _ldx * sin _mRot + _ldy * cos _mRot;
    private _alreadyInside = (((_lrx * _lrx) / ((_a max 1) * (_a max 1))) + ((_lry * _lry) / ((_b max 1) * (_b max 1)))) <= 1;
    if (_alreadyInside) then { _depth = 0; };
    // Dismount/advance point: 40% inside the marker (low confidence) or at the edge (high confidence)
    private _dismountPos = [(_targetPos select 0) - (_depth * _a) * cos _dirIn, (_targetPos select 1) - (_depth * _b) * sin _dirIn, 0];
    // Truck-mounted foot squads disembark 100m OUTSIDE the contested marker's edge - never inside
    // the marker. For an elliptical marker of half-axes _a,_b the center-to-edge distance along the
    // approach bearing _dirIn is the ellipse radial distance; the unload waypoint sits at the
    // contested center with a completion radius equal to that edge distance + 100m, so the truck
    // stops (and disembarks) the moment it crosses the ring just outside the marker boundary.
    private _rad = _a * _b / sqrt (((_b * cos _dirIn) ^ 2) + ((_a * sin _dirIn) ^ 2));
    private _unloadDist = _rad + (["truckUnloadBuffer", 100] call MISSION_CORE_fnc_tune);
    private _truckKillStreak = {
        params ["_s"];
        if (isNil "MISSION_CORE_TRUCK_KILLS") then { MISSION_CORE_TRUCK_KILLS = [[0, -1e10], [0, -1e10]]; };
        private _kIdx = if (_s == WEST) then { 0 } else { 1 };
        (MISSION_CORE_TRUCK_KILLS select _kIdx) select 0
    };
    // Every time a foot truck is destroyed before it reaches the drop, push the unload ring 50m
    // further out (150m outside the edge on the first death), up to five pushes (+250m total).
    private _streak = [_side] call _truckKillStreak;
    if (_streak > 0) then {
        private _push = (_streak min (["truckUnloadMaxPushes", 5] call MISSION_CORE_fnc_tune)) * (["truckUnloadPush", 50] call MISSION_CORE_fnc_tune);
        _unloadDist = _rad + (["truckUnloadBuffer", 100] call MISSION_CORE_fnc_tune) + _push;
    };

    // 2. One MOVE waypoint to the advance point, then one SAD waypoint at the marker center.
    //    High alert (AWARE) and engage at will (RED combat mode) throughout.
    private _addAssaultWps = {
        // _fireMode defaults to a literal, NOT to the enclosing function's _combatMode. A params
        // default that reaches out of the block for a variable from the caller's scope is the same
        // hazard that left _farFrom unbound in fn_getRetreatDest; every call site below now passes
        // _combatMode explicitly, so nothing is lost and the lookup is no longer cross-scope.
        params ["_grp", "_movePos", "_moveType", "_advSpeed", ["_fireMode", "RED"], ["_wpRadius", 10], ["_arrivalMarker", ""]];
        // Keep the squad in WEDGE formation while advancing at full speed to the contested marker.
        // Set the group's own behaviour/speed explicitly (not just the waypoints) so the squad is
        // AWARE and at FULL speed from the moment the order is issued.
        _grp setFormation "WEDGE";
        _grp setBehaviour "AWARE";
        _grp setSpeedMode _advSpeed;
        // ALWAYS issue a MOVE as the very first waypoint (Arma < 1.22 groups refuse to leave the
        // start line unless their first waypoint is MOVE). For truck squads this MOVE drives the
        // truck to the unload ring; the engine GETOUT that follows then triggers the dismount.
        private _wpFirst = _grp addWaypoint [_movePos, _wpRadius];
        _wpFirst setWaypointType "MOVE";
        _wpFirst setWaypointSpeed _advSpeed;
        _wpFirst setWaypointBehaviour "AWARE";
        private _wpMove = _wpFirst;
        if (_moveType != "MOVE") then {
            _wpMove = _grp addWaypoint [_movePos, _wpRadius];
            _wpMove setWaypointType _moveType;
            _wpMove setWaypointSpeed _advSpeed;
            _wpMove setWaypointBehaviour "AWARE";
        };
        if (_moveType == "GETOUT") then {
            // The transported squad's own GETOUT at the ring is not left to the engine: it funnels
            // through the SAME idempotent dismount (fn_unloadTransport, driver kept seated) that the
            // truck's dedicated driver group fires on its TR UNLOAD, so both events unload the one
            // truck exactly once instead of racing.
            _wpMove setWaypointScript "fnc\commander\transport_assaultUnload.sqf";
        };
        private _wpSad = _grp addWaypoint [_targetPos, 50];
        _wpSad setWaypointType "SAD";
        _wpSad setWaypointSpeed "FULL";
        _wpSad setWaypointBehaviour "COMBAT";
        _grp setCurrentWaypoint _wpFirst;
        _grp setCombatMode _fireMode;
        // Attach the arrival tasking to the ADVANCE waypoint when a marker identity was supplied:
        // crossing the ring fires fn_arrivalTasking -> fn_assignFootTask.
        if (_arrivalMarker != "") then {
            [_grp, _wpFirst, _arrivalMarker] call MISSION_CORE_fnc_markArrivalWaypoint;
        };
    };

    // Unarmed foot-transport squad: the transported group gets a GETOUT waypoint (its own units
    // exit) while the truck's dedicated driver group gets a TRANSPORT UNLOAD waypoint - cargo of
    // OTHER groups disembarks at the drop point. Both waypoints sit at the contested center with a
    // completion radius of _unloadDist, so they complete when the truck crosses the stand-off ring.
    private _sendTruckSquad = {
        params ["_truck"];
        private _drvGrp = _truck getVariable ["MISSION_CORE_DRIVER_GROUP", grpNull];
        // Passengers stay seated until the drop point: AUTOCOMBAT off so they never bail out under
        // fire, combat mode GREEN so they hold fire while riding.
        {
            if (vehicle _x == _truck) then { _x disableAI "AUTOCOMBAT"; };
        } forEach units _group;
        [_group, _targetPos, "GETOUT", _advSpeed, "GREEN", _unloadDist] call _addAssaultWps;
        if (!isNull _drvGrp) then {
            // Staging point near the origin, then the drop ring and its scripted unload. This used
            // to build a full fn_supplyRoute road path and add every node as a waypoint, but the
            // driver was then pointed at the drop ring and drove the whole route past unused: the
            // computed nodes were discarded. One staging waypoint clears the origin marker and the
            // driver heads straight for the ring from there, which is what the pre-route single MOVE
            // did. The router itself is untouched - supply, convoy, ammo, port and armor all still
            // use it; only this combat caller stopped pretending to route.
            [_drvGrp, getPos _truck, _targetPos, _advSpeed, _unloadDist] call MISSION_CORE_fnc_buildTruckDriverWps;
        };
        [_group, _truck, _side, _targetPos, 1, _unloadDist] spawn MISSION_CORE_fnc_splitAfterDismount;
    };

    // On-foot arrival: advance to the marker edge. Crossing the 1.5x arrival ring fires the arrival
    // waypoint script, which hands the squad its arrival task through fn_assignFootTask (defend /
    // local hunt / SAD / quadrant). When the target is not on a known marker there is nothing to
    // task against, so fall back to the plain aware patrol.
    private _sendFootArrival = {
        if (_mkrName != "") then {
            [_group, _dismountPos, "MOVE", _advSpeed, _combatMode, 10, _mkrName] call _addAssaultWps;
        } else {
            [_group, _targetPos, _side] call MISSION_CORE_fnc_footArrival;
        };
    };

    private _veh = vehicle _ldr;
    if (_veh != _ldr) then {
        // Already vehicle-mounted
        private _vehHasGun = [_veh] call MISSION_CORE_fnc_hasMountedGun;
        if (_vehHasGun || { !([_veh] call MISSION_CORE_fnc_isSoftTransport) }) then {
            // Gun vehicle or armor: crew stays in - MOVE to the advance point, then SAD.
            // These self-drive: mountInfantry puts their driver in the SQUAD group, not a dedicated
            // driver group, so fn_buildTruckDriverWps (which ends in TR UNLOAD) does not apply. They
            // still get the same staging point, added to the squad group ahead of the assault
            // waypoints so the crew clears its origin marker before driving the long leg.
            private _vehStage = [getPos _veh, _dismountPos] call MISSION_CORE_fnc_transportStagePos;
            private _wpVehStage = _group addWaypoint [_vehStage, 15];
            _wpVehStage setWaypointType "MOVE";
            _wpVehStage setWaypointSpeed _advSpeed;
            _wpVehStage setWaypointBehaviour "CARELESS";
            [_group, _dismountPos, "MOVE", _advSpeed, _combatMode, 10, _mkrName] call _addAssaultWps;
            _group setCurrentWaypoint _wpVehStage;
        } else {
            // Unarmed truck-mounted foot squad: move to 100m short of the contested center,
            // disembark (GETOUT + TRANSPORT UNLOAD), then SAD. GREEN (hold fire) while riding.
            [_veh] call _sendTruckSquad;
        };
    } else {
        // 3. Foot patrol: only squads 700m or farther from the contested area mount a truck to
        //    ride to the advance point, disembark, then assault on foot. Squads already inside
        //    700m just advance on foot. Never truck-mount toward a target no player is near -
        //    that only produces foot patrols driving to empty markers across the map.
        private _nearPlayers = allPlayers findIf { alive _x && { _x distance _targetPos < 2000 } } != -1;
        if ((leader _group) distance _targetPos >= 700 && { _nearPlayers }) then {
            private _truck = [_group, _side, getPos _ldr] call MISSION_CORE_fnc_mountInfantry;
            if (!isNull _truck) then {
                diag_log format ["AI COMMAND: %1 foot patrol (%2 men) from %3 boarding %4 -> contested %5", groupId _group, count units _group, _originName, typeOf _truck, _targetPos];
                if ([_truck] call MISSION_CORE_fnc_hasMountedGun) then {
                    // Gun truck - fight from the vehicle, crew stays in. Self-driven (the driver is
                    // in the squad group), so it gets the staging waypoint on that group ahead of
                    // the assault waypoints - same treatment as the mounted gun/armor branch above.
                    private _gtStage = [getPos _truck, _dismountPos] call MISSION_CORE_fnc_transportStagePos;
                    private _wpGtStage = _group addWaypoint [_gtStage, 15];
                    _wpGtStage setWaypointType "MOVE";
                    _wpGtStage setWaypointSpeed _advSpeed;
                    _wpGtStage setWaypointBehaviour "CARELESS";
                    [_group, _dismountPos, "MOVE", _advSpeed, _combatMode, 10, _mkrName] call _addAssaultWps;
                    _group setCurrentWaypoint _wpGtStage;
                } else {
                    // After everyone dismounts, split the foot infantry into a separate group so they
                    // never re-board; the driver stays with the truck and drives it away
                    [_truck] call _sendTruckSquad;
                };
            } else {
                // No transport available - advance on foot, then (never SAD the center) patrol /
                // catch the quadrant engagement on arrival.
                diag_log format ["AI COMMAND: %1 foot patrol (%2 men) from %3 no transport - advancing on foot to %4", groupId _group, count units _group, _originName, _targetPos];
                call _sendFootArrival;
            };
        } else {
            // Inside 700m of the contested area - advance on foot, then (never SAD the center)
            // patrol / catch the quadrant engagement on arrival.
            diag_log format ["AI COMMAND: %1 foot patrol (%2 men) from %3 within 700m - advancing on foot to %4", groupId _group, count units _group, _originName, _targetPos];
            call _sendFootArrival;
        };
    };
    // Report acceptance. Every refusal above returns false; reaching here means the squad actually
    // marched. Callers that dispatch a group and ignore the result are unaffected, but a caller that
    // must know whether the march HAPPENED - claiming a squad off a garrison and falling back to
    // conjuring one when the claim is refused - otherwise has no way to tell.
    true
};
