import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import "ICD10.js" as ICD10

Panel {
  id: root

  moduleName: "yamz8.icd10chy"
  ipcTarget: "yamz8.icd10chy"
  // The panel's own IpcHandler below replaces the one Panel installs, so
  // that lookup() can join the stock open/close/toggle methods on the same
  // target instead of contending with them for it.
  manageIpc: false

  implicitWidth: barButton.implicitWidth
  implicitHeight: barButton.implicitHeight

  // A luggage tag (U+F04F9) from the Material Design Icons range, drawn from
  // Omarchy's configured Nerd Font so it stays monochrome and theme-tinted.
  // A tag reads as "a label attached to a thing", which is what a diagnosis
  // code is, and no other installed widget uses it - pubmedchy takes the book
  // and clinical-trialchy the flask.
  readonly property string icdIcon: "󰓹"
  // Hard ceiling on how much of an NLM response the shell will ever hold. A
  // twelve-row answer is a couple of kilobytes, so 2 MiB is pure headroom
  // that still stops a hostile or hijacked endpoint from growing the shell
  // process without bound. Enforced in the fetch pipeline and re-checked here
  // before anything is parsed.
  readonly property int maxResponseBytes: 2 * 1024 * 1024
  readonly property int resultLimit: ICD10.clampResultLimit(setting("resultLimit", 8))
  // Descriptions run from three words to a full line and a half, so rows size
  // themselves and the list takes whatever they need up to this ceiling. That
  // keeps a short code list tight instead of padding every row to fit the
  // longest description the API can return.
  readonly property int maxResultsHeight: Style.space(430)
  readonly property int resultsHeight: results.length > 0 ? Math.min(resultList.contentHeight, root.maxResultsHeight) : 0
  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color accent: Color.accent
  readonly property color selectedBackground: Color.menu.selectedBackground
  readonly property color selectedText: Color.menu.selectedText
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  property string query: ""
  property string searchMode: "auto"
  property string resultsQuery: ""
  property string lastSignature: ""
  property var results: []
  property int totalCount: 0
  property int selectedIndex: 0
  property bool searching: false
  property bool aborting: false
  // A lookup that arrives while a request is in flight is remembered
  // rather than dropped, and replayed once that request settles.
  property bool pendingSearch: false
  property string errorText: ""
  property string copiedCode: ""

  function searchSignature() {
    return root.query.trim() + "\n" + root.searchMode
  }

  function modeLabel() {
    if (root.searchMode === "term") return "Description"
    if (root.searchMode === "code") return "Code"
    return ICD10.looksLikeCode(root.query) ? "Auto · code" : "Auto · description"
  }

  function restoreDefaults() {
    root.searchMode = ICD10.modeKey(root.setting("defaultMode", "auto"))
  }

  function stopRequests() {
    if (searchProcess.running) searchProcess.running = false
  }

  function clearSensitiveState() {
    root.aborting = true
    root.pendingSearch = false
    root.stopRequests()
    root.query = ""
    // The field owns the text once it has been typed in, so clearing the
    // query alone would leave the panel showing a term it no longer holds -
    // and a later lookup of that same term would set text to what it already
    // was, fire no change, and search for nothing.
    if (searchField)
      searchField.text = ""
    root.resultsQuery = ""
    root.lastSignature = ""
    root.results = []
    root.totalCount = 0
    root.selectedIndex = 0
    root.searching = false
    root.errorText = ""
    root.copiedCode = ""
  }

  // Called wherever a request settles. Replaying through callLater keeps
  // runSearch off its own call stack.
  function replayPendingSearch() {
    if (!root.pendingSearch)
      return

    root.pendingSearch = false
    Qt.callLater(function () {
      root.runSearch()
    })
  }

  function failWith(message) {
    root.searching = false
    root.results = []
    root.totalCount = 0
    root.errorText = message
    root.replayPendingSearch()
  }

  // curl is capped twice over. --max-filesize stops the transfer at the limit
  // even when the endpoint declares no Content-Length, and the head -c stage
  // holds the same bound on curl builds that only honour a declared length.
  // pipefail keeps curl's own status as the pipeline status, so timeouts and
  // transport failures still reach onExited unchanged. The URL is passed as a
  // positional argument and after --, never spliced into the script text.
  function fetchCommand(url) {
    return [
      "bash",
      "-c",
      "set -o pipefail; "
        + "curl -fsS --max-time 12 --connect-timeout 5 "
        + "--max-filesize " + root.maxResponseBytes + " "
        + "--user-agent icd10chy/1.0 -- \"$1\" "
        + "| head -c " + root.maxResponseBytes,
      "icd10chy",
      url
    ]
  }

  // A response that reaches the cap was truncated mid-flight and cannot be
  // valid JSON, so it is refused before any parser sees it.
  function refuseOversized(raw) {
    if (raw.length < root.maxResponseBytes) return false
    root.failWith("The code index returned an oversized response — narrow the search and retry")
    return true
  }

  function runSearch() {
    var url = ICD10.buildSearchUrl(root.query, root.searchMode, root.resultLimit)
    if (!url) {
      searchField.forceActiveFocus()
      return
    }
    if (root.searching) {
      root.pendingSearch = true
      return
    }
    root.aborting = false
    root.searching = true
    root.errorText = ""
    root.copiedCode = ""
    root.results = []
    root.totalCount = 0
    root.selectedIndex = 0
    root.resultsQuery = root.query.trim()
    root.lastSignature = root.searchSignature()
    searchProcess.command = root.fetchCommand(url)
    searchProcess.running = true
  }

  function applySearch(raw) {
    if (!root.opened || root.aborting) return
    if (root.refuseOversized(raw)) return

    var parsed
    try {
      parsed = ICD10.parseSearchResponse(raw)
    } catch (error) {
      root.failWith("The code index returned an unreadable response — retry shortly")
      return
    }

    root.totalCount = parsed.totalCount
    root.results = parsed.codes
    root.selectedIndex = 0
    root.searching = false
    root.errorText = parsed.codes.length === 0
    root.replayPendingSearch()
      ? "No billable code matched — try fewer words, or switch how the query is matched"
      : ""
  }

  function networkError(exitCode) {
    // 28 is curl's timeout. 63 is --max-filesize, 23 is curl failing to write
    // once head -c has closed the pipe, and 141 is that same stage seen as
    // SIGPIPE — all three mean the response outgrew the cap.
    if (exitCode === 28) return "The code index timed out — check the connection and retry"
    if (exitCode === 63 || exitCode === 23 || exitCode === 141)
      return "The code index returned an oversized response — narrow the search and retry"
    return "The code index is unavailable — check the connection and retry"
  }

  function refreshAfterModeChange() {
    if (root.resultsQuery !== "" && !root.searching) root.runSearch()
  }

  function moveSelection(delta) {
    if (root.results.length === 0) return
    root.selectedIndex = Math.max(0, Math.min(root.results.length - 1, root.selectedIndex + delta))
    resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
  }

  function selectedCode() {
    if (root.selectedIndex < 0 || root.selectedIndex >= root.results.length) return null
    return root.results[root.selectedIndex]
  }

  // Copying is the primary action: a coder wants the code on the clipboard,
  // not a browser tab. The panel stays open so the next code is one keystroke
  // away. The code is passed after -- as its own argument, never through a
  // shell.
  function copySelected() {
    var entry = root.selectedCode()
    if (!entry || entry.code === "") return
    Quickshell.execDetached(["wl-copy", "--", entry.code])
    root.copiedCode = entry.code
  }

  function openSelected() {
    var entry = root.selectedCode()
    if (!entry || entry.url === "") return
    Quickshell.execDetached(["omarchy-launch-browser", entry.url])
    root.close()
  }

  function openCodeSet() {
    Quickshell.execDetached(["omarchy-launch-browser", ICD10.BROWSER_URL])
    root.close()
  }

  function handleKey(event) {
    if (event.key === Qt.Key_Escape) {
      root.close()
      return true
    }
    if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
      root.switchPanel((event.modifiers & Qt.ShiftModifier) || event.key === Qt.Key_Backtab ? -1 : 1)
      return true
    }
    if (event.key === Qt.Key_Down) {
      root.moveSelection(1)
      return true
    }
    if (event.key === Qt.Key_Up) {
      root.moveSelection(-1)
      return true
    }
    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
      if (root.searching || root.results.length === 0
          || root.lastSignature !== root.searchSignature()) root.runSearch()
      else if (event.modifiers & Qt.ControlModifier) root.openSelected()
      else root.copySelected()
      return true
    }
    return false
  }

  onOpenedChanged: {
    root.clearSensitiveState()
    root.restoreDefaults()
    if (root.opened) Qt.callLater(function () {
      searchField.forceActiveFocus()
    })
  }

  IpcHandler {
    target: root.ipcTarget

    function open(): void {
      root.open()
    }
    function close(): void {
      root.close()
    }
    function show(): void {
      root.open()
    }
    function hide(): void {
      root.close()
    }
    function toggle(): void {
      root.toggle()
    }
    // Look a code up from a keybinding or a script:
    //   omarchy-shell yamz8.icd10chy lookup "chest pain"
    // The text is written to the field rather than to root.query, because the
    // field owns the query once it has been typed in and would otherwise keep
    // showing the previous term.
    function lookup(query: string): string {
      var normalized = String(query || "").trim()
      if (normalized === "")
        return "empty query"

      root.open()
      searchField.text = normalized
      Qt.callLater(function () {
        root.runSearch()
      })
      return "ok"
    }
    // Copy whatever is selected, so a keybinding can pair with lookup to put
    // the closest code on the clipboard without touching the panel.
    function copy(): string {
      var entry = root.selectedCode();
      if (!entry)
        return "no selection";

      root.copySelected();
      return entry.code;
    }
  }

  Process {
    id: searchProcess

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applySearch(text)
    }
    stderr: StdioCollector {
      waitForEnd: true
    }
    onExited: function (exitCode) {
      if (root.aborting) {
        root.aborting = false
        return
      }
      if (exitCode !== 0 && root.opened) root.failWith(root.networkError(exitCode))
    }
  }

  BarIconButton {
    id: barButton

    anchors.fill: parent
    bar: root.bar
    text: root.icdIcon
    tooltipText: "icd10chy · look up billable ICD-10-CM codes"

    onPressed: function (mouseButton) {
      if (mouseButton === Qt.RightButton) root.openCodeSet()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: popout

    anchorItem: barButton
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: searchField
    contentWidth: popout.fittedContentWidth(Style.space(700))
    contentHeight: popout.fittedContentHeight(content.implicitHeight, Style.space(820))

    Column {
      id: content

      width: parent.width
      spacing: Style.space(12)

      PanelHero {
        width: parent.width
        title: "icd10chy"
        meta: "NLM ICD-10-CM billable code index"
        detail: "LIVE"
        foreground: root.foreground
        fontFamily: root.fontFamily

        iconComponent: Component {
          Text {
            text: root.icdIcon
            textFormat: Text.PlainText
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.display
          }
        }

        trailingControl: Component {
          Button {
            text: "ICD-10 at CMS"
            bordered: true
            foreground: root.foreground
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            onClicked: root.openCodeSet()
          }
        }
      }

      PanelSeparator {
        width: parent.width
        foreground: root.foreground
      }

      Column {
        width: parent.width
        spacing: Style.space(8)

        PanelSectionHeader {
          width: parent.width
          text: "FIND A CODE"
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        Row {
          width: parent.width
          spacing: Style.spacing.sm

          TextField {
            id: searchField

            width: parent.width - searchButton.width - parent.spacing
            foreground: root.foreground
            placeholderText: "Type 2 diabetes, chest pain, E11, J45.20…"
            text: root.query
            onTextChanged: {
              root.query = text
              root.copiedCode = ""
            }
            Keys.priority: Keys.BeforeItem
            Keys.onPressed: function (event) {
              if (root.handleKey(event)) event.accepted = true
            }
          }

          Button {
            id: searchButton

            width: Math.max(Style.space(88), implicitWidth)
            text: root.searching ? "Looking…" : "Look up"
            bordered: true
            selected: true
            enabled: root.query.trim() !== "" && !root.searching
            opacity: enabled ? 1 : 0.45
            foreground: root.foreground
            accent: root.accent
            fontFamily: root.fontFamily
            onClicked: root.runSearch()
          }
        }

        Text {
          width: parent.width
          text: root.copiedCode !== "" ? "Copied " + root.copiedCode + " to the clipboard"
            : root.results.length > 0 && root.lastSignature !== root.searchSignature()
              ? "Query changed — press Enter or Look up to refresh these results"
              : "A description, or a code prefix such as E11 or S72"
          textFormat: Text.PlainText
          color: root.foreground
          opacity: root.copiedCode !== "" ? 0.8
            : root.results.length > 0 && root.lastSignature !== root.searchSignature() ? 0.72 : 0.42
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      Item {
        width: parent.width
        implicitHeight: Math.max(modeHeader.implicitHeight, modeGroup.implicitHeight)

        PanelSectionHeader {
          id: modeHeader

          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          text: "MATCH ON"
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        ButtonGroup {
          id: modeGroup

          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          options: [
            {
              value: "auto",
              label: "Auto",
              tooltip: "Match a code when the query starts like one, otherwise the description"
            },
            {
              value: "term",
              label: "Description",
              tooltip: "Always match the code description"
            },
            {
              value: "code",
              label: "Code",
              tooltip: "Always match the code itself, as a prefix"
            }
          ]
          value: root.searchMode
          foreground: root.foreground
          background: "transparent"
          accent: root.accent
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          focusable: false
          onChanged: function (value) {
            root.searchMode = value
            root.refreshAfterModeChange()
            searchField.forceActiveFocus()
          }
        }
      }

      PanelSeparator {
        width: parent.width
        foreground: root.foreground
      }

      Item {
        width: parent.width
        visible: root.results.length > 0
        implicitHeight: visible ? Math.max(resultsHeader.implicitHeight, resultsMeta.implicitHeight) : 0

        PanelSectionHeader {
          id: resultsHeader

          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          text: "BILLABLE CODES"
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        Text {
          id: resultsMeta

          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          text: ICD10.formatCount(root.totalCount) + " matches  ·  showing "
                + root.results.length + "  ·  " + root.modeLabel()
          textFormat: Text.PlainText
          color: root.foreground
          opacity: 0.48
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }

      ListView {
        id: resultList

        width: parent.width
        height: root.resultsHeight
        visible: root.results.length > 0
        clip: true
        model: root.results
        currentIndex: root.selectedIndex
        boundsBehavior: Flickable.StopAtBounds

        delegate: Rectangle {
          required property var modelData
          required property int index

          width: ListView.view.width
          height: body.implicitHeight + Style.space(22)
          radius: Style.cornerRadius / 2
          color: index === root.selectedIndex ? root.selectedBackground : "transparent"

          Rectangle {
            anchors {
              left: parent.left
              right: parent.right
              bottom: parent.bottom
            }
            visible: index < root.results.length - 1 && index !== root.selectedIndex
            height: 1
            color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.08)
          }

          Column {
            id: body

            anchors {
              left: parent.left
              right: parent.right
              verticalCenter: parent.verticalCenter
              leftMargin: Style.spacing.rowPaddingX
              rightMargin: Style.spacing.rowPaddingX
            }
            spacing: Style.space(4)

            Item {
              width: parent.width
              implicitHeight: Math.max(codeLabel.implicitHeight, nameLabel.implicitHeight)

              Text {
                id: codeLabel

                anchors.left: parent.left
                anchors.top: parent.top
                width: Style.space(92)
                text: modelData.code
                textFormat: Text.PlainText
                color: index === root.selectedIndex ? root.selectedText : root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: true
                elide: Text.ElideRight
              }

              Text {
                id: nameLabel

                anchors {
                  left: codeLabel.right
                  right: parent.right
                  top: parent.top
                  leftMargin: Style.space(12)
                }
                text: modelData.name
                textFormat: Text.PlainText
                color: index === root.selectedIndex ? root.selectedText : root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                wrapMode: Text.WordWrap
                maximumLineCount: 2
                elide: Text.ElideRight
              }
            }

            Text {
              width: parent.width
              text: (modelData.category !== "" ? "Category " + modelData.category : "Uncategorised") + (modelData.chapter !== "" ? "  \u00b7  " + modelData.chapter : "") + "  \u00b7  BILLABLE"
              textFormat: Text.PlainText
              color: index === root.selectedIndex ? root.selectedText : root.foreground
              opacity: 0.5
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }

          MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            onEntered: root.selectedIndex = index
            onClicked: function (mouse) {
              root.selectedIndex = index
              if (mouse.button === Qt.RightButton)
                root.openSelected()
              else
                root.copySelected()
            }
          }
        }
      }

      BorderSurface {
        id: emptyState

        width: parent.width
        visible: root.results.length === 0
        implicitHeight: visible ? Style.space(92) : 0
        color: Style.controlFill(false, false, root.foreground, root.accent)
        borderSpec: Border.controlSpec("normal", root.foreground, root.accent)
        radius: Style.cornerRadius

        Column {
          width: parent.width - Style.space(40)
          anchors.centerIn: parent
          spacing: Style.space(5)

          Text {
            width: parent.width
            text: root.searching ? "Searching the code index…" : root.errorText !== "" ? "Couldn’t load codes" : "Look up an ICD-10-CM code"
            textFormat: Text.PlainText
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
            horizontalAlignment: Text.AlignHCenter
          }

          Text {
            width: parent.width
            text: root.searching ? "Matching on " + root.modeLabel() : root.errorText !== "" ? root.errorText : "Search by description, or by a code prefix — every result is billable"
            textFormat: Text.PlainText
            color: root.foreground
            opacity: 0.48
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
          }
        }
      }

      PanelSeparator {
        width: parent.width
        foreground: root.foreground
      }

      Item {
        width: parent.width
        implicitHeight: Math.max(safetyNote.implicitHeight, keyHints.implicitHeight)

        Text {
          id: safetyNote

          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          text: "Reference only  ·  no patient identifiers"
          textFormat: Text.PlainText
          color: root.foreground
          opacity: 0.46
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Text {
          id: keyHints

          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          text: "↑↓ select  ·  Enter copy  ·  Ctrl+Enter open  ·  Esc close"
          textFormat: Text.PlainText
          color: root.foreground
          opacity: 0.32
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }
  }
}
