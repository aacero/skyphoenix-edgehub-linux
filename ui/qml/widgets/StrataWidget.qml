import QtQuick
import QtQuick.Layouts

// Strata Monitor - Live telemetry dashboard for Strata LLM inference servers
// (inspired by strata-tui). Supports both dedicated single-machine monitoring
// (default 1x1.5 side-by-side or expanded up to 1x3 full-screen panoramic) and
// multi-server Fleet Overview with 1-tap drill-in to any node.
//
// Polls Strata HTTP endpoints (/metrics, /status, /v1/status, /v1/telemetry)
// plus an optional read-only remote GPU sysfs agent (/gpu) exclusively via
// NetHub (zero raw XHR, zero egress when unconfigured or inactive).
WidgetChrome {
    id: w
    property var metrics: ({})
    property bool expanded: false
    property bool active: true
    property var store: null
    property string instanceId: ""
    property int tick: 0
    property double nowMsOverride: -1

    // Egress gate (injected by Dashboard; local fallback for standalone/tests)
    property var netHub: null
    NetHub { id: _fallbackHub }
    function _hub() { return netHub ? netHub : _fallbackHub }
    property var xhrFactory: null
    property var priorityAlerts: null

    // ── Configuration ───────────────────────────────────────────────────────
    readonly property var cfg: {
        var _ = store ? store.revision : 0
        return (store && instanceId) ? JSON.parse(JSON.stringify(store.settingsFor(instanceId))) : ({})
    }

    readonly property string customTitle: String(cfg.title || "").trim()
    readonly property string serversRaw: String(cfg.servers || "").trim()
    readonly property int pollSec: Math.max(1, Math.min(30, Number(cfg.pollSec || 2)))
    readonly property string apiKey: String(cfg.apiKey || "").trim()
    readonly property string gpuAgentToken: String(cfg.gpuAgentToken || "").trim()
    readonly property bool showLiveTail: cfg.showLiveTail !== undefined ? Boolean(cfg.showLiveTail) : true
    readonly property bool showRequests: cfg.showRequests !== undefined ? Boolean(cfg.showRequests) : true

    readonly property var serverSpecs: parseServerList(serversRaw)
    readonly property bool configured: serverSpecs.length > 0
    readonly property bool isFleet: serverSpecs.length > 1

    // ── Ephemeral live state ────────────────────────────────────────────────
    property var snapshots: []
    property bool paused: false
    property bool loading: false
    // -1 = Fleet Overview when isFleet; >= 0 = specific node index
    property int selectedIndex: -1
    // Secondary card mode on 2-column 1x1.5 landscape ("engine" | "tail" | "reqs")
    property string secondaryTab: "engine"

    // Teardown & generation tracking (prevents destroyed-context XHR callbacks)
    property bool _alive: true
    property int _pollGen: 0
    property var _inFlight: []

    readonly property bool showingFleet: isFleet && selectedIndex < 0
    readonly property int effectiveNodeIndex: {
        if (snapshots.length === 0) return -1
        if (!isFleet) return 0
        if (selectedIndex >= 0 && selectedIndex < snapshots.length) return selectedIndex
        return 0
    }
    readonly property var activeSnap: (!showingFleet && effectiveNodeIndex >= 0 && effectiveNodeIndex < snapshots.length)
                                      ? snapshots[effectiveNodeIndex]
                                      : null

    // ── Fleet aggregates ────────────────────────────────────────────────────
    readonly property int fleetTotalCount: snapshots.length
    readonly property int fleetOnlineCount: {
        var n = 0
        for (var i = 0; i < snapshots.length; i++) if (snapshots[i] && snapshots[i].online) n++
        return n
    }
    readonly property double fleetDecodeTokS: {
        var s = 0
        for (var i = 0; i < snapshots.length; i++) {
            var sn = snapshots[i]
            if (sn && sn.online) s += Number(sn.tokS || 0)
        }
        return s
    }
    readonly property double fleetPrefillTokS: {
        var s = 0
        for (var i = 0; i < snapshots.length; i++) {
            var sn = snapshots[i]
            if (sn && sn.online) s += Number(sn.prefillTokS || 0)
        }
        return s
    }
    readonly property int fleetActiveCount: {
        var n = 0
        for (var i = 0; i < snapshots.length; i++) {
            var sn = snapshots[i]
            if (sn && sn.online && (sn.busy || sn.state === "decode" || sn.state === "prefill")) n++
        }
        return n
    }
    readonly property int fleetQueuedCount: {
        var n = 0
        for (var i = 0; i < snapshots.length; i++) {
            var sn = snapshots[i]
            if (sn && sn.online) n += Number(sn.queued || 0)
        }
        return n
    }
    readonly property int fleetTotalRequests: {
        var n = 0
        for (var i = 0; i < snapshots.length; i++) {
            var sn = snapshots[i]
            if (sn) n += Number(sn.totalRequests || 0)
        }
        return n
    }
    readonly property var fleetActivityEvents: {
        var out = []
        for (var i = 0; i < snapshots.length; i++) {
            var sn = snapshots[i]
            if (!sn || !sn.activityEvents) continue
            for (var j = 0; j < sn.activityEvents.length; j++) {
                var ev = sn.activityEvents[j]
                out.push({
                    node: sn.name,
                    seq: Number(ev.seq || 0),
                    at: String(ev.at || ""),
                    requestId: String(ev.requestId || ""),
                    event: String(ev.event || ""),
                    outcome: String(ev.outcome || "")
                })
            }
        }
        out.sort(function(a, b) {
            if (b.at !== a.at) return b.at > a.at ? 1 : -1
            return b.seq - a.seq
        })
        return out.slice(0, 10)
    }

    // ── Responsive geometry breakpoints ─────────────────────────────────────
    readonly property real _scaleEff: Math.max(1.0, theme.textScaleEff || theme.textScale || 1.0)
    readonly property real effW: width / _scaleEff
    readonly property bool isLandscape: width > height
    readonly property bool isPanoramic: isLandscape && effW >= 1450
    readonly property bool isDualCol: isLandscape && !isPanoramic
    readonly property bool isPortrait: !isLandscape
    readonly property bool compactText: effW < 600 || (isDualCol && effW < 920)

    // ── Chrome header properties ────────────────────────────────────────────
    title: {
        if (customTitle.length) return customTitle
        if (serverSpecs.length === 1) return "Strata · " + serverSpecs[0].name
        if (activeSnap && !showingFleet) return "Strata · " + activeSnap.name
        return "Strata Monitor"
    }
    iconName: "strata"
    accentColor: theme.catSystem
    showHeader: true
    status: {
        if (!configured) return ""
        if (paused) return "PAUSED"
        if (showingFleet) return fleetOnlineCount + "/" + fleetTotalCount + " online"
        if (!activeSnap) return loading ? "Connecting…" : ""
        if (!activeSnap.online) return "OFFLINE"
        if (activeSnap.state === "decode") return "DECODE · " + fmtTokS(activeSnap.tokS)
        if (activeSnap.state === "prefill") return "PREFILL · " + fmtTokS(activeSnap.prefillTokS)
        return "IDLE"
    }
    statusColor: {
        if (!configured || paused) return theme.textSecondary
        if (showingFleet) {
            if (fleetOnlineCount === 0) return theme.error
            return fleetOnlineCount < fleetTotalCount ? theme.warning : theme.success
        }
        if (!activeSnap) return theme.textSecondary
        if (!activeSnap.online) return theme.error
        if (activeSnap.state === "decode") return theme.success
        if (activeSnap.state === "prefill") return theme.warning
        return theme.textSecondary
    }

    Accessible.name: title
    Accessible.description: {
        if (!configured) return "Strata Monitor. No servers configured. Open Settings to add a Strata server URL."
        if (showingFleet) return "Strata Fleet: " + fleetOnlineCount + " of " + fleetTotalCount + " servers online, " + fmtTokS(fleetDecodeTokS) + " decode."
        if (!activeSnap) return "Strata Monitor waiting for telemetry."
        if (!activeSnap.online) return activeSnap.name + " offline: " + (activeSnap.error || "unreachable")
        return activeSnap.name + " " + activeSnap.state + ", " + fmtTokS(activeSnap.tokS) + ", model " + (activeSnap.model || "unknown")
    }

    headerRightItem: [
        RowLayout {
            visible: w.configured && w.effW >= 420
            spacing: theme.spacingXs
            Layout.rightMargin: theme.spacingSm

            Rectangle {
                id: pauseBtn
                objectName: "strataPauseBtn"
                implicitWidth: 44
                implicitHeight: 44
                radius: theme.radiusSm
                color: w.paused ? Qt.rgba(theme.warning.r, theme.warning.g, theme.warning.b, 0.22)
                                : Qt.rgba(1, 1, 1, 0.06)
                border.width: 1
                border.color: w.paused ? theme.warning : theme.cardBorder
                Accessible.role: Accessible.Button
                Accessible.name: w.paused ? "Resume polling" : "Pause polling"

                AppIcon {
                    anchors.centerIn: parent
                    name: w.paused ? "ui-play" : "ui-pause"
                    color: w.paused ? theme.warning : theme.textPrimary
                    size: 18
                }
                MouseArea {
                    anchors.fill: parent
                    onClicked: {
                        w.paused = !w.paused
                        if (!w.paused && w.active) w.refresh()
                    }
                }
            }

            Rectangle {
                id: refreshBtn
                objectName: "strataRefreshBtn"
                implicitWidth: 44
                implicitHeight: 44
                radius: theme.radiusSm
                color: Qt.rgba(1, 1, 1, 0.06)
                border.width: 1
                border.color: theme.cardBorder
                Accessible.role: Accessible.Button
                Accessible.name: "Refresh Strata telemetry"

                AppIcon {
                    anchors.centerIn: parent
                    name: "ui-refresh"
                    color: w.loading ? w.effAccent : theme.textPrimary
                    size: 18
                }
                MouseArea {
                    anchors.fill: parent
                    onClicked: w.refresh()
                }
            }
        }
    ]

    // ── Pure helpers (unit-tested in tst_strata.qml) ────────────────────────
    function currentMs() {
        return w.nowMsOverride >= 0 ? w.nowMsOverride : Date.now()
    }

    function normalizeUrl(raw) {
        var s = String(raw || "").trim()
        if (!s.length) return ""
        if (!/^https?:\/\//i.test(s)) s = "http://" + s
        return s.replace(/\/+$/, "")
    }

    function hostLabelFromUrl(url) {
        var m = String(url || "").match(/^https?:\/\/([^:\/]+)/i)
        return (m && m[1]) ? m[1] : String(url || "server")
    }

    function parseServerList(raw) {
        var out = []
        var lines = String(raw || "").split(/\r?\n/)
        for (var i = 0; i < lines.length; i++) {
            var line = lines[i].trim()
            if (!line.length || line.charAt(0) === "#") continue
            var parts = line.split("|")
            var name = ""
            var url = ""
            var gpuUrl = ""
            if (parts.length === 1) {
                url = normalizeUrl(parts[0])
                name = hostLabelFromUrl(url)
            } else if (parts.length === 2) {
                url = normalizeUrl(parts[1])
                name = parts[0].trim() || hostLabelFromUrl(url)
            } else {
                url = normalizeUrl(parts[1])
                name = parts[0].trim() || hostLabelFromUrl(url)
                gpuUrl = normalizeUrl(parts[2])
            }
            if (!url.length) continue
            out.push({ name: name, url: url, gpuAgentUrl: gpuUrl })
        }
        return out
    }

    function makeEmptySnapshot(spec) {
        return {
            name: spec ? spec.name : "server",
            url: spec ? spec.url : "",
            gpuAgentUrl: spec ? (spec.gpuAgentUrl || "") : "",
            online: false,
            error: "",
            lastUpdatedMs: 0,
            model: "",
            version: "",
            context: 0,
            kvQuant: "",
            drafting: "",
            mtpMax: 0,
            lookup: false,
            expertSlots: 0,
            expertCacheMib: 0,
            poolWorkers: 0,
            vramFreeMib: 0,
            uptimeS: 0,
            state: "offline",
            phase: "",
            busy: false,
            queued: 0,
            tool: "",
            tokS: 0,
            tokSMean: 0,
            prefillTokS: 0,
            promptTokens: 0,
            reusedTokens: 0,
            generated: 0,
            maxTokens: 0,
            thinkingBudget: 0,
            elapsedS: 0,
            reasoningRecoveries: 0,
            tail: "",
            gpuName: "",
            cpuName: "",
            gpuUtil: -1,
            gpuTemp: -1,
            gpuPower: -1,
            gpuPowerLimit: 0,
            gpuSclkMhz: 0,
            gpuPcieGen: 0,
            gpuPcieWidth: 0,
            memMode: "vram",
            gttUsedGib: 0,
            gttTotalGib: 0,
            vramUsedGib: 0,
            vramTotalGib: 0,
            ramUsedGib: 0,
            ramTotalGib: 0,
            cpuPct: -1,
            diskReadMb: 0,
            diskWriteMb: 0,
            draftsOffered: 0,
            draftsAccepted: 0,
            convCacheEnabled: false,
            convCacheSlots: 0,
            convCacheParked: 0,
            convCacheUsedMib: 0,
            convCacheBudgetMib: 0,
            convCachePromptTokens: 0,
            convCacheReusedTokens: 0,
            convCacheReusedReqs: 0,
            convCacheReqs: 0,
            convCacheParks: 0,
            convCacheRestores: 0,
            convCacheEvictions: 0,
            convCacheRefused: 0,
            totalRequests: 0,
            totalPromptTokens: 0,
            totalOutputTokens: 0,
            totalDecodeMs: 0,
            clientDisconnectCancels: 0,
            histTokS: [],
            histPrefill: [],
            histGpuUtil: [],
            histGpuTemp: [],
            histGpuPower: [],
            histCpu: [],
            histRam: [],
            activeRequests: [],
            recentRequests: [],
            activityEvents: []
        }
    }

    function _pushHist(arr, val, cap) {
        var next = Array.isArray(arr) ? arr.slice() : []
        var n = Number(val)
        if (!isNaN(n) && isFinite(n)) next.push(n)
        var maxLen = cap || 90
        if (next.length > maxLen) next = next.slice(next.length - maxLen)
        return next
    }

    function _seedOrPushHist(prevArr, serverArr, latestVal, cap) {
        var maxLen = cap || 90
        if ((!prevArr || prevArr.length === 0) && Array.isArray(serverArr) && serverArr.length > 0) {
            var seeded = []
            var start = Math.max(0, serverArr.length - maxLen)
            for (var i = start; i < serverArr.length; i++) {
                var v = Number(serverArr[i])
                if (!isNaN(v) && isFinite(v)) seeded.push(v)
            }
            if (seeded.length > 0) return seeded
        }
        return _pushHist(prevArr, latestVal, maxLen)
    }

    function _num(v, fallback) {
        if (v === undefined || v === null || v === "") return fallback
        var n = Number(v)
        return (isNaN(n) || !isFinite(n)) ? fallback : n
    }

    function mergeServerPayloads(prevSnap, spec, metricsObj, statusObj, v1StatusObj, telemetryObj, gpuObj, nowMs) {
        var base = prevSnap ? JSON.parse(JSON.stringify(prevSnap)) : makeEmptySnapshot(spec)
        if (spec) {
            base.name = spec.name
            base.url = spec.url
            base.gpuAgentUrl = spec.gpuAgentUrl || ""
        }
        base.online = true
        base.error = ""
        base.lastUpdatedMs = nowMs

        var m = (metricsObj && typeof metricsObj === "object") ? metricsObj : ({})
        var eng = (m.engine && typeof m.engine === "object") ? m.engine : ({})
        var live = (m.live && typeof m.live === "object") ? m.live : ({})
        var cc = (m.conversation_cache && typeof m.conversation_cache === "object") ? m.conversation_cache : ({})
        var tot = (m.totals && typeof m.totals === "object") ? m.totals : ({})
        var hw = (m.hardware && typeof m.hardware === "object") ? m.hardware : ({})
        var hws = (m.hardware_static && typeof m.hardware_static === "object") ? m.hardware_static : ({})
        var hist = (m.history && typeof m.history === "object") ? m.history : ({})
        var st = (statusObj && typeof statusObj === "object") ? statusObj : ({})
        var v1 = (v1StatusObj && typeof v1StatusObj === "object") ? v1StatusObj : ({})
        var tel = (telemetryObj && typeof telemetryObj === "object") ? telemetryObj : ({})
        var gpu = (gpuObj && typeof gpuObj === "object") ? gpuObj : null

        // Engine metadata
        var modelName = String(eng.model || v1.model || base.model || "")
        if (modelName.indexOf("/") >= 0) {
            var segs = modelName.split("/")
            modelName = segs[segs.length - 1]
        }
        base.model = modelName
        base.version = String(eng.version || v1.engine || base.version || "")
        base.context = _num(eng.context !== undefined ? eng.context : eng.max_context, base.context)
        base.kvQuant = String(eng.kv || base.kvQuant || "")
        base.drafting = String(eng.drafting || eng.spec || base.drafting || "")
        base.mtpMax = _num(eng.mtp_max, base.mtpMax)
        base.lookup = eng.lookup !== undefined ? Boolean(eng.lookup) : base.lookup
        base.expertSlots = _num(eng.expert_slots, base.expertSlots)
        base.expertCacheMib = _num(eng.expert_cache_mib, base.expertCacheMib)
        base.poolWorkers = _num(eng.pool_workers, base.poolWorkers)
        base.vramFreeMib = _num(eng.vram_free_mib, base.vramFreeMib)
        base.uptimeS = _num(v1.uptime_s, base.uptimeS)

        // Live inference state
        var phase = String(st.phase || live.phase || live.state || "").toLowerCase()
        var busy = st.busy !== undefined ? Boolean(st.busy)
                   : (phase === "decode" || phase === "prefill" || phase === "running" || phase === "generating")
        var stateStr = "idle"
        if (phase === "prefill" || phase === "prompt") stateStr = "prefill"
        else if (phase === "decode" || phase === "generating" || phase === "running" || busy) stateStr = "decode"
        base.state = stateStr
        base.phase = phase || stateStr
        base.busy = busy
        base.queued = _num(st.queued !== undefined ? st.queued : live.queued, 0)
        base.tool = String(st.tool || "")
        base.reasoningRecoveries = _num(st.reasoning_recoveries, 0)

        var lastTimings = (v1.last_timings && typeof v1.last_timings === "object") ? v1.last_timings : ({})
        var tokS = _num(live.tok_s !== undefined ? live.tok_s : hw.tok_s,
                        _num(st.tokens_per_s_mean, _num(lastTimings.predicted_per_second, 0)))
        var tokSMean = _num(live.tok_s_mean !== undefined ? live.tok_s_mean : st.tokens_per_s_mean, tokS)
        var prefillTokS = _num(live.prefill_tok_s_mean !== undefined ? live.prefill_tok_s_mean : hw.prefill_tok_s_mean,
                               _num(lastTimings.prompt_per_second, 0))
        base.tokS = tokS
        base.tokSMean = tokSMean
        base.prefillTokS = prefillTokS
        base.promptTokens = _num(st.prompt_tokens !== undefined ? st.prompt_tokens : live.prompt_tokens, 0)
        base.reusedTokens = _num(live.reused, 0)
        base.generated = _num(st.generated !== undefined ? st.generated : live.generated, 0)
        base.maxTokens = _num(st.max_tokens !== undefined ? st.max_tokens : live.max_tokens, 0)
        base.thinkingBudget = _num(st.thinking_budget, 0)
        base.elapsedS = _num(st.elapsed_s !== undefined ? st.elapsed_s : live.elapsed_s, 0)
        if (st.tail !== undefined && st.tail !== null) {
            base.tail = String(st.tail)
        }

        // Hardware & memory (prefer remote GPU agent sysfs for Strix Halo GTT/VRAM when available)
        base.gpuName = String(hws.gpu_name || base.gpuName || "")
        base.cpuName = String(hws.cpu_name || base.cpuName || "")
        base.gpuUtil = _num(hw.gpu_util, base.gpuUtil)
        base.gpuTemp = _num(hw.gpu_temp, base.gpuTemp)
        base.gpuPower = _num(hw.gpu_power, base.gpuPower)
        base.gpuPowerLimit = _num(hw.gpu_power_limit, base.gpuPowerLimit)
        base.gpuPcieGen = _num(hw.gpu_pcie_gen, base.gpuPcieGen)
        base.gpuPcieWidth = _num(hw.gpu_pcie_width, base.gpuPcieWidth)
        base.ramUsedGib = _num(hw.ram_used, base.ramUsedGib)
        base.ramTotalGib = _num(hw.ram_total, base.ramTotalGib)
        base.cpuPct = _num(hw.cpu, base.cpuPct)
        base.diskReadMb = _num(hw.disk_read_mb, 0)
        base.diskWriteMb = _num(hw.disk_write_mb, 0)

        var mVramUsed = _num(hw.gpu_mem_used, -1)
        var mVramTotal = _num(hw.gpu_mem_total, -1)
        if (mVramTotal > 0) {
            base.vramUsedGib = mVramUsed >= 0 ? mVramUsed : base.vramUsedGib
            base.vramTotalGib = mVramTotal
            base.memMode = "vram"
        }

        var GiB = 1073741824.0
        if (gpu && gpu.available !== false) {
            var gttTot = _num(gpu.gtt_total_bytes, 0)
            var gttUsed = _num(gpu.gtt_used_bytes, 0)
            var vTot = _num(gpu.vram_total_bytes, 0)
            var vUsed = _num(gpu.vram_used_bytes, 0)
            if (gttTot > 0) {
                base.gttUsedGib = gttUsed / GiB
                base.gttTotalGib = gttTot / GiB
                base.memMode = "gtt"
            }
            if (vTot > 0) {
                base.vramUsedGib = vUsed / GiB
                base.vramTotalGib = vTot / GiB
                if (gttTot <= 0) base.memMode = "vram"
            }
            if (gpu.gpu_busy_pct !== undefined && gpu.gpu_busy_pct !== null) base.gpuUtil = _num(gpu.gpu_busy_pct, base.gpuUtil)
            if (gpu.temp_c !== undefined && gpu.temp_c !== null) base.gpuTemp = _num(gpu.temp_c, base.gpuTemp)
            if (gpu.power_w !== undefined && gpu.power_w !== null) base.gpuPower = _num(gpu.power_w, base.gpuPower)
            if (gpu.sclk_mhz !== undefined && gpu.sclk_mhz !== null) base.gpuSclkMhz = _num(gpu.sclk_mhz, base.gpuSclkMhz)
            if (gpu.link_width !== undefined && gpu.link_width !== null) base.gpuPcieWidth = _num(gpu.link_width, base.gpuPcieWidth)
        }

        // Speculation, conversation cache, and totals
        base.draftsOffered = _num(tot.drafts_offered, base.draftsOffered)
        base.draftsAccepted = _num(tot.drafts_accepted, base.draftsAccepted)
        base.totalRequests = _num(tot.requests, base.totalRequests)
        base.totalPromptTokens = _num(tot.prompt_tokens, base.totalPromptTokens)
        base.totalOutputTokens = _num(tot.output_tokens, base.totalOutputTokens)
        base.totalDecodeMs = _num(tot.decode_ms, base.totalDecodeMs)

        if (m.conversation_cache) {
            base.convCacheEnabled = cc.enabled !== undefined ? Boolean(cc.enabled) : true
            base.convCacheSlots = _num(cc.slots, 0)
            base.convCacheParked = _num(cc.parked, 0)
            base.convCacheBudgetMib = _num(cc.budget_mib, 0)
            base.convCacheUsedMib = _num(cc.bytes, 0) / 1048576.0
            base.convCachePromptTokens = _num(cc.prompt_tokens, 0)
            base.convCacheReusedTokens = _num(cc.reused_tokens, 0)
            base.convCacheReqs = _num(cc.requests, 0)
            base.convCacheReusedReqs = _num(cc.requests_reused, 0)
            base.convCacheParks = _num(cc.parks, 0)
            base.convCacheRestores = _num(cc.restores, 0)
            base.convCacheEvictions = _num(cc.evictions, 0)
            base.convCacheRefused = _num(cc.refused_total, 0)
        }

        // Rolling history buffers (seed from metrics.history on first poll)
        base.histTokS = _seedOrPushHist(base.histTokS, hist.tok_s, base.tokS, 90)
        base.histPrefill = _seedOrPushHist(base.histPrefill, hist.prefill_tok_s_mean, base.prefillTokS, 90)
        if (base.gpuUtil >= 0) base.histGpuUtil = _seedOrPushHist(base.histGpuUtil, hist.gpu_util, base.gpuUtil, 90)
        if (base.gpuTemp >= 0) base.histGpuTemp = _seedOrPushHist(base.histGpuTemp, hist.gpu_temp, base.gpuTemp, 90)
        if (base.gpuPower >= 0) base.histGpuPower = _seedOrPushHist(base.histGpuPower, hist.gpu_power, base.gpuPower, 90)
        if (base.cpuPct >= 0) base.histCpu = _seedOrPushHist(base.histCpu, hist.cpu, base.cpuPct, 90)
        if (base.ramUsedGib > 0) base.histRam = _seedOrPushHist(base.histRam, hist.ram_used, base.ramUsedGib, 90)

        // Completed requests from /metrics
        if (Array.isArray(m.requests)) {
            var reqs = []
            var rStart = Math.max(0, m.requests.length - 20)
            for (var ri = m.requests.length - 1; ri >= rStart; ri--) {
                var r = m.requests[ri]
                if (!r || typeof r !== "object") continue
                reqs.push({
                    id: String(r.id || ""),
                    finish: String(r.finish || "stop"),
                    promptTokens: _num(r.prompt_tokens, 0),
                    reused: _num(r.reused, 0),
                    outputTokens: _num(r.output_tokens, 0),
                    decodeTokS: _num(r.decode_tok_s, 0),
                    durationS: _num(r.duration_s, 0),
                    hitRate: _num(r.hit_rate, -1)
                })
            }
            base.recentRequests = reqs
        }

        // Active work + activity events from /v1/telemetry
        if (tel.work && typeof tel.work === "object") {
            base.clientDisconnectCancels = _num(tel.work.client_disconnect_cancels, base.clientDisconnectCancels)
            if (Array.isArray(tel.work.requests)) {
                var act = []
                for (var wi = 0; wi < tel.work.requests.length && wi < 12; wi++) {
                    var wr = tel.work.requests[wi]
                    if (!wr || typeof wr !== "object") continue
                    act.push({
                        id: String(wr.id || ""),
                        state: String(wr.state || "active"),
                        promptTokens: _num(wr.prompt_tokens, 0),
                        generated: _num(wr.generated, 0),
                        firstTokS: _num(wr.first_engine_token_s, 0)
                    })
                }
                base.activeRequests = act
            }
        }
        if (tel.activity && Array.isArray(tel.activity.events)) {
            var evs = []
            var eStart = Math.max(0, tel.activity.events.length - 16)
            for (var ei = tel.activity.events.length - 1; ei >= eStart; ei--) {
                var e = tel.activity.events[ei]
                if (!e || typeof e !== "object") continue
                evs.push({
                    seq: _num(e.seq, 0),
                    at: String(e.at || ""),
                    requestId: String(e.request_id || ""),
                    event: String(e.event || ""),
                    outcome: String(e.outcome || "")
                })
            }
            base.activityEvents = evs
        }

        return base
    }

    // ── Formatting helpers ──────────────────────────────────────────────────
    function fmtTokS(v) {
        var n = Number(v)
        if (isNaN(n) || !isFinite(n)) return "0.0 t/s"
        if (n >= 100) return Math.round(n) + " t/s"
        return n.toFixed(1) + " t/s"
    }

    function fmtInt(v) {
        var n = Math.round(Number(v) || 0)
        if (n >= 1000000) return (n / 1000000).toFixed(1) + "M"
        if (n >= 10000) return (n / 1000).toFixed(1) + "k"
        return String(n)
    }

    function fmtGib(v) {
        var n = Number(v)
        if (isNaN(n) || !isFinite(n) || n < 0) return "0.0G"
        return n >= 100 ? (Math.round(n) + "G") : (n.toFixed(1) + "G")
    }

    function fmtDuration(sec) {
        var s = Math.max(0, Number(sec) || 0)
        if (s < 60) return s.toFixed(1) + "s"
        var m = Math.floor(s / 60)
        var r = Math.floor(s % 60)
        if (m < 60) return m + "m " + r + "s"
        var h = Math.floor(m / 60)
        return h + "h " + (m % 60) + "m"
    }

    function fmtPct(num, den) {
        var d = Number(den) || 0
        if (d <= 0) return "—"
        return Math.round(Math.max(0, Math.min(100, (Number(num) || 0) * 100.0 / d))) + "%"
    }

    function stateColor(snap) {
        if (!snap || !snap.online) return theme.error
        if (snap.state === "decode") return theme.success
        if (snap.state === "prefill") return theme.warning
        return theme.textSecondary
    }

    function stateLabel(snap) {
        if (!snap || !snap.online) return "OFFLINE"
        if (snap.state === "decode") return "DECODE"
        if (snap.state === "prefill") return "PREFILL"
        return "IDLE"
    }

    function _ratio(used, total) {
        var t = Number(total) || 0
        if (t <= 0) return 0
        return Math.max(0, Math.min(1, (Number(used) || 0) / t))
    }

    function _barColor(ratio, defaultCol) {
        if (ratio >= 0.90) return theme.error
        if (ratio >= 0.75) return theme.warning
        return defaultCol
    }

    // ── Polling engine (NetHub-gated, teardown-safe) ────────────────────────
    function _abortAllInFlight() {
        var list = w._inFlight
        w._inFlight = []
        if (!Array.isArray(list)) return
        for (var i = 0; i < list.length; i++) {
            var h = list[i]
            if (h && typeof h.abort === "function") {
                try { h.abort() } catch (e) {}
            }
        }
    }

    function _trackXhr(xhr) {
        if (!xhr) return
        var list = w._inFlight.slice()
        list.push(xhr)
        w._inFlight = list
    }

    function _untrackXhr(xhr) {
        if (!xhr) return
        var list = w._inFlight
        var idx = list.indexOf(xhr)
        if (idx >= 0) {
            var next = list.slice()
            next.splice(idx, 1)
            w._inFlight = next
        }
    }

    function _syncSnapshotSlots() {
        var specs = w.serverSpecs
        var prevLen = w.snapshots.length
        var prevByUrl = {}
        for (var i = 0; i < w.snapshots.length; i++) {
            if (w.snapshots[i]) prevByUrl[w.snapshots[i].url] = w.snapshots[i]
        }
        var next = []
        for (var j = 0; j < specs.length; j++) {
            var prev = prevByUrl[specs[j].url]
            if (prev) {
                var copy = JSON.parse(JSON.stringify(prev))
                copy.name = specs[j].name
                copy.gpuAgentUrl = specs[j].gpuAgentUrl || ""
                next.push(copy)
            } else {
                next.push(makeEmptySnapshot(specs[j]))
            }
        }
        w.snapshots = next
        if (specs.length <= 1) {
            w.selectedIndex = 0
        } else if (prevLen <= 1 || w.selectedIndex >= specs.length) {
            w.selectedIndex = -1
        }
    }

    function _pollAll(force, gateOverride) {
        if (!w._alive) return
        var specs = w.serverSpecs
        if (specs.length === 0) {
            w._abortAllInFlight()
            w.snapshots = []
            w.loading = false
            return
        }
        if (!force && (!w.active || w.paused)) return

        w._pollGen += 1
        var gen = w._pollGen
        w._abortAllInFlight()
        w.loading = true

        if (w.snapshots.length !== specs.length) {
            w._syncSnapshotSlots()
        }

        var hub = gateOverride || w._hub()
        var pendingServers = specs.length

        function pollServer(index, spec) {
            var endpoints = [
                { key: "metrics", url: spec.url + "/metrics", token: w.apiKey },
                { key: "status", url: spec.url + "/status", token: w.apiKey },
                { key: "v1Status", url: spec.url + "/v1/status", token: w.apiKey },
                { key: "telemetry", url: spec.url + "/v1/telemetry", token: w.apiKey }
            ]
            if (spec.gpuAgentUrl && spec.gpuAgentUrl.length) {
                endpoints.push({ key: "gpu", url: spec.gpuAgentUrl + "/gpu", token: w.gpuAgentToken })
            }

            var results = {}
            var primaryOk = false
            var firstError = ""
            var remaining = endpoints.length

            function settleEndpoint() {
                remaining -= 1
                if (remaining > 0) return
                if (!w || !w._alive || gen !== w._pollGen) return

                var prev = (index < w.snapshots.length) ? w.snapshots[index] : makeEmptySnapshot(spec)
                var updated
                if (primaryOk) {
                    updated = mergeServerPayloads(
                        prev, spec,
                        results.metrics, results.status, results.v1Status, results.telemetry, results.gpu,
                        w.currentMs()
                    )
                } else {
                    updated = prev ? JSON.parse(JSON.stringify(prev)) : makeEmptySnapshot(spec)
                    updated.name = spec.name
                    updated.url = spec.url
                    updated.online = false
                    updated.state = "offline"
                    updated.busy = false
                    updated.tokS = 0
                    updated.error = firstError || "unreachable"
                }

                var list = w.snapshots.slice()
                if (index < list.length) {
                    list[index] = updated
                    w.snapshots = list
                }

                pendingServers -= 1
                if (pendingServers <= 0) w.loading = false
            }

            for (var e = 0; e < endpoints.length; e++) {
                (function(ep) {
                    var handle = null
                    var reqOpts = {
                        url: ep.url,
                        timeout: Math.min(4500, Math.max(1500, w.pollSec * 900)),
                        xhrFactory: w.xhrFactory,
                        onDone: function(status, body) {
                            if (!w || !w._alive || gen !== w._pollGen) return
                            w._untrackXhr(handle)
                            try {
                                var parsed = JSON.parse(body)
                                results[ep.key] = parsed
                                if (ep.key === "metrics" || ep.key === "status" || ep.key === "v1Status") {
                                    primaryOk = true
                                }
                            } catch (err) {
                                if (!firstError) firstError = "invalid json"
                            }
                            settleEndpoint()
                        },
                        onError: function(reason, detail) {
                            if (!w || !w._alive || gen !== w._pollGen) return
                            w._untrackXhr(handle)
                            if (!firstError && (ep.key === "metrics" || ep.key === "status" || ep.key === "v1Status")) {
                                firstError = detail ? (reason + ": " + detail) : String(reason || "error")
                            }
                            settleEndpoint()
                        }
                    }
                    if (ep.token && ep.token.length) {
                        reqOpts.authToken = ep.token
                    }
                    handle = hub.request(reqOpts)
                    w._trackXhr(handle)
                })(endpoints[e])
            }
        }

        for (var i = 0; i < specs.length; i++) {
            pollServer(i, specs[i])
        }
    }

    function refresh() {
        w._pollAll(true, null)
    }

    function testConnection(gateOverride) {
        w._pollAll(true, gateOverride || null)
    }

    readonly property string _cfgKey: serversRaw + "|" + pollSec + "|" + apiKey + "|" + gpuAgentToken
    on_CfgKeyChanged: {
        w._syncSnapshotSlots()
        if (w.active && !w.paused && w.configured) fetchDebounce.restart()
    }
    onActiveChanged: {
        if (!w.active) {
            w._pollGen += 1
            w._abortAllInFlight()
            w.loading = false
        } else if (w.configured && !w.paused) {
            fetchDebounce.restart()
        }
    }
    Component.onCompleted: {
        w._syncSnapshotSlots()
        if (w.active && !w.paused && w.configured) fetchDebounce.restart()
    }
    Component.onDestruction: {
        w._alive = false
        w._pollGen += 1
        w._abortAllInFlight()
    }

    Timer {
        id: fetchDebounce
        interval: 250
        repeat: false
        onTriggered: if (w._alive && w.active && !w.paused && w.configured) w._pollAll(false, null)
    }

    Timer {
        id: pollTimer
        interval: Math.max(1000, w.pollSec * 1000)
        repeat: true
        running: w._alive && w.active && !w.paused && w.configured
        onTriggered: w._pollAll(false, null)
    }

    // ── Reusable internal UI primitives ─────────────────────────────────────
    component SubCard: Rectangle {
        radius: theme.radiusMd
        color: Qt.rgba(theme.cardBackgroundAlt.r, theme.cardBackgroundAlt.g, theme.cardBackgroundAlt.b, 0.72)
        border.width: 1
        border.color: Qt.rgba(theme.cardBorder.r, theme.cardBorder.g, theme.cardBorder.b, 0.75)
        clip: true
    }

    component MetricBar: Item {
        id: mbar
        property string label: ""
        property string valueText: ""
        property real ratio: 0
        property color fillColor: theme.catSystem
        Layout.fillWidth: true
        implicitHeight: mbCol.implicitHeight

        ColumnLayout {
            id: mbCol
            anchors.left: parent.left
            anchors.right: parent.right
            spacing: 3

            RowLayout {
                Layout.fillWidth: true
                spacing: theme.spacingXs
                Text {
                    text: mbar.label
                    color: theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontDisplay
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                    Layout.minimumWidth: 40
                }
                Text {
                    text: mbar.valueText
                    color: theme.textPrimary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                    font.weight: Font.Medium
                    elide: Text.ElideRight
                    horizontalAlignment: Text.AlignRight
                    Layout.maximumWidth: Math.max(80, mbar.width * 0.60)
                }
            }
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 6
                radius: 3
                color: Qt.rgba(1, 1, 1, 0.10)
                Rectangle {
                    width: Math.max(0, Math.min(parent.width, parent.width * Math.max(0, Math.min(1, mbar.ratio))))
                    height: parent.height
                    radius: 3
                    color: mbar.fillColor
                    Behavior on width {
                        enabled: w.active && !theme.effectiveReduceMotion
                        NumberAnimation { duration: theme.motionFast }
                    }
                }
            }
        }
    }

    component TrendTile: Rectangle {
        id: ttile
        property string label: ""
        property string valueText: ""
        property var series: []
        property color lineColor: theme.catSystem
        property string scaleMode: "auto"
        property real minVal: 0
        property real maxVal: 100
        radius: theme.radiusSm
        color: Qt.rgba(1, 1, 1, 0.03)
        border.width: 1
        border.color: Qt.rgba(theme.cardBorder.r, theme.cardBorder.g, theme.cardBorder.b, 0.45)
        clip: true

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: theme.spacingXs + 2
            spacing: 2

            RowLayout {
                Layout.fillWidth: true
                spacing: theme.spacingXs
                Text {
                    text: ttile.label
                    color: theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontDisplay
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    text: ttile.valueText
                    color: ttile.lineColor
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                    Layout.maximumWidth: Math.max(70, ttile.width * 0.52)
                }
            }

            Sparkline {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumHeight: 28
                values: ttile.series || []
                color: ttile.lineColor
                fill: true
                showAxes: false
                showStatistics: false
                scaleMode: ttile.scaleMode
                minimumValue: ttile.minVal
                maximumValue: ttile.maxVal
                active: w.active
            }
        }
    }

    component TabChip: Rectangle {
        id: chip
        property string label: ""
        property bool selected: false
        property color dotColor: "transparent"
        property bool showDot: false
        signal tapped()

        implicitHeight: Math.max(44, chipLabel.implicitHeight + 14)
        implicitWidth: Math.max(68, chipRow.implicitWidth + 22)
        radius: theme.radiusSm
        color: selected ? Qt.rgba(w.effAccent.r, w.effAccent.g, w.effAccent.b, 0.22)
                        : Qt.rgba(1, 1, 1, 0.05)
        border.width: 1
        border.color: selected ? w.effAccent : theme.cardBorder
        Accessible.role: Accessible.Button
        Accessible.name: chip.label

        RowLayout {
            id: chipRow
            anchors.centerIn: parent
            spacing: 6
            Rectangle {
                visible: chip.showDot
                width: 8; height: 8; radius: 4
                color: chip.dotColor
            }
            Text {
                id: chipLabel
                text: chip.label
                color: chip.selected ? theme.textPrimary : theme.textSecondary
                font.pixelSize: theme.fontMinimum
                font.family: theme.fontDisplay
                font.weight: chip.selected ? Font.DemiBold : Font.Normal
                elide: Text.ElideRight
                Layout.maximumWidth: 160
            }
        }
        MouseArea {
            anchors.fill: parent
            onClicked: chip.tapped()
        }
    }

    // ── Reusable section cards for Node View ────────────────────────────────
    component LiveInferenceCard: SubCard {
        id: liveCard
        property var snap: null
        readonly property bool isOnline: Boolean(snap && snap.online)
        readonly property int ctxUsed: snap ? (Number(snap.promptTokens || 0) + Number(snap.generated || 0)) : 0
        readonly property real ctxRatio: snap && snap.context > 0 ? w._ratio(ctxUsed, snap.context) : 0
        implicitHeight: liveCol.implicitHeight + (theme.spacingSm + 2) * 2

        ColumnLayout {
            id: liveCol
            anchors.fill: parent
            anchors.margins: theme.spacingSm + 2
            spacing: theme.spacingXs + 2

            // Model + state row
            RowLayout {
                Layout.fillWidth: true
                spacing: theme.spacingSm

                Rectangle {
                    implicitWidth: badgeTxt.implicitWidth + 14
                    implicitHeight: Math.max(24, badgeTxt.implicitHeight + 6)
                    radius: 6
                    color: Qt.rgba(w.stateColor(liveCard.snap).r, w.stateColor(liveCard.snap).g, w.stateColor(liveCard.snap).b, 0.22)
                    border.width: 1
                    border.color: w.stateColor(liveCard.snap)
                    Text {
                        id: badgeTxt
                        anchors.centerIn: parent
                        text: w.stateLabel(liveCard.snap)
                        color: w.stateColor(liveCard.snap)
                        font.pixelSize: theme.fontMinimum
                        font.family: theme.fontMono
                        font.weight: Font.Bold
                    }
                }

                Text {
                    text: liveCard.isOnline
                          ? (liveCard.snap && liveCard.snap.model ? liveCard.snap.model : "No model reported")
                          : "Server offline"
                    color: theme.textPrimary
                    font.pixelSize: theme.fontLabel
                    font.family: theme.fontDisplay
                    font.weight: Font.DemiBold
                    wrapMode: Text.Wrap
                    Layout.fillWidth: true
                }
            }

            // Hero tok/s + secondary speeds
            RowLayout {
                Layout.fillWidth: true
                spacing: theme.spacingMd

                ColumnLayout {
                    spacing: 0
                    Layout.fillWidth: true
                    Text {
                        objectName: "strataHeroTokS"
                        text: liveCard.isOnline ? w.fmtTokS(liveCard.snap.tokS) : "—"
                        color: liveCard.isOnline ? (liveCard.snap.state === "decode" ? theme.success : theme.textPrimary) : theme.error
                        font.pixelSize: Math.max(theme.fontMinimum + 8, Math.round(theme.fontData * (w.compactText ? 0.72 : 0.85)))
                        font.family: theme.fontMono
                        font.weight: Font.Bold
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }
                    Text {
                        text: liveCard.isOnline
                              ? ("Prefill " + w.fmtTokS(liveCard.snap.prefillTokS)
                                 + (liveCard.snap.queued > 0 ? (" · Q:" + liveCard.snap.queued) : ""))
                              : (liveCard.snap && liveCard.snap.error ? liveCard.snap.error : (liveCard.snap ? liveCard.snap.url : ""))
                        color: liveCard.isOnline ? theme.textSecondary : theme.error
                        font.pixelSize: theme.fontMinimum
                        font.family: theme.fontMono
                        wrapMode: Text.Wrap
                        Layout.fillWidth: true
                    }
                }

                ColumnLayout {
                    visible: liveCard.isOnline && liveCard.width / w._scaleEff >= 340
                    spacing: 2
                    Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                    Text {
                        text: "Gen " + w.fmtInt(liveCard.snap ? liveCard.snap.generated : 0)
                              + (liveCard.snap && liveCard.snap.maxTokens > 0 ? ("/" + w.fmtInt(liveCard.snap.maxTokens)) : "")
                        color: theme.textPrimary
                        font.pixelSize: theme.fontMinimum
                        font.family: theme.fontMono
                        horizontalAlignment: Text.AlignRight
                        Layout.alignment: Qt.AlignRight
                    }
                    Text {
                        text: "Prompt " + w.fmtInt(liveCard.snap ? liveCard.snap.promptTokens : 0)
                              + (liveCard.snap && liveCard.snap.reusedTokens > 0
                                 ? (" (" + w.fmtPct(liveCard.snap.reusedTokens, liveCard.snap.promptTokens) + " hit)")
                                 : "")
                        color: theme.textSecondary
                        font.pixelSize: theme.fontMinimum
                        font.family: theme.fontMono
                        horizontalAlignment: Text.AlignRight
                        Layout.alignment: Qt.AlignRight
                    }
                }
            }

            // Context utilization bar
            MetricBar {
                label: liveCard.snap && liveCard.snap.kvQuant
                       ? ("Context · KV " + liveCard.snap.kvQuant + (liveCard.snap.drafting ? (" · " + liveCard.snap.drafting) : ""))
                       : "Context"
                valueText: liveCard.snap && liveCard.snap.context > 0
                           ? (w.fmtInt(liveCard.ctxUsed) + " / " + w.fmtInt(liveCard.snap.context))
                           : w.fmtInt(liveCard.ctxUsed)
                ratio: liveCard.ctxRatio
                fillColor: w._barColor(liveCard.ctxRatio, w.effAccent)
            }

            // Footer meta (uptime / elapsed / active requests)
            RowLayout {
                visible: liveCard.isOnline
                Layout.fillWidth: true
                spacing: theme.spacingSm
                Text {
                    text: (liveCard.snap && liveCard.snap.elapsedS > 0
                           ? ("Elapsed " + w.fmtDuration(liveCard.snap.elapsedS))
                           : (liveCard.snap && liveCard.snap.uptimeS > 0 ? ("Up " + w.fmtDuration(liveCard.snap.uptimeS)) : "Ready"))
                          + (liveCard.snap && liveCard.snap.tool ? (" · Tool: " + liveCard.snap.tool) : "")
                    color: theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    visible: liveCard.snap && liveCard.snap.version.length > 0
                    text: liveCard.snap ? liveCard.snap.version : ""
                    color: theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                    elide: Text.ElideRight
                    Layout.maximumWidth: Math.max(80, liveCard.width * 0.4)
                }
            }
        }
    }

    component HardwareCard: SubCard {
        id: hwCard
        property var snap: null
        readonly property bool isGtt: Boolean(snap && snap.memMode === "gtt" && snap.gttTotalGib > 0)
        readonly property real gpuMemUsed: isGtt ? Number(snap.gttUsedGib || 0) : (snap ? Number(snap.vramUsedGib || 0) : 0)
        readonly property real gpuMemTotal: isGtt ? Number(snap.gttTotalGib || 0) : (snap ? Number(snap.vramTotalGib || 0) : 0)
        readonly property real gpuMemRatio: w._ratio(gpuMemUsed, gpuMemTotal)
        readonly property real ramRatio: snap ? w._ratio(snap.ramUsedGib, snap.ramTotalGib) : 0
        readonly property real gpuUtilRatio: snap && snap.gpuUtil >= 0 ? Math.max(0, Math.min(1, snap.gpuUtil / 100.0)) : 0
        implicitHeight: hwCol.implicitHeight + (theme.spacingSm + 2) * 2

        ColumnLayout {
            id: hwCol
            anchors.fill: parent
            anchors.margins: theme.spacingSm + 2
            spacing: theme.spacingXs + 2

            RowLayout {
                Layout.fillWidth: true
                spacing: theme.spacingSm
                Text {
                    text: "Hardware"
                    color: theme.textPrimary
                    font.pixelSize: theme.fontLabel
                    font.family: theme.fontDisplay
                    font.weight: Font.DemiBold
                    Layout.fillWidth: true
                }
                Text {
                    text: {
                        if (!hwCard.snap || !hwCard.snap.online) return "—"
                        var parts = []
                        if (hwCard.snap.gpuTemp >= 0) parts.push(Math.round(hwCard.snap.gpuTemp) + "°C")
                        if (hwCard.snap.gpuPower >= 0) parts.push(Math.round(hwCard.snap.gpuPower) + "W")
                        if (hwCard.snap.gpuSclkMhz > 0 && hwCard.width / w._scaleEff >= 360) parts.push(Math.round(hwCard.snap.gpuSclkMhz) + "MHz")
                        return parts.length ? parts.join(" · ") : "—"
                    }
                    color: hwCard.snap && hwCard.snap.gpuTemp >= 85 ? theme.warning : theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                }
            }

            Text {
                visible: Boolean(hwCard.snap && hwCard.snap.gpuName && hwCard.snap.gpuName.length > 0)
                text: hwCard.snap ? hwCard.snap.gpuName : ""
                color: theme.textSecondary
                font.pixelSize: theme.fontMinimum
                font.family: theme.fontDisplay
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }

            MetricBar {
                label: "GPU Util"
                valueText: hwCard.snap && hwCard.snap.gpuUtil >= 0 ? (Math.round(hwCard.snap.gpuUtil) + "%") : "—"
                ratio: hwCard.gpuUtilRatio
                fillColor: w._barColor(hwCard.gpuUtilRatio, theme.catSystem)
            }

            MetricBar {
                label: hwCard.isGtt ? "Unified GTT" : "GPU VRAM"
                valueText: hwCard.gpuMemTotal > 0
                           ? (w.fmtGib(hwCard.gpuMemUsed) + " / " + w.fmtGib(hwCard.gpuMemTotal))
                           : "—"
                ratio: hwCard.gpuMemRatio
                fillColor: w._barColor(hwCard.gpuMemRatio, theme.success)
            }

            MetricBar {
                label: "System RAM"
                valueText: hwCard.snap && hwCard.snap.ramTotalGib > 0
                           ? (w.fmtGib(hwCard.snap.ramUsedGib) + " / " + w.fmtGib(hwCard.snap.ramTotalGib))
                           : "—"
                ratio: hwCard.ramRatio
                fillColor: w._barColor(hwCard.ramRatio, w.effAccent)
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: theme.spacingSm
                Text {
                    text: "CPU " + (hwCard.snap && hwCard.snap.cpuPct >= 0 ? (Math.round(hwCard.snap.cpuPct) + "%") : "—")
                    color: theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    visible: hwCard.snap && (hwCard.snap.diskReadMb > 0 || hwCard.snap.diskWriteMb > 0 || hwCard.snap.gpuPcieWidth > 0)
                    text: hwCard.snap && (hwCard.snap.diskReadMb > 0 || hwCard.snap.diskWriteMb > 0)
                          ? ("Disk R:" + hwCard.snap.diskReadMb.toFixed(0) + " W:" + hwCard.snap.diskWriteMb.toFixed(0) + " MB/s")
                          : (hwCard.snap && hwCard.snap.gpuPcieWidth > 0
                             ? ("PCIe x" + hwCard.snap.gpuPcieWidth + (hwCard.snap.gpuPcieGen > 0 ? (" Gen" + hwCard.snap.gpuPcieGen) : ""))
                             : "")
                    color: theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                    elide: Text.ElideRight
                    Layout.maximumWidth: Math.max(90, hwCard.width * 0.58)
                }
            }
        }
    }

    component TrendsCard: SubCard {
        id: trendsCard
        property var snap: null
        property bool fourUp: true

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: theme.spacingSm + 2
            spacing: theme.spacingXs + 2

            RowLayout {
                Layout.fillWidth: true
                Text {
                    text: "Live Trends"
                    color: theme.textPrimary
                    font.pixelSize: theme.fontLabel
                    font.family: theme.fontDisplay
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    text: (trendsCard.snap && trendsCard.snap.histTokS ? trendsCard.snap.histTokS.length : 0) + " pts"
                    color: theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                }
            }

            GridLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                columns: 2
                rowSpacing: theme.spacingXs + 2
                columnSpacing: theme.spacingXs + 2

                TrendTile {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    label: "Decode"
                    valueText: trendsCard.snap ? w.fmtTokS(trendsCard.snap.tokS) : "—"
                    series: trendsCard.snap ? trendsCard.snap.histTokS : []
                    lineColor: theme.success
                }

                TrendTile {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    label: trendsCard.fourUp ? "Prefill" : "GPU Util"
                    valueText: trendsCard.fourUp
                               ? (trendsCard.snap ? w.fmtTokS(trendsCard.snap.prefillTokS) : "—")
                               : (trendsCard.snap && trendsCard.snap.gpuUtil >= 0 ? (Math.round(trendsCard.snap.gpuUtil) + "%") : "—")
                    series: trendsCard.fourUp
                            ? (trendsCard.snap ? trendsCard.snap.histPrefill : [])
                            : (trendsCard.snap ? trendsCard.snap.histGpuUtil : [])
                    lineColor: trendsCard.fourUp ? theme.warning : theme.catSystem
                    scaleMode: trendsCard.fourUp ? "auto" : "fixed"
                    minVal: 0
                    maxVal: 100
                }

                TrendTile {
                    visible: trendsCard.fourUp
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    label: "GPU Util"
                    valueText: trendsCard.snap && trendsCard.snap.gpuUtil >= 0 ? (Math.round(trendsCard.snap.gpuUtil) + "%") : "—"
                    series: trendsCard.snap ? trendsCard.snap.histGpuUtil : []
                    lineColor: theme.catSystem
                    scaleMode: "fixed"
                    minVal: 0
                    maxVal: 100
                }

                TrendTile {
                    visible: trendsCard.fourUp
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    label: "GPU Power"
                    valueText: trendsCard.snap && trendsCard.snap.gpuPower >= 0 ? (Math.round(trendsCard.snap.gpuPower) + "W") : "—"
                    series: trendsCard.snap ? trendsCard.snap.histGpuPower : []
                    lineColor: w.effAccent
                }
            }
        }
    }

    component EngineCacheCard: SubCard {
        id: engCard
        property var snap: null
        readonly property real specRatio: snap && snap.draftsOffered > 0
                                          ? w._ratio(snap.draftsAccepted, snap.draftsOffered) : 0
        readonly property real cacheHitRatio: snap && snap.convCachePromptTokens > 0
                                              ? w._ratio(snap.convCacheReusedTokens, snap.convCachePromptTokens) : 0
        readonly property real cacheMemRatio: snap && snap.convCacheBudgetMib > 0
                                              ? w._ratio(snap.convCacheUsedMib, snap.convCacheBudgetMib) : 0
        implicitHeight: engCol.implicitHeight + (theme.spacingSm + 2) * 2

        ColumnLayout {
            id: engCol
            anchors.fill: parent
            anchors.margins: theme.spacingSm + 2
            spacing: theme.spacingXs + 2

            RowLayout {
                Layout.fillWidth: true
                Text {
                    text: "Speculation & KV Cache"
                    color: theme.textPrimary
                    font.pixelSize: theme.fontLabel
                    font.family: theme.fontDisplay
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    text: engCard.snap ? (w.fmtInt(engCard.snap.totalRequests) + " reqs") : "—"
                    color: theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                }
            }

            MetricBar {
                label: "Draft Accept" + (engCard.snap && engCard.snap.drafting ? (" (" + engCard.snap.drafting + ")") : "")
                valueText: engCard.snap && engCard.snap.draftsOffered > 0
                           ? (Math.round(engCard.specRatio * 100) + "% · " + w.fmtInt(engCard.snap.draftsAccepted) + "/" + w.fmtInt(engCard.snap.draftsOffered))
                           : "No drafts"
                ratio: engCard.specRatio
                fillColor: theme.success
            }

            MetricBar {
                label: "KV Cache Hit" + (engCard.snap && engCard.snap.convCacheSlots > 0
                                         ? (" · " + engCard.snap.convCacheParked + "/" + engCard.snap.convCacheSlots + " parked")
                                         : "")
                valueText: engCard.snap && engCard.snap.convCachePromptTokens > 0
                           ? (Math.round(engCard.cacheHitRatio * 100) + "% (" + w.fmtInt(engCard.snap.convCacheReusedTokens) + ")")
                           : (engCard.snap && engCard.snap.convCacheEnabled ? "Warming" : "Off")
                ratio: engCard.cacheHitRatio
                fillColor: theme.catSystem
            }

            MetricBar {
                visible: Boolean(engCard.snap && engCard.snap.convCacheBudgetMib > 0)
                label: "Cache Budget"
                valueText: engCard.snap
                           ? (Math.round(engCard.snap.convCacheUsedMib) + " / " + Math.round(engCard.snap.convCacheBudgetMib) + " MiB")
                           : "—"
                ratio: engCard.cacheMemRatio
                fillColor: w._barColor(engCard.cacheMemRatio, w.effAccent)
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: theme.spacingSm
                Text {
                    text: engCard.snap
                          ? ("Tokens In:" + w.fmtInt(engCard.snap.totalPromptTokens) + " Out:" + w.fmtInt(engCard.snap.totalOutputTokens))
                          : "—"
                    color: theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    visible: Boolean(engCard.snap && engCard.snap.expertSlots > 0)
                    text: engCard.snap ? ("Exp:" + engCard.snap.expertSlots) : ""
                    color: theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                }
            }
        }
    }

    component TailCard: SubCard {
        id: tailCard
        property var snap: null

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: theme.spacingSm + 2
            spacing: theme.spacingXs

            RowLayout {
                Layout.fillWidth: true
                Text {
                    text: "Live Output Tail"
                    color: theme.textPrimary
                    font.pixelSize: theme.fontLabel
                    font.family: theme.fontDisplay
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    visible: Boolean(tailCard.snap && tailCard.snap.reasoningRecoveries > 0)
                    text: "Recov:" + (tailCard.snap ? tailCard.snap.reasoningRecoveries : 0)
                    color: theme.warning
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                }
            }

            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                Text {
                    anchors.fill: parent
                    text: (tailCard.snap && tailCard.snap.tail && tailCard.snap.tail.length)
                          ? tailCard.snap.tail
                          : (tailCard.snap && tailCard.snap.busy ? "Generating tokens…" : "Idle — waiting for next generation stream.")
                    color: (tailCard.snap && tailCard.snap.tail && tailCard.snap.tail.length) ? theme.textPrimary : theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                    wrapMode: Text.Wrap
                    elide: Text.ElideRight
                    verticalAlignment: Text.AlignTop
                }
            }
        }
    }

    component RecentRequestsCard: SubCard {
        id: reqCard
        property var snap: null
        property int maxRows: 4
        readonly property var rows: (snap && Array.isArray(snap.recentRequests))
                                    ? snap.recentRequests.slice(0, maxRows) : []

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: theme.spacingSm + 2
            spacing: theme.spacingXs

            RowLayout {
                Layout.fillWidth: true
                Text {
                    text: "Recent Requests"
                    color: theme.textPrimary
                    font.pixelSize: theme.fontLabel
                    font.family: theme.fontDisplay
                    font.weight: Font.DemiBold
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    text: reqCard.rows.length ? (reqCard.rows.length + " latest") : "None yet"
                    color: theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontMono
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 4

                Repeater {
                    model: reqCard.rows
                    delegate: RowLayout {
                        required property var modelData
                        Layout.fillWidth: true
                        spacing: theme.spacingSm

                        Text {
                            text: String(modelData.finish || "stop").toUpperCase()
                            color: modelData.finish === "stop" ? theme.success
                                   : (modelData.finish === "length" ? theme.warning : theme.error)
                            font.pixelSize: theme.fontMinimum
                            font.family: theme.fontMono
                            font.weight: Font.DemiBold
                            elide: Text.ElideRight
                            Layout.maximumWidth: 74
                        }
                        Text {
                            text: w.fmtTokS(modelData.decodeTokS)
                            color: theme.textPrimary
                            font.pixelSize: theme.fontMinimum
                            font.family: theme.fontMono
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                        Text {
                            text: w.fmtInt(modelData.promptTokens) + "→" + w.fmtInt(modelData.outputTokens)
                            color: theme.textSecondary
                            font.pixelSize: theme.fontMinimum
                            font.family: theme.fontMono
                            elide: Text.ElideRight
                            Layout.maximumWidth: Math.max(85, reqCard.width * 0.42)
                        }
                    }
                }

                Item { Layout.fillHeight: true }
            }
        }
    }

    // ── Main body content ───────────────────────────────────────────────────
    ColumnLayout {
        anchors.fill: parent
        spacing: theme.spacingSm

        // 1. Unconfigured empty state (zero egress)
        Item {
            visible: !w.configured
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                anchors.centerIn: parent
                width: Math.min(parent.width - theme.spacingLg, 580)
                spacing: theme.spacingSm

                AppIcon {
                    name: "strata"
                    color: w.effAccent
                    size: 44
                    Layout.alignment: Qt.AlignHCenter
                }
                Text {
                    text: "Connect a Strata server"
                    color: theme.textPrimary
                    font.pixelSize: theme.fontTitle
                    font.family: theme.fontDisplay
                    font.weight: Font.DemiBold
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    Layout.fillWidth: true
                }
                Text {
                    text: "Open Settings to add one or more Strata endpoints (name | http://host:8080 | http://host:9101)."
                    color: theme.textSecondary
                    font.pixelSize: theme.fontMinimum
                    font.family: theme.fontDisplay
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    Layout.fillWidth: true
                }
            }
        }

        // 2. Fleet / Node tab bar (only when 2+ servers configured)
        Flickable {
            visible: w.configured && w.isFleet
            Layout.fillWidth: true
            Layout.preferredHeight: Math.max(46, tabRow.implicitHeight)
            contentWidth: tabRow.implicitWidth
            contentHeight: height
            clip: true
            flickableDirection: Flickable.HorizontalFlick

            RowLayout {
                id: tabRow
                height: parent.height
                spacing: theme.spacingXs + 2

                TabChip {
                    objectName: "strataFleetTab"
                    label: "Fleet (" + w.fleetOnlineCount + "/" + w.fleetTotalCount + ")"
                    selected: w.showingFleet
                    showDot: true
                    dotColor: w.fleetOnlineCount === w.fleetTotalCount ? theme.success
                              : (w.fleetOnlineCount > 0 ? theme.warning : theme.error)
                    onTapped: w.selectedIndex = -1
                }

                Repeater {
                    model: w.snapshots
                    delegate: TabChip {
                        required property var modelData
                        required property int index
                        objectName: "strataNodeTab_" + index
                        label: modelData.name + (modelData.online && modelData.tokS > 0
                                                 ? (" · " + Math.round(modelData.tokS) + "t/s") : "")
                        selected: !w.showingFleet && w.effectiveNodeIndex === index
                        showDot: true
                        dotColor: w.stateColor(modelData)
                        onTapped: w.selectedIndex = index
                    }
                }
            }
        }

        // 3. Fleet Overview (when 2+ servers and Fleet tab active)
        ColumnLayout {
            visible: w.configured && w.showingFleet
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: theme.spacingSm

            // Aggregate fleet KPI strip
            SubCard {
                Layout.fillWidth: true
                Layout.preferredHeight: fleetKpiRow.implicitHeight + theme.spacingSm * 2

                RowLayout {
                    id: fleetKpiRow
                    anchors.fill: parent
                    anchors.margins: theme.spacingSm
                    spacing: theme.spacingMd

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Text {
                            text: "Fleet Decode"
                            color: theme.textSecondary
                            font.pixelSize: theme.fontMinimum
                            font.family: theme.fontDisplay
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                        Text {
                            objectName: "strataFleetDecodeText"
                            text: w.fmtTokS(w.fleetDecodeTokS)
                            color: theme.success
                            font.pixelSize: Math.max(theme.fontTitle, Math.round(theme.fontData * 0.62))
                            font.family: theme.fontMono
                            font.weight: Font.Bold
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Text {
                            text: "Prefill"
                            color: theme.textSecondary
                            font.pixelSize: theme.fontMinimum
                            font.family: theme.fontDisplay
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                        Text {
                            text: w.fmtTokS(w.fleetPrefillTokS)
                            color: theme.warning
                            font.pixelSize: Math.max(theme.fontTitle, Math.round(theme.fontData * 0.62))
                            font.family: theme.fontMono
                            font.weight: Font.Bold
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                    }

                    ColumnLayout {
                        visible: w.effW >= 540
                        Layout.fillWidth: true
                        spacing: 0
                        Text {
                            text: "Active / Q"
                            color: theme.textSecondary
                            font.pixelSize: theme.fontMinimum
                            font.family: theme.fontDisplay
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                        Text {
                            text: w.fleetActiveCount + " / " + w.fleetQueuedCount
                            color: theme.textPrimary
                            font.pixelSize: Math.max(theme.fontTitle, Math.round(theme.fontData * 0.62))
                            font.family: theme.fontMono
                            font.weight: Font.Bold
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                    }

                    ColumnLayout {
                        visible: w.effW >= 780
                        Layout.fillWidth: true
                        spacing: 0
                        Text {
                            text: "Session Reqs"
                            color: theme.textSecondary
                            font.pixelSize: theme.fontMinimum
                            font.family: theme.fontDisplay
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                        Text {
                            text: w.fmtInt(w.fleetTotalRequests)
                            color: theme.textPrimary
                            font.pixelSize: Math.max(theme.fontTitle, Math.round(theme.fontData * 0.62))
                            font.family: theme.fontMono
                            font.weight: Font.Bold
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                    }
                }
            }

            // Fleet node cards grid (1-tap drill-in)
            GridLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                columns: w.isPanoramic ? Math.min(3, Math.max(2, w.snapshots.length))
                         : (w.isDualCol ? 2 : 1)
                rowSpacing: theme.spacingSm
                columnSpacing: theme.spacingSm

                Repeater {
                    model: w.snapshots
                    delegate: SubCard {
                        id: nodeCard
                        required property var modelData
                        required property int index
                        objectName: "strataFleetNodeCard_" + index
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.minimumHeight: 118
                        border.color: modelData.online ? Qt.rgba(w.stateColor(modelData).r, w.stateColor(modelData).g, w.stateColor(modelData).b, 0.55)
                                                       : Qt.rgba(theme.error.r, theme.error.g, theme.error.b, 0.45)

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: theme.spacingSm + 2
                            spacing: theme.spacingXs

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: theme.spacingXs
                                Text {
                                    text: modelData.name
                                    color: theme.textPrimary
                                    font.pixelSize: theme.fontLabel
                                    font.family: theme.fontDisplay
                                    font.weight: Font.DemiBold
                                    elide: Text.ElideRight
                                    Layout.fillWidth: true
                                }
                                Text {
                                    text: w.stateLabel(modelData)
                                    color: w.stateColor(modelData)
                                    font.pixelSize: theme.fontMinimum
                                    font.family: theme.fontMono
                                    font.weight: Font.Bold
                                }
                            }

                            Text {
                                text: modelData.online ? (modelData.model || modelData.url) : (modelData.error || "Offline")
                                color: theme.textSecondary
                                font.pixelSize: theme.fontMinimum
                                font.family: theme.fontDisplay
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: theme.spacingSm
                                Text {
                                    text: modelData.online ? w.fmtTokS(modelData.tokS) : "—"
                                    color: modelData.online ? theme.textPrimary : theme.error
                                    font.pixelSize: theme.fontTitle
                                    font.family: theme.fontMono
                                    font.weight: Font.Bold
                                }
                                Sparkline {
                                    visible: modelData.online && modelData.histTokS && modelData.histTokS.length > 1
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 32
                                    values: modelData.histTokS || []
                                    color: w.stateColor(modelData)
                                    scaleMode: "auto"
                                    fill: true
                                    showAxes: false
                                    showStatistics: false
                                    active: w.active
                                }
                            }

                            Text {
                                text: {
                                    if (!modelData.online) return modelData.url
                                    var memStr = (modelData.memMode === "gtt" && modelData.gttTotalGib > 0)
                                                 ? ("GTT " + w.fmtGib(modelData.gttUsedGib) + "/" + w.fmtGib(modelData.gttTotalGib))
                                                 : (modelData.vramTotalGib > 0
                                                    ? ("VRAM " + w.fmtGib(modelData.vramUsedGib) + "/" + w.fmtGib(modelData.vramTotalGib))
                                                    : ("RAM " + w.fmtGib(modelData.ramUsedGib)))
                                    var g = modelData.gpuUtil >= 0 ? ("GPU " + Math.round(modelData.gpuUtil) + "%") : ""
                                    var t = modelData.gpuTemp >= 0 ? (Math.round(modelData.gpuTemp) + "°C") : ""
                                    var p = modelData.gpuPower >= 0 ? (Math.round(modelData.gpuPower) + "W") : ""
                                    return [g, t, p, memStr].filter(function(x) { return x.length > 0 }).join(" · ")
                                }
                                color: theme.textSecondary
                                font.pixelSize: theme.fontMinimum
                                font.family: theme.fontMono
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: w.selectedIndex = nodeCard.index
                        }
                    }
                }
            }
        }

        // 4A. Node View — 3-Column Panoramic Landscape (1x3 and wide 1x2)
        RowLayout {
            visible: w.configured && !w.showingFleet && w.isPanoramic
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: theme.spacingSm

            // Column 1: Live Inference + Live Output Tail
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 34
                spacing: theme.spacingSm

                LiveInferenceCard {
                    snap: w.activeSnap
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: w.showLiveTail ? 56 : 100
                }
                TailCard {
                    visible: w.showLiveTail
                    snap: w.activeSnap
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: 44
                }
            }

            // Column 2: Hardware & Memory + Speculation & KV Cache
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 31
                spacing: theme.spacingSm

                HardwareCard {
                    snap: w.activeSnap
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: 52
                }
                EngineCacheCard {
                    snap: w.activeSnap
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: 48
                }
            }

            // Column 3: Live Trends (4-up) + Recent Requests
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 35
                spacing: theme.spacingSm

                TrendsCard {
                    snap: w.activeSnap
                    fourUp: true
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: w.showRequests ? 58 : 100
                }
                RecentRequestsCard {
                    visible: w.showRequests
                    snap: w.activeSnap
                    maxRows: 4
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: 42
                }
            }
        }

        // 4B. Node View — 2-Column Landscape (default 1x1.5 side-by-side)
        RowLayout {
            visible: w.configured && !w.showingFleet && w.isDualCol
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: theme.spacingSm

            // Left Column: Live Inference + Hardware & Memory
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 49
                spacing: theme.spacingSm

                LiveInferenceCard {
                    snap: w.activeSnap
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: 50
                }
                HardwareCard {
                    snap: w.activeSnap
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: 50
                }
            }

            // Right Column: Live Trends + Switchable Secondary Card (Engine | Tail | Reqs)
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 51
                spacing: theme.spacingSm

                TrendsCard {
                    snap: w.activeSnap
                    fourUp: w.effW >= 950 && !w.isFleet
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: 44
                }

                // Touch view switcher pills
                RowLayout {
                    visible: w.showLiveTail || w.showRequests
                    Layout.fillWidth: true
                    spacing: theme.spacingXs

                    TabChip {
                        objectName: "strataSubTabEngine"
                        label: "Cache"
                        selected: w.secondaryTab === "engine"
                        Layout.fillWidth: true
                        onTapped: w.secondaryTab = "engine"
                    }
                    TabChip {
                        visible: w.showLiveTail
                        objectName: "strataSubTabTail"
                        label: "Tail"
                        selected: w.secondaryTab === "tail"
                        Layout.fillWidth: true
                        onTapped: w.secondaryTab = "tail"
                    }
                    TabChip {
                        visible: w.showRequests
                        objectName: "strataSubTabReqs"
                        label: "Reqs"
                        selected: w.secondaryTab === "reqs"
                        Layout.fillWidth: true
                        onTapped: w.secondaryTab = "reqs"
                    }
                }

                EngineCacheCard {
                    visible: w.secondaryTab === "engine" || (!w.showLiveTail && !w.showRequests)
                    snap: w.activeSnap
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: 48
                }
                TailCard {
                    visible: w.showLiveTail && w.secondaryTab === "tail"
                    snap: w.activeSnap
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: 48
                }
                RecentRequestsCard {
                    visible: w.showRequests && w.secondaryTab === "reqs"
                    snap: w.activeSnap
                    maxRows: 4
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: 48
                }
            }
        }

        // 4C. Node View — Portrait Vertical Stack (1x1.5 / 1x2 / 1x3 portrait)
        ColumnLayout {
            visible: w.configured && !w.showingFleet && w.isPortrait
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: theme.spacingSm

            LiveInferenceCard {
                snap: w.activeSnap
                Layout.fillWidth: true
                Layout.preferredHeight: Math.max(170, implicitHeight)
            }

            HardwareCard {
                snap: w.activeSnap
                Layout.fillWidth: true
                Layout.preferredHeight: Math.max(170, implicitHeight)
            }

            TrendsCard {
                snap: w.activeSnap
                fourUp: true
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumHeight: 190
            }

            EngineCacheCard {
                snap: w.activeSnap
                Layout.fillWidth: true
                Layout.preferredHeight: Math.max(170, implicitHeight)
            }

            TailCard {
                visible: w.showLiveTail && w.height >= 1150
                snap: w.activeSnap
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumHeight: 130
            }

            RecentRequestsCard {
                visible: w.showRequests && w.height >= 1500
                snap: w.activeSnap
                maxRows: w.height >= 2000 ? 6 : 4
                Layout.fillWidth: true
                Layout.preferredHeight: Math.max(170, (w.height >= 2000 ? 6 : 4) * (theme.fontMinimum + 10) + 56)
            }
        }
    }
}
