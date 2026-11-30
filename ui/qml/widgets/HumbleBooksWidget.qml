import QtQuick
import QtQuick.Layouts
import QtQuick.Controls

// ─────────────────────────────────────────────────────────────────────────
// HumbleBooksWidget - monitors active book, comic, sci-fi, and cookbook
// bundles on Humble Bundle with live countdowns, cover art, tier values,
// and category filters (Tech, Comics, SF, RPG, Cookbooks, Hobbies, Other).
//
// Egress is gated exclusively through NetHub; bundle metadata is parsed
// from the public landing page without tracking, cookies, or user credentials.
// Multiple widget instances share cached bundle data via "humble-books-v1".
// ─────────────────────────────────────────────────────────────────────────
WidgetChrome {
    id: w
    property var metrics: ({})
    property bool expanded: false
    property bool active: true
    property var store: null
    property string instanceId: ""
    property int tick: 0
    property double nowMsOverride: -1

    // Egress gate: injected by Dashboard, fallback for standalone/tests.
    property var netHub: null
    NetHub { id: _fallbackHub }
    function _hub() { return netHub ? netHub : _fallbackHub }

    // Test seams for offline deterministic testing and external URL dispatch
    property var xhrFactory: null
    property var bridge: (typeof configBridge !== "undefined") ? configBridge : null
    property var externalOpener: function(url) {
        if (!url) return false
        var safeUrl = String(url).trim().replace(/["'`$\\]/g, "")
        if (w.bridge && typeof w.bridge.executeCommand === "function") {
            var cmd = "if command -v hyprctl >/dev/null 2>&1; then "
                    + "  TARGET_MON=$(hyprctl monitors 2>/dev/null | awk '/^Monitor / { cur=$2; mons[n++] = cur } /at 0x0/ { origin = cur } tolower($0) ~ /(xeneon|edge)/ { edge[cur] = 1 } END { if (origin && !edge[origin]) { print origin; exit } for (i=0; i<n; i++) { m = mons[i]; if (!edge[m]) { print m; exit } } }'); "
                    + "  if [ -n \"$TARGET_MON\" ]; then "
                    + "    hyprctl dispatch \"hl.dsp.focus({ monitor = \\\"$TARGET_MON\\\" })\" >/dev/null 2>&1 || hyprctl dispatch focusmonitor \"$TARGET_MON\" >/dev/null 2>&1 || true; "
                    + "    sleep 0.05; "
                    + "  fi; "
                    + "elif command -v swaymsg >/dev/null 2>&1; then "
                    + "  TARGET_OUT=$(swaymsg -t get_outputs 2>/dev/null | awk '/\"name\":/ { gsub(/[\" ,]/, \"\", $2); cur=$2; outs[n++] = cur } tolower($0) ~ /(xeneon|edge)/ { edge[cur] = 1 } END { for (i=0; i<n; i++) { o = outs[i]; if (!edge[o]) { print o; exit } } }'); "
                    + "  if [ -n \"$TARGET_OUT\" ]; then swaymsg focus output \"$TARGET_OUT\" >/dev/null 2>&1 || true; fi; "
                    + "fi; "
                    + "xdg-open \"" + safeUrl + "\" >/dev/null 2>&1 || true"
            if (w.bridge.executeCommand(cmd)) return true
        }
        return Qt.openUrlExternally(url)
    }

    title: (w.width < 360 && !w.expanded) ? "Books" : "Humble Books"
    iconName: "humblebooks"
    accentColor: theme.catEntertainment
    showHeader: !micro

    Accessible.name: "Humble Bundle Book Monitor"
    Accessible.description: w.filteredBundles.length === 0
        ? "No active book bundles"
        : (w.filteredBundles.length + " " + (w.activeCategory === "all" ? "bundles" : w.activeCategory + " bundles") + " available")

    // ── Live per-instance config ─────────────────────────────────────────────
    readonly property var cfg: {
        var _ = store ? store.revision : 0
        return (store && instanceId) ? JSON.parse(JSON.stringify(store.settingsFor(instanceId))) : ({})
    }
    readonly property string configuredCategory: (cfg && cfg.category) ? String(cfg.category).toLowerCase() : "all"
    readonly property int pollHours: Math.max(1, Math.min(24, Number((cfg && cfg.pollHours !== undefined) ? cfg.pollHours : 2)))

    // Active category filter state
    // selectedCategories is an array of lowercase keys, e.g. ["all"], ["tech"], ["tech", "sf"]
    property var selectedCategories: [configuredCategory || "all"]
    property string activeCategory: "all"

    onConfiguredCategoryChanged: {
        var c = (w.configuredCategory || "all").toLowerCase()
        w.selectedCategories = [c]
        w.activeCategory = c
    }

    onActiveCategoryChanged: {
        var cat = (w.activeCategory || "all").toLowerCase()
        if (cat.indexOf(",") >= 0) {
            var parts = cat.split(",").map(function(s) { return s.trim().toLowerCase() }).filter(function(s) { return s.length > 0 })
            w.selectedCategories = parts.length > 0 ? parts : ["all"]
        } else if (w.selectedCategories.length !== 1 || w.selectedCategories[0] !== cat) {
            w.selectedCategories = [cat]
        }
    }

    function isCategoryActive(key) {
        if (!key) return false
        var k = String(key).toLowerCase()
        var cats = w.selectedCategories || ["all"]
        return cats.indexOf(k) >= 0
    }

    function toggleCategory(key) {
        if (!key) return
        var k = String(key).toLowerCase()
        if (k === "all") {
            w.activeCategory = "all"
            w.selectedCategories = ["all"]
            return
        }
        if (w.isCategoryActive(k)) {
            w.activeCategory = "all"
            w.selectedCategories = ["all"]
        } else {
            w.activeCategory = k
            w.selectedCategories = [k]
        }
    }

    // ── State ────────────────────────────────────────────────────────────────
    property var bundles: []
    property bool loading: false
    property string errorText: ""
    property string stateHelp: ""
    property double lastSuccessAt: 0
    property int _seq: 0
    property var _xhr: null
    property var selectedBundle: null

    // ── Top-Tier Pricing Cache & Resolution ──────────────────────────────────
    property var tierPriceCache: ({})
    property var _tierResolveQueue: []
    property bool _resolvingTier: false

    readonly property var knownTopTierPrices: ({
        "batmandaycomicsbundledccomics_bookbundle": "$20",
        "50essentialfantagraphicstitlesfantagraphics_bookbundle": "$25",
        "dungeonmastersguildtopcontentfromddcommunity_bookbundle": "$25",
        "cprogrammingmasterclasscodefasterbuildsmartermasterc_bookbundle": "$18",
        "legendinmistotherscaperpgcollectionsonoak_bookbundle": "$18",
        "aiinproductiongovernancereliabilityandapplicationmanning_bookbundle": "$40",
        "thinklikeprogrammer2026nostarch_bookbundle": "$40",
        "softwarearchitecture2026oreilly_bookbundle": "$30",
        "masterscraftmegabundlevaliantentertainment_bookbundle": "$20",
        "ultimatelinuxcloudinfrastructurebundlepackt_bookbundle": "$25",
        "moderndesigncreativebundle2026packt_bookbundle": "$25",
        "imagein20smegabundleimagecomics_bookbundle": "$25",
        "cavernsthraciamoregoodmangames_bookbundle": "$40",
        "eatyourproteinketocookbookbundleforcarnivorespagestreetpublishing_bookbundle": "$18",
        "originalworldstimothyzahnopenroadmedia_bookbundle": "$18",
        "gregbearbirthdaybundleopenroadmedia_bookbundle": "$18",
        "bestcjcherryhdawbooks_bookbundle": "$18",
        "kurtbusieksastrocity30thanniversaryimagecomics_bookbundle": "$18",
        "joehaldemanforeverwarandbeyondopenroadmedia_bookbundle": "$18",
        "bestbrianwaldissopenroadmedia_bookbundle": "$18",
        "gatchamanandspeedracermadcavestudios_bookbundle": "$18"
    })

    readonly property string sharedKind: "humble-books-v1"
    readonly property string sharedKey: "books"
    readonly property string url: "https://www.humblebundle.com/books"

    function currentMs() { return w.nowMsOverride >= 0 ? w.nowMsOverride : Date.now() }

    // ── Classification ───────────────────────────────────────────────────────
    function classify(prod) {
        if (!prod) return "Other"
        var name = (prod.tile_name || prod.title || "") + " " + (prod.tile_short_name || "")
        var author = prod.author || ""
        var nameLower = (name + " " + author).toLowerCase()
        var stamp = (prod.tile_stamp || prod.category || "").toLowerCase()
        var rawDesc = (prod.description && prod.description !== "$undefined") ? prod.description : ""
        var blurb = (prod.short_marketing_blurb || "") + " " + (prod.marketing_blurb || "") + " " + rawDesc
        var blurbLower = blurb.toLowerCase()
        var allText = nameLower + " " + blurbLower

        // 1. Comics & Manga & Graphic Novels
        var comicPublishers = [
            "dark horse", "dynamite", "fantagraphics", "boom! studios", "boom studios",
            "image comics", "top shelf", "idw", "valiant", "last gasp", "oni press",
            "humanoids", "2000 ad", "titan comics", "heavy metal", "viz media", "kodansha",
            "mad cave studios", "dc comics", "marvel", "vault comics"
        ]
        var comicKeywords = [
            "comic", "comics", "manga", "graphic novel", "webtoon", "light novel",
            "bande dessinee", "superhero", "vampirella", "red sonja", "saga", "monstress"
        ]
        if (stamp === "comics" || nameLower.indexOf("comic bundle") >= 0 || nameLower.indexOf("comics bundle") >= 0) return "Comics"
        for (var cp = 0; cp < comicPublishers.length; cp++) {
            if (nameLower.indexOf(comicPublishers[cp]) >= 0) return "Comics"
        }
        for (var ck = 0; ck < comicKeywords.length; ck++) {
            if (allText.indexOf(comicKeywords[ck]) >= 0) return "Comics"
        }

        // 2. Tech / Programming / Engineering / Cloud / STEM (Check BEFORE Cookbooks so C++ / Python cookbooks map to Tech)
        var techPublishers = [
            "no starch", "packt", "o'reilly", "oreilly", "manning", "apress", "pragmatic",
            "mercury learning", "bpb", "bleeding edge", "springer", "morgan claypool",
            "morgan  claypool", "make:", "make -", "make co", "zenva", "mit press", "crc press"
        ]
        var techKeywords = [
            "tech book", "programming", "programmer", "software", "linux", "cloud",
            "cybersecurity", "python", "c++", "coding", "web dev", "ai in production",
            "creative bundle", "data science", "it & security", "devops", "code faster",
            "computer", "machine learning", "deep learning", "data visualization", "physics",
            "applied mathematics", "applied math", "maker", "electronics", "hacking", "hacker",
            "functional programming", "react.js", "nosql", "sql", "3d printing", "drones",
            "game dev", "game programming", "developing your own games", "uxui", "ux design",
            "claude code", "stem", "open source", "microcontroller", "arduino", "raspberry pi",
            "algorithms", "cyber", "sysadmin", "infrastructure & ops", "infrastructure  ops",
            "networking", "data architecture", "kubernetes", "docker", "rust",
            "javascript", "typescript", "golang", "pocket primers", "artificial intelligence"
        ]
        if (nameLower.indexOf("tech book bundle") >= 0) return "Tech"
        for (var tp = 0; tp < techPublishers.length; tp++) {
            if (nameLower.indexOf(techPublishers[tp]) >= 0) return "Tech"
        }
        for (var i = 0; i < techKeywords.length; i++) {
            if (allText.indexOf(techKeywords[i]) >= 0) return "Tech"
        }

        // 3. Tabletop RPGs (D&D, Pathfinder, Call of Cthulhu, etc.)
        var rpgPublishers = [
            "son of oak", "goodman games", "roll20", "paizo", "kobold press", "free league",
            "modiphius", "evil hat", "monte cook", "chaosium", "onyx path", "pelgrane",
            "green ronin", "steve jackson games", "troll lord", "cubicle 7"
        ]
        var rpgKeywords = [
            "rpg bundle", "tabletop rpg", "ttrpg", "dungeon master", "d&d", "dungeons & dragons",
            "pathfinder", "call of cthulhu", "roleplaying", "role playing", "role-playing",
            "campaign setting", "character sheet", "adventures in", "tabletop adventure"
        ]
        if (nameLower.indexOf("rpg bundle") >= 0) return "RPG"
        for (var rp = 0; rp < rpgPublishers.length; rp++) {
            if (nameLower.indexOf(rpgPublishers[rp]) >= 0) return "RPG"
        }
        for (var rk = 0; rk < rpgKeywords.length; rk++) {
            if (allText.indexOf(rpgKeywords[rk]) >= 0) return "RPG"
        }

        // 4. Cookbooks / Culinary / Baking / Food & Drinks
        var cookKeywords = [
            "cookbook", "cooking", "recipes", "baking", "bake", "keto", "kitchen", "food",
            "culinary", "protein", "diet", "cocktail", "cocktails", "party snacks", "cook drink",
            "home cooks", "grilling", "grill", "bbq", "chef", "meals", "vegan", "vegetarian",
            "sourdough", "fermentation", "brewing"
        ]
        for (var j = 0; j < cookKeywords.length; j++) {
            if (allText.indexOf(cookKeywords[j]) >= 0) return "Cookbooks"
        }

        // 5. Hobbies, Crafts, Outdoors, Music & Recreation
        if (stamp === "craft" || stamp === "crafts" || stamp === "hobbies" || stamp === "hobby"
            || nameLower.indexOf("craft book bundle") >= 0 || nameLower.indexOf("craft bundle") >= 0
            || nameLower.indexOf("crafts bundle") >= 0 || nameLower.indexOf("hobby bundle") >= 0
            || nameLower.indexOf("diy book bundle") >= 0 || nameLower.indexOf("diy bundle") >= 0) {
            return "Hobbies"
        }
        var hobbyKeywords = [
            "hobby", "hobbies", "crafting", "crafts", "handicraft", "arts & crafts", "arts and crafts",
            "crochet", "amigurumi", "mochimochi", "knitting", "knitwear", "hand knit", "knit pattern", "knitted", "sewing", "sewn",
            "quilt", "quilting", "embroidery", "cross stitch", "needlework", "yarn", "wearables",
            "textiles", "weaving", "macrame",
            "woodworking", "carpentry", "woodcraft", "wood carving", "woodturning",
            "furniture making", "blacksmithing", "metalworking", "leathercraft", "leatherwork",
            "guitar", "guitars", "guitar playing", "acoustic guitar", "electric guitar", "bass guitar",
            "piano", "ukulele", "drumming", "violin", "songwriting",
            "audio production", "music production", "home studio", "sound design",
            "digital audio workstation",
            "hunting", "bowhunting", "fishing", "angler", "fly fishing", "bushcraft",
            "wilderness survival", "outdoor survival", "survival", "survive", "camping", "hiking", "backpacking", "archery", "outdoors",
            "gardening", "gardener", "horticulture", "permaculture", "homesteading",
            "indoor plants", "houseplants",
            "drawing", "sketching", "sketchbook", "how to draw", "learn to draw", "painting", "watercolor", "acrylic painting", "oil painting",
            "calligraphy", "origami", "pottery", "ceramics", "sculpting", "jewelry making",
            "photography", "digital photography", "portrait photography", "landscape photography",
            "scale modeling", "model building", "model trains", "miniatures painting",
            "fitness", "yoga", "martial arts", "diy", "self-reliance", "off-grid"
        ]
        for (var h = 0; h < hobbyKeywords.length; h++) {
            if (allText.indexOf(hobbyKeywords[h]) >= 0) return "Hobbies"
        }

        // 6. Sci-Fi & Fantasy (SF)
        var sfPublishers = [
            "tor books", "tor publishing", "daw books", "baen", "black library",
            "subterranean press", "tachyon", "night shade", "haikasoru"
        ]
        for (var sp = 0; sp < sfPublishers.length; sp++) {
            if (nameLower.indexOf(sfPublishers[sp]) >= 0) return "SF"
        }
        var sfKeywords = [
            "sci-fi", "scifi", "science fiction", "space opera", "dystopian",
            "post-apocalyptic", "forever war", "worlds of", "super nebula", "nebula",
            "hugo", "malazan", "stars of sci-fi", "sff", "time travel", "cyberpunk",
            "steampunk", "warhammer", "horus heresy", "star trek", "star wars",
            "interdependency", "fantasy"
        ]
        for (var k = 0; k < sfKeywords.length; k++) {
            if (allText.indexOf(sfKeywords[k]) >= 0) return "SF"
        }
        var sfAuthors = [
            "timothy zahn", "greg bear", "c.j. cherryh", "cj cherryh", "joe haldeman",
            "brian w. aldiss", "brian aldiss", "arthur c. clarke", "isaac asimov",
            "philip k. dick", "ursula", "robert heinlein", "brandon sanderson", "neil gaiman",
            "steven erikson", "l.e. modesitt", "modesitt", "john scalzi", "scalzi",
            "robert silverberg", "stephen king", "octavia butler", "william gibson",
            "dan simmons", "peter f. hamilton", "alan dean foster", "poul anderson",
            "nnedi okorafor"
        ]
        for (var a = 0; a < sfAuthors.length; a++) {
            if (allText.indexOf(sfAuthors[a]) >= 0) return "SF"
        }

        // 7. Other (History, Biographies, Business, General)
        return "Other"
    }

    function extractItemCount(highlights) {
        if (!Array.isArray(highlights)) return ""
        for (var i = 0; i < highlights.length; i++) {
            var h = String(highlights[i]).trim()
            if (/\b\d+\s+(comics?|books?|items?|titles?|novels?)\b/i.test(h)) {
                return h
            }
        }
        return ""
    }

    function extractValue(highlights) {
        if (!Array.isArray(highlights)) return ""
        for (var i = 0; i < highlights.length; i++) {
            var h = String(highlights[i]).trim()
            if (/(\$|€|£|\bValue\b)/i.test(h) && /\d+/.test(h)) {
                return h
            }
        }
        return ""
    }

    function extractTierPrice(highlights, heroHighlights, machineName, customMap) {
        var topPrice = ""
        var map = customMap || w.tierPriceCache
        if (machineName && map && map[machineName]) {
            topPrice = map[machineName]
        } else if (machineName && w.knownTopTierPrices && w.knownTopTierPrices[machineName]) {
            topPrice = w.knownTopTierPrices[machineName]
        }
        if (topPrice) {
            return topPrice + " for all"
        }

        if (Array.isArray(heroHighlights)) {
            for (var i = 0; i < heroHighlights.length; i++) {
                var hh = heroHighlights[i]
                if (!hh) continue
                var heading = String(hh.heading || "").trim()
                var m = heading.match(/pay\s*([\$€£]\d+(?:\.\d+)?)\s*or\s*more/i)
                if (m && m[1]) return "From " + m[1]
                var m2 = heading.match(/^(from\s*[\$€£]\d+(?:\.\d+)?)/i)
                if (m2 && m2[1]) return m2[1]
            }
        }
        if (Array.isArray(highlights)) {
            for (var j = 0; j < highlights.length; j++) {
                var h = String(highlights[j]).trim()
                var mh = h.match(/^(from\s*[\$€£]\d+(?:\.\d+)?)/i)
                if (mh && mh[1]) return mh[1]
                var mh2 = h.match(/pay\s*([\$€£]\d+(?:\.\d+)?)\s*or\s*more/i)
                if (mh2 && mh2[1]) return "From " + mh2[1]
            }
        }
        return ""
    }

    function _formatMoneyObject(money) {
        if (!money || typeof money !== "object") return ""
        var amt = NaN
        if (typeof money.centAmount === "number") {
            var frac = (typeof money.fractionDigits === "number") ? money.fractionDigits : 2
            amt = money.centAmount / Math.pow(10, frac)
        } else if (typeof money.amount === "number") {
            amt = money.amount
        }
        if (isNaN(amt) || amt <= 0) return ""
        var cur = String(money.currencyCode || money.currency || "USD").toUpperCase()
        var sym = "$"
        if (cur === "EUR") sym = "€"
        else if (cur === "GBP") sym = "£"
        var amtStr = (amt % 1 === 0) ? String(amt) : amt.toFixed(2)
        return sym + amtStr
    }

    function _extractNextFlightStream(html) {
        if (!html || typeof html !== "string") return ""
        var marker = "self.__next_f.push([1,"
        var idx = 0
        var len = html.length
        var chunks = []
        while (idx < len) {
            var pos = html.indexOf(marker, idx)
            if (pos < 0) break
            var strStart = pos + marker.length
            while (strStart < len && html.charCodeAt(strStart) <= 32) strStart++
            if (strStart >= len || html.charCodeAt(strStart) !== 34) {
                idx = strStart + 1
                continue
            }
            var i = strStart + 1
            while (i < len) {
                var c = html.charCodeAt(i)
                if (c === 92) { // '\\'
                    i += 2
                    continue
                }
                if (c === 34) { // '"'
                    break
                }
                i++
            }
            if (i < len && html.charCodeAt(i) === 34) {
                try {
                    chunks.push(JSON.parse(html.substring(strStart, i + 1)))
                } catch (e) {}
                idx = i + 1
            } else {
                break
            }
        }
        return chunks.join("")
    }

    function _extractJsonAfterKey(text, key, fromIndex) {
        if (!text || !key) return null
        var searchIdx = fromIndex || 0
        var len = text.length
        while (searchIdx < len) {
            var pos = text.indexOf(key, searchIdx)
            if (pos < 0) return null
            var valStart = pos + key.length
            while (valStart < len && text.charCodeAt(valStart) <= 32) valStart++
            if (valStart >= len) return null
            var openChar = text.charCodeAt(valStart)
            if (openChar !== 91 && openChar !== 123) { // '[' or '{'
                searchIdx = valStart + 1
                continue
            }
            var depth = 0
            var inStr = false
            var i = valStart
            while (i < len) {
                var c = text.charCodeAt(i)
                if (inStr) {
                    if (c === 92) {
                        i += 2
                        continue
                    }
                    if (c === 34) inStr = false
                } else {
                    if (c === 34) {
                        inStr = true
                    } else if (c === 91 || c === 123) {
                        depth++
                    } else if (c === 93 || c === 125) {
                        depth--
                        if (depth === 0) {
                            try {
                                return JSON.parse(text.substring(valStart, i + 1))
                            } catch (e) {
                                break
                            }
                        }
                    }
                }
                i++
            }
            searchIdx = valStart + 1
        }
        return null
    }

    function extractTopTierPriceFromSubpage(html) {
        if (!html || typeof html !== "string") return ""
        var startIdx = 0
        while (true) {
            var sPos = html.indexOf("<script", startIdx)
            if (sPos === -1) break
            var ePos = html.indexOf("</script>", sPos)
            if (ePos === -1) break
            var chunk = html.substring(sPos, ePos)
            startIdx = ePos + 9
            if (chunk.indexOf("bundleData") !== -1 && chunk.indexOf("tier_pricing_data") !== -1) {
                var bStart = chunk.indexOf(">")
                if (bStart !== -1) {
                    try {
                        var data = JSON.parse(chunk.substring(bStart + 1))
                        var bd = data.bundleData || {}
                        var tpd = bd.tier_pricing_data || {}
                        var maxPrice = 0
                        var symbol = "$"
                        for (var tk in tpd) {
                            var item = tpd[tk]
                            if (!item) continue
                            var pm = item["price|money"]
                            if (pm && typeof pm.amount === "number") {
                                if (pm.amount > maxPrice) {
                                    maxPrice = pm.amount
                                    if (pm.currency === "EUR") symbol = "€"
                                    else if (pm.currency === "GBP") symbol = "£"
                                    else symbol = "$"
                                }
                            }
                        }
                        if (maxPrice > 0) {
                            var amtStr = (maxPrice % 1 === 0) ? String(maxPrice) : maxPrice.toFixed(2)
                            return symbol + amtStr
                        }
                    } catch (e) {}
                }
            }
        }

        // Next.js RSC Flight subpage format: bundlePage.tiers[].price
        var flight = _extractNextFlightStream(html)
        var sourceText = flight.length > 0 ? flight : html
        var tiers = _extractJsonAfterKey(sourceText, '"tiers":')
        if (Array.isArray(tiers)) {
            var maxTierAmt = 0
            var maxTierObj = null
            for (var ti = 0; ti < tiers.length; ti++) {
                var tObj = tiers[ti]
                if (!tObj || !tObj.price) continue
                var pObj = tObj.price
                var tierVal = (typeof pObj.centAmount === "number")
                    ? (pObj.centAmount / Math.pow(10, typeof pObj.fractionDigits === "number" ? pObj.fractionDigits : 2))
                    : (typeof pObj.amount === "number" ? pObj.amount : 0)
                if (tierVal > maxTierAmt) {
                    maxTierAmt = tierVal
                    maxTierObj = pObj
                }
            }
            if (maxTierObj) {
                return _formatMoneyObject(maxTierObj)
            }
        }
        return ""
    }

    function formatTimeRemaining(endStr, nowMs) {
        if (!endStr) return ""
        var endD = new Date(endStr)
        if (isNaN(endD.getTime())) return ""
        var now = (nowMs !== undefined && nowMs >= 0) ? nowMs : w.currentMs()
        var diffMs = endD.getTime() - now
        if (diffMs <= 0) return "Ended"
        var diffHours = Math.floor(diffMs / 3600000)
        var diffDays = Math.floor(diffHours / 24)
        if (diffDays >= 2) return diffDays + "d left"
        if (diffDays === 1) return "1d " + (diffHours % 24) + "h left"
        if (diffHours >= 1) return diffHours + "h left"
        var diffMinutes = Math.floor(diffMs / 60000)
        return Math.max(1, diffMinutes) + "m left"
    }

    function getEndMs(bundle) {
        if (!bundle || !bundle.endDate) return Infinity
        var d = new Date(bundle.endDate)
        var t = d.getTime()
        return isNaN(t) ? Infinity : t
    }

    function getRemainingMs(bundle) {
        var end = getEndMs(bundle)
        if (end === Infinity) return Infinity
        return end - w.currentMs()
    }

    function getSortScore(bundle) {
        var rem = getRemainingMs(bundle)
        if (isNaN(rem) || rem === Infinity) return 9999999999999
        if (rem <= 0) return 8888888888888 // ended bundles sink to the bottom
        return rem
    }

    function getExpiryLevel(bundle) {
        var rem = getRemainingMs(bundle)
        if (rem <= 0) return "ended"
        if (rem < 48 * 3600 * 1000) return "urgent"   // < 48 hours: red
        if (rem < 5 * 86400 * 1000) return "soon"     // < 5 days: yellow
        return "normal"                               // >= 5 days: no highlighting
    }

    function getExpiryColor(bundle) {
        var lvl = getExpiryLevel(bundle)
        if (lvl === "urgent") return theme.error      // Red (<48h)
        if (lvl === "soon") return theme.warning      // Yellow (<5d)
        if (lvl === "ended") return theme.textTertiary
        return theme.textSecondary                    // Normal (no highlighting)
    }

    function parseHumbleHtml(html) {
        if (!html || typeof html !== "string") return []
        var rawJson = ""
        var startTag = '<script id="landingPage-json-data" type="application/json">'
        var idx = html.indexOf(startTag)
        if (idx >= 0) {
            var endIdx = html.indexOf("</script>", idx + startTag.length)
            if (endIdx > idx) {
                rawJson = html.substring(idx + startTag.length, endIdx)
            }
        } else {
            var m = html.match(/<script\s+[^>]*id=["']landingPage-json-data["'][^>]*>([\s\S]*?)<\/script>/i)
            if (m && m[1]) rawJson = m[1]
        }
        if (rawJson) {
            try {
                var rootData = JSON.parse(rawJson)
                var prods = (rootData.data && rootData.data.books && rootData.data.books.mosaic
                             && rootData.data.books.mosaic[0] && rootData.data.books.mosaic[0].products)
                            ? rootData.data.books.mosaic[0].products : []
                var result = []
                for (var i = 0; i < prods.length; i++) {
                    var p = prods[i]
                    if (!p) continue
                    var cat = classify(p)
                    var rawTitle = p.tile_short_name || p.tile_name || "Book Bundle"
                    // Clean redundant bundle prefixes if present
                    var cleanTitle = rawTitle.replace(/^Humble\s+[^:]+\s+Bundle:\s*/i, "")
                    var pUrl = p.product_url ? String(p.product_url).trim() : ""
                    var fullUrl = pUrl.indexOf("http") === 0
                                  ? pUrl
                                  : ("https://www.humblebundle.com" + (pUrl.indexOf("/") === 0 ? "" : "/") + pUrl)

                    var endRaw = p["end_date|datetime"] || ""
                    var timeRem = formatTimeRemaining(endRaw, w.currentMs())
                    var imgUrl = p.high_res_tile_image || p.tile_image || ""
                    var hl = p.highlights || []
                    var heroHl = p.hero_highlights || []

                    result.push({
                        id: p.machine_name || ("bundle_" + i),
                        machineName: p.machine_name || "",
                        title: cleanTitle,
                        fullName: p.tile_name || rawTitle,
                        category: cat,
                        url: fullUrl,
                        imageUrl: imgUrl,
                        endDate: endRaw,
                        timeRemainingText: timeRem,
                        highlights: hl,
                        heroHighlights: heroHl,
                        itemCountText: extractItemCount(hl),
                        valueText: extractValue(hl),
                        tierPriceText: extractTierPrice(hl, heroHl, p.machine_name),
                        blurb: p.short_marketing_blurb || p.marketing_blurb || ""
                    })
                }
                if (result.length > 0) return result
            } catch (e) {}
        }

        // Next.js App Router (RSC Flight) format: self.__next_f.push([1, ...]) containing "feedItems":[...]
        var flight = _extractNextFlightStream(html)
        if (!flight) return []
        var feedItems = _extractJsonAfterKey(flight, '"feedItems":')
        if (!Array.isArray(feedItems)) return []

        var nextResult = []
        for (var fi = 0; fi < feedItems.length; fi++) {
            var entry = feedItems[fi]
            if (!entry) continue
            var v = (entry.value && typeof entry.value === "object" && !Array.isArray(entry.value))
                ? entry.value
                : entry
            if (!v || (!v.title && !v.tile_name && !v.productKey)) continue

            var fCat = classify(v)
            var fRawTitle = v.title || v.tile_short_name || v.tile_name || "Book Bundle"
            var fCleanTitle = fRawTitle.replace(/^Humble\s+[^:]+\s+Bundle:\s*/i, "")
            var fPath = (v.url || v.product_url) ? String(v.url || v.product_url).trim() : ""
            var fFullUrl = fPath.indexOf("http") === 0
                ? fPath
                : ("https://www.humblebundle.com" + (fPath.indexOf("/") === 0 ? "" : "/") + fPath)

            var fEndRaw = (v.endDate && v.endDate !== "$undefined")
                ? String(v.endDate)
                : (v["end_date|datetime"] || "")
            var fTimeRem = formatTimeRemaining(fEndRaw, w.currentMs())
            var fImgUrl = v.thumbnail || v.high_res_tile_image || v.tile_image || v.titleImageUrl || ""

            var countUnit = (fCat === "Comics")
                ? (v.itemsCount === 1 ? "comic" : "comics")
                : (v.itemsCount === 1 ? "book" : "books")
            var fItemCountText = (typeof v.itemsCount === "number" && v.itemsCount > 0)
                ? (v.itemsCount + " " + countUnit)
                : extractItemCount(v.highlights || [])

            var formattedVal = _formatMoneyObject(v.value)
            var fValueText = formattedVal
                ? (formattedVal + " Value")
                : extractValue(v.highlights || [])

            var curPriceObj = (v.displayPrice && (v.displayPrice.currentPrice || v.displayPrice.basePrice))
                ? (v.displayPrice.currentPrice || v.displayPrice.basePrice)
                : null
            var formattedCurPrice = _formatMoneyObject(curPriceObj)
            var synthHeroHl = formattedCurPrice
                ? [{ heading: "From " + formattedCurPrice }]
                : (v.hero_highlights || [])
            var synthHl = Array.isArray(v.highlights) ? v.highlights.slice() : []
            if (fItemCountText && synthHl.indexOf(fItemCountText) < 0) synthHl.push(fItemCountText)
            if (fValueText && synthHl.indexOf(fValueText) < 0) synthHl.push(fValueText)

            var machineKey = v.productKey || v.machine_name || v.slug || ""
            var fTierPriceText = extractTierPrice(synthHl, synthHeroHl, machineKey)
            var rawDesc = (v.description && v.description !== "$undefined") ? String(v.description) : ""
            var incTitles = Array.isArray(v.includedItemTitles) ? v.includedItemTitles.slice(0, 3).join(", ") : ""

            nextResult.push({
                id: machineKey || v.id || ("bundle_" + fi),
                machineName: machineKey,
                title: fCleanTitle,
                fullName: fRawTitle,
                category: fCat,
                url: fFullUrl,
                imageUrl: fImgUrl,
                endDate: fEndRaw,
                timeRemainingText: fTimeRem,
                highlights: synthHl,
                heroHighlights: synthHeroHl,
                itemCountText: fItemCountText,
                valueText: fValueText,
                tierPriceText: fTierPriceText,
                blurb: rawDesc || incTitles
            })
        }
        return nextResult
    }

    // ── Filtered bundles ─────────────────────────────────────────────────────
    readonly property var filteredBundles: {
        var _ = w.tick
        var list = (w.bundles || []).slice()
        list.sort(function(a, b) {
            var sa = getSortScore(a)
            var sb = getSortScore(b)
            if (sa !== sb) return sa - sb
            return (a.title || "").localeCompare(b.title || "")
        })
        var cats = w.selectedCategories || ["all"]
        if (cats.indexOf("all") >= 0) return list
        var out = []
        for (var i = 0; i < list.length; i++) {
            var bCat = String(list[i].category || "").toLowerCase()
            if (cats.indexOf(bCat) >= 0) {
                out.push(list[i])
            }
        }
        return out
    }

    function countForCategory(catName) {
        var list = w.bundles || []
        var target = String(catName).toLowerCase()
        if (target === "all") return list.length
        var c = 0
        for (var i = 0; i < list.length; i++) {
            if (String(list[i].category).toLowerCase() === target) c++
        }
        return c
    }

    function openBundle(bundle) {
        if (!bundle || !bundle.url) return
        if (w.externalOpener) w.externalOpener(bundle.url)
    }

    // ── Shared Provider Sync ─────────────────────────────────────────────────
    function _syncShared() {
        var hub = w._hub()
        if (!hub || !hub.sharedProvider) return
        var entry = hub.sharedProvider(w.sharedKind, w.sharedKey)
        if (!entry) return
        if (entry.bundles !== undefined) w.bundles = entry.bundles
        if (entry.errorText !== undefined) w.errorText = entry.errorText
        if (entry.stateHelp !== undefined) w.stateHelp = entry.stateHelp
        if (entry.lastSuccessAt !== undefined) w.lastSuccessAt = entry.lastSuccessAt
        w.loading = !!entry.loading
    }

    Connections {
        target: w._hub()
        function onSharedRevisionChanged() { w._syncShared() }
    }

    Timer {
        id: tierResolveTimer
        interval: 350
        repeat: false
        onTriggered: w._processNextTierResolve()
    }

    function _queueTierResolutions() {
        var q = []
        var list = w.bundles || []
        for (var i = 0; i < list.length; i++) {
            var b = list[i]
            if (!b || !b.url || !b.id) continue
            // If already resolved with "for all", skip
            if (b.tierPriceText && b.tierPriceText.indexOf("for all") >= 0) continue
            q.push(b)
        }
        w._tierResolveQueue = q
        if (q.length > 0 && !w._resolvingTier) {
            tierResolveTimer.restart()
        }
    }

    function _processNextTierResolve() {
        if (!w._tierResolveQueue || w._tierResolveQueue.length === 0) {
            w._resolvingTier = false
            return
        }
        var hub = w._hub()
        if (!hub || hub.offline) {
            w._resolvingTier = false
            return
        }
        var bundle = w._tierResolveQueue.shift()
        w._resolvingTier = true
        hub.request({
            url: bundle.url,
            timeout: 10000,
            maxResponseBytes: 2097152,
            xhrFactory: w.xhrFactory,
            onDone: function(status, body) {
                if (status >= 200 && status < 300 && body) {
                    var topPrice = extractTopTierPriceFromSubpage(body)
                    if (topPrice) {
                        var c = Object.assign({}, w.tierPriceCache)
                        c[bundle.id] = topPrice
                        if (bundle.machineName) c[bundle.machineName] = topPrice
                        w.tierPriceCache = c

                        // Update bundle in current list
                        var updated = false
                        for (var j = 0; j < w.bundles.length; j++) {
                            if (w.bundles[j].id === bundle.id) {
                                w.bundles[j].tierPriceText = topPrice + " for all"
                                updated = true
                                break
                            }
                        }
                        if (updated) {
                            w.bundles = w.bundles.slice()
                        }
                    }
                }
                // Schedule next in queue
                if (w._tierResolveQueue && w._tierResolveQueue.length > 0) {
                    tierResolveTimer.restart()
                } else {
                    w._resolvingTier = false
                }
            }
        })
    }

    Component.onDestruction: {
        w._seq++
        tierResolveTimer.stop()
        if (_xhr) { try { _xhr.abort() } catch (e) {} w._xhr = null }
        if (w._hub().releaseSharedProvider)
            w._hub().releaseSharedProvider(w.sharedKind, w.sharedKey, w, "")
    }

    function refresh(force) {
        var forceNow = force === undefined ? true : !!force
        if (_xhr) _xhr.abort()
        w._xhr = null

        var hub = w._hub()
        var maxAgeMs = Math.max(300000, w.pollHours * 3600000)
        if (hub.claimSharedProvider
                && !hub.claimSharedProvider(w.sharedKind, w.sharedKey, w,
                                            forceNow ? 0 : maxAgeMs)) {
            w._syncShared()
            return
        }

        w.loading = true
        w.stateHelp = ""
        var seq = ++w._seq
        var xhr = hub.request({
            url: w.url,
            timeout: 15000,
            maxResponseBytes: 2097152,
            xhrFactory: w.xhrFactory,
            onDone: function (status, body) {
                if (seq !== w._seq) return
                w._xhr = null
                w.loading = false
                try {
                    if (status >= 200 && status < 300) {
                        var parsed = w.parseHumbleHtml(body)
                        w.bundles = parsed
                        w.errorText = ""
                        w.stateHelp = parsed.length
                            ? "Active book bundles updated."
                            : "Connected to Humble Bundle, but no active book bundles were found."
                        w.lastSuccessAt = w.currentMs()
                        w._queueTierResolutions()
                        if (hub.publishSharedProvider) {
                            hub.publishSharedProvider(w.sharedKind, w.sharedKey, w, {
                                bundles: w.bundles,
                                errorText: "",
                                stateHelp: w.stateHelp,
                                lastSuccessAt: w.lastSuccessAt
                            })
                        }
                    } else if (status === 0) {
                        w.errorText = "Offline or request blocked."
                        w.stateHelp = "Check network connection or offline settings."
                        if (hub.releaseSharedProvider)
                            hub.releaseSharedProvider(w.sharedKind, w.sharedKey, w, w.errorText)
                    } else {
                        w.errorText = "HTTP error " + status
                        w.stateHelp = "Humble Bundle returned status " + status
                        if (hub.releaseSharedProvider)
                            hub.releaseSharedProvider(w.sharedKind, w.sharedKey, w, w.errorText)
                    }
                } catch (err) {
                    w.errorText = "Parse error"
                    w.stateHelp = err ? String(err.message || err) : "Unknown error"
                    if (hub.releaseSharedProvider)
                        hub.releaseSharedProvider(w.sharedKind, w.sharedKey, w, w.errorText)
                }
            }
        })
        w._xhr = xhr
    }

    Component.onCompleted: {
        _syncShared()
        if (w.active && w.bundles.length === 0) w.refresh(false)
    }

    // Refresh on tick intervals matching pollHours
    onTickChanged: {
        if (!w.active) return
        var now = w.currentMs()
        var maxAgeMs = Math.max(300000, w.pollHours * 3600000)
        if (w.bundles.length === 0 || (now - w.lastSuccessAt >= maxAgeMs)) {
            w.refresh(false)
        }
    }

    // Status in header
    status: {
        if (w.loading) return "Updating…"
        if (w.errorText.length > 0 && w.bundles.length === 0) return "Offline"
        var count = w.filteredBundles.length
        return count + (count === 1 ? " bundle" : " bundles")
    }
    statusColor: w.errorText.length > 0 && w.bundles.length === 0 ? theme.warning : theme.textSecondary

    // ── Category Definitions ─────────────────────────────────────────────────
    readonly property var categoryList: [
        { key: "all", label: "All" },
        { key: "tech", label: "Tech" },
        { key: "comics", label: "Comics" },
        { key: "sf", label: "SF" },
        { key: "rpg", label: "RPG" },
        { key: "cookbooks", label: "Cookbooks" },
        { key: "hobbies", label: "Hobbies" },
        { key: "other", label: "Other" }
    ]

    // ── UI Content ───────────────────────────────────────────────────────────
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: w.contentMargins
        spacing: theme.spacingSm

        // 1. Category Filter Pill Row (Scrollable / Flickable for all screen widths)
        Item {
            Layout.fillWidth: true
            implicitHeight: Math.max(44, theme.touchTertiary)
            visible: !w.micro && (w.errorText.length === 0 || w.bundles.length > 0) && w.height >= 160

            Flickable {
                id: pillFlick
                anchors.fill: parent
                contentWidth: pillRow.width
                contentHeight: height
                flickableDirection: Flickable.HorizontalFlick
                boundsBehavior: Flickable.StopAtBounds
                clip: true

                RowLayout {
                    id: pillRow
                    height: parent.height
                    spacing: theme.spacingXs

                    Repeater {
                        model: w.categoryList
                        delegate: Rectangle {
                            id: catPill
                            required property var modelData
                            readonly property bool isSelected: w.isCategoryActive(modelData.key)
                            readonly property int itemCount: w.countForCategory(modelData.key)

                            implicitHeight: Math.max(44, theme.touchTertiary)
                            implicitWidth: Math.max(56, pillText.implicitWidth + countBadge.implicitWidth + theme.spacingLg)
                            radius: height / 2

                            color: isSelected ? w.effAccent : Qt.rgba(255, 255, 255, 0.06)
                            border.width: activeFocus ? 2 : 1
                            border.color: activeFocus ? theme.textPrimary : (isSelected ? w.effAccent : theme.cardBorder)

                            activeFocusOnTab: true
                            Accessible.role: Accessible.Button
                            Accessible.name: modelData.label + " (" + itemCount + ")"
                            Accessible.checked: isSelected
                            Accessible.onPressAction: w.toggleCategory(modelData.key)

                            Keys.onPressed: function(event) {
                                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                                    w.toggleCategory(modelData.key)
                                    event.accepted = true
                                }
                            }

                            RowLayout {
                                anchors.centerIn: parent
                                spacing: 4

                                Text {
                                    id: pillText
                                    text: catPill.modelData.label
                                    color: catPill.isSelected ? "#0D1117" : theme.textPrimary
                                    font.pixelSize: theme.fontCaption
                                    font.weight: catPill.isSelected ? Font.DemiBold : Font.Normal
                                    Layout.preferredWidth: implicitWidth
                                    Layout.preferredHeight: implicitHeight
                                }

                                Text {
                                    id: countBadge
                                    text: catPill.itemCount > 0 ? ("(" + catPill.itemCount + ")") : ""
                                    color: catPill.isSelected ? "#0D1117" : theme.textSecondary
                                    font.pixelSize: theme.fontCaption
                                    visible: catPill.itemCount > 0
                                    Layout.preferredWidth: implicitWidth
                                    Layout.preferredHeight: implicitHeight
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    catPill.forceActiveFocus()
                                    w.toggleCategory(catPill.modelData.key)
                                }
                            }
                        }
                    }
                }
            }
        }

        // 2. Main Bundle Content Area
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true

            // Loading state
            ColumnLayout {
                anchors.centerIn: parent
                spacing: theme.spacingMd
                visible: w.loading && w.bundles.length === 0

                BusyIndicator {
                    Layout.alignment: Qt.AlignHCenter
                    running: true
                }
                Text {
                    text: "Checking Humble Bundle…"
                    color: theme.textSecondary
                    font.pixelSize: theme.fontLabel
                    Layout.alignment: Qt.AlignHCenter
                }
            }

            // Error / Offline State with Retry Button
            ColumnLayout {
                id: errCol
                anchors.centerIn: parent
                spacing: w.height < 180 ? 4 : theme.spacingMd
                visible: !w.loading && w.errorText.length > 0 && w.bundles.length === 0
                width: Math.min(parent.width - 32, 400)

                Text {
                    text: w.errorText
                    color: theme.warning
                    font.pixelSize: (w.height < 180 || w.width < 380) ? theme.fontLabel : theme.fontTitle
                    font.weight: Font.DemiBold
                    horizontalAlignment: Text.AlignHCenter
                    Layout.fillWidth: true
                    Layout.preferredHeight: contentHeight
                    wrapMode: Text.WordWrap
                }
                Text {
                    visible: w.height >= 180
                    text: w.stateHelp || "Unable to load active book bundles."
                    color: theme.textSecondary
                    font.pixelSize: theme.fontLabel
                    horizontalAlignment: Text.AlignHCenter
                    Layout.fillWidth: true
                    Layout.preferredHeight: contentHeight
                    wrapMode: Text.WordWrap
                }
                Rectangle {
                    visible: w.height >= 220
                    Layout.alignment: Qt.AlignHCenter
                    implicitHeight: Math.max(44, theme.touchTertiary)
                    implicitWidth: 120
                    radius: theme.radiusMd
                    color: w.effAccent
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: "Retry loading Humble Bundles"
                    Accessible.onPressAction: w.refresh(true)

                    Text {
                        anchors.centerIn: parent
                        text: "Retry"
                        color: "#0D1117"
                        font.pixelSize: theme.fontLabel
                        font.weight: Font.DemiBold
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: w.refresh(true)
                    }
                }
            }

            // Empty state (Category has 0 bundles)
            ColumnLayout {
                anchors.centerIn: parent
                spacing: theme.spacingMd
                visible: !w.loading && w.errorText.length === 0 && w.filteredBundles.length === 0
                width: Math.min(parent.width - 32, 360)

                Text {
                    text: w.isCategoryActive("all")
                        ? (w.stateHelp || "No bundles found.")
                        : ("No " + w.selectedCategories.map(function(s){ return s.toUpperCase() }).join(" / ") + " bundles right now.")
                    color: theme.textPrimary
                    font.pixelSize: theme.fontLabel
                    font.weight: Font.Medium
                    horizontalAlignment: Text.AlignHCenter
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                }
                Rectangle {
                    visible: !w.isCategoryActive("all")
                    Layout.alignment: Qt.AlignHCenter
                    implicitHeight: Math.max(44, theme.touchTertiary)
                    implicitWidth: 140
                    radius: theme.radiusMd
                    color: Qt.rgba(255, 255, 255, 0.1)
                    border.width: 1
                    border.color: theme.cardBorder
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: "Show all bundles"
                    Accessible.onPressAction: w.toggleCategory("all")

                    Text {
                        anchors.centerIn: parent
                        text: "Show All Bundles"
                        color: theme.textPrimary
                        font.pixelSize: theme.fontCaption
                        font.weight: Font.DemiBold
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: w.toggleCategory("all")
                    }
                }
            }

            // Bundles List (ListView with smooth touch scrolling and cards)
            ListView {
                id: bundleListView
                anchors.fill: parent
                model: w.filteredBundles
                spacing: theme.spacingSm
                visible: w.filteredBundles.length > 0
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                delegate: Rectangle {
                    id: card
                    required property var modelData
                    readonly property string expiryLevel: w.getExpiryLevel(modelData)
                    width: bundleListView.width
                    implicitHeight: Math.max(76, cardRow.implicitHeight + 16)
                    height: implicitHeight
                    radius: theme.radiusMd
                    color: cardArea.pressed
                           ? theme.cardBackground
                           : (cardArea.containsMouse
                              ? Qt.lighter(theme.cardBackgroundAlt, 1.15)
                              : theme.cardBackgroundAlt)
                    border.width: activeFocus ? 2 : 1
                    border.color: activeFocus ? theme.textPrimary
                                : (expiryLevel === "urgent"
                                   ? theme.error
                                   : (expiryLevel === "soon"
                                      ? theme.warning
                                      : (cardArea.containsMouse ? theme.cardBorderGlass : theme.cardBorder)))

                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: modelData.title + ", " + modelData.category + ", " + modelData.timeRemainingText
                    Accessible.description: modelData.itemCountText + " " + modelData.valueText
                    Accessible.onPressAction: w.openBundle(modelData)

                    Keys.onPressed: function(event) {
                        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                            w.openBundle(modelData)
                            event.accepted = true
                        }
                    }

                    RowLayout {
                        id: cardRow
                        anchors.fill: parent
                        anchors.margins: 8
                        spacing: theme.spacingSm

                        // Cover Image Thumbnail
                        Rectangle {
                            Layout.preferredWidth: w.micro ? 60 : (w.big ? 110 : 80)
                            Layout.fillHeight: true
                            radius: theme.radiusSm
                            color: Qt.rgba(0, 0, 0, 0.3)
                            clip: true

                            Image {
                                anchors.fill: parent
                                // Gate network load behind active flag — keeps egress through
                                // NetHub consistent and prevents spurious warnings in tests.
                                source: w.active ? (card.modelData.imageUrl || "") : ""
                                fillMode: Image.PreserveAspectCrop
                                asynchronous: true
                                visible: status === Image.Ready
                            }

                            // Fallback icon if image is loading or failed
                            AppIcon {
                                anchors.centerIn: parent
                                name: "humblebooks"
                                size: 24
                                tint: theme.textSecondary
                                opacity: 0.5
                            }
                        }

                        // Bundle Details
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: 3

                            // Category badge & Time remaining row
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 6

                                Rectangle {
                                    implicitHeight: 20
                                    implicitWidth: catLabel.implicitWidth + 10
                                    radius: 10
                                    color: Qt.rgba(255, 255, 255, 0.1)

                                    Text {
                                        id: catLabel
                                        anchors.centerIn: parent
                                        text: card.modelData.category
                                        color: w.effAccent
                                        font.pixelSize: theme.fontCaption
                                        font.weight: Font.DemiBold
                                    }
                                }

                                Rectangle {
                                    id: expiryBadge
                                    implicitHeight: 20
                                    implicitWidth: timeRemainingLabel.implicitWidth + (expiryLevel !== "normal" ? 12 : 0)
                                    radius: 10
                                    property string expiryLevel: w.getExpiryLevel(card.modelData)
                                    color: expiryLevel === "urgent"
                                           ? Qt.rgba(theme.error.r, theme.error.g, theme.error.b, 0.18)
                                           : (expiryLevel === "soon"
                                              ? Qt.rgba(theme.warning.r, theme.warning.g, theme.warning.b, 0.15)
                                              : "transparent")

                                    Text {
                                        id: timeRemainingLabel
                                        anchors.centerIn: parent
                                        text: w.formatTimeRemaining(card.modelData.endDate, w.currentMs()) || card.modelData.timeRemainingText
                                        color: w.getExpiryColor(card.modelData)
                                        font.pixelSize: theme.fontCaption
                                        font.weight: (parent.expiryLevel !== "normal") ? Font.DemiBold : Font.Medium
                                    }
                                }

                                Item { Layout.fillWidth: true }

                                // Open Arrow / Glyph
                                Text {
                                    text: "↗"
                                    color: theme.textSecondary
                                    font.pixelSize: theme.fontLabel
                                    visible: !w.micro
                                }
                            }

                            // Title
                            Text {
                                text: card.modelData.title
                                color: theme.textPrimary
                                font.pixelSize: w.big ? theme.fontLabel : theme.fontCaption
                                font.weight: Font.DemiBold
                                Layout.fillWidth: true
                                wrapMode: Text.Wrap
                            }

                            // Meta Row: Items count + Value
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8
                                visible: !w.micro

                                Text {
                                    text: card.modelData.itemCountText || ""
                                    color: theme.textPrimary
                                    font.pixelSize: theme.fontCaption
                                    visible: !!card.modelData.itemCountText
                                }

                                Text {
                                    text: "•"
                                    color: theme.textSecondary
                                    font.pixelSize: theme.fontCaption
                                    visible: !!card.modelData.itemCountText && !!card.modelData.valueText
                                }

                                Text {
                                    text: card.modelData.valueText || ""
                                    color: theme.textSecondary
                                    font.pixelSize: theme.fontCaption
                                    visible: !!card.modelData.valueText
                                }

                                Item { Layout.fillWidth: true }

                                Text {
                                    text: card.modelData.tierPriceText || ""
                                    color: w.effAccent
                                    font.pixelSize: theme.fontCaption
                                    font.weight: Font.Medium
                                    visible: !!card.modelData.tierPriceText && !w.micro
                                }
                            }
                        }
                    }

                    MouseArea {
                        id: cardArea
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        hoverEnabled: true
                        onClicked: {
                            card.forceActiveFocus()
                            w.openBundle(card.modelData)
                        }
                    }
                }
            }
        }
    }
}
