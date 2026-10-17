
// Recruit-queue gate engine - the ONE place that decides whether the spawn box has room RIGHT NOW.
// It never scans independently: it reuses the exact finders the spawn paths themselves run, with
// the exact object-detection distances those finders use -
//   * groups of vehicles: findVehicleColumnPos (one dry, geometry-light road spot per vehicle,
//     NO parked land vehicle within 40m, buildings/fences/terrain clear within 8m, spots >= 20m
//     apart, no flagged spawn-kill). A group MAY use more spots than the 4-spot pool when it has
//     more hulls - but every spot is inside the marker box.
//   * a single vehicle: the marker's 4-spot pre-built pool. Room exists IFF one of those spots is
//     clear RIGHT NOW; beyond the pool the request QUEUES (no fallback hunt) - the "4 safe spawns
//     then queue the rest" rule.
// Callers pass the SAME _size the spawn will use, so the gate is exactly as strict as the landing
// zone itself - never wider, so a fresh town never reports "occupied" just because ambient
// vehicles far outside the spawn box got scanned in.
//   [_center, _size, _count] call MISSION_CORE_fnc_vehicleSpawnRoom;
// Returns true when all _count vehicles fit, false when the box is full (caller queues).
MISSION_CORE_fnc_vehicleSpawnRoom = {
    params ["_center", ["_size", [200, 200]], ["_count", 1]];
    private _room = true;
    if (_count <= 0) exitWith { _room };
    if (isNil "_center" || { !(_center isEqualType []) } || { count _center < 2 }) exitWith { _room };
    if (_count > 1) then {
        _room = count ([_center, _size, _count, 30] call MISSION_CORE_fnc_findVehicleColumnPos) >= _count;
    } else {
        // Single vehicle: only the marker's pre-built pool counts. When the location has no pool
        // (reinforcement base, HQ point, etc.) fall back to the bounded finder.
        private _info = [_center] call MISSION_CORE_fnc_getSafeVehicleSpawns;
        private _key = _info select 0;
        private _spots = _info select 1;
        if (_key != "") then {
            _room = (_spots findIf { [_x] call MISSION_CORE_fnc_isSafeVehicleSpawnPos } > -1);
        } else {
            private _spot = [_center, _size, 20, 0, false] call MISSION_CORE_fnc_findVehiclePos;
            _room = (count _spot >= 2) && { [_spot] call MISSION_CORE_fnc_isSafeVehicleSpawnPos };
        };
    };
    _room
};

MISSION_CORE_fnc_findVehiclePos = {
    params ["_center", ["_size", [200, 200]], ["_attempts", 20], ["_dir", 0], ["_lax", false]];
    private _a = _size select 0;
    private _b = _size select 1;
    // Small-marker floor: only an axis SMALLER than the tune is widened to it. The search never
    // reaches past this box - no stretching spots kilometres out of town.
    private _floor = ["safeVehicleSpawnRadius", 200] call MISSION_CORE_fnc_tune;
    if (_a < _floor) then { _a = _floor; };
    if (_b < _floor) then { _b = _floor; };
    private _pos = _center;
    private _clear = false;
    // DEAD-VEHICLE SCAN: sweep wrecks inside the safe spawn area (the marker footprint + 25%
    // safety net) and delete ONLY those - never every dead vehicle on the map. A fresh vehicle
    // must never materialize on top of / beside a burned-out hull from an earlier fight.
    [_center, ((_a max _b) * 1.25)] call MISSION_CORE_fnc_clearNearbyWrecks;
    // PERMANENT RULE: anything spawned inside a marker spawns ON the road, facing along it. Tanks,
    // APCs, trucks and transports roll out of a town along its roads instead of materializing in a
    // field. Prefer the best road segment inside the marker footprint (dry, not a flagged-unsafe
    // spawn, clear of hard geometry, >=40m away from parked land vehicles); fall back to the
    // cached pool / bounded scan below when there is no usable road.
    private _roads = _center nearRoads ((_a max _b) * 1.25);
    if (count _roads > 0) then {
        // Only the best road that is ALSO >=40m from any parked or wrecked land vehicle is used:
        // repeated spawns to the same marker must never re-land on the road spot the previous
        // vehicle sits on. A road with armor parked on it does NOT resolve the spawn (queue it).
        private _roadBestClear = _center;
        private _roadScoreClear = 99999;
        private _rMax = ((count _roads) - 1) min (_attempts - 1);
        for "_r" from 0 to _rMax do {
            private _rcand = getPosATL (_roads select _r);
            private _nearBuildings = nearestObjects [_rcand, ["Building", "House", "Strategic", "Fortress", "Wall", "Fence"], 8];
            private _nTerrain = [_rcand, 8] call MISSION_CORE_fnc_countTerrainBlockers;
            private _nearVeh = count ([_rcand, 40] call MISSION_CORE_fnc_landVehiclesNear) > 0;
            private _roadScoreNow = count _nearBuildings + _nTerrain;
            if (!_nearVeh && _roadScoreNow < _roadScoreClear) then { _roadScoreClear = _roadScoreNow; _roadBestClear = _rcand; };
            if (_roadScoreNow <= 1 && { !_nearVeh } && { [_rcand] call MISSION_CORE_fnc_isDryPos } && { !([_rcand] call MISSION_CORE_fnc_isUnsafeVehicleSpawn) }) exitWith {
                _pos = _rcand;
                _clear = true;
            };
        };
        if (!_clear && _roadScoreClear <= 1 && { !([_roadBestClear] call MISSION_CORE_fnc_isUnsafeVehicleSpawn) }) then {
            _pos = _roadBestClear;
            _clear = true;
        };
    };
    if (isNil "MISSION_CORE_SAFE_VEHICLE_SPAWNS") then { MISSION_CORE_SAFE_VEHICLE_SPAWNS = createHashMap; };
    if (isNil "MISSION_CORE_SAFE_SPAWN_INDEX") then { MISSION_CORE_SAFE_SPAWN_INDEX = createHashMap; };
    // Managed 4-spot pool (vehicles only, not troops). A location WITH a pool uses it and nothing
    // else: if no pool spot is clear, return nothing so the caller queues - no 5th-spot hunt.
    private _spotInfo = ["", []];
    if (!_clear && { !_lax }) then { _spotInfo = [_center] call MISSION_CORE_fnc_getSafeVehicleSpawns; };
    private _poolKey = _spotInfo select 0;
    private _poolSpots = _spotInfo select 1;
    if (!_clear && { !_lax } && { _poolKey != "" }) then {
        private _idx = MISSION_CORE_SAFE_SPAWN_INDEX getOrDefault [_poolKey, 0];
        private _n = count _poolSpots;
        if (_n > 0) then {
            for "_k" from 0 to (_n - 1) do {
                private _spot = _poolSpots select ((_idx + _k) mod _n);
                if ([_spot] call MISSION_CORE_fnc_isSafeVehicleSpawnPos) exitWith {
                    MISSION_CORE_SAFE_SPAWN_INDEX set [_poolKey, (_idx + _k + 1) mod _n];
                    _pos = _spot;
                    _clear = true;
                };
            };
        };
        if (!_clear) then { _pos = []; };
    };
    // Bounded random scan - ONLY for troops (_lax) and for locations with no managed pool
    // (reinforcement providers, HQ points, etc.). Vehicles at a full pooled marker never get here:
    // they already returned nothing above, so their caller queues.
    if (!_clear && { _lax || { _poolKey == "" } }) then {
        private _best = _center;
        private _bestScore = 99999;
        private _bestClear = _center;
        private _bestClearScore = 99999;
        private _foundClearCand = false;
        private _clearR = if (_lax) then { 15 } else { 30 };
        private _acceptScore = if (_lax) then { 3 } else { 0 };
        for "_i" from 1 to _attempts do {
            private _ang = random 360;
            private _maxR = ([_a, _b, _ang, _dir] call MISSION_CORE_fnc_ellipseRadius) * 0.9;
            private _r = 0.2 * _maxR + random (0.6 * _maxR);
            private _cand = _center getPos [_r, _ang];
            // Obstacle check: buildings, trees/forest, fences/walls and rocks must stay clear of
            // the spawn. Troops may spawn next to a couple of minor objects.
            private _nearBuildings = nearestObjects [_cand, ["Building", "House", "Strategic", "Fortress", "Wall", "Fence"], _clearR];
            private _nTerrain = [_cand, _clearR] call MISSION_CORE_fnc_countTerrainBlockers;
            private _nearVeh = count ([_cand, 40] call MISSION_CORE_fnc_landVehiclesNear) > 0;
            private _score = count _nearBuildings + _nTerrain;
            if (_score < _bestScore) then { _bestScore = _score; _best = _cand; };
            if (!_nearVeh && _score < _bestClearScore) then { _bestClearScore = _score; _bestClear = _cand; _foundClearCand = true; };
            if (_score <= _acceptScore && { !_nearVeh } && { [_cand] call MISSION_CORE_fnc_isDryPos } && { !([_cand] call MISSION_CORE_fnc_isUnsafeVehicleSpawn) }) exitWith {
                _pos = _cand;
                _clear = true;
            };
        };
        // Vehicles (non-lax): NO fallback. If every candidate is occupied/blocked, return nothing so
        // the caller queues. Troops (_lax) keep the least-obstructed candidate so a dense town
        // still resolves infantry.
        if (!_clear) then {
            if (_lax) then {
                _pos = if (_foundClearCand) then { _bestClear } else { _best };
            } else {
                _pos = [];
            };
        };
    };
    if (count _pos < 2) exitWith { [] };
    [_pos] call MISSION_CORE_fnc_ensureLandPos
};

// Face a freshly spawned land vehicle along the road it sits on. PERMANENT RULE: tanks, APCs,
// trucks and transports must roll out facing the road, not sideways across it. No nearby road:
// leave the default spawn heading untouched.
MISSION_CORE_fnc_alignVehicleToRoad = {
    params ["_veh"];
    if (isNull _veh) exitWith {};
    private _roads = (getPosATL _veh) nearRoads 14;
    if (count _roads > 0) then { _veh setDir (getDir (_roads select 0)); };
};
