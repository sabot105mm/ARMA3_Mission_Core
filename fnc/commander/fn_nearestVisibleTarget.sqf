// Nearest ENEMY unit that _from can ACTUALLY see right now - a real terrain/building LOS check AND
// knowsAbout above the contact threshold, never mere proximity. Used by the arrival-duty SAD to
// anchor a squad on the closest threat it can perceive instead of the bare marker centre.
// Returns objNull when nothing enemy is currently visible.
MISSION_CORE_fnc_nearestVisibleTarget = {
    params ["_from", ["_radius", 900]];
    if (isNull _from) exitWith { objNull };
    private _side = side _from;
    private _knows = ["arrivalSadKnows", 0.7] call MISSION_CORE_fnc_tune;
    private _best = objNull;
    private _bd = 1e10;
    {
        if (isNull _x || { !(alive _x) }) then { continue; };
        if (side _x getFriend _side >= 0.6) then { continue; };
        private _d = _from distance2D _x;
        if (_d >= _bd || { _d > _radius }) then { continue; };
        if (_from knowsAbout _x < _knows) then { continue; };
        if !([_from, _x] call MISSION_CORE_fnc_hasLOS) then { continue; };
        _best = _x;
        _bd = _d;
    } forEach (allUnits select { !isNull _x && { alive _x } });
    _best
};
