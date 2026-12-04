import QtQuick
import QtTest
import "../../ui/qml" as App

// COVERS: widget:strata, schema:strata.servers, schema:strata.apiKey, schema:strata.gpuAgentToken, schema:strata.pollSec, schema:strata.showLiveTail, schema:strata.showRequests
// Offline deterministic test suite for StrataWidget.qml (single-node + fleet,
// Strix Halo GTT + discrete VRAM, NetHub FakeXHR seam, teardown abort safety).
Item {
    id: root
    width: 1400; height: 900

    function makeFake() {
        return {
            method: "", url: "", sent: false, aborted: false,
            readyState: 0, status: 0, responseText: "", headers: ({}),
            timeout: 0, ontimeout: null, onreadystatechange: null,
            open: function (m, u) { this.method = m; this.url = u; this.readyState = 1 },
            setRequestHeader: function (k, v) { this.headers[k] = v },
            send: function () { this.sent = true },
            abort: function () { this.aborted = true },
            resolveWith: function (status, body) {
                this.status = status; this.responseText = body; this.readyState = 4
                if (this.onreadystatechange) this.onreadystatechange()
            },
            fireTimeout: function () { if (this.ontimeout) this.ontimeout() }
        }
    }

    WidgetHarness {
        id: h
        x: 0; y: 0
        width: 1264; height: 612
        widgetFile: "StrataWidget.qml"
        expanded: false
        active: false
    }

    App.WidgetCatalog { id: catalog }
    App.WidgetConfigSchema { id: schema }

    function sampleMetricsPayload() {
        return JSON.stringify({
            engine: {
                model: "/models/Qwen3.5-397B-A17B",
                version: "strata 0.4.2",
                context: 131072,
                kv: "q8_0",
                drafting: "mtp",
                mtp_max: 3,
                lookup: true,
                expert_slots: 128,
                expert_cache_mib: 24576,
                pool_workers: 4
            },
            live: {
                state: "decode",
                phase: "decode",
                queued: 1,
                tok_s: 44.6,
                tok_s_mean: 41.2,
                prefill_tok_s_mean: 618.4,
                prompt_tokens: 8420,
                reused: 6100,
                generated: 348,
                max_tokens: 4096,
                elapsed_s: 8.5
            },
            conversation_cache: {
                enabled: true,
                slots: 4,
                parked: 2,
                budget_mib: 32768,
                bytes: 16 * 1024 * 1024 * 1024,
                prompt_tokens: 92000,
                reused_tokens: 71000,
                requests: 24,
                requests_reused: 19,
                parks: 14,
                restores: 11,
                evictions: 1,
                refused_total: 0
            },
            totals: {
                requests: 64,
                prompt_tokens: 284000,
                output_tokens: 49200,
                decode_ms: 1180000,
                drafts_offered: 2400,
                drafts_accepted: 1760
            },
            hardware: {
                gpu_util: 92.0,
                gpu_temp: 68.0,
                gpu_power: 94.0,
                gpu_power_limit: 120.0,
                gpu_mem_used: 20.5,
                gpu_mem_total: 24.0,
                gpu_pcie_gen: 4,
                gpu_pcie_width: 16,
                ram_used: 96.4,
                ram_total: 128.0,
                cpu: 26.5,
                disk_read_mb: 14.2,
                disk_write_mb: 1.5
            },
            hardware_static: {
                gpu_name: "Radeon 8060S",
                cpu_name: "Ryzen AI Max+ 395"
            },
            history: {
                tok_s: [31.0, 36.2, 41.5, 44.6],
                prefill_tok_s_mean: [510.0, 580.0, 618.4],
                gpu_util: [76.0, 88.0, 92.0],
                gpu_power: [70.0, 86.0, 94.0]
            },
            requests: [
                { id: "req-1", finish: "stop", prompt_tokens: 4200, reused: 3100, output_tokens: 320, decode_tok_s: 43.2, duration_s: 7.4, hit_rate: 0.74 },
                { id: "req-2", finish: "length", prompt_tokens: 6100, reused: 4800, output_tokens: 1024, decode_tok_s: 41.8, duration_s: 24.5, hit_rate: 0.79 }
            ]
        })
    }

    function sampleStatusPayload() {
        return JSON.stringify({
            busy: true,
            phase: "decode",
            queued: 1,
            tool: "bash",
            reasoning_recoveries: 1,
            tokens_per_s_mean: 42.1,
            prompt_tokens: 8420,
            generated: 348,
            max_tokens: 4096,
            elapsed_s: 8.5,
            tail: "Speculative MTP verification complete; streaming output tokens."
        })
    }

    function sampleV1StatusPayload() {
        return JSON.stringify({
            uptime_s: 86400,
            model: "Qwen3.5-397B-A17B",
            engine: "strata 0.4.2",
            last_timings: { prompt_n: 8420, prompt_per_second: 618.4, predicted_n: 348, predicted_per_second: 44.6 }
        })
    }

    function sampleTelemetryPayload() {
        return JSON.stringify({
            work: {
                client_disconnect_cancels: 2,
                requests: [{ id: "req-live", state: "decode", prompt_tokens: 8420, generated: 348, first_engine_token_s: 0.42 }]
            },
            activity: {
                events: [
                    { seq: 10, at: "2026-09-28T22:00:01Z", request_id: "req-live", event: "admitted", outcome: "ok" }
                ]
            }
        })
    }

    function sampleStrixGpuPayload() {
        var GiB = 1073741824
        return JSON.stringify({
            available: true,
            card: "card0",
            gtt_used_bytes: Math.round(91.4 * GiB),
            gtt_total_bytes: Math.round(112.0 * GiB),
            vram_used_bytes: Math.round(1.8 * GiB),
            vram_total_bytes: Math.round(4.0 * GiB),
            gpu_busy_pct: 95.0,
            temp_c: 69.5,
            power_w: 97.2,
            sclk_mhz: 2650,
            link_width: 16
        })
    }

    TestCase {
        name: "StrataWidgetTests"
        when: windowShown

        function init() {
            tryVerify(function () { return h.ready }, 4000)
            h.active = false
            h.item.xhrFactory = null
            h.item.paused = false
            h.item.selectedIndex = -1
            h.item.secondaryTab = "engine"
            h.item.snapshots = []
            h.storeCtl.resetSettings(h.instanceId, {})
            wait(20)
        }

        function test_catalog_and_schema_contract() {
            var entry = catalog.def("strata")
            verify(entry !== null, "strata registered in WidgetCatalog")
            compare(entry.type, "strata")
            compare(entry.category, "System")
            compare(entry.dflt, "1x1.5")
            compare(entry.sizes.join(","), "1x1.5,1x2,1x3")
            verify(catalog.desc("strata").length > 0, "strata has a catalog description")

            var scObj = schema.schemaFor("strata")
            var keys = []
            for (var s = 0; s < scObj.sections.length; s++) {
                var flds = scObj.sections[s].fields || []
                for (var f = 0; f < flds.length; f++)
                    if (flds[f].key) keys.push(flds[f].key)
            }
            verify(keys.indexOf("servers") >= 0, "schema has servers")
            verify(keys.indexOf("apiKey") >= 0, "schema has apiKey")
            verify(keys.indexOf("gpuAgentToken") >= 0, "schema has gpuAgentToken")
            verify(keys.indexOf("pollSec") >= 0, "schema has pollSec")
            verify(keys.indexOf("showLiveTail") >= 0, "schema has showLiveTail")
            verify(keys.indexOf("showRequests") >= 0, "schema has showRequests")

            // Verify settings round-trip into widget properties
            h.storeCtl.resetSettings(h.instanceId, {
                servers: "alpaca | http://alpaca:8080",
                apiKey: "tok-a",
                gpuAgentToken: "tok-g",
                pollSec: 5,
                showLiveTail: false,
                showRequests: false
            })
            compare(h.item.serversRaw, "alpaca | http://alpaca:8080", "servers setting applied")
            compare(h.item.apiKey, "tok-a", "apiKey setting applied")
            compare(h.item.gpuAgentToken, "tok-g", "gpuAgentToken setting applied")
            compare(h.item.pollSec, 5, "pollSec setting applied")
            compare(h.item.showLiveTail, false, "showLiveTail setting applied")
            compare(h.item.showRequests, false, "showRequests setting applied")
        }

        function test_unconfigured_zero_egress() {
            var count = 0
            h.item.xhrFactory = function () { count++; return root.makeFake() }
            h.active = true
            h.item.refresh()
            wait(300)
            compare(h.item.configured, false, "empty servers is unconfigured")
            compare(count, 0, "unconfigured widget makes zero outbound HTTP requests")
            h.active = false
        }

        function test_parseServerList_formats() {
            var list = h.item.parseServerList(
                "# comment line\n\n"
                + "alpaca | http://alpaca:8080/ | http://alpaca:9101/\n"
                + "llama | 10.0.0.22:8080\n"
                + "https://gpu-box.local:8443\n"
            )
            compare(list.length, 3, "parses 3 valid lines and ignores comments/blanks")
            compare(list[0].name, "alpaca")
            compare(list[0].url, "http://alpaca:8080")
            compare(list[0].gpuAgentUrl, "http://alpaca:9101")
            compare(list[1].name, "llama")
            compare(list[1].url, "http://10.0.0.22:8080")
            compare(list[1].gpuAgentUrl, "")
            compare(list[2].name, "gpu-box.local")
            compare(list[2].url, "https://gpu-box.local:8443")
        }

        function test_single_server_poll_strix_halo_gtt() {
            var xhrs = []
            h.item.xhrFactory = function () {
                var f = root.makeFake()
                xhrs.push(f)
                return f
            }
            h.storeCtl.resetSettings(h.instanceId, {
                servers: "alpaca | http://alpaca:8080 | http://alpaca:9101",
                pollSec: 10
            })
            h.item.testConnection()
            compare(xhrs.length, 5, "polls /metrics, /status, /v1/status, /v1/telemetry, and /gpu")

            for (var i = 0; i < xhrs.length; i++) {
                var u = xhrs[i].url
                if (u.indexOf("/metrics") >= 0) xhrs[i].resolveWith(200, root.sampleMetricsPayload())
                else if (u.indexOf("/v1/status") >= 0) xhrs[i].resolveWith(200, root.sampleV1StatusPayload())
                else if (u.indexOf("/status") >= 0) xhrs[i].resolveWith(200, root.sampleStatusPayload())
                else if (u.indexOf("/v1/telemetry") >= 0) xhrs[i].resolveWith(200, root.sampleTelemetryPayload())
                else if (u.indexOf("/gpu") >= 0) xhrs[i].resolveWith(200, root.sampleStrixGpuPayload())
            }

            compare(h.item.isFleet, false, "single server stays in dedicated Node View")
            compare(h.item.showingFleet, false)
            compare(h.item.snapshots.length, 1)
            var sn = h.item.activeSnap
            verify(sn !== null && sn.online, "snapshot is online")
            compare(sn.model, "Qwen3.5-397B-A17B", "strips path prefix from model")
            compare(sn.state, "decode")
            fuzzyCompare(sn.tokS, 44.6, 0.01)
            fuzzyCompare(sn.prefillTokS, 618.4, 0.01)
            compare(sn.memMode, "gtt", "sysfs /gpu GTT total selects Unified GTT mode")
            fuzzyCompare(sn.gttUsedGib, 91.4, 0.1)
            fuzzyCompare(sn.gttTotalGib, 112.0, 0.1)
            compare(sn.gpuSclkMhz, 2650)
            compare(sn.histTokS.length, 4, "seeds history from metrics.history")
            compare(sn.recentRequests.length, 2, "populates recent completed requests newest-first")
            compare(sn.recentRequests[0].id, "req-2")
            verify(sn.tail.indexOf("Speculative MTP") >= 0, "populates live output tail")
            compare(h.item.loading, false)
        }

        function test_fleet_aggregation_and_drill_in() {
            var xhrs = []
            h.item.xhrFactory = function () {
                var f = root.makeFake()
                xhrs.push(f)
                return f
            }
            h.storeCtl.resetSettings(h.instanceId, {
                servers: "alpaca | http://alpaca:8080\nllama | http://llama:8080",
                pollSec: 10
            })
            h.item.testConnection()
            compare(xhrs.length, 8, "polls 4 endpoints per server for 2 servers")

            for (var i = 0; i < xhrs.length; i++) {
                var u = xhrs[i].url
                if (u.indexOf("alpaca") >= 0) {
                    if (u.indexOf("/metrics") >= 0) xhrs[i].resolveWith(200, root.sampleMetricsPayload())
                    else if (u.indexOf("/v1/status") >= 0) xhrs[i].resolveWith(200, root.sampleV1StatusPayload())
                    else if (u.indexOf("/status") >= 0) xhrs[i].resolveWith(200, root.sampleStatusPayload())
                    else xhrs[i].resolveWith(200, root.sampleTelemetryPayload())
                } else {
                    xhrs[i].resolveWith(503, "Service Unavailable")
                }
            }

            compare(h.item.isFleet, true, "2 servers enables Fleet mode")
            compare(h.item.showingFleet, true, "opens on Fleet Overview by default")
            compare(h.item.fleetTotalCount, 2)
            compare(h.item.fleetOnlineCount, 1)
            fuzzyCompare(h.item.fleetDecodeTokS, 44.6, 0.01)
            compare(h.item.snapshots[0].memMode, "vram", "without /gpu agent uses discrete VRAM from /metrics")
            compare(h.item.snapshots[1].online, false, "503 server marked offline")

            // Drill into node 0 and return to fleet
            h.item.selectedIndex = 0
            compare(h.item.showingFleet, false)
            compare(h.item.activeSnap.name, "alpaca")
            h.item.selectedIndex = -1
            compare(h.item.showingFleet, true)
        }

        function test_destruction_aborts_in_flight_requests() {
            var comp = Qt.createComponent("WidgetHarness.qml")
            compare(comp.status, Component.Ready, "WidgetHarness compiles cleanly")
            var dynH = comp.createObject(root, {
                width: 1264, height: 612, active: false, widgetFile: "StrataWidget.qml"
            })
            verify(dynH !== null)
            tryVerify(function () { return dynH.ready }, 4000)

            var fakeList = []
            dynH.item.xhrFactory = function () { var f = root.makeFake(); fakeList.push(f); return f }
            dynH.storeCtl.resetSettings(dynH.instanceId, { servers: "alpaca | http://alpaca:8080", pollSec: 10 })
            dynH.item.testConnection()
            compare(fakeList.length, 4)

            dynH.destroy()
            wait(50)

            var aborted = 0
            for (var i = 0; i < fakeList.length; i++) {
                if (fakeList[i].aborted) aborted++
                // Firing late callbacks after destroy must not throw or warn
                fakeList[i].resolveWith(200, "{}")
            }
            compare(aborted, 4, "all in-flight XHRs aborted on Component.onDestruction")
        }
    }
}
