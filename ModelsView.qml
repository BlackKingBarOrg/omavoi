import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Io
import qs.Commons
import qs.Ui
import "UiLabels.js" as Labels

// Two model families side by side, because they are not the same kind of
// thing. Exactly one speech engine runs; any number of LLMs can be defined,
// since different modes reach for different ones. Their costs differ too —
// a speech model is VRAM and RTF, an LLM is latency and, if remote, a key.
Item {
  id: root
  property var payload: ({ models: [], llm: [], vram: ({}), active: "", backend: "", root: "" })
  property var pulling: ({})
  readonly property int pad: Style.space(20)
  property var strings: null
  property bool saving: false
  property bool speechDraft: false
  property bool localModelsOpen: false

  signal command(string cmd)
  // Forwarded from EndpointFields, whose base_url and model id are typed
  // into a text box and must never be spliced into a shell string.
  signal commandArgs(var argv)
  signal commandBatch(var commands)

  // `strings` is null for the instant between creation and the Loader setting
  // it, so the key stands in until then rather than a blank.
  function t(k) { return root.strings ? root.strings.t(k) : k }
  function tf(k, a) { return root.strings ? root.strings.tf(k, a) : k }

  // A gguf LLM is also fmt=ggml, so the format alone put chat models in the
  // speech table — with a Use button that would have written one into
  // speech.model. The two families split on `kind`.
  readonly property var speechModels: (payload.models || []).filter(function (m) {
    return m.kind === "speech" && m.fmt === "ggml"
  })
  readonly property var llmModels: (payload.models || []).filter(function (m) {
    return m.kind === "llm"
  })
  // The entries a downloadable LLM can be pointed at. Removing "Use" from
  // these rows was right in one way — a mode names an entry, not a model —
  // and wrong in another: you could download gemma and have no way to make
  // anything use it.
  readonly property var localLlms: (payload.llm || []).filter(function (l) {
    return l.backend === "llama-local" || l.backend === "llama.cpp"
  })
  // What the daemon has actually loaded. The config only says what was asked
  // for, and the two differ from the moment of an edit until a restart.
  readonly property var engines: payload.engines || ({})
  readonly property var speechNow: engines.speech || ({})
  // Servers resident on this machine right now. The cards below already say
  // which configurations are usable; what they cannot say is what is actually
  // loaded and holding memory, which is the whole of what the speech column's
  // matching line is for.
  //
  // `live`, without a pid test. An agent is a command we shell out to: it
  // is live and it has no pid of ours, so requiring one put "none loaded"
  // directly above a card of the same agent marked running. The pid and the
  // url are printed below only where there is one.
  readonly property var llmResident: (engines.llm || []).filter(function (l) {
    return l.live === true
  })
  // The mode every take uses now, or "" while it follows the window, so a
  // route card can say it is the one the next take goes through. Said in its
  // note and never by a frame: a frame on this console marks a choice made on
  // this page, and which route a mode uses is chosen on the Modes page.
  readonly property string currentMode: String(payload.current_mode || "")
  readonly property bool daemonUp: payload.daemon === true
  readonly property bool speechLive: root.speechNow.live === true
  // The engines that run weights here. Which of them a take uses is the
  // weights' business — whisper.cpp for whisper, llama.cpp for Qwen3-ASR — so
  // the one "on this computer" card stands for both.
  function localSpeech(backend) {
    var b = String(backend || "")
    return b === "local-whispercpp" || b === "local-llama-asr"
  }
  function engineIs(id, backend) {
    return id === "api" ? String(backend || "") === "api" : root.localSpeech(backend)
  }
  // The local engine the chosen weights need, for leaving the API: writing
  // whisper.cpp's name over Qwen3-ASR's weights is what the daemon would then
  // have to second-guess.
  function localEngineForActive() {
    var rows = root.speechModels.filter(function (m) { return m.key === root.payload.active })
    return rows.length && root.localSpeech(rows[0].backend) ? rows[0].backend : "local-whispercpp"
  }
  readonly property bool stale: root.daemonUp && root.speechLive
      && (String(root.speechNow.model || "") !== String(root.payload.active || "")
          || String(root.speechNow.backend || "") !== String(root.payload.backend || ""))

  // The theme gives accent, urgent and muted, and in most omarchy themes
  // accent equals foreground — not enough to tell two model families apart.
  // These are the two colours this console already uses for local-and-good
  // and for attention, so the bar stays in the same vocabulary as the badges.
  readonly property color speechColor: tones.good
  readonly property color llmColor: tones.warn
  readonly property color otherColor: Qt.rgba(Color.foreground.r, Color.foreground.g,
                                              Color.foreground.b, 0.28)

  readonly property var vramSegments: (payload.vram && payload.vram.segments) || []
  // Which card the local models run on, and which others they could. No
  // `cards` is one card in the machine, or a daemon too old to say: nothing to
  // choose either way.
  readonly property var gpuInfo: payload.gpu || ({})
  readonly property string gpuChosen: String(root.gpuInfo.device || "")
  readonly property var gpuCards: root.gpuInfo.cards || []
  readonly property var gpuUnseen: root.gpuInfo.unseen || []
  readonly property bool gpuMissing: root.gpuChosen !== "" && root.gpuInfo.found !== true
  // A chosen card that is not here keeps its chip, so the choice stays on
  // screen to be changed rather than looking like "automatic".
  readonly property var gpuChoices: {
    var out = [{ v: "", label: root.t("models.gpu.auto") }]
    root.gpuCards.forEach(function (c) { out.push({ v: c.name, label: c.name }) })
    if (root.gpuMissing) out.push({ v: root.gpuChosen, label: root.gpuChosen })
    return out
  }
  // An integrated GPU has no pool of its own -- the daemon reports system RAM
  // and says so, and the two readings need different words for the same bar.
  readonly property bool unifiedMem: ((payload.vram || {}).unified === true)
  function segColor(kind) {
    if (kind === "speech") return root.speechColor
    if (kind === "llm") return root.llmColor
    return root.otherColor
  }
  function segLabel(kind) {
    if (kind === "speech") return root.t("models.seg.speech")
    if (kind === "llm") return root.t("models.seg.llm")
    return root.t("models.seg.other")
  }

  // The fields are a detour, not the page: three rows say what is configured,
  // and only the one you are changing needs to be open.
  // The remote speech endpoint. It had no payload at all, so the console
  // offered a "remote API" engine card with nothing behind it — the engine
  // could be selected and never configured.
  readonly property var speechApi: payload.speech_api || ({})
  readonly property bool speechApiBlank: {
    var a = root.speechApi
    if (a.provider === undefined) return false
    // A provider preset supplies the URL, so blank means neither is there.
    // `ready`, not `has_key`: an endpoint that wants no key at all is
    // configured, and asking about the key said it was not.
    return (String(a.base_url || "") === ""
            && String(a.default_base_url || "") === "")
           || a.ready !== true
  }
  property var speechApiOpen: null
  readonly property bool editingSpeechApi: root.speechApiOpen !== null
                                           ? root.speechApiOpen === true
                                           : root.speechApiBlank

  // The endpoint panel starts open while there is nothing in it.
  //
  // It was collapsed behind an Edit button always, which was right for an
  // endpoint already set up — and wrong for one that has never been touched,
  // where a button nobody has a reason to press is indistinguishable from
  // there being no way to do it at all. So: open until it is configured,
  // closed once it is, and whatever the user clicks wins over both.
  property var apiOpen: null
  // Open by default only where it is needed: a mode's step names the API
  // and the API is not set up. Blank alone opened it for everyone who has
  // never wanted a remote model, which is most people.
  readonly property bool apiBlank: {
    var a = root.entryNamed("api")
    return a ? ((a.used_by || []).length > 0
                && (String(a.base_url || "") === "" || a.ready !== true)) : false
  }
  readonly property bool editingApi: root.apiOpen !== null ? root.apiOpen === true
                                                          : root.apiBlank

  // The configured entry behind one of the three kinds, or null when the
  // config has none — an older config may predate them.
  function entryNamed(key) {
    var l = payload.llm || []
    for (var i = 0; i < l.length; i++)
      if (String(l[i].name) === String(key)) return l[i]
    return null
  }

  // An entry's kind as the cards name it: `local: llama-server is not
  // installed` put a config key in front of the one sentence on the page
  // written for someone to act on.
  function llmKindName(key) {
    return key === "agent" ? root.t("models.k.agent")
         : key === "api" ? root.t("models.k.api")
         : key === "local" ? root.t("models.k.local")
         : String(key || "")
  }

  // "127.0.0.1:43593" reads better in a strip than the whole URL.
  function hostport(url) {
    var u = String(url || "")
    if (u === "") return ""
    return u.replace(/^[a-z]+:\/\//, "")
  }

  Tones { id: tones }

  // Advanced opens once and stays open while the console does.
  property bool advancedOpen: false

  // One column, the common half first. Two columns side by side — speech on
  // the left, LLM on the right — put a card with five fixed-width parts into
  // half of the console, and at the console's own size both columns ran off
  // their edges: the notes were cut at the divider and the LLM statuses at
  // the window. What is running, with its pid and port, and the memory bar
  // are for when something is wrong, and fold under Advanced at the bottom.
  Flickable {
    id: pane
    anchors.fill: parent
    clip: true
    ScrollBar.vertical: ScrollBar {}
    contentHeight: col.implicitHeight + root.pad * 2

    ColumnLayout {
      id: col
      x: root.pad
      y: root.pad
      width: Math.min(pane.width - root.pad * 2, Style.space(960))
      spacing: Style.space(22)

      // ================= VOICE RECOGNITION =================
      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(10)
        SectionTitle { rule: false; title: root.t("models.speech"); note: root.t("models.speechsub") }

        // -- engines, single choice --
        Repeater {
          model: [
            { id: "local-whispercpp", name: root.t("models.e.vulkan"),
              detail: root.t("models.e.vulkan.sub"),
              note: root.t("models.e.vulkan.note") },
            { id: "api", name: root.t("models.e.api"),
              detail: root.t("models.e.api.sub"),
              note: root.t("models.e.api.note") }
          ]
          ConfigCard {
            readonly property var eng: modelData
            readonly property bool up: root.daemonUp && root.speechLive
                                       && root.engineIs(eng.id, root.speechNow.backend)
            selectable: true
            selected: root.engineIs(eng.id, root.payload.backend)
            running: up
            name: eng.name
            // The weights, not the engine: the detail line below already
            // says what the engine is, and naming it here put it twice in
            // one card. The LLM cards follow the same rule — the model when
            // there is one, the engine only when there is not.
            secondary: up ? String(root.speechNow.model || root.speechNow.engine || "").replace("ggml:", "")
                          : ""
            detail: eng.detail
            // Selected and not up is a fault here, unlike an LLM server,
            // which is cold until a take reaches it.
            status: up ? root.t("models.running")
                    : (root.engineIs(eng.id, root.payload.backend) && root.daemonUp
                       ? root.t("models.notloaded") : "")
            statusColor: up ? Color.accent : Color.urgent
            note: eng.note
            noteColor: eng.id === "api" ? tones.warn : Color.muted
            onChosen: {
              if (eng.id === "api") { root.speechDraft = true; root.speechApiOpen = true }
              else {
                root.speechDraft = false
                // Already local: the weights' Use button is how one local
                // engine gives way to the other, not this card.
                if (!root.localSpeech(root.payload.backend))
                  root.command("omavoi config set speech.backend " + root.localEngineForActive())
              }
            }
          }
        }

        // -- the daemon has not caught up --
        Rectangle {
          Layout.fillWidth: true
          Layout.topMargin: Style.space(4)
          visible: root.stale
          implicitHeight: staleRow.implicitHeight + Style.space(16)
          color: Qt.rgba(Color.urgent.r, Color.urgent.g, Color.urgent.b, 0.09)
          border.width: 1
          border.color: Color.urgent
          radius: Style.cornerRadius
          RowLayout {
            id: staleRow
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: Style.space(11)
            spacing: Style.space(10)
            ColumnLayout {
              Layout.fillWidth: true
              spacing: 1
              OmText {
                text: root.t("models.stale")
                size: "body"
                color: Color.foreground
              }
              OmText {
                Layout.fillWidth: true
                elide: Text.ElideRight
                text: root.t("models.loaded") + String(root.speechNow.model || "").replace("ggml:", "")
                      + "   ·   " + root.t("models.configured")
                      + String(root.payload.active || "").replace("ggml:", "")
                color: Color.muted
              }
            }
            Button {
              text: root.t("models.restart")
              bordered: true
              fontSize: Style.font.caption
              onClicked: root.command("systemctl --user restart omavoid")
            }
          }
        }

        // ---- the remote endpoint, when speech is the one going out ------
        //
        // Only where it applies. It sat open on every visit, three fields and
        // a Test button, above the local models of an engine that was not
        // the remote one — the one part of the page that did nothing.
        RowLayout {
          visible: (root.payload.backend === "api" || root.speechDraft) && root.speechApi.provider !== undefined
          Layout.topMargin: Style.space(4)
          Layout.fillWidth: true
          spacing: Style.space(10)
          OmText {
            text: root.t("models.speechapi")
            size: "body"
            color: Color.muted
          }
          OmText {
            Layout.fillWidth: true
            elide: Text.ElideRight
            text: root.t("models.speechapi.sub")
            color: Color.muted
          }
          OmChip {
            label: root.editingSpeechApi ? root.t("models.f.close")
                                         : root.t("models.f.edit")
            on: root.editingSpeechApi
            onClicked: root.speechApiOpen = !root.editingSpeechApi
          }
        }

        EndpointFields {
          Layout.fillWidth: true
          Layout.leftMargin: Style.space(22)
          visible: (root.payload.backend === "api" || root.speechDraft) && root.editingSpeechApi
                   && root.speechApi.provider !== undefined
          strings: root.strings
          prefix: "speech.api"
          objectName: "speechEndpoint"
          activateOnSave: root.payload.backend !== "api"
          saving: root.saving
          onCommandBatch: function(commands) { root.commandBatch(commands) }
          // Whatever ApiWhisperBackend will read it by. Hardcoding a name
          // here stored a key nothing would ever have found.
          secretName: String(root.speechApi.key_name || "speech-api")
          checkArgv: ["omavoi", "speech", "check", "--json"]
          baseUrl: String(root.speechApi.base_url || "")
          model: String(root.speechApi.model || "")
          hasKey: root.speechApi.has_key === true
          keySource: String(root.speechApi.key_source || "")
          keyEnv: String(root.speechApi.key_env || "")
          // The preset's values as placeholders: what applies when the field is
          // left empty, rather than something that happens invisibly.
          defaultBaseUrl: String(root.speechApi.default_base_url || "")
          defaultModel: String(root.speechApi.default_model || "")
          onCommand: function (c) { root.command(c) }
          onCommandArgs: function (a) { root.commandArgs(a) }
        }

        Button {
          visible: root.speechDraft && root.payload.backend !== "api"
          text: root.t("word.cancel"); bordered: true; fontSize: Style.font.caption
          onClicked: root.speechDraft = false
        }
        // -- the voice models --
        ColumnLayout {
          Layout.fillWidth: true
          Layout.topMargin: Style.space(8)
          spacing: Style.space(2)
          OmText {
            text: root.t("models.list.speech")
            size: "body"
            color: Color.foreground
          }
          // The table is the local engine's weights. With the remote engine
          // selected it is still true and no longer relevant, and saying so
          // is cheaper than a user wondering why "use" changed nothing they
          // could hear.
          OmText {
            Layout.fillWidth: true
            Layout.maximumWidth: Style.space(680)
            wrapMode: Text.Wrap
            text: root.payload.backend === "api" ? root.t("models.speechapi.cat")
                                                 : root.t("models.list.speech.sub")
            color: root.payload.backend === "api" ? tones.warn : Color.muted
          }
        }
        Button {
          visible: root.payload.backend === "api"
          text: root.t("models.localfiles"); bordered: true; fontSize: Style.font.caption
          onClicked: root.localModelsOpen = !root.localModelsOpen
        }
        Repeater {
          model: root.payload.backend === "api" && !root.localModelsOpen ? [] : root.speechModels
          ModelRow {
            m: modelData
            strings: root.strings
            pulling: root.pulling
            useCommand: root.payload.backend === "api" ? "" : "omavoi model use " + modelData.key
            useLabel: root.t("models.usespeech")
            activeLabel: root.t("models.chosenspeech")
            onCommand: function (c) { root.command(c) }
          }
        }
      }

      // ================= AI REWRITE =================
      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(10)
        SectionTitle { title: root.t("models.llm"); note: root.t("models.llmsub") }

        // Three kinds, one row each, in the same shape as the speech engines
        // above — an LLM step is one of these, and nothing else. It was an
        // open-ended list of named entries, which put an implementation detail
        // on screen as a configuration surface and read as a mess with four of
        // them. Which weights the local one runs is a per-step choice now, so
        // one row still serves modes that want different models.
        Repeater {
          model: [
            { key: "agent", name: root.t("models.k.agent"),
              detail: root.t("models.k.agent.sub") },
            { key: "local", name: root.t("models.k.local"),
              detail: root.t("models.k.local.sub") },
            { key: "api", name: root.t("models.k.api"),
              detail: root.t("models.k.api.sub") }
          ]
          ConfigCard {
            readonly property var kind: modelData
            readonly property var l: root.entryNamed(kind.key)
            readonly property var users: l ? (l.used_by || []) : []
            readonly property bool current: root.currentMode !== ""
                                            && users.indexOf(root.currentMode) >= 0
            selectable: false
            selected: false
            name: kind.name
            // What it is actually set to: the weights, or the agent's own
            // name when it has no model of ours. Not both — the detail line
            // below already names llama.cpp.
            secondary: l ? (l.model ? String(l.model).replace("llm:", "")
                                    : String(l.live_engine || l.backend || ""))
                         : ""
            // The argv note belongs on the line that says what this route
            // is, and it is only ever true of an agent whose own
            // non-interactive mode has nowhere else to take a prompt.
            detail: kind.detail + (l && l.transcript_in_argv === true
                                   ? " " + root.t("models.k.agent.argv") : "")
            // "no key" only where a key is the thing missing. It used to
            // stand for any live_problem at all, and the commonest one on
            // the local row is weights that were never downloaded --
            // llama.cpp wants no key, so the card was sending people to
            // look for a field that does not exist. The reason itself is
            // printed in full under the catalogue below either way.
            //
            // "Running" is a process of ours holding weights. A coding agent
            // has none — it starts afresh on each take — so it is ready,
            // never running.
            status: !l ? root.t("models.k.unset")
                    : l.live_problem
                      ? (l.remote === true && l.has_key !== true
                         ? root.t("models.nokey") : root.t("models.notready"))
                    : l.live_resident === true ? root.t("models.running")
                    : (l.remote ? root.t("models.ready") : root.t("models.coldshort"))
            statusColor: !l ? Qt.darker(Color.muted, 1.2)
                         : l.live_problem ? Color.urgent
                         : l.live_resident === true ? Color.accent
                         : Qt.darker(Color.muted, 1.1)
            // Whether the next take goes through it, which other modes use
            // it — the question a card is looked at for: "can I take this
            // away" — and how long its steps have taken on this machine, the
            // one thing that says a route is too slow for every take.
            note: {
              var parts = []
              var rest = users
              if (current) {
                parts.push(root.tf("models.k.current", Labels.mode(root.currentMode, root.strings)))
                rest = users.filter(function (m) { return m !== root.currentMode })
              }
              if (rest.length)
                parts.push(root.tf("models.usedby", rest.map(function (m) {
                  return Labels.mode(m, root.strings) }).join(root.t("word.sep"))))
              if (l && l.recent_seconds)
                parts.push(root.tf("models.k.recent", String(l.recent_seconds)))
              return parts.join(" · ")
            }
            noteColor: current ? Color.accent : Qt.darker(Color.muted, 1.2)
            actionLabel: kind.key === "api"
                         ? (root.editingApi ? root.t("models.f.close")
                                            : root.t("models.f.edit"))
                         : ""
            actionOn: root.editingApi
            reserveAction: true
            onAction: root.apiOpen = !root.editingApi
          }
        }

        // The one thing worth shouting about: an entry that cannot work, and
        // nothing else on its row says why.
        Repeater {
          model: (root.payload.llm || []).filter(function (l) { return !!l.live_problem })
          OmText {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            text: root.llmKindName(modelData.name) + ": " + modelData.live_problem
            color: Color.urgent
          }
        }

        // ---- the three things a remote endpoint needs -----------------------
        EndpointFields {
          Layout.fillWidth: true
          Layout.leftMargin: Style.space(22)
          visible: root.editingApi && root.entryNamed("api") !== null
          strings: root.strings
          prefix: "llm.api"
          saving: root.saving
          onCommandBatch: function(commands) { root.commandBatch(commands) }
          // The name the daemon actually reads the key by, not a guess.
          secretName: {
            var e = root.entryNamed("api")
            return e ? String(e.key_name || "openai") : "openai"
          }
          checkArgv: ["omavoi", "llm", "check", "api", "--json"]
          baseUrl: {
            var e = root.entryNamed("api"); return e ? String(e.base_url || "") : ""
          }
          model: {
            var e = root.entryNamed("api"); return e ? String(e.model || "") : ""
          }
          hasKey: {
            var e = root.entryNamed("api"); return !!(e && e.has_key)
          }
          keySource: {
            var e = root.entryNamed("api"); return e ? String(e.key_source || "") : ""
          }
          keyEnv: {
            var e = root.entryNamed("api"); return e ? String(e.key_env || "") : ""
          }
          defaultBaseUrl: "https://api.openai.com/v1"
          defaultModel: "gpt-4o-mini"
          onCommand: function (c) { root.command(c) }
          onCommandArgs: function (a) { root.commandArgs(a) }
        }

        // -- the local model's weights --
        //
        // Under AI rewrite, not in the voice table above, because they are
        // the other family's weights — same file container, different job.
        // Use points the local configuration at them, which is the global
        // switch; a mode's step can still pin different weights for itself
        // in the Modes tab.
        ColumnLayout {
          Layout.fillWidth: true
          Layout.topMargin: Style.space(8)
          spacing: Style.space(2)
          OmText {
            text: root.t("models.list.llm")
            size: "body"
            color: Color.foreground
          }
          OmText {
            Layout.fillWidth: true
            Layout.maximumWidth: Style.space(680)
            wrapMode: Text.Wrap
            text: root.t("models.list.llm.sub")
            color: Color.muted
          }
        }
        Repeater {
          model: root.llmModels
          ModelRow {
            m: modelData
            strings: root.strings
            pulling: root.pulling
            // The one real difference: LLM weights are chosen by pointing
            // the local configuration at them.
            useCommand: "omavoi config set llm." + (root.localLlms.length ? root.localLlms[0].name : "local") + ".model " + modelData.key
            onCommand: function (c) { root.command(c) }
          }
        }
      }

      // ================= ADVANCED =================
      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(12)
        FoldHeader {
          objectName: "modelsAdvanced"
          title: root.t("modes.adv")
          open: root.advancedOpen
          // The one thing in the fold worth saying while it is closed.
          summary: root.stale ? root.t("models.stale") : ""
          onToggled: root.advancedOpen = !root.advancedOpen
        }

        ColumnLayout {
          objectName: "modelsAdvancedBody"
          visible: root.advancedOpen
          Layout.fillWidth: true
          spacing: Style.space(14)

          // -- what is loaded right now --
          //
          // The rest of the page is the config: which engine is selected,
          // which weights are on disk. None of it answers "and what is
          // running", which is the question you have while dictation is
          // behaving oddly.
          ColumnLayout {
            Layout.fillWidth: true
            spacing: Style.space(4)
            OmText {
              text: root.t("models.now")
              size: "body"
              color: Color.muted
            }
            OmText {
              visible: !root.daemonUp
              Layout.fillWidth: true
              wrapMode: Text.Wrap
              text: root.t("models.nodaemon")
              color: Color.urgent
            }
            OmText {
              visible: root.daemonUp
              Layout.fillWidth: true
              wrapMode: Text.Wrap
              text: root.speechLive
                    ? (root.speechNow.engine + "  " + String(root.speechNow.model || "").replace("ggml:", "")
                       + "  [" + root.speechNow.device + "]"
                       + (root.speechNow.url ? "  " + root.hostport(root.speechNow.url) : "")
                       + (root.speechNow.pid ? "  pid " + root.speechNow.pid : ""))
                    : root.t("models.notloaded")
              color: root.speechLive ? Color.foreground : Color.urgent
            }
            // Not urgent when empty, unlike speech: an LLM server is cold
            // until a take reaches it, and that is the resting state rather
            // than a fault.
            OmText {
              visible: root.daemonUp && root.llmResident.length === 0
              Layout.fillWidth: true
              text: root.t("models.llmnone")
              color: Color.muted
            }
            Repeater {
              model: root.daemonUp ? root.llmResident : []
              OmText {
                readonly property var l: modelData
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                text: l.engine + (l.model ? "  " + String(l.model).replace("llm:", "") : "")
                      + (l.url ? "  " + root.hostport(l.url) : "")
                      + ((l.pid || 0) > 0 ? "  pid " + l.pid : "")
                color: Color.foreground
              }
            }
          }

          // ---- which card, on a machine with more than one ------------------
          //
          // Above the bar because it decides which card the bar is: naming one
          // puts every local engine on it, and the daemon then reads that card.
          ColumnLayout {
            Layout.fillWidth: true
            spacing: Style.space(5)
            visible: root.gpuCards.length > 1 || root.gpuChosen !== ""
                     || root.gpuUnseen.length > 0

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(10)
              OmText {
                text: root.t("models.gpu")
                size: "body"
                color: Color.muted
              }
              Flow {
                Layout.fillWidth: true
                spacing: Style.space(6)
                Repeater {
                  model: root.gpuChoices
                  OmChip {
                    readonly property var choice: modelData
                    objectName: "gpu:" + choice.v
                    label: choice.label
                    on: root.gpuChosen === choice.v
                    // argv, not a shell string: a card's name has spaces and
                    // brackets in it.
                    onClicked: if (!on) root.commandArgs(
                      ["omavoi", "config", "set", "gpu.device", choice.v])
                  }
                }
              }
            }
            OmText {
              visible: root.gpuMissing
              Layout.fillWidth: true
              Layout.maximumWidth: Style.space(680)
              wrapMode: Text.Wrap
              text: root.tf("models.gpu.missing", root.gpuChosen)
              color: tones.warn
            }
            Repeater {
              model: root.gpuUnseen
              OmText {
                Layout.fillWidth: true
                Layout.maximumWidth: Style.space(680)
                wrapMode: Text.Wrap
                text: root.t("models.gpu.unseen").replace("%1", modelData.name)
                                                 .replace("%2", modelData.package)
                color: Color.muted
              }
            }
            OmText {
              visible: root.gpuCards.length > 1
              Layout.fillWidth: true
              Layout.maximumWidth: Style.space(680)
              wrapMode: Text.Wrap
              text: root.t("models.gpu.note")
              color: Color.muted
            }
          }

          // ---- the machine's memory, under both families -------------------
          ColumnLayout {
            Layout.fillWidth: true
            spacing: Style.space(5)
            visible: (root.payload.vram || {}).total_mb !== undefined

            RowLayout {
              Layout.fillWidth: true
              OmText {
                text: root.t(root.unifiedMem ? "models.shared" : "models.vram")
                      + ((root.payload.vram || {}).name || "")
                size: "body"
                color: Color.muted
              }
              Item { Layout.fillWidth: true }
              OmText {
                text: (((root.payload.vram || {}).used_mb || 0) / 1024).toFixed(1) + " / "
                      + (((root.payload.vram || {}).total_mb || 0) / 1024).toFixed(1) + " GB"
                size: "body"
                color: Color.foreground
              }
            }
            Rectangle {
              id: vramTrack
              Layout.fillWidth: true
              implicitHeight: Style.space(12)
              radius: Style.cornerRadius
              color: Qt.rgba(Color.foreground.r, Color.foreground.g, Color.foreground.b, 0.12)

              readonly property int totalMb: ((root.payload.vram || {}).total_mb || 0)

              // Stacked left to right in the order the segments arrive, so the
              // two families keep the same place every time you look.
              Row {
                anchors.fill: parent
                spacing: 0
                Repeater {
                  model: root.vramSegments
                  Rectangle {
                    readonly property var seg: modelData
                    visible: seg.used_mb > 0
                    width: vramTrack.totalMb > 0
                           ? vramTrack.width * Math.max(0, Math.min(1,
                               seg.used_mb / vramTrack.totalMb))
                           : 0
                    height: vramTrack.height
                    color: root.segColor(seg.kind)
                    opacity: seg.kind === "other" ? 1.0 : 0.8
                  }
                }
              }

              // Fallback for a daemon too old to send segments: the single fill
              // this replaced, rather than an empty track.
              Rectangle {
                visible: root.vramSegments.length === 0
                width: vramTrack.totalMb > 0
                       ? vramTrack.width * Math.max(0, Math.min(1,
                           ((root.payload.vram || {}).used_mb || 0) / vramTrack.totalMb))
                       : 0
                height: parent.height
                color: Color.accent
                opacity: 0.65
              }
            }

            // -- legend --
            //
            // A two-colour bar with no key is a puzzle, and which colour is
            // which is exactly the thing being asked.
            Flow {
              Layout.fillWidth: true
              spacing: Style.space(14)
              visible: root.vramSegments.length > 0
              Repeater {
                model: root.vramSegments
                Row {
                  readonly property var seg: modelData
                  visible: seg.used_mb > 0
                  spacing: Style.space(5)
                  Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(9); height: Style.space(9)
                    radius: Style.space(2)
                    color: root.segColor(seg.kind)
                    opacity: seg.kind === "other" ? 1.0 : 0.8
                  }
                  OmText {
                    text: root.segLabel(seg.kind) + "  "
                          + (seg.used_mb / 1024).toFixed(1) + " GB"
                    color: Color.foreground
                  }
                  OmText {
                    text: seg.label
                    color: Color.muted
                  }
                }
              }
            }
            OmText {
              Layout.fillWidth: true
              Layout.maximumWidth: Style.space(680)
              wrapMode: Text.Wrap
              text: root.t(root.unifiedMem ? "models.sharednote" : "models.vramnote")
              color: Color.muted
            }
          }

          OmText {
            Layout.fillWidth: true
            Layout.maximumWidth: Style.space(680)
            wrapMode: Text.Wrap
            text: root.tf("models.outside", root.payload.root || root.t("models.ourstore"))
            color: Color.muted
          }
          OmText {
            Layout.fillWidth: true
            Layout.maximumWidth: Style.space(680)
            wrapMode: Text.Wrap
            text: root.t("models.endpointnote")
            color: Color.muted
          }
        }
      }
    }
  }
}
