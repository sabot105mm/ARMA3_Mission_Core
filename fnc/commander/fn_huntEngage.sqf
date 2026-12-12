// =====================================================================
// HUNT ACTION - executes a player hunt (the ACTION tier of the hunt
// domain). It drives the contingent to the last-known point, sweeps,
// clears buildings on the line and runs the leader-death torch. It draws
// waypoints and moves the squad ONLY - it never decides WHICH group hunts
// and never claims a task. The RULES (director / dispatch / contingent
// ladder / spawn queue) live in fn_huntRules.sqf.
// =====================================================================

// CLEAR HOUSES - when a hunt squad is searching near built-up areas (a player's last-known spot
// in a town, or after losing contact), fan the unitS out into DIFFERENT buildings to clear them:
// each living footman is doMove'd to a random distinct buildingPos, so the squad splits up and
// sweeps multiple houses instead of all stacking at one. Foot units cover the entries, then the
// whole group re-converges on the search center for the ongoing sweep.
MISSION_CORE_fnc_huntClearBuildings = {
    params ["_grp", "_center", ["_radius", 400]];
    if (isNull _grp || { count units _grp == 0 }) exitWith {};
    private _men = units _grp select { alive _x && { vehicle _x == _x && { !(isNull _x) } } };
    if (count _men == 0) exitWith {};

    private _houses = nearestObjects [_center, ["House", "Building", "Strategic", "Fortress"], _radius];
    private _spots = [];
    {
        for "_i" from 0 to 39 do {
            private _p = _x buildingPos _i;
            if (_p isEqualTo [0, 0, 0]) exitWith {};
            _spots pushBack _p;
        };
    } forEach _houses;
    // No buildings here - nothing to clear (caller keeps sweeping blind).
    if (count _spots == 0) exitWith {};

    // Give each man a random, distinct entry/building point. They split up and move in.
    private _cleared = 0;
    {
        if (count _spots == 0) exitWith {};
        private _p = _spots deleteAt (floor (random (count _spots)));
        _x doMove _p;
        _cleared = _cleared + 1;
    } forEach _men;
    _grp setBehaviour "AWARE";
    _grp setCombatMode "RED";
    diag_log format ["PLAYER HUNT: %1 clearing %2 houses (%3 spots) at %4", groupId _grp, count _houses, _cleared, _center];
};

// Hunt leader Killed EH (the "torch"): the sweep samples contact from the group's LIVING LEADER
// ONLY (see huntSeesPlayer), so when the leader goes down the torch must pass to the next alive
// member. The engine auto-promotes a leader on death, but we still switch explicitly (selectLeader
// when the leader slot is dead) and re-arm the EH on the new leader so a chain of leader deaths
// never leaves the sweep reading a dead unit / without the hunt leader state.
MISSION_CORE_fnc_huntLeaderTorch = {
    params ["_dead", "_killer"];
    private _g = group _dead;
    if (isNull _g) exitWith {};
    if ((_g getVariable ["MISSION_CORE_HUNT_KEY", ""]) == "") exitWith {};
    private _alive = units _g select { alive _x };
    if (count _alive == 0) exitWith {};
    if (isNull (leader _g) || { !(alive (leader _g)) }) then { _g selectLeader (_alive select 0); };
    private _new = leader _g;
    if (isNull _new) exitWith {};
    _new setVariable ["MISSION_CORE_PATROLLING", false];
    _new addEventHandler ["Killed", { _this call MISSION_CORE_fnc_huntLeaderTorch; }];
    diag_log format ["PLAYER HUNT: %1 leader down - %2 takes over", groupId _g, name _new];
};

// Sweep controller for one hunt contingent.
MISSION_CORE_fnc_huntSweep = {
    params ["_grp", "_lkp", "_heading", "_side", "_player", "_playerKey", "_srcName", "_srcPos", "_srcD"];
    if (isNull _grp) exitWith {};
    _grp setVariable ["MISSION_CORE_PATROLLING", false];
    leader _grp setVariable ["MISSION_CORE_PATROLLING", false];
    // Arm the leader torch (passes to the next alive member on leader death).
    (leader _grp) addEventHandler ["Killed", { _this call MISSION_CORE_fnc_huntLeaderTorch; }];

    // Transport rule for the hunt:
    //   - Player FAR away     -> mount a transport to close the distance (even a footman far out
    //                            is worth riding toward; the truck unloads well short of contact).
    //   - Player NEAR on foot -> advance barefoot, no trucks - a troop truck rolling up next to a
    //                            nearby footman is cheesy and easy to spot.
    //   - Player in a VEHICLE -> transport allowed (needed to keep pace), no range restriction.
    private _ldr = leader _grp;
    private _playerDist = if (isNull _player) then { _ldr distance2D _lkp } else { _ldr distance2D _player };
    private _targetInVeh = !isNull _player && { vehicle _player != _player };
    private _mounted = vehicle _ldr != _ldr;
    if (!_mounted && { _targetInVeh || { _playerDist >= (["huntMountDist", 700] call MISSION_CORE_fnc_tune) } }) then {
        // Self-drive: the contingent crews its own truck (no spawned driver / dedicated driver group).
        [_grp, _side, getPos _ldr, true] call MISSION_CORE_fnc_mountInfantry;
    };
    _mounted = vehicle _ldr != _ldr;

    // HUNT CONTACT RULE: fight on foot, never from the truck.
    //   - Plain cargo truck (self-driven) -> EVERYONE out, the driver included. The empty truck is
    //                                       left parked + cargo-locked where it stopped.
    //   - Gun truck (gun MRAP)            -> the DRIVER and GUNNER stay mounted as mobile fire
    //                                       support, the CARGO dismounts. Re-embarking is locked out.
    // After the unload the step behaves COMBAT + combat mode RED.
    private _disembark = {
        params ["_g"];
        private _gLdr = leader _g;
        private _v = vehicle _gLdr;
        if (isNull _v || { _v == _gLdr }) exitWith {};
        // Bring the truck to a FULL STOP before ejecting anyone. The arrival/re-spot code can fire
        // while the truck is still rolling toward the contact, and ejecting at speed kills the men.
        // New waypoints assigned right after the drop cancel the doStop so the truck can drive on.
        // Shared stop routine (see fn_stopForDismount.sqf).
        [_v] call MISSION_CORE_fnc_stopForDismount;
        private _keepCrew = [_v] call MISSION_CORE_fnc_hasMountedGun;
        private _gDrv = driver _v;
        _v lock false;
        // Per-unit leaveVehicle is what actually stops the AI re-boarding loop - orderGetIn false
        // and lockCargo alone just make the men yell "get back in" while being refused. It is
        // applied per rider (not _g leaveVehicle) so a kept driver/gunner is never told to leave.
        // A plain truck keeps NO crew - only a gun truck retains its driver+gunner.
        {
            if (_keepCrew && { _x isEqualTo _gDrv }) then { continue; };
            if (_keepCrew && { _x isEqualTo (gunner _v) }) then { continue; };
            if (_keepCrew && { _x isEqualTo (commander _v) }) then { continue; };
            if (vehicle _x != _v) then { continue; };
            unassignVehicle _x;
            _x leaveVehicle _v;
            [_x] orderGetIn false;
            _x action ["getOut", _v];
        } forEach (crew _v);
        sleep 0.6;
        _v lockCargo true;
        _g setCombatMode "RED";
        _g setBehaviour "COMBAT";
        diag_log format ["PLAYER HUNT: %1 dismounted (%2 stayed mounted)", groupId _g, if (_keepCrew) then { "driver+gunner" } else { "nobody" }];
    };

    // Advance to the LKP. The contingent drives its OWN truck now (no dedicated driver group), so
    // this is a plain MOVE for both mounted and on-foot - at arrival _disembark does the unload: a
    // plain truck empties completely (driver included), a gun truck keeps its driver+gunner. No
    // waypoint script is needed and no separate driver group exists to receive a TR UNLOAD.
    // A MOUNTED contingent now stages on a road near _srcPos first, so it clears the source marker
    // before committing to the drive instead of driving straight through it. On-foot contingents
    // have no road to clear and go straight to the LKP.
    private _fromPos = if (!isNil "_srcPos" && { count _srcPos >= 2 }) then { _srcPos } else { getPosATL _grp };
    [_grp, _fromPos, _lkp] call MISSION_CORE_fnc_buildHuntApproachWps;

    // Arrive: wait until the leader reaches the LKP (or timeout).
    private _arrival = time + (["huntSweepSeconds", 600] call MISSION_CORE_fnc_tune);
    waitUntil { sleep 2;
        isNull _grp || { count units _grp == 0 } ||
        { (leader _grp) distance2D _lkp < 150 } ||
        { time > _arrival }
    };

    // Arrival done - get the squad on the ground (gun trucks only now eject their cargo; the
    // driver+gunner stay). No-op when already on foot.
    [_grp] call _disembark;

    // The self-driven truck is left parked + cargo-locked where it stopped - no driver group to
    // send it home (a gun truck keeps its own driver+gunner aboard as fire support).

    // The 10-minute sweep clock starts when the contingent REACHES the player's last known pos.
    private _sweepEnd = time + (["huntSweepSeconds", 600] call MISSION_CORE_fnc_tune);
    private _curLkp = _lkp;
    private _curHead = _heading;

    private _step = 300;
    private _chainWp = {
        params ["_g", "_base", "_head", "_count"];
        [_g] call MISSION_CORE_fnc_clearGroupWaypoints;
        private _wps = [];
        for "_i" from 1 to _count do {
            private _pos = _base getPos [_i * _step, _head];
            private _wp = _g addWaypoint [_pos, 60];
            _wp setWaypointType "MOVE";
            _wp setWaypointSpeed "NORMAL";
            _wp setWaypointBehaviour "COMBAT";
            _wps pushBack _wp;
        };
        _g setCurrentWaypoint (_wps select 0);
        _g setBehaviour "COMBAT";
        _g setCombatMode "RED";
    };

    // Initial sweep chain along the extrapolated heading.
    [_grp, _curLkp, _curHead, 10] call _chainWp;

    if (isNil "MISSION_CORE_HUNT_INTEL") then { MISSION_CORE_HUNT_INTEL = createHashMap; };
    private _lastRetarget = 0;
    private _lastClear = 0;
    while { time < _sweepEnd && { !isNull _grp } && { count units _grp > 0 } && { { alive _x } count units _grp > 0 } } do {
        sleep 8;
        if (isNull _player) then { continue; };

        // ---- Re-spot (REAL contact only) ----
        // The group's ALIVE LEADER is considered to have "seen" the player when it has actual line
        // of sight AND knowsAbout > 0.7. Raw distance is NEVER sight (no wallhacking through a house
        // or a hill). A tiny 30m bump-in radius is the only non-LOS trigger (they practically
        // stepped on him).
        private _ldrS = leader _grp;
        private _sight = !isNull _ldrS && { [_ldrS, _player] call MISSION_CORE_fnc_huntSeesPlayer };
        private _close = (leader _grp) distance2D _player < (["huntReSpotRadius", 30] call MISSION_CORE_fnc_tune);
        if (_sight || _close) then {
            // PUBLISH the real sighting as shared intel immediately. Until this moment no group
            // knew the player's EXACT position (the sweep ran on stale intel/LKP); this hunt squad
            // just ACTUALLY laid eyes on him. Every marked quadrant for his contested marker repoints
            // onto this fresh position right now - no waiting for the next director tick.
            if (isNil "MISSION_CORE_HUNT_INTEL") then { MISSION_CORE_HUNT_INTEL = createHashMap; };
            MISSION_CORE_HUNT_INTEL set [_playerKey, [getPos _player, _curHead, time]];
            if (isNil "MISSION_CORE_PLAYER_LKP") then { MISSION_CORE_PLAYER_LKP = createHashMap; };
            MISSION_CORE_PLAYER_LKP set [_playerKey, [getPos _player, _curHead, time]];
            diag_log format ["PLAYER HUNT: %1 re-sighted player - publishing fresh intel", groupId _grp];
            [_player, getPos _player] call MISSION_CORE_fnc_updateQuadrantsForPlayer;
            // ABORT sweep - engage on foot: never fight from the truck. Gun trucks keep their
            // driver+gunner mounted as fire support and dump the cargo; cargo trucks dump everyone.
            [_grp] call _disembark;
            // The waypoint aims at the last position where a unit could actually see the player
            // (his current pos IS a legit sighted position right now).
            [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
            private _wp = _grp addWaypoint [getPos _player, 40];
            _wp setWaypointType "SAD";
            _wp setWaypointSpeed "FULL";
            _wp setWaypointBehaviour "COMBAT";
            _grp setCurrentWaypoint _wp;
            _grp setBehaviour "COMBAT";
            _grp setCombatMode "RED";

            // Wait for them to shake him again (or kill him): the chase continues ONLY while a
            // member still has LOS+knows, or he is within 30m bump range. No 1500m distance glue.
            private _lastSeen = getPos _player;
            private _escAt = time + 30;
            while { time < _escAt && { !isNull _grp } && { alive _player } && { !isNull _player } } do {
                sleep 5;
                if (isNull _grp) exitWith {};
                private _ldrS2 = leader _grp;
                private _still = !isNull _ldrS2 && { [_ldrS2, _player] call MISSION_CORE_fnc_huntSeesPlayer };
                if (_still || { (leader _grp) distance2D _player < (["huntReSpotRadius", 30] call MISSION_CORE_fnc_tune) }) then {
                    _lastSeen = getPos _player;
                    _escAt = time + 30;
                    [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
                    if (alive _player) then {
                        private _wpE = _grp addWaypoint [getPos _player, 60];
                        _wpE setWaypointType "SAD";
                        _wpE setWaypointSpeed "FULL";
                        _grp setCurrentWaypoint _wpE;
                    };
                };
            };
            if (isNull _grp || { isNull _player } || { !(alive _player) }) then { break; };
            // Contact lost: resume sweeping from WHERE HE WAS LAST SEEN (not his live pos) + the
            // recorded heading. Fresh 10-min clock.
            _curLkp = _lastSeen;
            if (isNil "MISSION_CORE_PLAYER_LKP") then { MISSION_CORE_PLAYER_LKP = createHashMap; };
            _curHead = (MISSION_CORE_PLAYER_LKP getOrDefault [_playerKey, [_curLkp, _heading, 0]]) select 1;
            if (count (MISSION_CORE_HUNT_INTEL getOrDefault [_playerKey, []]) > 0) then {
                private _i = MISSION_CORE_HUNT_INTEL get _playerKey;
                if (time - (_i select 2) <= (["huntIntelDecay", 60] call MISSION_CORE_fnc_tune)) then { _curLkp = _i select 0; _curHead = _i select 1; };
            };
            _sweepEnd = time + (["huntSweepSeconds", 600] call MISSION_CORE_fnc_tune);
            // He was last seen at _curLkp - if a town/compound is here, clear its houses so he
            // can't be hiding inside one while they sweep past outside.
            [_grp, _curLkp] call MISSION_CORE_fnc_huntClearBuildings;
            [_grp, _curLkp, _curHead, 10] call _chainWp;
        } else {
            // ---- Sweeping blind, steered ONLY by stale shared intel ----
            // Every ~45s, if a garrison unit has ACTUALLY sighted the player within the last ~60s
            // (shared intel), nudge the sweep anchor/heading toward that known point. No contact =
            // keep walking the original extrapolated line. NEVER steered from a live player pos.
            if (time > _lastRetarget + (["huntRetargetEvery", 45] call MISSION_CORE_fnc_tune)) then {
                _lastRetarget = time;
                private _intel = MISSION_CORE_HUNT_INTEL getOrDefault [_playerKey, []];
                if (count _intel >= 3 && { (time - (_intel select 2)) <= 60 }) then {
                    private _nb = _curLkp getDir (_intel select 0);
                    [_grp, _curLkp, _nb, 10] call _chainWp;
                };
            };
            // When the squad is walking THROUGH houses on the sweep line, fan out and clear the
            // buildings along the way - keeps them from ignoring whole streets of cover. Throttled
            // to once per ~2min so doMove doesn't re-yank the squad every 8s tick.
            if (time > _lastClear + (["huntClearEvery", 120] call MISSION_CORE_fnc_tune) && { (leader _grp) distance2D _curLkp < 800 }) then {
                _lastClear = time;
                [_grp, getPos (leader _grp)] call MISSION_CORE_fnc_huntClearBuildings;
            };
        };
    };

    // Release THIS squad's hunt slot so a future loiter can dispatch a fresh contingent (other
    // squads hunting the same player stay registered).
    if (isNil "MISSION_CORE_HUNT_ACTIVE") then { MISSION_CORE_HUNT_ACTIVE = createHashMap; };
    private _list = MISSION_CORE_HUNT_ACTIVE getOrDefault [_playerKey, []];
    _list = _list - [_grp];
    MISSION_CORE_HUNT_ACTIVE set [_playerKey, _list];

    // Declared out here, beside the branch that reads them, rather than inside it. The retreat
    // destination is consumed two blocks deeper (in the else), and a private declared inside a then
    // block is not reliably in scope at that depth.
    private _dest = [];
    private _hasDest = false;

    // No re-contact within the window -> retreat to the closest same-side marker, despawn on arrival.
    if (!isNull _grp && { count units _grp > 0 }) then {
        diag_log format ["PLAYER HUNT: contingent %1 sweep over - retreating", groupId _grp];
        // The hunt is over - release ownership so the commander can recommit this squad later.
        _grp setVariable ["MISSION_CORE_HUNT_KEY", ""];
        _grp setVariable ["MISSION_CORE_ORDER", ""];
        _dest = [getPos (leader _grp), _side, [_srcName]] call MISSION_CORE_fnc_getRetreatDest;
        // fn_getRetreatDest answers [0,0,0] for "nowhere to go", but a call that fails partway can
        // leave _dest as something that is not a position at all. Measure nothing until the shape is
        // known: both distance and addWaypoint need three numbers, and handing either a non-position
        // is what produced "0 elements provided, 3 expected" at the distance test and again at the
        // waypoint, with the error reported against addWaypoint and _grp rather than the real cause.
        if (count _dest == 3 && { _dest isEqualType [] }) then {
            _hasDest = count (_dest select { _x isEqualType 0 }) == 3;
        };
        if (!_hasDest || { _dest distance2D [0, 0, 0] < 1 }) then {
            // Nowhere to walk to - the men still go back to the marker the hunt drew them from.
            [_grp, getPos (leader _grp), _srcName] call MISSION_CORE_fnc_retreatPayout;
            [_grp] call MISSION_CORE_fnc_deleteGroupCompletely;
        } else {
            // Record the destination so fn_retreatPayout can resolve which marker these survivors
            // are being credited to on arrival. MISSION_CORE_ORDER is deliberately left "" - the
            // hunt releases ownership so the commander can recommit this squad later, and the
            // despawn sweeper only ever touches groups tagged "retreat".
            _grp setVariable ["MISSION_CORE_RETREAT_DEST", _dest];
            _grp setCombatMode "GREEN";
            _grp setBehaviour "AWARE";
            _grp setSpeedMode "FULL";
            [_grp] call MISSION_CORE_fnc_clearGroupWaypoints;
            private _wp = _grp addWaypoint [_dest, 100];
            _wp setWaypointType "MOVE";
            _wp setWaypointSpeed "FULL";
            // Despawn on arrival - transport_retreatArrive.sqf fires on the MOVE completion.
            _wp setWaypointScript "fnc\commander\transport_retreatArrive.sqf";
            _grp setCurrentWaypoint _wp;
        };
    } else {
        if (!isNull _grp) then { [_grp] call MISSION_CORE_fnc_deleteGroupCompletely; };
    };
};
