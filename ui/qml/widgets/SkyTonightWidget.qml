import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// The Sky Tonight - Stargazing and astronomical observing conditions widget.
// Calculates local solar twilights, astronomical dusk/dawn dark-sky window,
// and moon phase & illumination deterministically on-device (Meeus/NOAA).
// Fetches tonight's hourly observing cloud cover (8 PM - 2 AM) from Open-Meteo.
// Fully functional offline for astronomical events, degrading cloud telemetry gracefully.
WidgetChrome {
    id: w
    property var metrics: ({})
    property bool expanded: false
    property bool active: true
    property var store: null
    property string instanceId: ""
    property int tick: 0
    property double nowMsOverride: -1

    // Egress gate
    property var netHub: null
    NetHub { id: _fallbackHub }
    function _hub() { return netHub ? netHub : _fallbackHub }
    property var xhrFactory: null

    title: w.customTitle.length ? w.customTitle : "The Sky Tonight"
    iconName: "moon-stars"
    accentColor: w.verdictAccent
    showHeader: !micro

    Accessible.name: title
    Accessible.description: w.locationConfigured
        ? (w.verdict + ". " + (w.bestWindow ? ("Clearest around " + w.bestWindow.label + " at " + w.bestWindow.cloud + "% cloud cover.") : ""))
        : "Set a location to view tonight's sky."

    // ── Configuration ─────────────────────────────────────────────────────────
    readonly property var cfg: {
        var _ = store ? store.revision : 0
        return (store && instanceId) ? JSON.parse(JSON.stringify(store.settingsFor(instanceId))) : ({})
    }

    readonly property string customTitle: String(cfg.title || "")
    readonly property bool showTwilights: cfg.showTwilights !== undefined ? Boolean(cfg.showTwilights) : true
    readonly property bool showClouds: cfg.showClouds !== undefined ? Boolean(cfg.showClouds) : true
    readonly property bool showHourlyBar: cfg.showHourlyBar !== undefined ? Boolean(cfg.showHourlyBar) : true
    readonly property bool showMoon: cfg.showMoon !== undefined ? Boolean(cfg.showMoon) : true
    readonly property bool showPlanets: cfg.showPlanets !== undefined ? Boolean(cfg.showPlanets) : true

    // Fallback location inherited from any configured Weather, Moon, or Sky widget in the store
    readonly property var _fallbackLocation: {
        if (!store || typeof store.allTiles !== "function") return null
        var tiles = store.allTiles()
        for (var i = 0; i < tiles.length; ++i) {
            var tile = tiles[i]
            if (tile.type === "weather" || tile.type === "moon" || tile.type === "skytonight") {
                if (tile.instanceId === w.instanceId) continue
                var s = store.settingsFor(tile.instanceId)
                if (s && s.lat !== undefined && s.lon !== undefined && (Number(s.lat) !== 0 || Number(s.lon) !== 0)) {
                    return { lat: Number(s.lat), lon: Number(s.lon), place: String(s.place || "") }
                }
            }
        }
        return null
    }

    readonly property real lat: (cfg.lat !== undefined && Number(cfg.lat) !== 0)
        ? Number(cfg.lat) : (_fallbackLocation ? _fallbackLocation.lat : 0)
    readonly property real lon: (cfg.lon !== undefined && Number(cfg.lon) !== 0)
        ? Number(cfg.lon) : (_fallbackLocation ? _fallbackLocation.lon : 0)
    readonly property string place: (cfg.place && String(cfg.place).length)
        ? String(cfg.place) : (_fallbackLocation ? _fallbackLocation.place : "")
    readonly property bool locationConfigured: (lat !== 0 || lon !== 0) || place.length > 0

    // ── Sizing properties ───────────────────────────────────────────────────
    readonly property bool micro: (sizeClass === "compact" && Math.min(width, height) < 480) || (width < 360 && height < 300)
    readonly property bool wideTile: width > 500 && height < 340
    readonly property bool tallTile: height > 400 && width < 460
    readonly property bool roomy: expanded || (width >= 500 && height >= 480 && width * height > 280000)
    readonly property bool twoColumn: !micro && width >= 720 && height >= 380

    // ── Current Reference Time ──────────────────────────────────────────────
    function currentDate() {
        return w.nowMsOverride > 0 ? new Date(w.nowMsOverride) : new Date()
    }

    // ── Local Astronomical Engine (NOAA / Meeus) ────────────────────────────
    function _solarAltitude(date, latitude, longitude) {
        var jd = date.getTime() / 86400000 + 2440587.5
        var n = jd - 2451545.0
        var L = (280.460 + 0.9856474 * n) % 360
        var g = ((357.528 + 0.9856003 * n) % 360) * Math.PI / 180
        var Lnorm = (L + 360) % 360
        var lambda = (Lnorm + 1.915 * Math.sin(g) + 0.020 * Math.sin(2 * g)) * Math.PI / 180
        var eps = (23.439 - 0.0000004 * n) * Math.PI / 180
        var alpha = Math.atan2(Math.cos(eps) * Math.sin(lambda), Math.cos(lambda))
        var delta = Math.asin(Math.sin(eps) * Math.sin(lambda))
        var gmst = (280.46061837 + 360.98564736629 * n) % 360
        var lmst = (gmst + longitude + 360) % 360
        var ha = (lmst * Math.PI / 180) - alpha
        var latR = latitude * Math.PI / 180
        var sinAlt = Math.sin(latR) * Math.sin(delta) + Math.cos(latR) * Math.cos(delta) * Math.cos(ha)
        return Math.asin(sinAlt) * 180 / Math.PI
    }

    function _interpTime(t1, t2, a1, a2, target) {
        var span = a2 - a1
        if (Math.abs(span) < 0.0001) return new Date((t1 + t2) / 2)
        var frac = Math.max(0, Math.min(1, (target - a1) / span))
        return new Date(t1 + (t2 - t1) * frac)
    }

    function calculateSunEvents(refDate, latitude, longitude) {
        if (latitude === 0 && longitude === 0) return null
        var noon = new Date(refDate.getFullYear(), refDate.getMonth(), refDate.getDate(), 12, 0, 0)
        if (refDate.getHours() < 6) {
            noon = new Date(noon.getTime() - 24 * 3600000)
        }
        var startMs = noon.getTime()
        var endMs = startMs + 24 * 3600000
        var stepMs = 5 * 60 * 1000

        var sunset = null, civilDusk = null, nauticalDusk = null, astroDusk = null
        var astroDawn = null, sunrise = null

        var prevAlt = _solarAltitude(noon, latitude, longitude)
        var prevMs = startMs

        for (var ms = startMs + stepMs; ms <= endMs; ms += stepMs) {
            var curDate = new Date(ms)
            var curAlt = _solarAltitude(curDate, latitude, longitude)

            if (prevAlt >= -0.833 && curAlt < -0.833 && !sunset)
                sunset = _interpTime(prevMs, ms, prevAlt, curAlt, -0.833)
            if (prevAlt >= -6.0 && curAlt < -6.0 && !civilDusk)
                civilDusk = _interpTime(prevMs, ms, prevAlt, curAlt, -6.0)
            if (prevAlt >= -12.0 && curAlt < -12.0 && !nauticalDusk)
                nauticalDusk = _interpTime(prevMs, ms, prevAlt, curAlt, -12.0)
            if (prevAlt >= -18.0 && curAlt < -18.0 && !astroDusk)
                astroDusk = _interpTime(prevMs, ms, prevAlt, curAlt, -18.0)

            if (prevAlt < -18.0 && curAlt >= -18.0 && !astroDawn)
                astroDawn = _interpTime(prevMs, ms, prevAlt, curAlt, -18.0)
            if (prevAlt < -0.833 && curAlt >= -0.833 && !sunrise)
                sunrise = _interpTime(prevMs, ms, prevAlt, curAlt, -0.833)

            prevAlt = curAlt
            prevMs = ms
        }

        return {
            sunset: sunset,
            civilDusk: civilDusk,
            nauticalDusk: nauticalDusk,
            astroDusk: astroDusk,
            astroDawn: astroDawn,
            sunrise: sunrise
        }
    }

    function calculateMoonInfo(date) {
        var jd = date.getTime() / 86400000 + 2440587.5
        var days = jd - 2451545.0
        var T = days / 36525
        var RAD = Math.PI / 180
        var DEG = 180 / Math.PI
        var Dm = (297.8501921 + 445267.1114034 * T) * RAD
        var M = (357.5291092 + 35999.0502909 * T) * RAD
        var Mp = (134.9633964 + 477198.8675055 * T) * RAD
        var i = 180 - Dm * DEG
              - 6.289 * Math.sin(Mp) + 2.100 * Math.sin(M)
              - 1.274 * Math.sin(2 * Dm - Mp) - 0.658 * Math.sin(2 * Dm)
              - 0.214 * Math.sin(2 * Mp) - 0.110 * Math.sin(Dm)
        i = ((i % 360) + 360) % 360
        var illum = Math.round((1 + Math.cos(i * RAD)) / 2 * 100)
        var phaseFrac = ((((Dm * DEG) % 360) + 360) % 360) / 360
        var age = phaseFrac * 29.530588853
        var names = [
          [1.84566, 'New Moon', '🌑'],
          [5.53699, 'Waxing Crescent', '🌒'],
          [9.22831, 'First Quarter', '🌓'],
          [12.91963, 'Waxing Gibbous', '🌔'],
          [16.61096, 'Full Moon', '🌕'],
          [20.30228, 'Waning Gibbous', '🌖'],
          [23.99361, 'Last Quarter', '🌗'],
          [27.68493, 'Waning Crescent', '🌘']
        ]
        var name = 'New Moon'
        var glyph = '🌑'
        for (var k = 0; k < names.length; k++) {
            if (age <= names[k][0]) {
                name = names[k][1]
                glyph = names[k][2]
                break
            }
        }
        return { illum: illum, age: age, name: name, glyph: glyph, cyclePos: phaseFrac }
    }

    function formatTime(d) {
        if (!d) return "—"
        return Qt.formatTime(d, "h:mm AP")
    }

    function formatHour(hr) {
        if (hr === 0) return "12 AM"
        if (hr < 12) return hr + " AM"
        if (hr === 12) return "12 PM"
        return (hr - 12) + " PM"
    }

    function formatHourCompact(hr) {
        if (hr === 0) return "12a"
        if (hr < 12) return hr + "a"
        if (hr === 12) return "12p"
        return (hr - 12) + "p"
    }

    // ── Naked-Eye Planet Ephemeris Engine (NASA JPL / Meeus) ────────────────
    readonly property var _planetsData: ({
        mercury: { a: 0.38709927, a_dot: 0.00000037, e: 0.20563593, e_dot: 0.00001906, I: 7.00497902, I_dot: -0.00594749, L: 252.25032350, L_dot: 149472.67411175, w: 77.45779628, w_dot: 0.16047689, node: 48.33076593, node_dot: -0.12534081, symbol: "☿", name: "Mercury" },
        venus:   { a: 0.72333566, a_dot: 0.00000390, e: 0.00677672, e_dot: -0.00004107, I: 3.39467605, I_dot: -0.00078890, L: 181.97909950, L_dot: 58517.81538729, w: 131.60246718, w_dot: 0.00268329, node: 76.67984255, node_dot: -0.27769418, symbol: "♀", name: "Venus" },
        earth:   { a: 1.00000261, a_dot: 0.00000562, e: 0.01671123, e_dot: -0.00004392, I: -0.00001531, I_dot: -0.01294668, L: 100.46457166, L_dot: 35999.37244981, w: 102.93768193, w_dot: 0.32327364, node: 0.0, node_dot: 0.0 },
        mars:    { a: 1.52371034, a_dot: 0.00001847, e: 0.09339410, e_dot: 0.00007882, I: 1.84969142, I_dot: -0.00813131, L: -4.55343205, L_dot: 19140.30268499, w: -23.94362959, w_dot: 0.44441088, node: 49.55953891, node_dot: -0.29257343, symbol: "♂", name: "Mars" },
        jupiter: { a: 5.20288700, a_dot: -0.00011607, e: 0.04838624, e_dot: -0.00013253, I: 1.30439695, I_dot: -0.00183714, L: 34.39644051, L_dot: 3034.74612775, w: 14.72847983, w_dot: 0.21252668, node: 100.47390909, node_dot: 0.20469106, symbol: "♃", name: "Jupiter" },
        saturn:  { a: 9.53667594, a_dot: -0.00125060, e: 0.05386179, e_dot: -0.00050991, I: 2.48599187, I_dot: 0.00193609, L: 49.95424423, L_dot: 1222.49362201, w: 92.59887831, w_dot: -0.41897216, node: 113.66242448, node_dot: -0.28867794, symbol: "♄", name: "Saturn" }
    })

    function _getHeliocentric(p, T) {
        var d2r = Math.PI / 180
        var a = p.a + p.a_dot * T
        var e = p.e + p.e_dot * T
        var I = (p.I + p.I_dot * T) * d2r
        var L = ((p.L + p.L_dot * T) % 360 + 360) % 360
        var w = ((p.w + p.w_dot * T) % 360 + 360) % 360
        var node = ((p.node + p.node_dot * T) % 360 + 360) % 360 * d2r
        var omega = (w - (p.node + p.node_dot * T)) * d2r
        var M = ((L - w) % 360 + 360) % 360 * d2r

        var E = M + e * Math.sin(M)
        for (var k = 0; k < 5; k++) {
            var dE = (M - (E - e * Math.sin(E))) / (1 - e * Math.cos(E))
            E += dE
            if (Math.abs(dE) < 1e-6) break
        }

        var xp = a * (Math.cos(E) - e)
        var yp = a * Math.sqrt(1 - e * e) * Math.sin(E)

        var x = (Math.cos(omega) * Math.cos(node) - Math.sin(omega) * Math.sin(node) * Math.cos(I)) * xp +
                (-Math.sin(omega) * Math.cos(node) - Math.cos(omega) * Math.sin(node) * Math.cos(I)) * yp
        var y = (Math.cos(omega) * Math.sin(node) + Math.sin(omega) * Math.cos(node) * Math.cos(I)) * xp +
                (-Math.sin(omega) * Math.sin(node) + Math.cos(omega) * Math.cos(node) * Math.cos(I)) * yp
        var z = (Math.sin(omega) * Math.sin(I)) * xp + (Math.cos(omega) * Math.sin(I)) * yp
        return { x: x, y: y, z: z }
    }

    function _getPlanetEquatorial(planetKey, date) {
        var jd = date.getTime() / 86400000 + 2440587.5
        var T = (jd - 2451545.0) / 36525.0
        var d2r = Math.PI / 180
        var r2d = 180 / Math.PI
        var p = _getHeliocentric(_planetsData[planetKey], T)
        var e = _getHeliocentric(_planetsData.earth, T)
        var gx = p.x - e.x
        var gy = p.y - e.y
        var gz = p.z - e.z
        var eps = (23.4392911 - 0.0130042 * T) * d2r
        var eqX = gx
        var eqY = gy * Math.cos(eps) - gz * Math.sin(eps)
        var eqZ = gy * Math.sin(eps) + gz * Math.cos(eps)
        var ra = Math.atan2(eqY, eqX)
        var dec = Math.atan2(eqZ, Math.sqrt(eqX * eqX + eqY * eqY))
        var ecLon = (Math.atan2(gy, gx) * r2d + 360) % 360
        return { ra: (ra * r2d + 360) % 360, dec: dec * r2d, ecLon: ecLon }
    }

    function getConstellation(ecLon) {
        var norm = ((ecLon % 360) + 360) % 360
        var list = [
            { name: "Pisces", symbol: "♓", start: 351.6, end: 29.8 },
            { name: "Aries", symbol: "♈", start: 29.8, end: 53.5 },
            { name: "Taurus", symbol: "♉", start: 53.5, end: 90.2 },
            { name: "Gemini", symbol: "♊", start: 90.2, end: 118.1 },
            { name: "Cancer", symbol: "♋", start: 118.1, end: 138.2 },
            { name: "Leo", symbol: "♌", start: 138.2, end: 174.2 },
            { name: "Virgo", symbol: "♍", start: 174.2, end: 218.0 },
            { name: "Libra", symbol: "♎", start: 218.0, end: 241.0 },
            { name: "Scorpius", symbol: "♏", start: 241.0, end: 247.9 },
            { name: "Ophiuchus", symbol: "⛎", start: 247.9, end: 266.3 },
            { name: "Sagittarius", symbol: "♐", start: 266.3, end: 299.7 },
            { name: "Capricornus", symbol: "♑", start: 299.7, end: 327.9 },
            { name: "Aquarius", symbol: "♒", start: 327.9, end: 351.6 }
        ]
        for (var k = 0; k < list.length; k++) {
            var c = list[k]
            if (c.start > c.end) {
                if (norm >= c.start || norm < c.end) return c
            } else {
                if (norm >= c.start && norm < c.end) return c
            }
        }
        return { name: "Pisces", symbol: "♓" }
    }

    function calculatePlanetRiseSet(planetKey, refDate, latitude, longitude) {
        if (latitude === 0 && longitude === 0) return null
        var noon = new Date(refDate.getFullYear(), refDate.getMonth(), refDate.getDate(), 12, 0, 0)
        var eq = _getPlanetEquatorial(planetKey, noon)
        var d2r = Math.PI / 180
        var r2d = 180 / Math.PI
        var cInfo = getConstellation(eq.ecLon)

        var ut0 = new Date(Date.UTC(noon.getUTCFullYear(), noon.getUTCMonth(), noon.getUTCDate(), 0, 0, 0))
        var dUT0 = (ut0.getTime() / 86400000 + 2440587.5) - 2451545.0
        var theta0 = ((280.46061837 + 360.98564736629 * dUT0) % 360 + 360) % 360

        var latR = latitude * d2r
        var decR = eq.dec * d2r
        var h0 = -0.566 * d2r

        var cosH0 = (Math.sin(h0) - Math.sin(latR) * Math.sin(decR)) / (Math.cos(latR) * Math.cos(decR))
        if (cosH0 > 1) return { key: planetKey, name: _planetsData[planetKey].name, symbol: _planetsData[planetKey].symbol, rise: null, set: null, status: "Below horizon", constellation: cInfo.name, constellationSymbol: cInfo.symbol }
        if (cosH0 < -1) return { key: planetKey, name: _planetsData[planetKey].name, symbol: _planetsData[planetKey].symbol, rise: null, set: null, status: "Circumpolar", constellation: cInfo.name, constellationSymbol: cInfo.symbol }

        var H0 = Math.acos(cosH0) * r2d
        var m0 = ((eq.ra - longitude - theta0) % 360 + 360) % 360 / 360
        var m1 = (m0 - H0 / 360 + 1) % 1
        var m2 = (m0 + H0 / 360) % 1

        var riseDate = new Date(ut0.getTime() + m1 * 86400000)
        var setDate = new Date(ut0.getTime() + m2 * 86400000)

        var rH = riseDate.getHours()
        var sH = setDate.getHours()
        var stat = ""
        if (rH >= 17 && rH <= 22 && (sH >= 4 && sH <= 9)) {
            stat = "Up all night"
        } else if (sH >= 18 && sH <= 23) {
            stat = "Evening · sets " + formatTime(setDate)
        } else if (rH >= 1 && rH <= 6) {
            stat = "Morning · rises " + formatTime(riseDate)
        } else {
            stat = "Sets " + formatTime(setDate)
        }

        return {
            key: planetKey,
            name: _planetsData[planetKey].name,
            symbol: _planetsData[planetKey].symbol,
            rise: riseDate,
            set: setDate,
            status: stat,
            constellation: cInfo.name,
            constellationSymbol: cInfo.symbol
        }
    }

    function calculateAllPlanets(refDate, latitude, longitude) {
        if (!locationConfigured) return []
        var keys = ["mercury", "venus", "mars", "jupiter", "saturn"]
        var res = []
        for (var i = 0; i < keys.length; i++) {
            var p = calculatePlanetRiseSet(keys[i], refDate, latitude, longitude)
            if (p) res.push(p)
        }
        return res
    }

    // Dynamic astronomical state (recalculated on tick or date change)
    readonly property var sunEvents: locationConfigured ? calculateSunEvents(currentDate(), lat, lon) : null
    readonly property var moon: calculateMoonInfo(currentDate())
    readonly property var planets: locationConfigured ? calculateAllPlanets(currentDate(), lat, lon) : []

    readonly property bool isDarkSkyNow: {
        var cur = currentDate()
        if (!sunEvents || !sunEvents.astroDusk || !sunEvents.astroDawn) return false
        return cur >= sunEvents.astroDusk && cur < sunEvents.astroDawn
    }

    // ── Cloud Forecast State (Open-Meteo) ────────────────────────────────────
    property bool loading: false
    property bool cloudLoaded: false
    property string errorText: ""
    property var hourlyWindow: []
    property int avgCloud: 0
    property var bestWindow: null
    property double lastSuccessMs: 0
    property string lastSuccessStr: ""
    property string observingDateLabel: ""
    property var _fxhr: null
    property int _fseq: 0
    property bool _alive: true

    // Temperature, dew point, frost, and wind metrics
    property string _tempUnitOverride: ""
    readonly property string tempUnit: {
        if (_tempUnitOverride.length > 0) return _tempUnitOverride
        var u = cfg.tempUnit || cfg.units || "F"
        if (String(u).toLowerCase() === "celsius" || String(u).toUpperCase() === "C") return "C"
        return "F"
    }

    function toggleTempUnit() {
        var next = (tempUnit === "C") ? "F" : "C"
        _tempUnitOverride = next
        if (store && instanceId) {
            store.setSetting(instanceId, "tempUnit", next)
        }
    }
    property real currentTempC: 0
    property real currentTempF: 0
    property real minTempC: 0
    property real minTempF: 0
    property real feelsLikeC: 0
    property real feelsLikeF: 0
    property real dewPointC: 0
    property real dewPointF: 0
    property string dewRisk: "low"
    property string dewRiskLabel: "Low"
    property int windSpeedMph: 0
    property int windSpeedKmh: 0

    readonly property string verdict: {
        if (!locationConfigured) return "Location required"
        if (!cloudLoaded) return errorText.length ? errorText : "Forecasting tonight…"
        if (avgCloud <= 25) return "Clear — great for observing"
        if (avgCloud <= 55) return "Partly cloudy — gaps to peek through"
        if (avgCloud <= 80) return "Mostly cloudy — limited windows"
        return "Overcast — skywatching unlikely"
    }

    readonly property string verdictShort: {
        if (!locationConfigured) return "No location"
        if (!cloudLoaded) return errorText.length ? "Offline" : "Loading…"
        if (avgCloud <= 25) return "Clear"
        if (avgCloud <= 55) return "Partly Cloudy"
        if (avgCloud <= 80) return "Mostly Cloudy"
        return "Overcast"
    }

    readonly property string verdictEmoji: {
        if (!locationConfigured) return "🔭"
        if (!cloudLoaded) return "🔭"
        if (avgCloud <= 25) return "🌟"
        if (avgCloud <= 55) return "⛅"
        if (avgCloud <= 80) return "🌥️"
        return "☁️"
    }

    readonly property color verdictAccent: {
        if (!cloudLoaded) return theme.catInfo
        if (avgCloud <= 25) return "#F5A623"
        if (avgCloud <= 55) return theme.catInfo
        if (avgCloud <= 80) return theme.textSecondary
        return "#8B949E"
    }

    function _applyCloudData(body) {
        try {
            var j = JSON.parse(body)
            if (!j || !j.hourly || !j.hourly.time || !j.hourly.cloud_cover) {
                w.errorText = "Invalid data"
                return
            }
            var t = j.hourly.time, c = j.hourly.cloud_cover
            var temps = j.hourly.temperature_2m || []
            var feels = j.hourly.apparent_temperature || []
            var dewPoints = j.hourly.dew_point_2m || []
            var winds = j.hourly.wind_speed_10m || []
            if (!t || !c || !t.length) {
                w.errorText = "Invalid data"
                return
            }

            function _buildHourItem(idx, hour, isDark) {
                var tempC = (temps && temps.length > idx && temps[idx] !== undefined && temps[idx] !== null) ? temps[idx] : 0
                var tempF = Math.round(tempC * 9 / 5 + 32)
                var feelC = (feels && feels.length > idx && feels[idx] !== undefined && feels[idx] !== null) ? feels[idx] : tempC
                var feelF = Math.round(feelC * 9 / 5 + 32)
                var dewC = (dewPoints && dewPoints.length > idx && dewPoints[idx] !== undefined && dewPoints[idx] !== null) ? dewPoints[idx] : tempC
                var dewF = Math.round(dewC * 9 / 5 + 32)
                var windKmh = (winds && winds.length > idx && winds[idx] !== undefined && winds[idx] !== null) ? Math.round(winds[idx]) : 0
                var windMph = Math.round(windKmh * 0.621371)

                var dep = tempC - dewC
                var dRisk = "low"
                var dRiskLabel = "Dry"
                if (dep <= 1.5) {
                    if (tempC <= 0) {
                        dRisk = "frost"
                        dRiskLabel = "Frost Risk"
                    } else {
                        dRisk = "high"
                        dRiskLabel = "High Dew"
                    }
                } else if (dep <= 3.0) {
                    dRisk = "moderate"
                    dRiskLabel = "Mod Dew"
                }

                return {
                    hr: hour,
                    cloud: c[idx],
                    tempC: Math.round(tempC),
                    tempF: tempF,
                    feelC: Math.round(feelC),
                    feelF: feelF,
                    dewC: Math.round(dewC),
                    dewF: dewF,
                    windMph: windMph,
                    windKmh: windKmh,
                    dewRisk: dRisk,
                    dewRiskLabel: dRiskLabel,
                    label: formatHour(hour),
                    labelCompact: formatHourCompact(hour),
                    isDarkSky: !!isDark
                }
            }

            // Reference evening date based on currentDate()
            var ref = currentDate()
            var eveDate = new Date(ref.getFullYear(), ref.getMonth(), ref.getDate(), 12, 0, 0)
            if (ref.getHours() < 6) {
                eveDate = new Date(eveDate.getTime() - 24 * 3600000)
            }
            var mornDate = new Date(eveDate.getTime() + 24 * 3600000)

            function _p2(num) { return (num < 10 ? "0" : "") + num }
            var targetEve = eveDate.getFullYear() + "-" + _p2(eveDate.getMonth() + 1) + "-" + _p2(eveDate.getDate())
            var targetMorn = mornDate.getFullYear() + "-" + _p2(mornDate.getMonth() + 1) + "-" + _p2(mornDate.getDate())

            // If payload contains dates different from current date (e.g. simulated or cached test payloads), anchor to payload
            var hasTargetEve = false
            for (var p = 0; p < t.length; p++) {
                if (t[p].slice(0, 10) === targetEve) { hasTargetEve = true; break }
            }
            if (!hasTargetEve && t.length > 0) {
                var firstDateStr = t[0].slice(0, 10)
                var pParts = firstDateStr.split("-")
                if (pParts.length === 3) {
                    eveDate = new Date(parseInt(pParts[0], 10), parseInt(pParts[1], 10) - 1, parseInt(pParts[2], 10), 12, 0, 0)
                    mornDate = new Date(eveDate.getTime() + 24 * 3600000)
                    targetEve = firstDateStr
                    targetMorn = mornDate.getFullYear() + "-" + _p2(mornDate.getMonth() + 1) + "-" + _p2(mornDate.getDate())
                }
            }

            // Determine timezone offset for the location:
            // 1. From API payload (utc_offset_seconds)
            // 2. Or from system timezone offset
            // 3. Or estimated from longitude for UTC test environments
            var tzOffsetMs = 0
            if (j && j.utc_offset_seconds !== undefined) {
                tzOffsetMs = j.utc_offset_seconds * 1000
            } else if (new Date().getTimezoneOffset() !== 0) {
                tzOffsetMs = -new Date().getTimezoneOffset() * 60 * 1000
            } else if (w.lon !== 0) {
                var approxHours = w.lon / 15
                var mth = eveDate.getMonth() + 1
                var isDst = (mth >= 4 && mth <= 10)
                var offHrs = isDst ? Math.round(approxHours) + 1 : Math.round(approxHours)
                tzOffsetMs = Math.max(-12, Math.min(14, offHrs)) * 3600 * 1000
            }

            // Determine post-sunset to pre-sunrise hour window
            var sun = (w.locationConfigured) ? w.calculateSunEvents(eveDate, w.lat, w.lon) : w.sunEvents
            var startHr = 19
            var endHr = 6
            if (sun && sun.sunset && sun.sunrise) {
                var localSunset = new Date(sun.sunset.getTime() + tzOffsetMs)
                var localSunrise = new Date(sun.sunrise.getTime() + tzOffsetMs)
                startHr = localSunset.getUTCHours() + (localSunset.getUTCMinutes() >= 30 ? 1 : 0)
                endHr = localSunrise.getUTCHours() - (localSunrise.getUTCMinutes() <= 30 ? 1 : 0)
                if (startHr < 17) startHr = 17
                if (startHr > 22) startHr = 21
                if (endHr < 4) endHr = 4
                if (endHr > 8) endHr = 7
            }

            var win = []
            for (var k = 0; k < t.length; k++) {
                var itemDate = t[k].slice(0, 10)
                var hr = parseInt(t[k].slice(11, 13), 10)
                if ((itemDate === targetEve && hr >= startHr) || (itemDate === targetMorn && hr <= endHr)) {
                    var localEpochMs = Date.UTC(
                        (hr >= 12 ? eveDate.getFullYear() : mornDate.getFullYear()),
                        (hr >= 12 ? eveDate.getMonth() : mornDate.getMonth()),
                        (hr >= 12 ? eveDate.getDate() : mornDate.getDate()),
                        hr, 0, 0
                    )
                    var utcItemMs = localEpochMs - tzOffsetMs
                    var isDarkSky = (sun && sun.astroDusk && sun.astroDawn)
                        ? (utcItemMs >= sun.astroDusk.getTime() && utcItemMs <= sun.astroDawn.getTime())
                        : false
                    win.push(_buildHourItem(k, hr, isDarkSky))
                }
            }

            var resolvedEveStr = targetEve
            if (!win.length) {
                var today = t[0].slice(0, 10)
                var tomorrow = ""
                for (var i = 0; i < t.length; i++) {
                    if (t[i].slice(0, 10) !== today) { tomorrow = t[i].slice(0, 10); break }
                }
                resolvedEveStr = today
                for (var k2 = 0; k2 < t.length; k2++) {
                    var d2 = t[k2].slice(0, 10)
                    var hr2 = parseInt(t[k2].slice(11, 13), 10)
                    if ((d2 === today && hr2 >= startHr) || (d2 === tomorrow && hr2 <= endHr)) {
                        win.push(_buildHourItem(k2, hr2, false))
                    }
                }
            }

            if (!win.length) {
                for (var k3 = 0; k3 < t.length; k3++) {
                    var hr3 = parseInt(t[k3].slice(11, 13), 10)
                    if (hr3 >= 18 || hr3 <= 6) {
                        win.push(_buildHourItem(k3, hr3, false))
                    }
                }
            }

            if (!win.length) {
                w.errorText = "No evening data"
                return
            }
            w.hourlyWindow = win
            var sum = 0
            var best = win[0]
            var minC = win[0].tempC
            var overallDew = "low"
            var overallDewLabel = "Dry Optics"

            for (var m = 0; m < win.length; m++) {
                sum += win[m].cloud
                if (win[m].cloud < best.cloud) best = win[m]
                if (win[m].tempC < minC) minC = win[m].tempC
                if (win[m].dewRisk === "frost") {
                    overallDew = "frost"
                    overallDewLabel = "Frost Alert"
                } else if (win[m].dewRisk === "high" && overallDew !== "frost") {
                    overallDew = "high"
                    overallDewLabel = "High Dew Risk"
                } else if (win[m].dewRisk === "moderate" && overallDew === "low") {
                    overallDew = "moderate"
                    overallDewLabel = "Moderate Dew"
                }
            }
            w.avgCloud = Math.round(sum / win.length)
            w.bestWindow = best
            w.currentTempC = win[0].tempC
            w.currentTempF = win[0].tempF
            w.minTempC = minC
            w.minTempF = Math.round(minC * 9 / 5 + 32)
            w.feelsLikeC = win[0].feelC
            w.feelsLikeF = win[0].feelF
            w.dewPointC = win[0].dewC
            w.dewPointF = win[0].dewF
            w.windSpeedMph = win[0].windMph
            w.windSpeedKmh = win[0].windKmh
            w.dewRisk = overallDew
            w.dewRiskLabel = overallDewLabel
            w.cloudLoaded = true
            w.errorText = ""
            w.lastSuccessMs = Date.now()
            w.lastSuccessStr = Qt.formatTime(new Date(), "h:mm AP")

            var todayRef = ref.getFullYear() + "-" + _p2(ref.getMonth() + 1) + "-" + _p2(ref.getDate())
            if (resolvedEveStr === todayRef) {
                w.observingDateLabel = "Tonight (" + Qt.formatDate(eveDate, "ddd MMM d") + ")"
            } else if (ref.getHours() < 6) {
                w.observingDateLabel = "Tonight (" + Qt.formatDate(eveDate, "ddd MMM d") + ")"
            } else {
                w.observingDateLabel = Qt.formatDate(eveDate, "ddd MMM d")
            }
        } catch (e) {
            w.errorText = "Parse error"
        }
    }

    function refresh() {
        if (!w._alive) return
        if (!w.locationConfigured) {
            w.errorText = "Set location"
            w.cloudLoaded = false
            return
        }
        var url = "https://api.open-meteo.com/v1/forecast?latitude=" + w.lat + "&longitude=" + w.lon
                + "&hourly=cloud_cover,temperature_2m,apparent_temperature,dew_point_2m,wind_speed_10m&timezone=auto&forecast_days=2&past_days=1"
        if (w._fxhr) { try { w._fxhr.abort() } catch (e) {} }
        w._fxhr = null
        w.loading = true
        var seq = ++w._fseq
        var xhr = w._hub().request({
            url: url,
            timeout: 8000,
            xhrFactory: w.xhrFactory,
            onDone: function(status, body) {
                if (!w || !w._alive || seq !== w._fseq || typeof w._applyCloudData !== "function") return
                w._fxhr = null
                w.loading = false
                w._applyCloudData(body)
            },
            onError: function(reason) {
                if (!w || !w._alive || seq !== w._fseq) return
                w._fxhr = null
                w.loading = false
                w.errorText = reason === "timeout" ? "Timed out"
                    : reason === "offline" ? "Offline"
                    : "Forecast unavailable"
            }
        })
        if (seq === w._fseq) w._fxhr = xhr
    }

    // Geocoding city search
    property bool geocoding: false
    property string geocodeError: ""
    property string geocodeStatus: ""
    property var _geocodeXhr: null
    property int _geocodeSeq: 0

    function geocode(name) {
        if (!w._alive || !name || !name.trim().length) return
        if (_geocodeXhr) { try { _geocodeXhr.abort() } catch (e) {} _geocodeXhr = null }
        geocoding = true
        geocodeError = ""
        geocodeStatus = "Searching…"
        var seq = ++_geocodeSeq
        var xhr = _hub().request({
            url: "https://geocoding-api.open-meteo.com/v1/search?count=1&name=" + encodeURIComponent(name.trim()),
            timeout: 8000,
            xhrFactory: w.xhrFactory,
            onDone: function(status, body) {
                if (!w || !w._alive || seq !== _geocodeSeq) return
                _geocodeXhr = null
                geocoding = false
                try {
                    var d = JSON.parse(body)
                    if (d && d.results && d.results.length) {
                        var r = d.results[0]
                        var label = r.name + (r.country_code ? ", " + r.country_code : "")
                        if (store) store.patchSettings(instanceId, {
                            lat: r.latitude, lon: r.longitude, place: label
                        })
                        geocodeStatus = "✓ Set to " + label
                        refresh()
                    } else {
                        geocodeError = "City not found"
                        geocodeStatus = geocodeError
                    }
                } catch (e) {
                    geocodeError = "Lookup failed"
                    geocodeStatus = geocodeError
                }
            },
            onError: function(reason) {
                if (!w || !w._alive || seq !== _geocodeSeq) return
                _geocodeXhr = null
                geocoding = false
                geocodeError = reason === "offline" ? "Offline" : "Lookup failed"
                geocodeStatus = geocodeError
            }
        })
        if (seq === _geocodeSeq) _geocodeXhr = xhr
    }

    // Auto-refresh when active and data is missing or older than 15 minutes
    Timer {
        id: pollTimer
        interval: 60000 // Check every minute
        running: w.active && w.locationConfigured
        repeat: true
        onTriggered: {
            if (w.active) {
                var age = Date.now() - w.lastSuccessMs
                if (!w.cloudLoaded || age >= 900000) w.refresh()
            }
        }
    }

    onActiveChanged: {
        if (active && locationConfigured) {
            var age = Date.now() - w.lastSuccessMs
            if (!cloudLoaded || age >= 900000) refresh()
        }
    }
    onLatChanged: if (active && locationConfigured) refresh()
    onLonChanged: if (active && locationConfigured) refresh()

    Component.onCompleted: {
        if (active && locationConfigured) refresh()
    }

    Component.onDestruction: {
        w._alive = false
        w._fseq++
        w._geocodeSeq++
        if (w._fxhr) { try { w._fxhr.abort() } catch (e) {} w._fxhr = null }
        if (w._geocodeXhr) { try { w._geocodeXhr.abort() } catch (e) {} w._geocodeXhr = null }
    }

    // ── Main UI Layout ──────────────────────────────────────────────────────
    ColumnLayout {
        id: mainLay
        anchors.fill: parent
        anchors.margins: w.micro ? theme.spacingXs : theme.spacingSm
        spacing: w.micro ? 2 : theme.spacingSm

        // ── Micro Mode (0.5x0.5) ────────────────────────────────────────────
        Item {
            visible: w.micro
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                anchors.centerIn: parent
                width: parent.width
                spacing: 2

                Text {
                    id: microEmoji
                    text: w.verdictEmoji
                    font.pixelSize: Math.max(theme.fontMinimum, Math.min(parent.width * 0.35, 42))
                    Layout.alignment: Qt.AlignHCenter
                }

                Text {
                    id: microCloud
                    text: w.cloudLoaded ? (w.avgCloud + "%") : w.verdictShort
                    font.bold: true
                    font.pixelSize: Math.max(theme.fontMinimum, Math.min(parent.width * 0.22, 22))
                    color: w.verdictAccent
                    Layout.alignment: Qt.AlignHCenter
                }

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 4
                    Text {
                        text: w.moon.glyph
                        font.pixelSize: theme.fontCaption
                    }
                    Text {
                        text: w.cloudLoaded ? w.verdictShort : (w.moon.illum + "%")
                        font.pixelSize: theme.fontMinimum
                        color: theme.textSecondary
                    }
                }
            }
        }

        // ── Standard & Roomy Header / Location ──────────────────────────────
        RowLayout {
            visible: !w.micro && w.place.length > 0
            Layout.fillWidth: true

            Text {
                text: "📍 " + ((w.width < 340) ? w.place.split(" ")[0] : w.place)
                font.pixelSize: theme.fontCaption
                font.bold: true
                color: theme.textSecondary
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }

            Rectangle {
                visible: w.isDarkSkyNow && w.width >= 340
                Layout.preferredHeight: 20
                Layout.preferredWidth: darkLabel.implicitWidth + 12
                radius: 10
                color: Qt.rgba(w.accentColor.r, w.accentColor.g, w.accentColor.b, 0.2)
                border.color: w.accentColor
                border.width: 1

                Text {
                    id: darkLabel
                    anchors.centerIn: parent
                    text: "🌌 DARK SKY ACTIVE"
                    font.pixelSize: theme.fontMinimum
                    font.bold: true
                    color: w.accentColor
                }
            }
        }

        // ── Card Components ─────────────────────────────────────────────────
        Component {
            id: heroCardComp
            Rectangle {
                id: heroCard
                anchors.fill: parent
                implicitHeight: Math.max(w.roomy ? 86 : 64,
                                         heroInnerRow.implicitHeight + theme.spacingSm * 2)
                radius: theme.radiusSm
                color: theme.cardBackgroundAlt
                border.color: Qt.rgba(w.verdictAccent.r, w.verdictAccent.g, w.verdictAccent.b, 0.35)
                border.width: 1

                RowLayout {
                    id: heroInnerRow
                    anchors.fill: parent
                    anchors.margins: theme.spacingSm
                    spacing: theme.spacingSm

                    Text {
                        id: heroEmojiText
                        text: w.verdictEmoji
                        font.pixelSize: w.roomy ? 40 : 32
                        Layout.alignment: Qt.AlignVCenter
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 2

                        Text {
                            id: heroTitle
                            text: (heroCard.width < 360) ? (w.verdict.indexOf("—") >= 0 ? w.verdict.split("—")[0].trim() : w.verdict) : w.verdict
                            font.bold: true
                            font.pixelSize: (w.roomy && heroCard.width >= 500) ? theme.fontTitle : theme.fontLabel
                            color: theme.textPrimary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }

                        Flow {
                            id: heroBadgesFlow
                            Layout.fillWidth: true
                            spacing: 6
                            visible: w.cloudLoaded

                            Rectangle {
                                height: Math.max(18, avgText.implicitHeight + 2)
                                width: Math.min(avgText.implicitWidth + 8, heroBadgesFlow.width)
                                radius: 4
                                color: Qt.rgba(theme.textSecondary.r, theme.textSecondary.g, theme.textSecondary.b, 0.15)
                                Text {
                                    id: avgText
                                    anchors.centerIn: parent
                                    text: (heroCard.width < 360) ? ("~" + w.avgCloud + "%") : ("~" + w.avgCloud + "% avg cover")
                                    font.pixelSize: theme.fontMinimum
                                    color: theme.textSecondary
                                }
                            }

                            Rectangle {
                                id: tempBadge
                                visible: w.cloudLoaded && (w.currentTempC !== 0 || w.minTempC !== 0 || w.currentTempF !== 0)
                                height: Math.max(18, tempContentRow.implicitHeight + 2)
                                width: Math.min(tempContentRow.implicitWidth + 10, heroBadgesFlow.width)
                                radius: 4
                                color: tempBadgeHover.containsMouse ? theme.cardBackgroundHover : Qt.rgba(theme.textSecondary.r, theme.textSecondary.g, theme.textSecondary.b, 0.15)
                                border.color: tempBadgeHover.containsMouse ? theme.cardBorder : "transparent"
                                border.width: 1

                                RowLayout {
                                    id: tempContentRow
                                    anchors.centerIn: parent
                                    spacing: 4

                                    Text {
                                        id: tempText
                                        text: (heroCard.width < 460)
                                            ? ((w.tempUnit === "C") ? (w.currentTempC + "°C") : (w.currentTempF + "°F"))
                                            : ((w.tempUnit === "C")
                                                ? (w.currentTempC + "°C (Low " + w.minTempC + "°C)")
                                                : (w.currentTempF + "°F (Low " + w.minTempF + "°F)"))
                                        font.pixelSize: theme.fontMinimum
                                        color: tempBadgeHover.containsMouse ? theme.textPrimary : theme.textSecondary
                                    }

                                    Text {
                                        text: "⇄"
                                        font.pixelSize: theme.fontMinimum
                                        color: tempBadgeHover.containsMouse ? w.accentColor : theme.textTertiary
                                    }
                                }

                                MouseArea {
                                    id: tempBadgeHover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: w.toggleTempUnit()
                                }
                            }

                            Rectangle {
                                id: dewBadge
                                visible: w.cloudLoaded && (w.dewRisk === "high" || w.dewRisk === "frost" || (w.dewRisk === "moderate" && heroCard.width >= 560))
                                height: Math.max(18, dewBadgeTxt.implicitHeight + 2)
                                width: Math.min(dewBadgeTxt.implicitWidth + 8, heroBadgesFlow.width)
                                radius: 4
                                color: (w.dewRisk === "frost") ? Qt.rgba(0, 210, 255, 0.18)
                                     : (w.dewRisk === "high") ? Qt.rgba(255, 152, 0, 0.18)
                                     : Qt.rgba(121, 184, 255, 0.15)
                                border.color: (w.dewRisk === "frost") ? "#00D2FF"
                                            : (w.dewRisk === "high") ? "#FF9800"
                                            : "#79B8FF"
                                border.width: 1
                                Text {
                                    id: dewBadgeTxt
                                    anchors.centerIn: parent
                                    text: (w.dewRisk === "frost" ? "❄ " : "💧 ") + w.dewRiskLabel
                                    font.pixelSize: theme.fontMinimum
                                    font.bold: true
                                    color: (w.dewRisk === "frost") ? "#00D2FF"
                                         : (w.dewRisk === "high") ? "#FF9800"
                                         : "#79B8FF"
                                }
                            }

                            Text {
                                visible: w.bestWindow !== null && heroCard.width >= 420
                                text: w.bestWindow ? ((heroCard.width < 620) ? (w.bestWindow.label + " (" + w.bestWindow.cloud + "%)") : ("Clearest at " + w.bestWindow.label + " (" + w.bestWindow.cloud + "%)")) : ""
                                font.pixelSize: theme.fontMinimum
                                color: w.verdictAccent
                                wrapMode: Text.WordWrap
                                width: Math.min(implicitWidth, heroBadgesFlow.width)
                                height: Math.max(18, contentHeight)
                                verticalAlignment: Text.AlignVCenter
                            }

                            Text {
                                visible: heroCard.width >= 620 && w.lastSuccessStr.length > 0
                                text: "· " + (w.loading ? "Updating…" : ("Updated " + w.lastSuccessStr))
                                font.pixelSize: theme.fontMinimum
                                color: theme.textTertiary
                                wrapMode: Text.WordWrap
                                width: Math.min(implicitWidth, heroBadgesFlow.width)
                                height: Math.max(18, contentHeight)
                                verticalAlignment: Text.AlignVCenter
                            }
                        }
                    }
                }
            }
        }

        Component {
            id: twilightCardComp
            Rectangle {
                id: twilightCard
                anchors.fill: parent
                radius: theme.radiusSm
                color: theme.cardBackgroundAlt
                border.color: theme.cardBorder
                border.width: 1

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: theme.spacingSm
                    spacing: 4

                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            text: (twilightCard.width < 450) ? "☀️ TWILIGHT" : "☀️ TWILIGHT & DARK SKY"
                            font.pixelSize: theme.fontMinimum
                            font.bold: true
                            color: theme.textSecondary
                            Layout.fillWidth: true
                        }
                        Text {
                            visible: twilightCard.width >= 560
                            text: w.sunEvents ? ("Dark Sky: " + w.formatTime(w.sunEvents.astroDusk) + " – " + w.formatTime(w.sunEvents.astroDawn)) : ""
                            font.pixelSize: theme.fontMinimum
                            font.bold: true
                            color: w.isDarkSkyNow ? w.accentColor : theme.textPrimary
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: theme.spacingSm

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0
                            Text { text: "Sunset"; font.pixelSize: theme.fontMinimum; color: theme.textSecondary }
                            Text { text: w.sunEvents ? w.formatTime(w.sunEvents.sunset) : "—"; font.pixelSize: (twilightCard.width < 360) ? theme.fontCaption : theme.fontLabel; font.bold: true; color: theme.textPrimary }
                        }

                        ColumnLayout {
                            visible: w.roomy && twilightCard.width >= 620
                            Layout.fillWidth: true
                            spacing: 0
                            Text { text: "Civil Dusk"; font.pixelSize: theme.fontMinimum; color: theme.textSecondary }
                            Text { text: w.sunEvents ? w.formatTime(w.sunEvents.civilDusk) : "—"; font.pixelSize: (twilightCard.width < 360) ? theme.fontCaption : theme.fontLabel; font.bold: true; color: theme.textPrimary }
                        }

                        ColumnLayout {
                            visible: w.roomy && twilightCard.width >= 620
                            Layout.fillWidth: true
                            spacing: 0
                            Text { text: "Nautical"; font.pixelSize: theme.fontMinimum; color: theme.textSecondary }
                            Text { text: w.sunEvents ? w.formatTime(w.sunEvents.nauticalDusk) : "—"; font.pixelSize: (twilightCard.width < 360) ? theme.fontCaption : theme.fontLabel; font.bold: true; color: theme.textPrimary }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0
                            Text { text: twilightCard.width >= 480 ? "Astro Dusk (Dark)" : (twilightCard.width < 320 ? "Dark Sky" : "Astro Dusk"); font.pixelSize: theme.fontMinimum; color: w.accentColor }
                            Text { text: w.sunEvents ? w.formatTime(w.sunEvents.astroDusk) : "—"; font.pixelSize: (twilightCard.width < 360) ? theme.fontCaption : theme.fontLabel; font.bold: true; color: w.accentColor }
                        }

                        ColumnLayout {
                            visible: twilightCard.width >= 320
                            Layout.fillWidth: true
                            spacing: 0
                            Text { text: "Sunrise"; font.pixelSize: theme.fontMinimum; color: theme.textSecondary }
                            Text { text: w.sunEvents ? w.formatTime(w.sunEvents.sunrise) : "—"; font.pixelSize: (twilightCard.width < 360) ? theme.fontCaption : theme.fontLabel; font.bold: true; color: theme.textPrimary }
                        }
                    }
                }
            }
        }

        Component {
            id: chartCardComp
            Rectangle {
                id: chartCard
                anchors.fill: parent
                radius: theme.radiusSm
                color: theme.cardBackgroundAlt
                border.color: theme.cardBorder
                border.width: 1

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: theme.spacingSm
                    spacing: 4

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: theme.spacingSm

                        Text {
                            text: {
                                if (chartCard.width <= 480) return "🔭 OBSERVING"
                                if (w.hourlyWindow && w.hourlyWindow.length >= 2) {
                                    return "🔭 OBSERVING WINDOW (" + w.hourlyWindow[0].label + " – " + w.hourlyWindow[w.hourlyWindow.length - 1].label + ")"
                                }
                                return "🔭 OBSERVING WINDOW"
                            }
                            font.pixelSize: theme.fontMinimum
                            font.bold: true
                            color: theme.textSecondary
                        }
                        Text {
                            visible: w.width > 600
                            text: "· " + (w.observingDateLabel.length ? w.observingDateLabel : "Tonight")
                            font.pixelSize: theme.fontMinimum
                            font.bold: true
                            color: w.accentColor
                            elide: Text.ElideRight
                        }
                        Item { Layout.fillWidth: true }
                        Text {
                            visible: w.width > 700 && (w.lastSuccessMs > 0 || w.loading)
                            text: w.loading ? "Refreshing…" : (w.lastSuccessStr.length ? ("Updated " + w.lastSuccessStr) : "")
                            font.pixelSize: theme.fontMinimum
                            color: w.loading ? w.accentColor : theme.textTertiary
                        }
                        Rectangle {
                            id: cardUnitToggleBtn
                            width: 32; height: 28
                            radius: 14
                            color: cardUnitHover.containsMouse ? theme.cardBackgroundHover : Qt.rgba(255, 255, 255, 0.06)
                            border.color: theme.cardBorder; border.width: 1

                            Text {
                                anchors.centerIn: parent
                                text: (w.tempUnit === "C") ? "°C" : "°F"
                                font.pixelSize: Math.max(theme.fontMinimum, 12)
                                font.bold: true
                                color: cardUnitHover.containsMouse ? theme.textPrimary : w.accentColor
                            }
                            MouseArea {
                                id: cardUnitHover
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: w.toggleTempUnit()
                            }
                        }

                        Rectangle {
                            id: cardRefreshBtn
                            width: 28; height: 28
                            radius: 14
                            color: cardRefHover.containsMouse ? theme.cardBackgroundHover : Qt.rgba(255, 255, 255, 0.06)
                            border.color: theme.cardBorder; border.width: 1

                            Text {
                                anchors.centerIn: parent
                                text: "↻"
                                font.pixelSize: Math.max(theme.fontMinimum, 15)
                                font.bold: true
                                color: w.loading ? w.accentColor : (cardRefHover.containsMouse ? theme.textPrimary : theme.textSecondary)
                                rotation: w.loading ? 360 : 0
                                Behavior on rotation {
                                    NumberAnimation { duration: 800; loops: Animation.Infinite; running: w.loading }
                                }
                            }
                            MouseArea {
                                id: cardRefHover
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: w.refresh()
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            text: "Sky Clarity"
                            font.pixelSize: theme.fontMinimum
                            color: theme.textSecondary
                            Layout.fillWidth: true
                        }
                        Text {
                            visible: w.bestWindow !== null
                            text: w.bestWindow
                                ? (w.bestWindow.cloud <= 10
                                    ? ("★ Optimal: " + w.bestWindow.label + " (Clear)")
                                    : ("★ Best: " + w.bestWindow.label + " (" + w.bestWindow.cloud + "% cloud)"))
                                : ""
                            font.pixelSize: theme.fontMinimum
                            font.bold: true
                            color: w.accentColor
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: (chartCard.width < 600) ? 3 : 5

                        Repeater {
                            model: w.hourlyWindow

                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                spacing: 2

                                Text {
                                    text: modelData.cloud <= 5 ? ((chartCard.width >= 560) ? "Clear" : "0%") : (modelData.cloud + "%")
                                    font.pixelSize: theme.fontMinimum
                                    font.bold: (w.bestWindow && modelData.hr === w.bestWindow.hr)
                                    color: (modelData.cloud <= 20)
                                        ? w.accentColor
                                        : ((w.bestWindow && modelData.hr === w.bestWindow.hr) ? theme.textPrimary : theme.textSecondary)
                                    Layout.alignment: Qt.AlignHCenter
                                }

                                Item {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true

                                    // Full-height subtle background track
                                    Rectangle {
                                        anchors.fill: parent
                                        anchors.leftMargin: Math.max(0, (parent.width - barWidth) / 2)
                                        anchors.rightMargin: Math.max(0, (parent.width - barWidth) / 2)
                                        readonly property real barWidth: Math.max(8, Math.min(parent.width * 0.65, 24))
                                        radius: 4
                                        color: modelData.isDarkSky
                                            ? Qt.rgba(w.accentColor.r, w.accentColor.g, w.accentColor.b, 0.08)
                                            : Qt.rgba(1, 1, 1, 0.05)
                                        border.color: (w.bestWindow && modelData.hr === w.bestWindow.hr)
                                            ? Qt.rgba(w.accentColor.r, w.accentColor.g, w.accentColor.b, 0.45)
                                            : (modelData.isDarkSky ? Qt.rgba(w.accentColor.r, w.accentColor.g, w.accentColor.b, 0.18) : "transparent")
                                        border.width: 1
                                    }

                                    // Observing Clarity bar: 100% height when clear (0% cloud)
                                    Rectangle {
                                        readonly property real barWidth: Math.max(8, Math.min(parent.width * 0.65, 24))
                                        readonly property int clarity: Math.max(0, 100 - modelData.cloud)
                                        anchors.bottom: parent.bottom
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        width: barWidth
                                        height: Math.max(6, parent.height * (clarity / 100))
                                        radius: 4
                                        color: {
                                            if (clarity >= 80) {
                                                return (w.bestWindow && modelData.hr === w.bestWindow.hr)
                                                    ? w.accentColor
                                                    : Qt.rgba(theme.catInfo.r, theme.catInfo.g, theme.catInfo.b, 0.85)
                                            } else if (clarity >= 45) {
                                                return Qt.rgba(theme.catInfo.r, theme.catInfo.g, theme.catInfo.b, 0.5)
                                            } else {
                                                return Qt.rgba(theme.textSecondary.r, theme.textSecondary.g, theme.textSecondary.b, 0.35)
                                            }
                                        }
                                    }
                                }

                                Text {
                                    text: (chartCard.width < 540) ? (modelData.labelCompact || modelData.label) : modelData.label
                                    font.pixelSize: theme.fontMinimum
                                    font.bold: (w.bestWindow && modelData.hr === w.bestWindow.hr)
                                    color: (w.bestWindow && modelData.hr === w.bestWindow.hr) ? theme.textPrimary : theme.textSecondary
                                    Layout.alignment: Qt.AlignHCenter
                                }

                                Text {
                                    visible: modelData.tempF !== undefined
                                    text: (w.tempUnit === "C") ? (modelData.tempC + "°") : (modelData.tempF + "°")
                                    font.pixelSize: theme.fontMinimum
                                    color: (modelData.dewRisk === "frost") ? "#00D2FF"
                                         : (modelData.dewRisk === "high" ? "#FF9800" : theme.textTertiary)
                                    Layout.alignment: Qt.AlignHCenter
                                }
                            }
                        }
                    }
                }
            }
        }

        Component {
            id: moonCardComp
            Rectangle {
                id: moonCard
                anchors.fill: parent
                radius: theme.radiusSm
                color: theme.cardBackgroundAlt
                border.color: theme.cardBorder
                border.width: 1

                RowLayout {
                    anchors.fill: parent
                    anchors.margins: theme.spacingSm
                    spacing: theme.spacingSm

                    Text {
                        text: w.moon.glyph
                        font.pixelSize: w.roomy ? 32 : 24
                        Layout.alignment: Qt.AlignVCenter
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 1

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: theme.spacingSm
                            Text {
                                text: (moonCard.width < 320) ? String(w.moon.name).split(" ")[0] : w.moon.name
                                font.bold: true
                                font.pixelSize: (moonCard.width < 340) ? theme.fontCaption : theme.fontLabel
                                color: theme.textPrimary
                                wrapMode: Text.WordWrap
                                Layout.fillWidth: true
                            }
                            Text {
                                text: (moonCard.width < 450) ? (w.moon.illum + "%") : ("· " + w.moon.illum + "% illuminated")
                                font.pixelSize: (moonCard.width < 340) ? theme.fontCaption : theme.fontLabel
                                color: theme.textSecondary
                                Layout.preferredWidth: contentWidth
                            }
                        }

                        Text {
                            visible: moonCard.width >= 340
                            text: (moonCard.width < 450)
                                ? ("Age ~" + w.moon.age.toFixed(1) + "d · " + (w.moon.cyclePos < 0.5 ? "Waxing" : "Waning"))
                                : ("Lunar age ~" + w.moon.age.toFixed(1) + " days (" + (w.moon.cyclePos < 0.5 ? "Waxing" : "Waning") + ")")
                            font.pixelSize: theme.fontMinimum
                            color: theme.textSecondary
                            Layout.fillWidth: true
                        }
                    }
                }
            }
        }

        Component {
            id: planetsCardComp
            Rectangle {
                id: planetsCard
                anchors.fill: parent
                radius: theme.radiusSm
                color: theme.cardBackgroundAlt
                border.color: theme.cardBorder
                border.width: 1
                readonly property real effW: planetsCard.width / Math.max(1.0, theme.textScale || 1.0)

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: theme.spacingSm
                    spacing: 4

                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            text: (planetsCard.effW < 450) ? "🪐 PLANETS" : "🪐 NAKED-EYE PLANETS"
                            font.pixelSize: theme.fontMinimum
                            font.bold: true
                            color: theme.textSecondary
                            Layout.fillWidth: true
                        }
                        Text {
                            text: "Rise & Set Tonight"
                            font.pixelSize: theme.fontMinimum
                            color: theme.textSecondary
                            visible: w.roomy && planetsCard.effW >= 420
                        }
                    }

                    // ── 2-Column Mode: 5 Full-Width Ephemeris Rows ──────────
                    ColumnLayout {
                        visible: w.twoColumn
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: (planetsCard.height < 210) ? 2 : 4

                        Repeater {
                            model: w.planets

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                Layout.minimumHeight: (planetsCard.height < 210) ? 26 : 32
                                radius: theme.radiusSm
                                color: Qt.rgba(1, 1, 1, 0.035)
                                border.color: (modelData.status.indexOf("Up all night") >= 0 || modelData.status.indexOf("Evening") >= 0)
                                    ? Qt.rgba(w.accentColor.r, w.accentColor.g, w.accentColor.b, 0.28)
                                    : "transparent"
                                border.width: 1

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: (planetsCard.effW < 520) ? theme.spacingSm : (theme.spacingSm + 4)
                                    anchors.rightMargin: (planetsCard.effW < 520) ? theme.spacingSm : (theme.spacingSm + 4)
                                    spacing: (planetsCard.effW < 520) ? 6 : theme.spacingSm

                                    // Planet symbol & Name
                                    RowLayout {
                                        spacing: (planetsCard.effW < 520) ? 6 : 8
                                        Layout.preferredWidth: (planetsCard.effW < 580) ? 90 : 110

                                        Text {
                                            text: modelData.symbol
                                            font.pixelSize: Math.max(theme.fontMinimum, 18)
                                            font.bold: true
                                            color: (modelData.status.indexOf("Up all night") >= 0 || modelData.status.indexOf("Evening") >= 0)
                                                ? w.accentColor : theme.textPrimary
                                        }

                                        Text {
                                            text: modelData.name
                                            font.bold: true
                                            font.pixelSize: theme.fontLabel
                                            color: theme.textPrimary
                                        }
                                    }

                                    // Constellation pill badge
                                    Rectangle {
                                        radius: 4
                                        color: Qt.rgba(theme.catServices.r, theme.catServices.g, theme.catServices.b, 0.12)
                                        border.color: Qt.rgba(theme.catServices.r, theme.catServices.g, theme.catServices.b, 0.28)
                                        border.width: 1
                                        implicitHeight: 22
                                        implicitWidth: constelTxt.implicitWidth + 14
                                        visible: modelData.constellation !== undefined && String(modelData.constellation).length > 0

                                        Text {
                                            id: constelTxt
                                            anchors.centerIn: parent
                                            text: modelData.constellation || ""
                                            font.pixelSize: theme.fontMinimum
                                            font.bold: true
                                            color: theme.catServices
                                        }
                                    }

                                    // Status pill badge
                                    Rectangle {
                                        radius: 4
                                        color: (modelData.status.indexOf("Up all night") >= 0 || modelData.status.indexOf("Evening") >= 0)
                                            ? Qt.rgba(w.accentColor.r, w.accentColor.g, w.accentColor.b, 0.18)
                                            : Qt.rgba(1, 1, 1, 0.06)
                                        border.color: (modelData.status.indexOf("Up all night") >= 0 || modelData.status.indexOf("Evening") >= 0)
                                            ? Qt.rgba(w.accentColor.r, w.accentColor.g, w.accentColor.b, 0.4)
                                            : "transparent"
                                        border.width: 1
                                        implicitHeight: 22
                                        implicitWidth: statusTxt.implicitWidth + 14

                                        Text {
                                            id: statusTxt
                                            anchors.centerIn: parent
                                            text: {
                                                if (planetsCard.effW >= 680) return modelData.status
                                                var s = String(modelData.status).split("·")[0].trim()
                                                if (s.indexOf("Sets ") === 0) return "Night"
                                                if (s.indexOf("Rises ") === 0) return "Morning"
                                                if (planetsCard.effW < 480 && s === "Up all night") return "All night"
                                                return s
                                            }
                                            font.pixelSize: theme.fontMinimum
                                            font.bold: (modelData.status.indexOf("Up all night") >= 0 || modelData.status.indexOf("Evening") >= 0)
                                            color: (modelData.status.indexOf("Up all night") >= 0 || modelData.status.indexOf("Evening") >= 0)
                                                ? w.accentColor : theme.textSecondary
                                        }
                                    }

                                    Item { Layout.fillWidth: true }

                                    // Rise & Set times
                                    RowLayout {
                                        visible: planetsCard.effW >= 400
                                        spacing: theme.spacingSm

                                        RowLayout {
                                            spacing: 3
                                            visible: modelData.rise !== null && (planetsCard.effW >= 540 || modelData.set === null)
                                            Text {
                                                text: "Rise"
                                                font.pixelSize: theme.fontCaption
                                                color: theme.textSecondary
                                            }
                                            Text {
                                                text: modelData.rise ? w.formatTime(modelData.rise) : ""
                                                font.pixelSize: theme.fontCaption
                                                font.bold: true
                                                color: theme.textPrimary
                                            }
                                        }

                                        Text {
                                            visible: modelData.rise !== null && modelData.set !== null && planetsCard.effW >= 540
                                            text: "·"
                                            font.pixelSize: theme.fontCaption
                                            color: theme.textSecondary
                                        }

                                        RowLayout {
                                            spacing: 3
                                            visible: modelData.set !== null
                                            Text {
                                                text: "Set"
                                                font.pixelSize: theme.fontCaption
                                                color: theme.textSecondary
                                            }
                                            Text {
                                                text: modelData.set ? w.formatTime(modelData.set) : ""
                                                font.pixelSize: theme.fontCaption
                                                font.bold: true
                                                color: theme.textPrimary
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ── Single-Column Compact Mode: Horizontal Planet Row ──
                    RowLayout {
                        visible: !w.twoColumn
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: theme.spacingSm

                        Repeater {
                            model: (planetsCard.effW < 450) ? w.planets.slice(0, 2) : ((planetsCard.effW < 650) ? w.planets.slice(0, 3) : ((planetsCard.effW < 850) ? w.planets.slice(0, 4) : w.planets))

                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                spacing: 1

                                RowLayout {
                                    spacing: 3
                                    Text {
                                        text: modelData.symbol
                                        font.bold: true
                                        font.pixelSize: theme.fontLabel
                                        color: theme.textPrimary
                                    }
                                    Text {
                                        text: modelData.name
                                        font.bold: true
                                        font.pixelSize: theme.fontCaption
                                        color: theme.textPrimary
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        visible: planetsCard.effW >= 380 && modelData.constellation !== undefined && String(modelData.constellation).length > 0
                                        text: "· " + modelData.constellation
                                        font.pixelSize: theme.fontMinimum
                                        color: theme.catServices
                                        elide: Text.ElideRight
                                    }
                                }

                                Text {
                                    text: {
                                        var s = (planetsCard.effW < 600) ? String(modelData.status).split("·")[0].trim() : String(modelData.status)
                                        if (planetsCard.effW < 600) {
                                            if (s.indexOf("Sets ") === 0) s = "Night"
                                            else if (s.indexOf("Rises ") === 0) s = "Morning"
                                        }
                                        if (planetsCard.effW < 380 && s === "Up all night") return "All night"
                                        return s
                                    }
                                    font.pixelSize: theme.fontMinimum
                                    color: (modelData.status.indexOf("Up all night") >= 0 || modelData.status.indexOf("Evening") >= 0)
                                        ? w.accentColor : theme.textSecondary
                                }

                                Text {
                                    visible: planetsCard.effW > 500 && modelData.set !== null
                                    text: "Set " + w.formatTime(modelData.set)
                                    font.pixelSize: theme.fontMinimum
                                    color: theme.textSecondary
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }
                }
            }
        }

        // ── 2-Column Balanced Cards Layout (wide / roomy tiles) ─────────────
        RowLayout {
            id: cardsTwoCol
            visible: !w.micro && w.twoColumn
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: theme.spacingSm

            // Left Column: Weather & Observing Window
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 1
                spacing: theme.spacingSm

                Loader {
                    active: cardsTwoCol.visible && w.showClouds
                    visible: w.showClouds
                    sourceComponent: heroCardComp
                    Layout.fillWidth: true
                    Layout.preferredHeight: item
                        ? Math.max(w.roomy ? 88 : 72, item.implicitHeight)
                        : (w.roomy ? 88 : 72)
                }

                Loader {
                    active: cardsTwoCol.visible && w.showHourlyBar && w.hourlyWindow.length > 0
                    visible: w.showHourlyBar && w.hourlyWindow.length > 0
                    sourceComponent: chartCardComp
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumHeight: 130
                }
            }

            // Right Column: Celestial Bodies & Twilights
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 1
                spacing: theme.spacingSm

                Loader {
                    active: cardsTwoCol.visible && w.showTwilights && w.sunEvents !== null
                    visible: w.showTwilights && w.sunEvents !== null
                    sourceComponent: twilightCardComp
                    Layout.fillWidth: true
                    Layout.preferredHeight: (w.height < 480) ? 66 : (w.roomy ? 80 : 64)
                }

                Loader {
                    active: cardsTwoCol.visible && w.showMoon
                    visible: w.showMoon
                    sourceComponent: moonCardComp
                    Layout.fillWidth: true
                    Layout.preferredHeight: (w.height < 480) ? 52 : (w.roomy ? 64 : 48)
                }

                Loader {
                    active: cardsTwoCol.visible && w.showPlanets && w.planets.length > 0
                    visible: w.showPlanets && w.planets.length > 0
                    sourceComponent: planetsCardComp
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumHeight: 80
                }
            }
        }

        // ── Single-Column Layout (compact, narrow, or portrait tiles) ────────
        ColumnLayout {
            id: cardsSingleCol
            visible: !w.micro && !w.twoColumn
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: theme.spacingSm

            Loader {
                active: cardsSingleCol.visible && w.showClouds
                visible: w.showClouds
                sourceComponent: heroCardComp
                Layout.fillWidth: true
                Layout.preferredHeight: item
                    ? Math.max(w.roomy ? 86 : 64, item.implicitHeight)
                    : (w.roomy ? 86 : 64)
            }

            Loader {
                active: cardsSingleCol.visible && w.showTwilights && w.sunEvents !== null && w.height >= 340
                visible: w.showTwilights && w.sunEvents !== null && w.height >= 340
                sourceComponent: twilightCardComp
                Layout.fillWidth: true
                Layout.preferredHeight: w.roomy ? 72 : 56
            }

            Loader {
                active: cardsSingleCol.visible && w.showHourlyBar && w.hourlyWindow.length > 0 && w.roomy && w.width >= 360
                visible: w.showHourlyBar && w.hourlyWindow.length > 0 && w.roomy && w.width >= 360
                sourceComponent: chartCardComp
                Layout.fillWidth: true
                Layout.preferredHeight: 124
                Layout.maximumHeight: 155
            }

            Loader {
                active: cardsSingleCol.visible && w.showMoon && w.height >= 520
                visible: w.showMoon && w.height >= 520
                sourceComponent: moonCardComp
                Layout.fillWidth: true
                Layout.preferredHeight: w.roomy ? 56 : 44
            }

            Loader {
                active: cardsSingleCol.visible && w.showPlanets && w.planets.length > 0 && w.height >= 580
                visible: w.showPlanets && w.planets.length > 0 && w.height >= 580
                sourceComponent: planetsCardComp
                Layout.fillWidth: true
                Layout.preferredHeight: w.roomy ? 72 : 56
            }
        }

        // ── Roomy Footer with Refresh Button & Attribution ──────────────────
        RowLayout {
            visible: w.roomy
            Layout.fillWidth: true

            Text {
                text: w.lastSuccessMs > 0
                    ? ((w.width < 620)
                        ? ("Updated " + Qt.formatTime(new Date(w.lastSuccessMs), "HH:mm"))
                        : ("Updated " + Qt.formatTime(new Date(w.lastSuccessMs), "HH:mm") + " · Open-Meteo & Local Astro"))
                    : (w.locationConfigured
                        ? (w.width < 620 ? "Astronomical calculations active" : "Local astronomical calculations active")
                        : "Unconfigured")
                font.pixelSize: theme.fontMinimum
                color: theme.textSecondary
                Layout.fillWidth: true
            }

            PillButton {
                id: refreshBtn
                label: "Refresh"
                glyph: "↻"
                visible: w.locationConfigured
                onClicked: w.refresh()
            }
        }
    }
}
