// =====================================================================
// TANK ACTION - the ACTION tier of the tank / armor-delivery domain.
//
// These helpers physically field armour: deploy an abstract column at a
// marker, materialise a shipment into a visible convoy, and bail the crew of
// a combat-crippled tank to a runner group. They spawn, crew, waypoint and
// set behaviour ONLY - they never decide WHETHER/WHERE a tank is ordered and
// never touch the MBT ledger beyond what the caller hands them. The LOGIC
// (order loop, shipment state machine, slot/path rules, delivery accounting)
// lives in fn_tankOrderLoop.sqf.
//
// Tanks are MOVE / SAD-ONLY: there is deliberately no hunt or quadrant sweep
// here - every column either drives to its marker (MOVE) or is spawned as a
// defender (the finalise helper stamps the defend order).
// =====================================================================

// Abstract arrival: no player ever approached the route - deliver a crewed column at the
// target edge (facing away from the nearest player) that drives in to defend the marker.
MISSION_CORE_fnc_tankDeployAbstract = {
    params ["_side", "_targetPos", "_targetName", "_count", "_spawnPos", ["_vehClass", ""], ["_cost", 0]];
    private _factionData = if (_side == WEST) then { MISSION_CORE_BLUFOR_DATA } else { MISSION_CORE_REDFOR_DATA };
    private _mbtClasses = (_factionData select 7) getOrDefault ["mbt", []];
    if (count _mbtClasses == 0) exitWith { grpNull };
    // Players choose the exact MBT class they order (e.g. Slammer) - deliver THAT class, not a
    // random pick. Fall back to a random MBT only when no specific class was requested.
    if (_vehClass == "" || { !(_vehClass in _mbtClasses) }) then { _vehClass = selectRandom _mbtClasses; };
    private _crewClass = if (_side == WEST) then { "B_crew_F" } else { "O_crew_F" };
    [_spawnPos, 100] call MISSION_CORE_fnc_clearNearbyWrecks;
    private _spawn = [_spawnPos, 0, 100, 15, 0, 0.5, 0] call BIS_fnc_findSafePos;
    if (count _spawn < 2) then { _spawn = [_spawnPos] call MISSION_CORE_fnc_ensureLandPos; };
    if (count _spawn == 2) then { _spawn pushBack 0; };
    _spawn = [_spawn, _spawnPos, [150, 150]] call MISSION_CORE_fnc_safeVehicleSpawnPos;
    if (count _spawn < 2) then { _spawn = [_spawnPos] call MISSION_CORE_fnc_ensureLandPos; };
    if (count _spawn == 2) then { _spawn pushBack 0; };
    // Column the tanks: an abstract arrival delivers _count tanks in a line on the road rather
    // than stacking them all on the single safe spot.
    private _colSpots = [_spawn, [150, 150], _count, 20] call MISSION_CORE_fnc_findVehicleColumnPos;
    private _vehs = [];
    private _grp = createGroup _side;
    for "_i" from 1 to _count do {
        private _spot = if (_i - 1 < count _colSpots) then { _colSpots select (_i - 1) } else { _spawn };
        if (count _spot == 2) then { _spot pushBack 0; };
        private _veh = [_vehClass, _spot] call MISSION_CORE_fnc_safeVehicleSpawn;
        if (isNull _veh) then { continue; };
        _vehs pushBack _veh;
        _grp addVehicle _veh;
        for "_c" from 1 to 3 do { _grp createUnit [_crewClass, _spot, [], 0, "NONE"]; };
    };
    private _crewIdx = 0;
    {
        private _crewOf = units _grp select [_crewIdx, 3];
        _crewIdx = _crewIdx + 3;
        if (count _crewOf > 0 && { isNull (driver _x) }) then { (_crewOf select 0) moveInDriver _x; };
        if (count _crewOf > 1 && { isNull (gunner _x) }) then { (_crewOf select 1) moveInGunner _x; };
        if (count _crewOf > 2 && { isNull (commander _x) }) then { (_crewOf select 2) moveInCommander _x; };
    } forEach _vehs;
    _grp setBehaviour "AWARE"; _grp setCombatMode "YELLOW"; _grp setSpeedMode "FULL";
    private _wp = _grp addWaypoint [_targetPos, 100];
    _wp setWaypointType "MOVE";
    _wp setWaypointSpeed "FULL";
    _wp setWaypointBehaviour "AWARE";
    _grp setCurrentWaypoint _wp;
    [_grp, _vehs, _side, _targetPos, _targetName, _targetName] call MISSION_CORE_fnc_tankFinalizeDefenders;
    // Refill bookkeeping: base recruit cost + vehicle identity (used to rebuild a destroyed tank
    // at 4x MP). Only meaningful for player-ordered BLUFOR tanks - convoys pass 0.
    _grp setVariable ["MISSION_CORE_RECRUIT_COST", _cost];
    _grp setVariable ["MISSION_CORE_RECRUIT_VEH", [_vehClass, "tank"]];
    diag_log format ["DYNAMIC TANK: %1 abstract arrival - %2 tanks deployed at %3 (garrison=%4)", _side, _count, _targetName, _grp getVariable ["MISSION_CORE_GARRISON", false]];
    diag_log format ["DYNAMIC TANK: %1 grp=%2 targetPos=%3 spawnPos=%4 home=%5", _side, groupId _grp, _targetPos, _spawnPos, _grp getVariable ["MISSION_CORE_MARKER_CENTER", []]];
    _grp
};

// MATERIALIZE CONVOY (action): a shipment has come within materialize range
// of a player, so spawn the tanks as a visible column and give them MOVE legs
// along the stored route to the arrival waypoint. Returns @[_vehs, _grp]. The
// destroyed-en-route Killed handler, drowned-watch registration and economy-
// armour stamp are all attached here; the caller owns the record bookkeeping.
MISSION_CORE_fnc_tankMaterializeConvoy = {
    params ["_sSide", "_curPos", "_sCount", "_sTarget", "_sPath", "_sCum", "_frac", "_sAssault", "_sDepot", "_sCid", "_mbtClasses", "_crewClass"];
                    [_curPos, 100] call MISSION_CORE_fnc_clearNearbyWrecks;
                    private _spawn = [_curPos, 0, 100, 15, 0, 0.5, 0] call BIS_fnc_findSafePos;
                    if (count _spawn < 2) then { _spawn = [_curPos] call MISSION_CORE_fnc_ensureLandPos; };
                    if (count _spawn == 2) then { _spawn pushBack 0; };
                    _spawn = [_spawn, _curPos, [150, 150]] call MISSION_CORE_fnc_safeVehicleSpawnPos;
                    if (count _spawn < 2) then { _spawn = [_curPos] call MISSION_CORE_fnc_ensureLandPos; };
                    if (count _spawn == 2) then { _spawn pushBack 0; };
                    // Column the tanks: the materialized convoy spawns as a road line instead of all
                    // tanks stacked on one spot (convoy driving style, closely spaced).
                    private _colSpots = [_spawn, [150, 150], _sCount, 20] call MISSION_CORE_fnc_findVehicleColumnPos;
                    private _vehs = [];
                    private _grp = createGroup _sSide;
                    for "_i" from 1 to _sCount do {
                        private _spot = if (_i - 1 < count _colSpots) then { _colSpots select (_i - 1) } else { _spawn };
                        if (count _spot == 2) then { _spot pushBack 0; };
                        private _veh = [selectRandom _mbtClasses, _spot] call MISSION_CORE_fnc_safeVehicleSpawn;
                        if (isNull _veh) then { continue; };
                        _vehs pushBack _veh;
                        _grp addVehicle _veh;
                        for "_c" from 1 to 3 do { _grp createUnit [_crewClass, _spot, [], 0, "NONE"]; };
                    };
                    private _crewIdx = 0;
                    {
                        private _crewOf = units _grp select [_crewIdx, 3];
                        _crewIdx = _crewIdx + 3;
                        if (count _crewOf > 0 && { isNull (driver _x) }) then { (_crewOf select 0) moveInDriver _x; };
                        if (count _crewOf > 1 && { isNull (gunner _x) }) then { (_crewOf select 1) moveInGunner _x; };
                        if (count _crewOf > 2 && { isNull (commander _x) }) then { (_crewOf select 2) moveInCommander _x; };
                    } forEach _vehs;
                    // Assault/counter-attack tanks drive in as a fighting column (AWARE/RED/NORMAL)
                    // so they engage on approach; normal deliveries stay a passive convoy so they only
                    // drive and never get tangled in a fight before reaching the pool.
                    private _grpBeh = if (_sAssault) then { "AWARE" } else { "CARELESS" };
                    private _grpCmbt = if (_sAssault) then { "RED" } else { "GREEN" };
                    private _grpSpd = if (_sAssault) then { "NORMAL" } else { "FULL" };
                    _grp setBehaviour _grpBeh; _grp setCombatMode _grpCmbt; _grp setSpeedMode _grpSpd;
                    // Completion radius = half the target marker's size, so the convoy "arrives" as
                    // soon as it enters the marker area instead of driving to the exact path end.
                    private _arrLoc = MISSION_CORE_CACHED_POSITIONS select { (_x select 0) == _sTarget };
                    private _arrSize = if (count _arrLoc > 0 && { count (_arrLoc select 0) > 8 }) then { (_arrLoc select 0) select 8 } else { [200, 200, 0] };
                    private _arrRadius = (((_arrSize select 0) max (_arrSize select 1)) / 2) max 30;
                    // Stride legs along the route the shipment already stored (same _sPath/_sCum the
                    // icon is tracing - no re-plan). This used to be a SINGLE waypoint at the path end,
                    // so a tank column drove in a straight line and took whatever terrain lay between it
                    // and the target. The legs are emitted in front of the arrival waypoint rather than
                    // through applyRouteLegWps, because that waypoint carries the arrival script and a
                    // marker-sized completion radius, both of which must be preserved exactly.
                    private _dest = _sPath select (count _sPath - 1);
                    private _legs = [_sPath, _sCum, _frac, _dest] call MISSION_CORE_fnc_routeLegWps;
                    private _firstWp = objNull;
                    // Counted, not isNull-tested: `addWaypoint` returns an ARRAY here, so isNull on a
                    // waypoint is a hard type error ("Type Array, expected Object,Group,..."). This
                    // line is reached on EVERY tank shipment whose route emits at least one leg.
                    private _legCount = 0;
                    for "_i" from 0 to (count _legs - 1) do {
                        private _legWp = _grp addWaypoint [_legs select _i, _arrRadius];
                        _legWp setWaypointType "MOVE";
                        _legWp setWaypointSpeed _grpSpd;
                        _legWp setWaypointBehaviour _grpBeh;
                        _legCount = _legCount + 1;
                        if (_legCount == 1) then { _firstWp = _legWp; };
                    };
                    private _wp = _grp addWaypoint [_dest, _arrRadius];
                    _wp setWaypointType "MOVE";
                    _wp setWaypointSpeed _grpSpd;
                    _wp setWaypointBehaviour _grpBeh;
                    _wp setWaypointScript "fnc\commander\transport_tankArrival.sqf";
                    // The arrival waypoint is the last on the list, but the FIRST waypoint is what the
                    // group actually starts on - and it must be MOVE or an Arma < 1.22 group refuses to
                    // leave the start line. If the route was too short to emit any legs, the arrival
                    // waypoint is itself the first.
                    if (_legCount == 0) then { _firstWp = _wp; };
                    _grp setCurrentWaypoint _firstWp;
                    // Destroyed-en-route cleanup: if players kill the WHOLE convoy while it drives, the
                    // arrival waypoint never completes so transport_tankArrival.sqf can never write it
                    // off. Stamp the shipment onto the group and watch via a per-vehicle Killed handler -
                    // it refunds the MBT inflight count exactly once. The arrival script flicks the same
                    // guard flag, so the two paths can never double-account.
                    _grp setVariable ["MISSION_CORE_TANK_SHIP_SIDE", _sSide];
                    _grp setVariable ["MISSION_CORE_TANK_SHIP_COUNT", _sCount];
                    _grp setVariable ["MISSION_CORE_TANK_SHIP_DEPOT", _sDepot];
                    _grp setVariable ["MISSION_CORE_TANK_SHIP_TARGET", _sTarget];
                    _grp setVariable ["MISSION_CORE_TANK_SHIP_VEHS", _vehs];
                    {
                        _x addEventHandler ["Killed", {
                            params ["_unit"];
                            private _sg = group _unit;
                            if (isNull _sg) exitWith {};
                            if (_sg getVariable ["MISSION_CORE_TANK_ARRIVED", false]) exitWith {};
                            private _convVehs = _sg getVariable ["MISSION_CORE_TANK_SHIP_VEHS", []];
                            if (count _convVehs == 0) exitWith {};
                            if ({ alive _x } count _convVehs > 0) exitWith {};
                            _sg setVariable ["MISSION_CORE_TANK_ARRIVED", true];
                            private _side = _sg getVariable ["MISSION_CORE_TANK_SHIP_SIDE", WEST];
                            private _cnt = _sg getVariable ["MISSION_CORE_TANK_SHIP_COUNT", 0];
                            private _depot = _sg getVariable ["MISSION_CORE_TANK_SHIP_DEPOT", ""];
                            private _tgt = _sg getVariable ["MISSION_CORE_TANK_SHIP_TARGET", ""];
                            if (isNil "MISSION_CORE_TANK_INFLIGHT") then { MISSION_CORE_TANK_INFLIGHT = createHashMap; };
                            MISSION_CORE_TANK_INFLIGHT set [_side, (MISSION_CORE_TANK_INFLIGHT getOrDefault [_side, 0]) - _cnt];
                            diag_log format ["DYNAMIC TANK: materialized convoy %1 -> %2 destroyed en route - %3 tanks lost", _depot, _tgt, _cnt];
                        }];
                    } forEach _vehs;
                    // DROWNED RECOVERY. "Drowned" is a MISSION level event (removed in 2.02, brought
                    // back in 2.14) and NOT a per-object one, so it is registered ONCE here with
                    // addMissionEventHandler and the selectivity this system needs comes from a
                    // REGISTRY rather than from the attachment. The previous code called
                    // _hull addEventHandler ["Drowned", ...], which is not in the per-object EH enum
                    // at all: every hull threw "Unknown enum value: Drowned", the uncaught error
                    // aborted the forEach, and the success line printed anyway - so nothing was ever
                    // attached while the log claimed otherwise.
                    //
                    // A bare mission handler would be no good either: it also fires for depot stock
                    // inside createVehicle, before MISSION_CORE_TANK_HOME and the park-list entry
                    // exist, so no variable gate can keep it away from a parked hull. So the handler
                    // ignores anything not in the registry, and the registry is populated HERE and
                    // only here - at the assault materialize step, once those variables do exist.
                    // Factory/depot stock and passive delivery convoys are therefore never in it,
                    // so a submerged parked hull stays invisible to this system, which was the point.
                    if (_sAssault) then {
                        if (!isNil "MISSION_CORE_fnc_vehicleDrowned") then {
                            // Registration, pruning and handler installation all live in the helper -
                            // this is no longer the only writer of the registry, it is just one caller.
                            if (!isNil "MISSION_CORE_fnc_drownedWatch") then {
                                [_vehs, format ["convoy %1 -> %2", _sCid, _sTarget]] call MISSION_CORE_fnc_drownedWatch;
                            };
                        } else {
                            diag_log "DROWN-EH: handler not compiled - assault tanks get no drowned recovery";
                        };
                    };
                    // WRECK-REAPER ECONOMY STAMP. The AI-wreck reaper (fn_safeVehicleSpawn) is
                    // armed on every tracked hull, so it needs to know which hulls are battlefield
                    // casualties and which are POOL/ECONOMY stock. Only an assault column is a
                    // casualty. A passive delivery is armor the pool ledger has already spent and
                    // the player paid for - deleting one would drain the pool with no accounting
                    // and no replacement, because the Killed -> requestArmorReinforcement path only
                    // fires on destruction, not on an abandoned-but-alive hull. Same split as the
                    // Drowned EH above, for the same reason.
                    { if (!isNull _x) then { _x setVariable ["MISSION_CORE_ECONOMY_ARMOR", !_sAssault]; }; } forEach _vehs;
    [_vehs, _grp]
};

// BAIL CREW (action): a materialised tank that is combat-crippled has its
// crew bail, form a runner group, and MOVE to the nearest friendly marker to
// despawn (the runner script writes it off). Returns nothing - the caller
// (fn_tankShipmentTick) owns the MBT write-off accounting.
MISSION_CORE_fnc_tankBailCrew = {
    params ["_tank", "_sSide", "_sDepot"];
                        private _tankCrew = crew _tank;
                        if (count _tankCrew > 0) then {
                            // This bail is ORDERED, not an abandonment: the write-off path below
                            // accounts the lost delivery itself. Suppress the get-out handler so it
                            // does not also resolve the hull and double-account the shipment.
                            _tank setVariable ["MISSION_CORE_GETOUT_SUPPRESS", true];
                            { unassignVehicle _x; _x leaveVehicle _tank; [_x] orderGetIn false; _x action ["getOut", _tank]; } forEach _tankCrew;
                            sleep 0.3;
                            private _runnerGrp = createGroup _sSide;
                            { if (!isNull _x) then { [_x] joinSilent _runnerGrp; }; } forEach _tankCrew;
                            if ({ alive _x } count units _runnerGrp > 0) then {
                                // Run to the NEAREST friendly marker (same side as the convoy).
                                private _frends = MISSION_CORE_CACHED_POSITIONS select { (_x select 4) == _sSide };
                                private _fb = [];
                                if (count _frends > 0) then {
                                    private _sb = [_frends, [], { (_x select 1) distance2D (getPos leader _runnerGrp) }, "ASCEND"] call BIS_fnc_sortBy;
                                    if (count _sb > 0) then { _fb = _sb select 0; };
                                };
                                private _targetPos = if (count _fb > 0) then { (_fb select 1) } else { getPos leader _runnerGrp };
                                _runnerGrp setVariable ["MISSION_CORE_WRITEOFF", true];
                                private _fwp = _runnerGrp addWaypoint [_targetPos, 40];
                                _fwp setWaypointType "MOVE";
                                _fwp setWaypointSpeed "NORMAL";
                                _fwp setWaypointBehaviour "CARELESS";
                                _fwp setWaypointScript "fnc\commander\transport_tankWriteoff.sqf";
                                _runnerGrp setCurrentWaypoint _fwp;
                                diag_log format ["DYNAMIC TANK: %1 crew bailed (write-off) - running to %2", _sDepot, if (count _fb > 0) then { _fb select 0 } else { "home" }];
                            };
                        };
};
