// =====================================================================
// TERRAIN ROUTER - SYNCHRONOUS DRY-LAND FALLBACK
//
// WHAT THIS IS: a bounded, deterministic, agent-free fallback used ONLY when the road
// router (fn_supplyRoutes.sqf routePlan) cannot find a route between two markers. Where
// routePlan would straight-fall to a 3-point line, this draws a curve that stays on dry
// land and bends around water, then hands back the exact same [_path, _cum, _dist] shape
// straightPlan does, so a caller can swap one for the other without changing anything else.
//
// WHY NOT calculatePath: it spawns a live agent per call, is asynchronous (the path
// arrives on a PathCalculated event handler, not as a return value), returns only the
// first segment for long distances, and is non-deterministic - none of which can sit on
// the synchronous routePlan path the abstract legs are built around. See the design note
// in MISSION_RULES.md. This router is synchronous, cacheable and keeps to the mission's
// retry/budget idiom instead.
//
// SCOPE: troop legs and armour ORDER plans (fn_abstractLeg, later fn_requestArmorReinforcement).
// Supplies deliberately keep their straight fallback - this touch nothing in the supply path.
//
// THE ALGORITHM: a coarse 8-connected A* over a padded bounding box around the straight
// line, water cells blocked, then a line-of-sight string-pull and one Chaikin pass so the
// result is a curve rather than a staircase. Every stage is bounded: a cell budget sizes
// the grid, an expansion cap bounds the search, and any overflow returns an empty plan so
// the caller simply keeps its existing straight line. The failure mode is "no improvement",
// never a broken route.
//
// NOTE: SQF code blocks do NOT close over the scope they are defined in, so the helper
// below is a top-level function taking everything it needs as arguments - never an inline
// lambda reaching for this file's caller's locals.
// =====================================================================

// Is the straight segment A->B free of water, sampled every _step metres?
// Points are 2D [x,y]. Returns true when the whole segment is dry.
MISSION_CORE_fnc_terrainClear2D = {
    params ["_a", "_b", ["_step", 25]];
    private _ax = _a select 0; private _ay = _a select 1;
    private _bx = _b select 0; private _by = _b select 1;
    private _d = [_ax, _ay] distance2D [_bx, _by];
    if (_d <= _step) exitWith { !(surfaceIsWater [_bx, _by]) };
    private _n = (floor (_d / _step)) max 1;
    private _clear = true;
    private _i = 1;
    while { (_i <= _n) && _clear } do {
        private _t = _i / _n;
        if (surfaceIsWater [_ax + ((_bx - _ax) * _t), _ay + ((_by - _ay) * _t)]) then { _clear = false; };
        _i = _i + 1;
    };
    _clear
};

// A synchronous dry-land route between two positions. Returns [_path, _cum, _dist] - the
// SAME shape as MISSION_CORE_fnc_straightPlan - or [[], [], 0] when no dry corridor exists
// within budget (the caller keeps its straight line). Cached per quantised endpoint pair,
// misses included, so a refused pair never re-runs the search.
MISSION_CORE_fnc_terrainRoute = {
    params ["_fromPos", "_toPos"];
    if !(_fromPos isEqualType []) exitWith { [[], [], 0] };
    if !(_toPos isEqualType []) exitWith { [[], [], 0] };
    if ((["terrainRouteEnabled", 1] call MISSION_CORE_fnc_tune) <= 0) exitWith { [[], [], 0] };

    private _fx = _fromPos select 0; private _fy = _fromPos select 1;
    private _tx = _toPos select 0; private _ty = _toPos select 1;
    if (([_fx, _fy] distance2D [_tx, _ty]) < 50) exitWith { [[], [], 0] };

    if (isNil "MISSION_CORE_TERRAIN_ROUTE_CACHE") then { MISSION_CORE_TERRAIN_ROUTE_CACHE = createHashMap; };
    private _key = format ["T%1_%2_%3_%4", floor (_fx / 50), floor (_fy / 50), floor (_tx / 50), floor (_ty / 50)];
    private _hit = MISSION_CORE_TERRAIN_ROUTE_CACHE getOrDefault [_key, []];
    if ((_hit isEqualType []) && { count _hit == 3 }) exitWith { _hit };

    private _result = [[], [], 0];

    // ---- grid around the straight line ----
    private _pad = 250;
    private _minX = (_fx min _tx) - _pad;
    private _maxX = (_fx max _tx) + _pad;
    private _minY = (_fy min _ty) - _pad;
    private _maxY = (_fy max _ty) + _pad;
    private _spanX = (_maxX - _minX) max 1;
    private _spanY = (_maxY - _minY) max 1;

    private _maxCells = ["terrainRouteMaxCells", 2500] call MISSION_CORE_fnc_tune;
    if !(_maxCells isEqualType 1) then { _maxCells = 2500; };
    if (_maxCells < 200) then { _maxCells = 200; };
    // Coarsen only as far as the budget forces; 50m floor keeps the curve from cutting corners.
    private _cell = sqrt ((_spanX * _spanY) / _maxCells);
    if (_cell < 50) then { _cell = 50; };
    if (_cell > 250) then { _cell = 250; };
    private _nx = (floor (_spanX / _cell)) + 1;
    private _ny = (floor (_spanY / _cell)) + 1;
    // Hard guard: if even the capped cell size leaves more cells than the budget allows (an
    // extreme end-to-end haul), refuse rather than build a grid that would stall the tick.
    // Refusing is safe - the caller keeps its straight line - and the miss is cached.
    if ((_nx * _ny) > (_maxCells * 4)) exitWith {
        MISSION_CORE_TERRAIN_ROUTE_CACHE set [_key, [[], [], 0]];
        [[], [], 0]
    };

    // Water mask, then a "next to water" mask used as a soft cost so the path prefers to
    // hug the shoreline rather than run parallel to it at the last free cell.
    private _blocked = [];
    for "_iy" from 0 to (_ny - 1) do {
        for "_ix" from 0 to (_nx - 1) do {
            _blocked pushBack (surfaceIsWater [_minX + ((_ix + 0.5) * _cell), _minY + ((_iy + 0.5) * _cell)]);
        };
    };
    private _near = [];
    for "_iy" from 0 to (_ny - 1) do {
        for "_ix" from 0 to (_nx - 1) do {
            private _idx = (_iy * _nx) + _ix;
            private _n = false;
            if ((_ix > 0) && { _blocked select (_idx - 1) }) then { _n = true; };
            if ((!_n) && (_ix < (_nx - 1)) && { _blocked select (_idx + 1) }) then { _n = true; };
            if ((!_n) && (_iy > 0) && { _blocked select (_idx - _nx) }) then { _n = true; };
            if ((!_n) && (_iy < (_ny - 1)) && { _blocked select (_idx + _nx) }) then { _n = true; };
            _near pushBack _n;
        };
    };

    private _startIx = (floor ((_fx - _minX) / _cell)) max 0 min (_nx - 1);
    private _startIy = (floor ((_fy - _minY) / _cell)) max 0 min (_ny - 1);
    private _endIx = (floor ((_tx - _minX) / _cell)) max 0 min (_nx - 1);
    private _endIy = (floor ((_ty - _minY) / _cell)) max 0 min (_ny - 1);
    private _startIdx = (_startIy * _nx) + _startIx;
    private _endIdx = (_endIy * _nx) + _endIx;

    private _solved = false;
    private _pts2 = [];

    // If either endpoint sits on water there is no dry-land premise to solve against - bail
    // to the caller's straight line rather than inventing a shore-to-shore crossing.
    if (!(_blocked select _startIdx) && { !(_blocked select _endIdx) }) then {
        private _open = [[ (sqrt (((_endIx - _startIx) ^ 2) + ((_endIy - _startIy) ^ 2))), _startIdx ]];
        private _g = createHashMap;
        private _came = createHashMap;
        private _closed = createHashMap;
        _g set [str _startIdx, 0];

        private _maxExp = ["terrainRouteMaxExpansions", 8000] call MISSION_CORE_fnc_tune;
        if !(_maxExp isEqualType 1) then { _maxExp = 8000; };
        if (_maxExp < 100) then { _maxExp = 100; };
        private _expansions = 0;
        private _found = false;

        while { ((count _open) > 0) && { _expansions < _maxExp } && { !_found } } do {
            // Pop the lowest-f open node. Linear scan: the grid is small and this is a rare,
            // cached fallback, so a heap is not worth the code.
            private _bestPos = 0;
            private _bestF = (_open select 0) select 0;
            private _oi = 1;
            while { _oi < (count _open) } do {
                private _of = (_open select _oi) select 0;
                if (_of < _bestF) then { _bestF = _of; _bestPos = _oi; };
                _oi = _oi + 1;
            };
            private _curIdx = (_open select _bestPos) select 1;
            _open deleteAt _bestPos;

            if !(_closed getOrDefault [str _curIdx, false]) then {
                _closed set [str _curIdx, true];
                if (_curIdx == _endIdx) then {
                    _found = true;
                } else {
                    _expansions = _expansions + 1;
                    private _cix = _curIdx mod _nx;
                    private _ciy = floor (_curIdx / _nx);
                    private _cg = _g getOrDefault [str _curIdx, 0];
                    for "_d" from -1 to 1 do {
                        for "_e" from -1 to 1 do {
                            if (!((_d == 0) && (_e == 0)) && { !_found }) then {
                                private _nix = _cix + _e;
                                private _niy = _ciy + _d;
                                if ((_nix >= 0) && (_nix < _nx) && (_niy >= 0) && (_niy < _ny)) then {
                                    private _nIdx = (_niy * _nx) + _nix;
                                    if !(_blocked select _nIdx) then {
                                        // No corner-cutting: a diagonal move needs both adjacent orthogonals free.
                                        private _ok = true;
                                        if ((_d != 0) && (_e != 0)) then {
                                            if (_blocked select ((_ciy * _nx) + _nix)) then { _ok = false; };
                                            if (_ok && { _blocked select ((_niy * _nx) + _cix) }) then { _ok = false; };
                                        };
                                        if (_ok) then {
                                            private _stepC = if ((_d != 0) && (_e != 0)) then { 1.41421 } else { 1 };
                                            if (_near select _nIdx) then { _stepC = _stepC + 0.4; };
                                            private _tent = _cg + _stepC;
                                            private _oldg = _g getOrDefault [str _nIdx, -1];
                                            if ((_oldg < 0) || { _tent < _oldg }) then {
                                                _g set [str _nIdx, _tent];
                                                _came set [str _nIdx, _curIdx];
                                                private _dxh = _endIx - _nix;
                                                private _dyh = _endIy - _niy;
                                                _open pushBack [_tent + (sqrt ((_dxh ^ 2) + (_dyh ^ 2))), _nIdx];
                                                if (_nIdx == _endIdx) then { _found = true; };
                                            };
                                        };
                                    };
                                };
                            };
                        };
                    };
                };
            };
        };

        if (_found) then {
            private _rev = [];
            private _node = _endIdx;
            private _guard = 0;
            while { (_node >= 0) && { _guard <= (count _blocked) } } do {
                _guard = _guard + 1;
                _rev pushBack _node;
                _node = _came getOrDefault [str _node, -1];
            };
            private _ri = (count _rev) - 1;
            while { _ri >= 0 } do {
                private _id = _rev select _ri;
                private _ix = _id mod _nx;
                private _iy = floor (_id / _nx);
                _pts2 pushBack [_minX + ((_ix + 0.5) * _cell), _minY + ((_iy + 0.5) * _cell)];
                _ri = _ri - 1;
            };
            if ((count _pts2) >= 2) then { _solved = true; };
        };
    };

    if (_solved) then {
        // ---- string-pull: keep only the corners, dropping any point with clear line of sight ----
        private _pulled = [0];
        private _a = 0;
        private _j = 1;
        private _los = (_cell * 0.5) max 12;
        while { _j < (count _pts2) } do {
            if ([(_pts2 select _a), (_pts2 select _j), _los] call MISSION_CORE_fnc_terrainClear2D) then {
                _j = _j + 1;
            } else {
                private _newA = _j - 1;
                if (_newA == _a) then { _a = _j; _j = _j + 1; } else { _a = _newA; };
                _pulled pushBack _a;
            };
        };
        _pulled pushBack ((count _pts2) - 1);
        private _ptsPulled = [];
        private _lastP = -1;
        private _pi = 0;
        while { _pi < (count _pulled) } do {
            private _ixP = _pulled select _pi;
            if (_ixP != _lastP) then { _ptsPulled pushBack (_pts2 select _ixP); _lastP = _ixP; };
            _pi = _pi + 1;
        };

        // ---- one Chaikin pass to round the staircase ----
        private _sm = [];
        if ((count _ptsPulled) >= 2) then {
            _sm pushBack (_ptsPulled select 0);
            for "_s" from 0 to ((count _ptsPulled) - 2) do {
                private _p0 = _ptsPulled select _s;
                private _p1 = _ptsPulled select (_s + 1);
                _sm pushBack [((_p0 select 0) * 0.75) + ((_p1 select 0) * 0.25), ((_p0 select 1) * 0.75) + ((_p1 select 1) * 0.25)];
                _sm pushBack [((_p0 select 0) * 0.25) + ((_p1 select 0) * 0.75), ((_p0 select 1) * 0.25) + ((_p1 select 1) * 0.75)];
            };
            _sm pushBack (_ptsPulled select ((count _ptsPulled) - 1));
        };
        // Smoothing can round a corner into a water cell; if it did, keep the raw pulled path
        // (still dry) rather than shipping a curve that clips a lake.
        private _smOk = ((count _sm) >= 2) && { (_sm findIf { surfaceIsWater [_x select 0, _x select 1]; }) < 0 };
        private _final2 = if (_smOk) then { _sm } else { _ptsPulled };

        // Pin the exact requested endpoints (the grid only knows cell centres).
        _final2 set [0, [_fx, _fy]];
        _final2 set [(count _final2) - 1, [_tx, _ty]];

        private _path3 = _final2 apply { [_x select 0, _x select 1, 0] };
        private _cumParts = [_path3] call MISSION_CORE_fnc_routeCum;
        private _cum = _cumParts select 0;
        private _dist = _cumParts select 1;
        if (((count _path3) >= 2) && { (count _cum) >= 2 } && { _dist > 0 }) then {
            _result = [_path3, _cum, _dist];
            diag_log format ["TERRAIN ROUTE: %1 -> %2 dry-land fallback (%3m, %4 points, %5 cells)", [_fx, _fy], [_tx, _ty], round _dist, count _path3, count _blocked];
        };
    };

    MISSION_CORE_TERRAIN_ROUTE_CACHE set [_key, _result];
    _result
};
