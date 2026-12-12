// =====================================================================
// ASSAULT ACTION - the ACTION tier of the REDFOR assault domain.
//
// These helpers field the physical assault: spawn a column of factory tanks,
// commit the delivered tank columns into the push, and spawn the infantry
// waves that ride to the target and lay their MOVE/SAD/UNLOAD waypoints.
// They are handed targets/positions already chosen by the LOGIC in
// fn_aiAssaultLoop.sqf and never decide WHETHER a marker attacks or WHAT it
// attacks.
// =====================================================================

// SPAWN ABSTRACT-DELIVERED TANK COLUMN (action): tanks whose shipment never
// materialized (no player nearby) are spawned here so the assault still gets
// its full delivered force. Returns the column group, or grpNull when no MBT
// class exists.
MISSION_CORE_fnc_assaultSpawnTankColumn = {
    params ["_sourcePos", "_sourceName", "_missing", "_targetPos"];
    private _col = grpNull;
                            private _mbtClasses = (MISSION_CORE_REDFOR_DATA select 7) getOrDefault ["mbt", []];
                            if (count _mbtClasses > 0) then {
                                _col = createGroup EAST;
                                private _colVehs = [];
                                private _spawnPos = [_sourcePos, [150, 150], 15] call MISSION_CORE_fnc_findVehiclePos;
                                if (count _spawnPos < 2) then { _spawnPos = _sourcePos; };
                                if (count _spawnPos == 2) then { _spawnPos pushBack 0; };
                                // Column the abstract-delivered tanks on the road so the assault force
                                // appears as a line of armor driving in, not a stack on one spot.
                                private _colSpots = [_spawnPos, [150, 150], _missing, 20] call MISSION_CORE_fnc_findVehicleColumnPos;
                                for "_mc" from 1 to _missing do {
                                    private _spot = if (_mc - 1 < count _colSpots) then { _colSpots select (_mc - 1) } else { _spawnPos };
                                    if (count _spot == 2) then { _spot pushBack 0; };
                                    private _tv = [selectRandom _mbtClasses, _spot] call MISSION_CORE_fnc_safeVehicleSpawn;
                                    if (isNull _tv) then { continue; };
                                    _col addVehicle _tv;
                                    _colVehs pushBack _tv;
                                    for "_tc" from 1 to 3 do { _col createUnit ["O_crew_F", _spot, [], 0, "NONE"]; };
                                };
                                private _crew1 = units _col;
                                private _ci = 0;
                                {
                                    private _cg = _crew1 select [_ci, 3]; _ci = _ci + 3;
                                    if (count _cg > 0 && { isNull (driver _x) }) then { (_cg select 0) moveInDriver _x; };
                                    if (count _cg > 1 && { isNull (gunner _x) }) then { (_cg select 1) moveInGunner _x; };
                                    if (count _cg > 2 && { isNull (commander _x) }) then { (_cg select 2) moveInCommander _x; };
                                } forEach _colVehs;
                                _col setBehaviour "AWARE"; _col setCombatMode "RED"; _col setSpeedMode "FULL";
                                _col setVariable ["MISSION_CORE_REDFOR", true];
                                _col setVariable ["MISSION_CORE_ORIGIN_MARKER", _sourceName];
                                if (isNil "MISSION_CORE_SPAWNED_GROUPS") then { MISSION_CORE_SPAWNED_GROUPS = []; };
                                MISSION_CORE_SPAWNED_GROUPS pushBack _col;
                                // Track the assault tanks under the ordered-vehicle cleanup: they are
                                // ordered (sendCounterAttack below) to leave spawn for _targetPos; one
                                // that never leaves is recycled and its slot freed.
                                { [_x, _targetPos] call MISSION_CORE_fnc_tagOrderedVehicle; } forEach _colVehs;
                                _tankGroups pushBack _col;
                                diag_log format ["AI ASSAULT: %1 spawned %2 abstract-delivered tanks into the assault on %3", _sourceName, _missing, _targetName];
                            };
    _col
};

// COMMIT TANK COLUMNS (action): order every delivered column into the push -
// ORDER=counterattack, SAD via sendCounterAttack, and drive in formation
// behind the lead tank (doFollow).
MISSION_CORE_fnc_assaultCommitTankColumns = {
    params ["_tankGroups", "_targetPos", "_targetSize"];
                        {
                            if (!isNull _x && { count units _x > 0 } && { alive leader _x }) then {
                                _x setVariable ["MISSION_CORE_ORDER", "counterattack"];
                                // Committed to the assault - exempt from the "target no longer
                                // contested" neighbor cleanup (same rule as joined foot patrols).
                                _x setVariable ["MISSION_CORE_ASSAULT_GROUP", true];
                                [_x, _targetPos, _targetSize, "YELLOW", "counterattack"] call MISSION_CORE_fnc_sendCounterAttack;
                                // PERMANENT RULE (ARMOR FORMATION): every column committed to the
                                // assault drives in formation behind its lead tank (doFollow), not
                                // each tank free-driving to the target. The leader himself is skipped.
                                private _fLdr = leader _x;
                                { if (_x != _fLdr) then { _x doFollow _fLdr; }; } forEach units _x;
                            };
                        } forEach _tankGroups;
};

// SPAWN WAVES (action): spawn the infantry waves (capped by the foot-squad
// cap), mount them on trucks, and lay each wave's MOVE / SAD / ring / UNLOAD
// waypoints. Returns @[_assaultWaves, _waveTrucks, _waveDrvGroups].
MISSION_CORE_fnc_assaultSpawnWaves = {
    params ["_sourcePos", "_sourceName", "_importance", "_infPool", "_targetPos", "_targetSize"];
                    private _assaultWaves = [];
                    private _waveTrucks = [];
                    private _waveDrvGroups = [];
                    for "_w" from 1 to (1 + _importance) do {
                        // Respect the per-side foot-squad cap: stop spawning waves once 10 alive
                        // foot squads exist for this side (the assault never floods past the cap).
                        if (([EAST] call MISSION_CORE_fnc_countFootSquads) >= (["footSquadCapSquads", 10] call MISSION_CORE_fnc_tune)) exitWith {};
                        private _wavePos = [_sourcePos getPos [300 + random 200, random 360]] call MISSION_CORE_fnc_ensureLandPos;
                        private _waveGrp = grpNull;
                        if (count _infPool > 0) then {
                            private _tmpl = _infPool select floor (random (count _infPool));
                            _waveGrp = [(_tmpl select 0), _wavePos, EAST, MISSION_CORE_REDFOR_DATA select 3, "AWARE", "FULL", _importance, _sourcePos, [200, 200]] call MISSION_CORE_fnc_spawnGroup;
                        } else {
                            _waveGrp = createGroup EAST;
                            private _unitPool = (MISSION_CORE_REDFOR_DATA select 19) select { [_x] call MISSION_CORE_fnc_isCombatMan };
                            if (count _unitPool == 0) then { _unitPool = ["O_Soldier_F"]; };
                            for "_u" from 1 to (4 + _importance) do {
                                _waveGrp createUnit [selectRandom _unitPool, _wavePos, [], 0, "FORM"];
                            };
                        };
                        if (isNull _waveGrp) then { continue; };
                        _waveGrp setVariable ["MISSION_CORE_REDFOR", true];
                        _waveGrp setVariable ["MISSION_CORE_ORIGIN_MARKER", _sourceName];
                        _waveGrp setBehaviour "AWARE";
                        _waveGrp setCombatMode "RED";
                        _waveGrp setSpeedMode "FULL";
                        // spawnGroup seeded this REDFOR group with a patrol MOVE+CYCLE route. The wave
                        // must NEVER ride to the assault carrying that cycle: combat waypoints added
                        // after a CYCLE get looped back to the waypoint following it once the SAD
                        // completes, so dismounted squads run back out to the unload ring (~400m) and
                        // then back in, and the old patrol waypoints stay visible on the group. Clear
                        // the whole patrol route so the wave runs exactly [ring MOVE -> SAD].
                        [_waveGrp] call MISSION_CORE_fnc_clearGroupWaypoints;
                        // Foot waves ride a wheeled truck to the target, then pause at the stand-off
                        // ring just OUTSIDE the marker's edge and EJECT to assault on foot. Gun
                        // mounts fight from the vehicle and never eject (crew stays in). The truck's
                        // dedicated driver group STOPS at the ring (TRANSPORT UNLOAD) so the pause
                        // is a real halt; a per-wave controller waits for the truck to cross the
                        // ring, holds 1.5s, then ejects everyone. No GETOUT waypoint - ejection is
                        // timed by the controller, and AUTOCOMBAT is off while riding so nobody
                        // bails out mid-ride.
                        [_waveGrp, EAST, _wavePos] call MISSION_CORE_fnc_mountInfantry;
                        private _waveTruck = vehicle leader _waveGrp;
                        private _waveDrvGrp = _waveTruck getVariable ["MISSION_CORE_DRIVER_GROUP", grpNull];
                        private _wa2 = _targetSize select 0;
                        private _wb2 = if (count _targetSize > 1) then { _targetSize select 1 } else { _wa2 };
                        // Completion radius = the marker's biggest axis (half of its largest
                        // dimension) for BOTH square and ellipse markers. For a square that is
                        // simply the larger half-edge; for an ellipse it equals the semi-major
                        // axis. Either way it is an upper bound on the per-direction edge
                        // distance, so trucks stop comfortably outside the whole marker area.
                        private _wRad = _wa2 max _wb2;
                        private _wUnload = _wRad + 100;
                        if ([_waveTruck] call MISSION_CORE_fnc_hasMountedGun) then {
                            // Gun truck - crew stays in, drives to the edge ring, then SAD
                            private _wpM = _waveGrp addWaypoint [_targetPos, _wUnload];
                            _wpM setWaypointType "MOVE";
                            _wpM setWaypointSpeed "FULL";
                            _wpM setWaypointBehaviour "AWARE";
                            private _wpS = _waveGrp addWaypoint [_targetPos, 100];
                            _wpS setWaypointType "SAD";
                            _wpS setWaypointSpeed "FULL";
                            _wpS setWaypointBehaviour "COMBAT";
                            _waveGrp setCurrentWaypoint _wpM;
                        } else {
                            // Soft cargo truck - ride to the stand-off ring, then dismount on arrival.
                            // The unload fires via a waypoint script (matching the recruit menu): the
                            // moment the group reaches the ring waypoint, transport_assaultUnload.sqf
                            // ejects every rider, relocks cargo, and lets the SAD waypoint take over.
                            _waveGrp setCombatMode "GREEN";
                            { if (vehicle _x == _waveTruck) then { _x disableAI "AUTOCOMBAT"; }; } forEach units _waveGrp;
                            private _wpRing = _waveGrp addWaypoint [_targetPos, _wUnload];
                            _wpRing setWaypointType "MOVE";
                            _wpRing setWaypointSpeed "FULL";
                            _wpRing setWaypointBehaviour "AWARE";
                            _wpRing setWaypointScript "fnc\commander\transport_assaultUnload.sqf";
                            if (!isNull _waveDrvGrp) then {
                                // MOVE first (pre-1.22 rule), then TRANSPORT UNLOAD at the ring.
                                private _wpDrvMove = _waveDrvGrp addWaypoint [_targetPos, _wUnload];
                                _wpDrvMove setWaypointType "MOVE";
                                _wpDrvMove setWaypointSpeed "FULL";
                                _wpDrvMove setWaypointBehaviour "CARELESS";
                                private _wpTUnload = _waveDrvGrp addWaypoint [_targetPos, _wUnload];
                                _wpTUnload setWaypointType "TR UNLOAD";
                                _wpTUnload setWaypointSpeed "FULL";
                                _wpTUnload setWaypointBehaviour "CARELESS";
                                _waveDrvGrp setCombatMode "GREEN";
                                _waveDrvGrp setBehaviour "CARELESS";
                                _waveDrvGrp setCurrentWaypoint _wpDrvMove;
                                _waveTrucks pushBack _waveTruck;
                                _waveDrvGroups pushBack _waveDrvGrp;
                            };
                            private _wpS = _waveGrp addWaypoint [_targetPos, 100];
                            _wpS setWaypointType "SAD";
                            _wpS setWaypointSpeed "FULL";
                            _wpS setWaypointBehaviour "COMBAT";
                            _waveGrp setCurrentWaypoint _wpRing;
                        };
                        _assaultWaves pushBack _waveGrp;
                        // Register the wave in the global spawn registry so the per-side foot-squad
                        // cap (countFootSquads) counts this wave before the loop spawns the next one,
                        // and so the wave obeys normal cleanup. Without this the cap check at the top
                        // of the loop never saw waves 2+, letting one assault overshoot the cap.
                        if (isNil "MISSION_CORE_SPAWNED_GROUPS") then { MISSION_CORE_SPAWNED_GROUPS = []; };
                        MISSION_CORE_SPAWNED_GROUPS pushBack _waveGrp;
                    };
    [_assaultWaves, _waveTrucks, _waveDrvGroups]
};
